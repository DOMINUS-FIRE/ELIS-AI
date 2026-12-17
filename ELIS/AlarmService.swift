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
    static let soundKey = "elis.alarm.sound.v1"
    private var soundChoice: String { UserDefaults.standard.string(forKey: Self.soundKey) ?? "system" }
    private var soundFile: String { soundChoice == "bright" ? "ELISAlarmBright.wav" : "ELISAlarm.wav" }
    func selectSound(_ choice: String) -> String {
        guard ["system", "chime", "bright"].contains(choice) else { return "Выбери системный звук, мелодию или яркий сигнал." }
        UserDefaults.standard.set(choice, forKey: Self.soundKey)
        let names = ["system":"системный звук", "chime":"мелодию Элис", "bright":"яркий сигнал"]
        return "Выбрала " + (names[choice] ?? choice) + " для новых будильников. Их громкость регулирует iOS."
    }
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
                schedule: .fixed(date), attributes: attributes, sound: soundChoice == "system" ? .default : .named(soundFile))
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
        content.sound = soundChoice == "system" ? .default : UNNotificationSound(named: UNNotificationSoundName(soundFile))
        content.userInfo = ["elisAlarm": true]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, interval), repeats: false)
        try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id.uuidString, content: content, trigger: trigger))
    }

    private func format(_ date: Date) -> String {
        let f = DateFormatter(); f.locale = .init(identifier: "ru_RU")
        f.dateFormat = "d MMMM, HH:mm:ss"
        return f.string(from: date)
    }

    private func create(date: Date, timer: Bool) async throws -> Entry {
        try Task.checkCancellation()
        let id = UUID()
        let system = (try? await scheduleSystem(id: id, at: date, timer: timer)) == true
        if !system { try await scheduleNotification(id: id, at: date, timer: timer) }
        let entry = Entry(id: id, date: date, timer: timer, systemAlarm: system)
        entries.append(entry); persist()
        return entry
    }
    private func remove(_ item: Entry) -> Bool {
        if item.systemAlarm {
            #if canImport(AlarmKit)
            if #available(iOS 26.0, *) {
                do { try AlarmManager.shared.cancel(id: item.id) } catch { if item.date > Date() { return false } }
            }
            #endif
        }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [item.id.uuidString])
        center.removeDeliveredNotifications(withIdentifiers: [item.id.uuidString])
        entries.removeAll { $0.id == item.id }; persist()
        return true
    }
    func moveLast(_ command: AlarmCommand) async -> String {
        guard let old = entries.last(where: { !$0.timer && $0.date > Date() }) else { return "Нет активного будильника для переноса." }
        guard let date = command.date(), date > Date() else { return "Указанное время уже прошло." }
        do {
            _ = try await create(date: date, timer: false)
            return remove(old) ? "Перенесла будильник на " + format(date) + "." : "Новый будильник поставлен, но прежний отменить не удалось. Проверь список."
        } catch { return "Не удалось перенести будильник: " + error.localizedDescription }
    }

    func handle(_ command: AlarmCommand, scope: String = "any", all: Bool = false) async -> String {
        switch command {
        case .clarify: return "Скажи, на какое время поставить будильник или через сколько минут запустить таймер."
        case .list:
            let future = entries.filter { $0.date > Date() }.sorted { $0.date < $1.date }
            if future.isEmpty { return "Активных будильников и таймеров нет." }
            return future.prefix(5).map { ($0.timer ? "Таймер: " : "Будильник: ") + format($0.date) }.joined(separator: ". ") + "."
        case .cancel:
            let timerOnly = scope == "timer"
            let alarmOnly = scope == "alarm"
            var matches = entries.filter { (!timerOnly || $0.timer) && (!alarmOnly || !$0.timer) }
            if !all { matches = Array(matches.sorted { $0.date < $1.date }.suffix(1)) }
            guard !matches.isEmpty else { return "Не нашла такой будильник или таймер." }
            let canceled = matches.filter { remove($0) }
            return canceled.isEmpty ? "Не удалось отменить сигнал." : "Отменила сигнал."
        case .schedule, .clock:
            guard let date = command.date(), date > Date() else { return "Это время уже прошло. Назови другое." }
            let timer = command.isTimer
            do {
                let item = try await create(date: date, timer: timer)
                let prefix = timer ? "Запустила таймер. Сигнал в " : "Поставила будильник на "
                let relative: String
                if case .schedule(let seconds, _) = command { relative = " Через \(Int(seconds)) сек." } else { relative = "" }
                return prefix + format(date) + "." + relative + (item.systemAlarm ? "" : " Сработает уведомление со звуком, если он разрешён в iOS.")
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
