import SwiftUI

@main
@MainActor
struct ELISApp: App {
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
    @State private var requestingPermissions = true

    var body: some View {
        ZStack {
            Color("LaunchBackground").ignoresSafeArea()
            if let assistant {
                OrbScreen(assistant: assistant)
                    .allowsHitTesting(!requestingPermissions)
                    .transition(.opacity)
                if requestingPermissions {
                    VStack(spacing: 0) {
                        Spacer()
                        Text("Подготовка разрешений…")
                            .font(.footnote).foregroundStyle(.secondary)
                            .padding(.bottom, 88)
                    }
                    .allowsHitTesting(false)
                }
            } else {
                LaunchIntro().transition(.opacity)
            }
        }
        .task {
            guard assistant == nil else { return }
            // Let SwiftUI present the first frame before constructing the assistant.
            try? await Task.sleep(nanoseconds: 650_000_000)
            guard !Task.isCancelled else { return }
            VoiceProfile.installDefaultIfNeeded()
            let instance = Assistant()
            withAnimation(.easeInOut(duration: 0.42)) { assistant = instance }
            // Let the first screen settle; permission prompts then appear in order.
            try? await Task.sleep(nanoseconds: 450_000_000)
            while scene != .active && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            guard !Task.isCancelled else { return }
            await instance.device.requestInitialPermissions()
            withAnimation(.easeOut(duration: 0.25)) { requestingPermissions = false }
        }
        .onChange(of: scene) { _, value in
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
