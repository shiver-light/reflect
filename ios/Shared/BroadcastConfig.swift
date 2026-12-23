import Foundation

struct BroadcastSessionConfig: Codable {
    let wsUrl: String
    let sessionId: String
    let peerSecret: String
    let iceServers: [String]
}

enum BroadcastIPC {
    static let startedNotification = "com.reflect.app.broadcastStarted" as CFString
    static let finishedNotification = "com.reflect.app.broadcastFinished" as CFString
    static let statsUpdatedNotification = "com.reflect.app.statsUpdated" as CFString
    private static let configKey = "reflect_broadcast_config"
    private static let statsKey = "reflect_broadcast_stats"

    static var appGroupID: String {
        Bundle.main.object(forInfoDictionaryKey: "ReflectAppGroup") as? String ?? ""
    }

    static func saveConfig(_ config: BroadcastSessionConfig) {
        guard let defaults = UserDefaults(suiteName: appGroupID),
              let data = try? JSONEncoder().encode(config) else { return }
        defaults.set(data, forKey: configKey)
        defaults.synchronize()
    }

    static func loadConfig() -> BroadcastSessionConfig? {
        guard let defaults = UserDefaults(suiteName: appGroupID),
              let data = defaults.data(forKey: configKey) else { return nil }
        return try? JSONDecoder().decode(BroadcastSessionConfig.self, from: data)
    }

    static func clearConfig() {
        guard let defaults = UserDefaults(suiteName: appGroupID) else { return }
        defaults.removeObject(forKey: configKey)
        defaults.removeObject(forKey: statsKey)
        defaults.synchronize()
    }

    static func saveStats(_ stats: [String: Any]) {
        guard let defaults = UserDefaults(suiteName: appGroupID) else { return }
        defaults.set(stats, forKey: statsKey)
    }

    static func loadStats() -> [String: Any]? {
        guard let defaults = UserDefaults(suiteName: appGroupID) else { return nil }
        return defaults.dictionary(forKey: statsKey)
    }

    static func postNotification(_ name: CFString) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(name),
            nil,
            nil,
            true
        )
    }
}
