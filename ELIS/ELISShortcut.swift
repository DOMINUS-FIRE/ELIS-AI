import AppIntents
import Foundation

struct StartELISIntent: AppIntent {
    static var title: LocalizedStringResource = "Включить Элис"
    static var description = IntentDescription("Открывает ELIS и начинает голосовой диалог.")
    static var openAppWhenRun = true
    static let activationKey = "elis.shortcut.start.request"
    static let activationNotification = Notification.Name("elis.shortcut.start")
    @MainActor func perform() async throws -> some IntentResult {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.activationKey)
        NotificationCenter.default.post(name: Self.activationNotification, object: nil)
        return .result()
    }
}
struct ELISShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartELISIntent(),
                    phrases: ["Включи \(.applicationName)", "Start \(.applicationName)"],
                    shortTitle: "Включить Элис", systemImageName: "waveform")
    }
}
