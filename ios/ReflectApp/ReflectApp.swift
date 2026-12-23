import SwiftUI

@main
struct ReflectApp: App {
    @StateObject private var sessionManager = SessionManager()

    var body: some Scene {
        WindowGroup {
            ReflectRootView(manager: sessionManager)
        }
    }
}
