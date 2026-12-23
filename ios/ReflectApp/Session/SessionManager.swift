import Foundation
import UIKit
import WebRTC

enum AppScreen {
    case home
    case shareWaiting
    case joinCode
    case connecting
    case sharing
    case viewer
    case settings
}

struct PendingJoinRequest: Identifiable {
    let id: String
    let viewerLabel: String
}

@MainActor
final class SessionManager: ObservableObject {
    @Published var screen: AppScreen = .home
    @Published var wsUrl: String = Bundle.main.object(forInfoDictionaryKey: "ReflectSignalingURL") as? String ?? "wss://43.142.245.121/ws"
    @Published var stunUrl: String = Bundle.main.object(forInfoDictionaryKey: "ReflectStunURL") as? String ?? "stun:43.142.245.121:3478"
    @Published var code: String = ""
    @Published var shareLink: String = ""
    @Published var statusText: String = ""
    @Published var errorText: String = ""
    @Published var pendingJoin: PendingJoinRequest?
    @Published var stats: ConnectionStats = ConnectionStats()
    @Published var showStats: Bool = false
    @Published var remoteVideoTrack: RTCVideoTrack?
    @Published var capturedFrames: Int = 0

    private var isHost = false
    private var sessionId = ""
    private var peerSecret = ""
    private let shareBaseUrl: String = Bundle.main.object(forInfoDictionaryKey: "ReflectShareBaseURL") as? String ?? "https://43.142.245.121"
    private var iceServers: [String] = [Bundle.main.object(forInfoDictionaryKey: "ReflectStunURL") as? String ?? "stun:43.142.245.121:3478"]
    private var reconnectAttempts = 0

    private var signaling: SignalingClient?
    private var transport: PeerTransport?
    private let captureSource: ScreenCaptureSource = ReplayKitAppGroupSource()

    func updateSettings(ws: String, stun: String) {
        let trimmedWs = ws.trimmingCharacters(in: .whitespaces)
        #if !DEBUG
        guard trimmedWs.lowercased().hasPrefix("wss://") else {
            errorText = "Release builds require wss:// signaling URLs."
            return
        }
        #endif
        let trimmedStun = stun.trimmingCharacters(in: .whitespaces)
        guard trimmedStun.lowercased().hasPrefix("stun:") else {
            errorText = "Only stun: URLs are permitted (TURN is forbidden)."
            return
        }
        wsUrl = trimmedWs
        stunUrl = trimmedStun
        errorText = ""
        screen = .home
    }

    func startHostSession() {
        cleanupSession(keepScreen: false)
        isHost = true
        errorText = ""
        statusText = "Creating session..."
        screen = .shareWaiting
        connectSignaling(joinCode: nil, joinToken: nil)
    }

    func startViewerSession(codeOrToken: String, isToken: Bool = false) {
        cleanupSession(keepScreen: false)
        isHost = false
        errorText = ""
        statusText = "Connecting to signaling..."
        screen = .connecting
        connectSignaling(
            joinCode: isToken ? nil : codeOrToken.trimmingCharacters(in: .whitespaces),
            joinToken: isToken ? codeOrToken.trimmingCharacters(in: .whitespaces) : nil
        )
    }

    func respondToJoinRequest(accepted: Bool) {
        guard let req = pendingJoin else { return }
        pendingJoin = nil
        signaling?.send(
            type: "confirm_viewer",
            payload: ["viewerId": req.id, "accepted": accepted],
            sessionId: sessionId
        )
    }

    func endSession(reason: String = "user_ended") {
        if !sessionId.isEmpty {
            signaling?.send(type: "end_session", payload: ["reason": reason], sessionId: sessionId)
        }
        cleanupSession(keepScreen: false)
        screen = .home
        statusText = ""
    }

    private func connectSignaling(joinCode: String?, joinToken: String?) {
        guard let url = URL(string: wsUrl) else {
            errorText = "Invalid signaling URL."
            screen = .connecting
            return
        }

        let client = SignalingClient(
            url: url,
            onMessage: { [weak self] type, sid, payload in
                self?.handleSignalMessage(type: type, sid: sid, payload: payload)
            },
            onOpen: { [weak self] in
                guard let self else { return }
                if self.reconnectAttempts > 0, !self.sessionId.isEmpty, !self.peerSecret.isEmpty {
                    self.signaling?.send(
                        type: "rejoin_session",
                        payload: [
                            "sessionId": self.sessionId,
                            "role": self.isHost ? "host" : "viewer",
                            "peerSecret": self.peerSecret
                        ]
                    )
                } else if self.isHost {
                    self.signaling?.send(
                        type: "create_session",
                        payload: ["deviceName": UIDevice.current.name]
                    )
                } else {
                    var payload: [String: Any] = ["viewerLabel": UIDevice.current.name]
                    if let joinCode { payload["code"] = joinCode }
                    if let joinToken { payload["token"] = joinToken }
                    self.signaling?.send(type: "join_session", payload: payload)
                }
            },
            onClose: { [weak self] clean, errorMsg in
                guard let self, !clean else { return }
                if self.sessionId.isEmpty {
                    self.statusText = "Connection failed"
                    self.errorText = errorMsg ?? "Unable to connect to signaling server."
                    self.cleanupSession(keepScreen: true)
                } else if self.reconnectAttempts < 3, !self.peerSecret.isEmpty {
                    self.reconnectAttempts += 1
                    self.statusText = "Reconnecting (\(self.reconnectAttempts)/3)..."
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                        self?.signaling?.connect()
                    }
                } else {
                    self.errorText = errorMsg ?? "Signaling connection lost."
                    self.cleanupSession(keepScreen: true)
                }
            }
        )
        self.signaling = client
        client.connect()
    }

    private func handleSignalMessage(type: String, sid: String?, payload: [String: Any]) {
        print("[Reflect] WS recv type=\(type) sid=\(sid ?? "-")")
        switch type {
        case "session_created":
            sessionId = payload["sessionId"] as? String ?? ""
            peerSecret = payload["peerSecret"] as? String ?? ""
            code = payload["code"] as? String ?? ""
            let token = payload["token"] as? String ?? ""
            shareLink = "\(shareBaseUrl)/?token=\(token)"
            iceServers = parseIceServers(payload)
            statusText = "Waiting for viewer..."

        case "join_requested":
            let vid = payload["viewerId"] as? String ?? ""
            let label = payload["viewerLabel"] as? String ?? "Viewer"
            pendingJoin = PendingJoinRequest(id: vid, viewerLabel: label)

        case "join_pending":
            sessionId = payload["sessionId"] as? String ?? sid ?? ""
            peerSecret = payload["peerSecret"] as? String ?? ""
            let hostLabel = payload["hostLabel"] as? String ?? "Host"
            statusText = "Waiting for \(hostLabel) to accept..."

        case "join_rejected":
            errorText = "Host declined join request."
            cleanupSession(keepScreen: true)

        case "session_ready":
            sessionId = payload["sessionId"] as? String ?? sid ?? sessionId
            iceServers = parseIceServers(payload)
            if isHost {
                // Save credentials to App Group and hand off WebSocket + WebRTC to Broadcast Extension
                // so screen sharing continues uninterrupted when ReflectApp is backgrounded.
                let cfg = BroadcastSessionConfig(
                    wsUrl: wsUrl,
                    sessionId: sessionId,
                    peerSecret: peerSecret,
                    iceServers: iceServers
                )
                BroadcastIPC.saveConfig(cfg)
                registerBroadcastObservers()
                screen = .sharing
                statusText = "Ready — tap Broadcast button above"
            } else {
                initTransport()
                screen = .connecting
                statusText = "Establishing P2P connection..."
            }

        case "signal_offer":
            guard let sdp = payload["sdp"] as? String else { return }
            transport?.handleOffer(sdp: sdp) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self else { return }
                    switch result {
                    case .success(let answer):
                        self.signaling?.send(type: "signal_answer", payload: ["sdp": answer], sessionId: self.sessionId)
                    case .failure(let err):
                        self.errorText = err.localizedDescription
                        self.cleanupSession(keepScreen: true)
                    }
                }
            }

        case "signal_answer":
            guard let sdp = payload["sdp"] as? String else { return }
            transport?.handleAnswer(sdp: sdp) { [weak self] err in
                if let err {
                    DispatchQueue.main.async {
                        self?.errorText = err.localizedDescription
                        self?.cleanupSession(keepScreen: true)
                    }
                }
            }

        case "signal_ice":
            guard let cand = payload["candidate"] as? String else { return }
            let sdpMid = payload["sdpMid"] as? String
            let idx = payload["sdpMLineIndex"] as? Int32 ?? 0
            transport?.addRemoteIce(candidate: RTCIceCandidate(sdp: cand, sdpMLineIndex: idx, sdpMid: sdpMid))

        case "session_ended":
            cleanupSession(keepScreen: false)
            screen = .home
            statusText = ""

        case "error":
            let errCode = payload["code"] as? String ?? "ERROR"
            let msg = payload["message"] as? String ?? "Unknown error"
            if errCode == "SESSION_NOT_FOUND" && screen == .shareWaiting {
                errorText = "Session expired while in background. Tap Cancel and Share again."
                statusText = "Session expired"
            } else {
                errorText = "\(errCode): \(msg)"
            }
            cleanupSession(keepScreen: true)

        default:
            break
        }
    }

    private func initTransport() {
        transport?.dispose()
        transport = PeerTransport(
            stunUrls: iceServers,
            isHost: isHost,
            onIceCandidate: { [weak self] cand in
                guard let self else { return }
                self.signaling?.send(
                    type: "signal_ice",
                    payload: [
                        "candidate": cand.sdp,
                        "sdpMid": cand.sdpMid ?? "",
                        "sdpMLineIndex": cand.sdpMLineIndex
                    ],
                    sessionId: self.sessionId
                )
            },
            onConnectionStateChange: { [weak self] pcState in
                guard let self else { return }
                switch pcState {
                case .connected:
                    self.statusText = "P2P Connected"
                    self.screen = self.isHost ? .sharing : .viewer
                case .failed:
                    self.errorText = "Direct P2P connection failed (relay disabled)."
                    self.endSession(reason: "p2p_failed")
                case .disconnected:
                    self.statusText = "Reconnecting P2P..."
                default:
                    break
                }
            },
            onRemoteVideoTrack: { [weak self] track in
                self?.remoteVideoTrack = track
            },
            onRelayDetected: { [weak self] in
                self?.errorText = "Relay ICE candidate rejected."
                self?.endSession(reason: "relay_forbidden")
            },
            onStats: { [weak self] newStats in
                self?.stats = newStats
            }
        )
    }

    private func registerBroadcastObservers() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()

        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, observer, _, _, _ in
                guard let observer else { return }
                let mgr = Unmanaged<SessionManager>.fromOpaque(observer).takeUnretainedValue()
                Task { @MainActor in
                    // Close main app's signaling socket so Broadcast Extension owns the host role cleanly.
                    mgr.signaling?.close()
                    mgr.signaling = nil
                    mgr.capturedFrames = 1
                    mgr.statusText = "Broadcasting P2P (background-safe)"
                }
            },
            BroadcastIPC.startedNotification,
            nil,
            .deliverImmediately
        )

        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, observer, _, _, _ in
                guard let observer else { return }
                let mgr = Unmanaged<SessionManager>.fromOpaque(observer).takeUnretainedValue()
                Task { @MainActor in
                    if let dict = BroadcastIPC.loadStats() {
                        mgr.stats = ConnectionStats(
                            state: dict["state"] as? String ?? "connected",
                            width: dict["width"] as? Int ?? 0,
                            height: dict["height"] as? Int ?? 0,
                            fps: dict["fps"] as? Int ?? 0,
                            bitrateKbps: dict["bitrateKbps"] as? Int ?? 0,
                            rttMs: dict["rttMs"] as? Int ?? 0,
                            candidateType: dict["candidateType"] as? String ?? "-"
                        )
                    }
                }
            },
            BroadcastIPC.statsUpdatedNotification,
            nil,
            .deliverImmediately
        )

        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, observer, _, _, _ in
                guard let observer else { return }
                let mgr = Unmanaged<SessionManager>.fromOpaque(observer).takeUnretainedValue()
                Task { @MainActor in
                    mgr.cleanupSession(keepScreen: false)
                    mgr.screen = .home
                    mgr.statusText = ""
                }
            },
            BroadcastIPC.finishedNotification,
            nil,
            .deliverImmediately
        )
    }

    private func unregisterBroadcastObservers() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterRemoveEveryObserver(center, observer)
    }

    private func parseIceServers(_ payload: [String: Any]) -> [String] {
        guard let arr = payload["iceServers"] as? [[String: Any]] else { return [stunUrl] }
        let urls = arr.flatMap { $0["urls"] as? [String] ?? [] }
            .filter { $0.lowercased().hasPrefix("stun:") }
        return urls.isEmpty ? [stunUrl] : urls
    }

    private func cleanupSession(keepScreen: Bool) {
        unregisterBroadcastObservers()
        captureSource.stop()
        BroadcastIPC.clearConfig()
        transport?.dispose()
        transport = nil
        signaling?.close()
        signaling = nil
        remoteVideoTrack = nil
        capturedFrames = 0
        sessionId = ""
        peerSecret = ""
        reconnectAttempts = 0
        if !keepScreen {
            pendingJoin = nil
            code = ""
            shareLink = ""
        }
    }
}
