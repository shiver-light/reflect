import CoreVideo
import Foundation
import WebRTC

struct ConnectionStats {
    var state: String = "new"
    var width: Int = 0
    var height: Int = 0
    var fps: Int = 0
    var bitrateKbps: Int = 0
    var rttMs: Int = 0
    var candidateType: String = "-"
}

final class PeerTransport: NSObject {
    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        let encoderFactory = RTCDefaultVideoEncoderFactory()
        let decoderFactory = RTCDefaultVideoDecoderFactory()
        return RTCPeerConnectionFactory(encoderFactory: encoderFactory, decoderFactory: decoderFactory)
    }()

    private var peerConnection: RTCPeerConnection?
    private var videoSource: RTCVideoSource?
    private var localVideoTrack: RTCVideoTrack?
    private var videoCapturer: RTCVideoCapturer?
    private let iceLock = NSLock()
    private var pendingIce: [RTCIceCandidate] = []
    private var remoteDescSet = false

    private var statsTimer: Timer?
    private var prevBytes: Int64 = 0
    private var prevTs: Double = 0

    private let isHost: Bool
    private let onIceCandidate: (RTCIceCandidate) -> Void
    private let onConnectionStateChange: (RTCPeerConnectionState) -> Void
    private let onRemoteVideoTrack: (RTCVideoTrack) -> Void
    private let onRelayDetected: () -> Void
    private let onStats: (ConnectionStats) -> Void

    init(
        stunUrls: [String],
        isHost: Bool,
        onIceCandidate: @escaping (RTCIceCandidate) -> Void,
        onConnectionStateChange: @escaping (RTCPeerConnectionState) -> Void,
        onRemoteVideoTrack: @escaping (RTCVideoTrack) -> Void,
        onRelayDetected: @escaping () -> Void,
        onStats: @escaping (ConnectionStats) -> Void
    ) {
        self.isHost = isHost
        self.onIceCandidate = onIceCandidate
        self.onConnectionStateChange = onConnectionStateChange
        self.onRemoteVideoTrack = onRemoteVideoTrack
        self.onRelayDetected = onRelayDetected
        self.onStats = onStats
        super.init()

        let validStun = stunUrls.filter { $0.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("stun:") }
        let config = RTCConfiguration()
        config.iceServers = [RTCIceServer(urlStrings: validStun)]
        config.sdpSemantics = .unifiedPlan
        config.iceTransportPolicy = .all
        config.continualGatheringPolicy = .gatherContinually

        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        self.peerConnection = Self.factory.peerConnection(with: config, constraints: constraints, delegate: self)

        if isHost {
            let source = Self.factory.videoSource(forScreenCast: true)
            let track = Self.factory.videoTrack(with: source, trackId: "reflect_screen_v0")
            track.isEnabled = true
            let sender = peerConnection?.add(track, streamIds: ["reflect_stream"])
            if let params = sender?.parameters {
                for enc in params.encodings {
                    enc.maxBitrateBps = NSNumber(value: 2_500_000)
                    enc.minBitrateBps = NSNumber(value: 400_000)
                    enc.maxFramerate = NSNumber(value: 30)
                }
                sender?.parameters = params
            }
            self.videoSource = source
            self.localVideoTrack = track
            self.videoCapturer = RTCVideoCapturer(delegate: source)
        } else {
            let initParams = RTCRtpTransceiverInit()
            initParams.direction = .recvOnly
            peerConnection?.addTransceiver(of: .video, init: initParams)
        }
    }

    private var adaptedWidth: Int32 = 0
    private var adaptedHeight: Int32 = 0

    func pushFrame(pixelBuffer: CVPixelBuffer, timeStampNs: Int64, rotation: RTCVideoRotation = ._0) {
        guard let source = videoSource, let capturer = videoCapturer else { return }
        let srcW = Int32(CVPixelBufferGetWidth(pixelBuffer))
        let srcH = Int32(CVPixelBufferGetHeight(pixelBuffer))
        if srcW > 0 && srcH > 0 {
            // Preserve exact device aspect ratio while capping short edge at 720px
            let scale = min(1.0, 720.0 / Double(min(srcW, srcH)))
            let targetW = Int32((Double(srcW) * scale).rounded()) & ~1
            let targetH = Int32((Double(srcH) * scale).rounded()) & ~1
            if targetW != adaptedWidth || targetH != adaptedHeight {
                adaptedWidth = targetW
                adaptedHeight = targetH
                source.adaptOutputFormat(toWidth: targetW, height: targetH, fps: 30)
            }
        }
        let rtcBuffer = RTCCVPixelBuffer(pixelBuffer: pixelBuffer)
        let frame = RTCVideoFrame(buffer: rtcBuffer, rotation: rotation, timeStampNs: timeStampNs)
        source.capturer(capturer, didCapture: frame)
    }

    func createOffer(completion: @escaping (Result<String, Error>) -> Void) {
        let constraints = RTCMediaConstraints(
            mandatoryConstraints: ["OfferToReceiveVideo": "false", "OfferToReceiveAudio": "false"],
            optionalConstraints: nil
        )
        peerConnection?.offer(for: constraints) { [weak self] sdp, error in
            if let error {
                completion(.failure(error))
                return
            }
            guard let sdp else { return }
            self?.peerConnection?.setLocalDescription(sdp) { err in
                if let err {
                    completion(.failure(err))
                } else {
                    completion(.success(sdp.sdp))
                }
            }
        }
    }

    func handleOffer(sdp: String, completion: @escaping (Result<String, Error>) -> Void) {
        let offer = RTCSessionDescription(type: .offer, sdp: sdp)
        peerConnection?.setRemoteDescription(offer) { [weak self] err in
            if let err {
                completion(.failure(err))
                return
            }
            guard let self else { return }
            self.flushPendingIce()
            let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
            self.peerConnection?.answer(for: constraints) { ans, err2 in
                if let err2 {
                    completion(.failure(err2))
                    return
                }
                guard let ans else { return }
                self.peerConnection?.setLocalDescription(ans) { err3 in
                    if let err3 {
                        completion(.failure(err3))
                    } else {
                        completion(.success(ans.sdp))
                    }
                }
            }
        }
    }

    func handleAnswer(sdp: String, completion: @escaping (Error?) -> Void) {
        let answer = RTCSessionDescription(type: .answer, sdp: sdp)
        peerConnection?.setRemoteDescription(answer) { [weak self] err in
            if err == nil {
                self?.flushPendingIce()
            }
            completion(err)
        }
    }

    func addRemoteIce(candidate: RTCIceCandidate) {
        if Self.isRelayCandidate(candidate.sdp) {
            onRelayDetected()
            return
        }
        iceLock.lock()
        if !remoteDescSet {
            pendingIce.append(candidate)
            iceLock.unlock()
            return
        }
        iceLock.unlock()
        peerConnection?.add(candidate) { _ in }
    }

    func dispose() {
        statsTimer?.invalidate()
        statsTimer = nil
        peerConnection?.close()
        peerConnection = nil
        localVideoTrack = nil
        videoSource = nil
        videoCapturer = nil
        pendingIce.removeAll()
    }

    static func isRelayCandidate(_ sdp: String) -> Bool {
        let lower = sdp.lowercased()
        return lower.contains(" typ relay") || lower.hasPrefix("typ relay")
    }

    private func flushPendingIce() {
        iceLock.lock()
        remoteDescSet = true
        let toAdd = pendingIce
        pendingIce.removeAll()
        iceLock.unlock()
        toAdd.forEach { peerConnection?.add($0) { _ in } }
    }

    private func startStatsLoop() {
        DispatchQueue.main.async { [weak self] in
            self?.statsTimer?.invalidate()
            self?.statsTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                self?.collectStats()
            }
        }
    }

    private func collectStats() {
        peerConnection?.statistics { [weak self] report in
            guard let self else { return }
            var stats = ConnectionStats()
            stats.state = "connected"

            var localCandidates: [String: String] = [:]
            var selectedPairId: String?

            for (_, stat) in report.statistics {
                if stat.type == "local-candidate" {
                    localCandidates[stat.id] = (stat.values["candidateType"] as? String) ?? "unknown"
                } else if stat.type == "transport" {
                    selectedPairId = stat.values["selectedCandidatePairId"] as? String
                } else if (stat.type == "outbound-rtp" || stat.type == "inbound-rtp"),
                          (stat.values["kind"] as? String) == "video" {
                    stats.width = (stat.values["frameWidth"] as? NSNumber)?.intValue ?? stats.width
                    stats.height = (stat.values["frameHeight"] as? NSNumber)?.intValue ?? stats.height
                    stats.fps = (stat.values["framesPerSecond"] as? NSNumber)?.intValue ?? stats.fps
                    let bytes = ((stat.values["bytesSent"] ?? stat.values["bytesReceived"]) as? NSNumber)?.int64Value ?? 0
                    let ts = stat.timestamp_us / 1000.0
                    if self.prevTs > 0 && ts > self.prevTs {
                        stats.bitrateKbps = Int((Double(bytes - self.prevBytes) * 8.0) / (ts - self.prevTs))
                    }
                    self.prevBytes = bytes
                    self.prevTs = ts
                }
            }

            for (_, stat) in report.statistics {
                if stat.type == "candidate-pair",
                   ((selectedPairId != nil && stat.id == selectedPairId) ||
                    ((stat.values["nominated"] as? Bool) == true && (stat.values["state"] as? String) == "succeeded")) {
                    let rttSec = (stat.values["currentRoundTripTime"] as? NSNumber)?.doubleValue ?? 0
                    stats.rttMs = Int(rttSec * 1000)
                    if let localId = stat.values["localCandidateId"] as? String {
                        stats.candidateType = localCandidates[localId] ?? "direct"
                        if stats.candidateType == "relay" {
                            DispatchQueue.main.async { self.onRelayDetected() }
                        }
                    }
                }
            }

            DispatchQueue.main.async {
                self.onStats(stats)
            }
        }
    }
}

extension PeerTransport: RTCPeerConnectionDelegate {
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        if Self.isRelayCandidate(candidate.sdp) { return }
        onIceCandidate(candidate)
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        DispatchQueue.main.async { [weak self] in
            self?.onConnectionStateChange(newState)
            if newState == .connected {
                self?.startStatsLoop()
            }
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd rtpReceiver: RTCRtpReceiver, streams mediaStreams: [RTCMediaStream]) {
        if let track = rtpReceiver.track as? RTCVideoTrack {
            DispatchQueue.main.async { [weak self] in
                self?.onRemoteVideoTrack(track)
            }
        }
    }
}
