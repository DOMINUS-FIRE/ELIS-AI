import SwiftUI

@main
@MainActor
struct ELISApp: App {
    @UIApplicationDelegateAdaptor(ELISNotificationDelegate.self) private var notifications
    var body: some Scene {
        WindowGroup {
            RootScreen().preferredColorScheme(.dark)
        }
    }
}

@MainActor
private struct RootScreen: View {
    @Environment(\.scenePhase) private var scene
    @State private var assistant: Assistant?

    private func consumeShortcut() {
        guard scene == .active, let assistant else { return }
        let timestamp = UserDefaults.standard.double(forKey: StartELISIntent.activationKey)
        guard timestamp > 0 else { return }
        UserDefaults.standard.removeObject(forKey: StartELISIntent.activationKey)
        if Date().timeIntervalSince1970 - timestamp < 120, !assistant.isActive { assistant.toggle() }
    }

    var body: some View {
        ZStack {
            Color("LaunchBackground").ignoresSafeArea()
            if let assistant {
                // Optional permissions must never make this screen inaccessible.
                OrbScreen(assistant: assistant).transition(.opacity)
            } else {
                LaunchIntro().transition(.opacity)
            }
        }
        .task {
            guard assistant == nil else { return }
            try? await Task.sleep(nanoseconds: 650_000_000)
            guard !Task.isCancelled else { return }
            VoiceProfile.installDefaultIfNeeded()
            let instance = Assistant()
            withAnimation(.easeInOut(duration: 0.42)) { assistant = instance }
            consumeShortcut()
            instance.requestStartupPermissions()
        }
        .onReceive(NotificationCenter.default.publisher(for: StartELISIntent.activationNotification)) { _ in consumeShortcut() }
        .onChange(of: scene) { _, value in
            if value == .active { consumeShortcut(); assistant?.requestStartupPermissions() }
            if value == .background { assistant?.stop() }
        }
    }
}

private struct LaunchIntro: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var lit = false
    var body: some View {
        VStack(spacing: 17) {
            Image("LaunchMark")
                .resizable().scaledToFit()
                .frame(width: 220, height: 220)
                .scaleEffect(reduced ? 1 : (lit ? 1.035 : 0.97))
                .shadow(color: .cyan.opacity(lit ? 0.34 : 0.12), radius: 25)
            Text("Элис")
                .font(.system(size: 23, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.9))
            ProgressView().tint(.cyan).scaleEffect(0.8)
        }
        .onAppear {
            withAnimation(reduced ? nil : .easeInOut(duration: 0.72).repeatForever(autoreverses: true)) { lit = true }
        }
    }
}
