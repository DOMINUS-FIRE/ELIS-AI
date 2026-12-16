import SwiftUI

@main
@MainActor
struct ELISApp: App {
    @StateObject private var assistant = Assistant()
    @Environment(\.scenePhase) private var scene

    var body: some Scene {
        WindowGroup {
            OrbScreen(assistant: assistant)
                .preferredColorScheme(.dark)
                .onChange(of: scene) { _, value in
                    if value == .background { assistant.stop() }
                }
        }
    }
}
