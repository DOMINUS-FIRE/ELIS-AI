import SwiftUI
import CoreLocation
import UIKit

@MainActor
struct PermissionScreen: View {
    let assistant: Assistant
    @Environment(\.dismiss) private var dismiss
    @AppStorage(VoiceProfile.selectionKey) private var voice = VoiceChoice.f1.rawValue
    @State private var permissionMessage = ""
    var body: some View {
        NavigationStack {
            Form {
                Section("Голос Элис") {
                    Picker("Голос", selection: $voice) {
                        ForEach(VoiceChoice.allCases, id: \.rawValue) { option in
                            Text(option.label).tag(option.rawValue)
                        }
                    }
                    Text("F1–F5 — новые нейроголоса Supertonic 3. При первом выборе требуется около 145 МБ, затем работают офлайн. Ирина — предыдущий голос, уже включён в приложение.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Доступ к iPhone") {
                    Button { assistant.device.location.ask(); permissionMessage = "Геопозиция запрашивается через iOS. Погода использует приблизительные координаты." } label: {
                        Label("Геопозиция и погода", systemImage: "location")
                    }
                    Button {
                        Task { permissionMessage = await assistant.device.authorizeCalendar() ? "Календарь доступен." : "Доступ к календарю не разрешён." }
                    } label: { Label("Календарь", systemImage: "calendar") }
                    Button {
                        Task { permissionMessage = await assistant.device.authorizeReminders() ? "Напоминания доступны." : "Доступ к напоминаниям не разрешён." }
                    } label: { Label("Напоминания", systemImage: "checklist") }
                    Button {
                        Task { permissionMessage = await assistant.device.authorizeContacts() ? "Контакты доступны." : "Доступ к контактам не разрешён." }
                    } label: { Label("Контакты", systemImage: "person.crop.circle") }
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    } label: { Label("Настройки разрешений iOS", systemImage: "gear") }
                    if !permissionMessage.isEmpty { Text(permissionMessage).font(.footnote).foregroundStyle(.secondary) }
                }
                Section("Голосовые команды") {
                    Text("«Какая погода?», «Где я?», «Что в календаре завтра?», «Мои напоминания», «Найди контакт Анна», «Какой заряд?», «Найди в интернете…»")
                    Text("«Стоп», «Тихо», «Замолчи» — прервать ответ. Нажатие на сферу во время ответа тоже прерывает речь.")
                    Text("Погода и поиск используют интернет. Данные контактов и календаря не отправляются в нейросеть и не сохраняются в её истории.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section { Text("ELIS Mobile 0.1.3").font(.footnote).foregroundStyle(.secondary) }
            }
            .navigationTitle("Настройки")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Готово") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }
}
