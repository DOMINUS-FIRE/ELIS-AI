import Foundation
import SwiftUI
import UserNotifications
import UIKit
#if canImport(AlarmKit)
import AlarmKit
@available(iOS 26.0, *)
private struct ELISAlarmMetadata: AlarmMetadata {}
#endif

// The OS owns the alert after scheduling. No permanent microphone or background
// inference service is required to ring a timer while the app is suspended.
@MainActor
final class AlarmService {
    static let shared = AlarmService()
    private struct Entry: Codable {
        let id: UUID
        let date: Date
        let timer: Bool
        let systemAlarm: Bool
    }
    private let key = "elis.alarms.v1"
    private var entries: [Entry] = []

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let items = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = items.filter { $0.date.timeIntervalSinceNow > -86400 }
        }
    }

    private func persist() {
        entries = entries.filter { $0.date.timeIntervalSinceNow > -86400 }
        if let data = try? JSONEncoder().encode(entries) { UserDefaults.standard.set(data, forKey: key) }
    }

    private func notificationAccess() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            return (try? await center.requestAuthorization(options: [.alert, .sound])) == true
        }
        return settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
    }

    func requestAtLaunch() async {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            if AlarmManager.shared.authorizationState == .authorized { return }
            if AlarmManager.shared.authorizationState == .notDetermined {
                if (try? await AlarmManager.shared.requestAuthorization()) == .authorized { return }
            }
        }
        #endif
        _ = await notificationAccess()
    }

    private func scheduleSystem(id: UUID, at date: Date, timer: Bool) async throws -> Bool {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            let manager = AlarmManager.shared
            var status = manager.authorizationState
            if status == .notDetermined { status = try await manager.requestAuthorization() }
            guard status == .authorized else { return false }
            let title: LocalizedStringResource = timer ? "Время вышло" : "Будильник Элис"
            let button = AlarmButton(text: "Выключить", textColor: .white, systemImageName: "stop.circle")
            let alert = AlarmPresentation.Alert(title: title, stopButton: button)
            let attributes = AlarmAttributes<ELISAlarmMetadata>(
                presentation: AlarmPresentation(alert: alert), metadata: ELISAlarmMetadata(), tintColor: .cyan)
            let configuration = AlarmManager.AlarmConfiguration<ELISAlarmMetadata>(
                schedule: .fixed(date), attributes: attributes, sound: .default)
            _ = try await manager.schedule(id: id, configuration: configuration)
            return true
        }
        #endif
        return false
    }

    private func scheduleNotification(id: UUID, at date: Date, timer: Bool) async throws {
        guard await notificationAccess() else {
            throw ELISFailure.message("Разреши уведомления Элис, иначе она не сможет подать сигнал.")
        }
        let interval = date.timeIntervalSinceNow
        guard interval > 0 else { throw ELISFailure.message("Это время уже прошло.") }
        let content = UNMutableNotificationContent()
        content.title = timer ? "Элис · Таймер" : "Элис · Будильник"
        content.body = timer ? "Время вышло!" : "Пора вставать."
        content.sound = UNNotificationSound(named: UNNotificationSoundName("ELISAlarm.wav"))
        content.userInfo = ["elisAlarm": true]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, interval), repeats: false)
        try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id.uuidString, content: content, trigger: trigger))
    }

    private func format(_ date: Date) -> String {
        let f = DateFormatter(); f.locale = .init(identifier: "ru_RU")
        f.dateFormat = "d MMMM, HH:mm"
        return f.string(from: date)
    }

    func handle(_ command: AlarmCommand, input: String) async -> String {
        switch command {
        case .clarify: return "Скажи, на какое время поставить будильник или через сколько минут запустить таймер."
        case .list:
            let future = entries.filter { $0.date > Date() }.sorted { $0.date < $1.date }
            if future.isEmpty { return "Активных будильников и таймеров нет." }
            return future.prefix(5).map { ($0.timer ? "Таймер: " : "Будильник: ") + format($0.date) }.joined(separator: ". ") + "."
        case .cancel:
            let text = CommandRouting.clean(input)
            let timerOnly = text.contains("таймер") || text.contains("timer")
            let alarmOnly = !timerOnly && (text.contains("будильник") || text.contains("alarm"))
            var matches = entries.filter { (!timerOnly || $0.timer) && (!alarmOnly || !$0.timer) }
            let all = text.contains("все") || text.contains("all")
            if !all { matches = Array(matches.sorted { $0.date < $1.date }.suffix(1)) }
            guard !matches.isEmpty else { return "Не нашла такой будильник или таймер." }
            var canceled = [UUID]()
            for item in matches {
                if item.systemAlarm {
                    #if canImport(AlarmKit)
                    if #available(iOS 26.0, *) {
                        do { try AlarmManager.shared.cancel(id: item.id) } catch { if item.date > Date() { continue } }
                    }
                    #endif
                }
                let center = UNUserNotificationCenter.current()
                center.removePendingNotificationRequests(withIdentifiers: [item.id.uuidString])
                center.removeDeliveredNotifications(withIdentifiers: [item.id.uuidString])
                canceled.append(item.id)
            }
            entries.removeAll { canceled.contains($0.id) }; persist()
            return canceled.isEmpty ? "Не удалось отменить сигнал." : "Отменила сигнал."
        case .schedule, .clock:
            guard let date = command.date(), date > Date() else { return "Это время уже прошло. Назови другое." }
            let id = UUID()
            let timer = command.isTimer
            do {
                try Task.checkCancellation()
                let system = (try? await scheduleSystem(id: id, at: date, timer: timer)) == true
                if !system { try await scheduleNotification(id: id, at: date, timer: timer) }
                entries.append(Entry(id: id, date: date, timer: timer, systemAlarm: system)); persist()
                let prefix = timer ? "Запустила таймер. Сигнал в " : "Поставила будильник на "
                return prefix + format(date) + "." + (system ? "" : " Сработает уведомление со звуком, если он разрешён в iOS.")
            } catch { return "Не смогла поставить сигнал. " + error.localizedDescription }
        }
    }
}

// Foreground delivery also shows and sounds an alert instead of silently consuming it.
final class ELISNotificationDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
}
