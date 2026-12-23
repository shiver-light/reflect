import Foundation

final class SignalingClient: NSObject, URLSessionWebSocketDelegate {
    private var task: URLSessionWebSocketTask?
    private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        return URLSession(configuration: cfg, delegate: self, delegateQueue: .main)
    }()
    private var heartbeatTimer: Timer?
    private var closedByUser = false
    private var didCloseNotified = false

    private let url: URL
    private let onMessage: (String, String?, [String: Any]) -> Void
    private let onOpen: () -> Void
    private let onClose: (Bool, String?) -> Void

    init(
        url: URL,
        onMessage: @escaping (String, String?, [String: Any]) -> Void,
        onOpen: @escaping () -> Void,
        onClose: @escaping (Bool, String?) -> Void
    ) {
        self.url = url
        self.onMessage = onMessage
        self.onOpen = onOpen
        self.onClose = onClose
        super.init()
    }

    func connect() {
        closedByUser = false
        didCloseNotified = false
        let wsTask = session.webSocketTask(with: url)
        self.task = wsTask
        wsTask.resume()
        receiveLoop()
    }

    func send(type: String, payload: [String: Any] = [:], sessionId: String? = nil) {
        var env: [String: Any] = ["type": type, "payload": payload]
        if let sessionId, !sessionId.isEmpty {
            env["sessionId"] = sessionId
        }
        guard let data = try? JSONSerialization.data(withJSONObject: env),
              let text = String(data: data, encoding: .utf8) else {
            return
        }
        task?.send(.string(text)) { [weak self] err in
            if let err {
                DispatchQueue.main.async {
                    self?.notifyClose(errorMsg: err.localizedDescription)
                }
            }
        }
    }

    func close() {
        closedByUser = true
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        startHeartbeat()
        onOpen()
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        notifyClose(errorMsg: "WebSocket closed (\(closeCode.rawValue))")
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            notifyClose(errorMsg: error.localizedDescription)
        }
    }

    private func receiveLoop() {
        task?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                if case .string(let text) = message,
                   let data = text.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let type = obj["type"] as? String {
                    let sid = obj["sessionId"] as? String
                    let payload = obj["payload"] as? [String: Any] ?? [:]
                    DispatchQueue.main.async {
                        self.onMessage(type, sid, payload)
                    }
                }
                self.receiveLoop()
            case .failure(let error):
                DispatchQueue.main.async {
                    self.notifyClose(errorMsg: error.localizedDescription)
                }
            }
        }
    }

    private func notifyClose(errorMsg: String?) {
        guard !didCloseNotified else { return }
        didCloseNotified = true
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        onClose(closedByUser, errorMsg)
    }

    private func startHeartbeat() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            self?.send(type: "ping")
        }
    }
}
