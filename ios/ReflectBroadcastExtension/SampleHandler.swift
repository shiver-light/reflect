import CoreVideo
import Foundation
import ReplayKit
import WebRTC

/// ReplayKit Broadcast Upload Extension.
/// Owns SignalingClient + PeerTransport directly so screen sharing continues
/// uninterrupted when the host switches away from ReflectApp to any other app.
final class SampleHandler: RPBroadcastSampleHandler {
    private var signaling: SignalingClient?
    private var transport: PeerTransport?
    private var config: BroadcastSessionConfig?
    private var lastFrameTsNs: UInt64 = 0
    private var isNegotiating = false

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        guard let cfg = BroadcastIPC.loadConfig(), let url = URL(string: cfg.wsUrl) else {
            let err = NSError(
                domain: "com.reflect.app",
                code: 1,
                userInfo: [NSLocalizedFailureReasonErrorKey: "No active Reflect session. Open Reflect, accept a viewer, then start broadcast."]
            )
            finishBroadcastWithError(err)
            return
        }
        self.config = cfg
        BroadcastIPC.postNotification(BroadcastIPC.startedNotification)

        let client = SignalingClient(
            url: url,
            onMessage: { [weak self] type, _, payload in
                self?.handleSignalMessage(type: type, payload: payload)
            },
            onOpen: { [weak self] in
                guard let self, let cfg = self.config else { return }
                self.signaling?.send(
                    type: "rejoin_session",
                    payload: [
                        "sessionId": cfg.sessionId,
                        "role": "host",
                        "peerSecret": cfg.peerSecret
                    ]
                )
            },
            onClose: { [weak self] clean, _ in
                guard let self, !clean else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                    self?.signaling?.connect()
                }
            }
        )
        self.signaling = client
        DispatchQueue.main.async {
            client.connect()
        }
    }

    override func broadcastFinished() {
        if let cfg = config {
            signaling?.send(type: "end_session", payload: ["reason": "broadcast_finished"], sessionId: cfg.sessionId)
        }
        cleanup()
        BroadcastIPC.postNotification(BroadcastIPC.finishedNotification)
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }
        let nowNs = DispatchTime.now().uptimeNanoseconds
        if nowNs - lastFrameTsNs < 33_000_000 { // ~30 FPS cap
            return
        }
        lastFrameTsNs = nowNs
        let rotation = sampleRotation(sampleBuffer)
        transport?.pushFrame(pixelBuffer: pixelBuffer, timeStampNs: Int64(nowNs), rotation: rotation)
    }

    private func sampleRotation(_ sampleBuffer: CMSampleBuffer) -> RTCVideoRotation {
        guard let orientationNum = CMGetAttachment(
            sampleBuffer,
            key: RPVideoSampleOrientationKey as CFString,
            attachmentModeOut: nil
        ) as? NSNumber else {
            return ._0
        }
        switch CGImagePropertyOrientation(rawValue: orientationNum.uint32Value) {
        case .left:
            return ._90
        case .down:
            return ._180
        case .right:
            return ._270
        default:
            return ._0
        }
    }

    private func handleSignalMessage(type: String, payload: [String: Any]) {
        guard let cfg = config else { return }
        switch type {
        case "session_ready":
            guard !isNegotiating else { return }
            isNegotiating = true
            startTransportAndOffer(cfg: cfg)

        case "signal_answer":
            guard let sdp = payload["sdp"] as? String else { return }
            transport?.handleAnswer(sdp: sdp) { _ in }

        case "signal_ice":
            guard let cand = payload["candidate"] as? String else { return }
            let sdpMid = payload["sdpMid"] as? String
            let idx = payload["sdpMLineIndex"] as? Int32 ?? 0
            transport?.addRemoteIce(candidate: RTCIceCandidate(sdp: cand, sdpMLineIndex: idx, sdpMid: sdpMid))

        case "session_ended":
            cleanup()
            let err = NSError(
                domain: "com.reflect.app",
                code: 2,
                userInfo: [NSLocalizedFailureReasonErrorKey: "Reflect session ended."]
            )
            finishBroadcastWithError(err)

        default:
            break
        }
    }

    private func startTransportAndOffer(cfg: BroadcastSessionConfig) {
        transport?.dispose()
        transport = PeerTransport(
            stunUrls: cfg.iceServers,
            isHost: true,
            onIceCandidate: { [weak self] cand in
                guard let self else { return }
                self.signaling?.send(
                    type: "signal_ice",
                    payload: [
                        "candidate": cand.sdp,
                        "sdpMid": cand.sdpMid ?? "",
                        "sdpMLineIndex": cand.sdpMLineIndex
                    ],
                    sessionId: cfg.sessionId
                )
            },
            onConnectionStateChange: { [weak self] pcState in
                if pcState == .failed {
                    self?.signaling?.send(type: "end_session", payload: ["reason": "p2p_failed"], sessionId: cfg.sessionId)
                    self?.cleanup()
                }
            },
            onRemoteVideoTrack: { _ in },
            onRelayDetected: { [weak self] in
                self?.signaling?.send(type: "end_session", payload: ["reason": "relay_forbidden"], sessionId: cfg.sessionId)
                self?.cleanup()
            },
            onStats: { stats in
                BroadcastIPC.saveStats([
                    "state": stats.state,
                    "width": stats.width,
                    "height": stats.height,
                    "fps": stats.fps,
                    "bitrateKbps": stats.bitrateKbps,
                    "rttMs": stats.rttMs,
                    "candidateType": stats.candidateType
                ])
                BroadcastIPC.postNotification(BroadcastIPC.statsUpdatedNotification)
            }
        )

        transport?.createOffer { [weak self] result in
            guard let self else { return }
            if case .success(let sdp) = result {
                self.signaling?.send(type: "signal_offer", payload: ["sdp": sdp], sessionId: cfg.sessionId)
            }
        }
    }

    private func cleanup() {
        transport?.dispose()
        transport = nil
        signaling?.close()
        signaling = nil
        BroadcastIPC.clearConfig()
    }
}
