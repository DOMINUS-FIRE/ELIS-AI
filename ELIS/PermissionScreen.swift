import SwiftUI
import CoreLocation
import UIKit

@MainActor
struct PermissionScreen: View {
    @ObservedObject var assistant: Assistant
    @Environment(\.dismiss) private var dismiss
    @AppStorage(VoiceProfile.selectionKey) private var voice = VoiceChoice.f5.rawValue
    @AppStorage(BrainChoice.selectionKey) private var brain = BrainChoice.compact.rawValue
    @AppStorage(SpeechLanguage.key) private var language = SpeechLanguage.russian.rawValue
    @AppStorage(SpeechQuality.key) private var quality = SpeechQuality.accurate.rawValue
    @AppStorage(DiagnosticLog.enabledKey) private var logEnabled = true
    @ObservedObject private var diagnostics = DiagnosticLog.shared
    @State private var logURL: URL?
    @State private var logError = ""
    @AppStorage(AlarmService.soundKey) private var alarmSound = "system"
    @State private var requestingMore = false
    @State private var permissionMessage = ""
    @State private var confirmClear = false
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
                Section("Интеллект и распознавание") {
                    Picker("Модель Qwen", selection: $brain) {
                        Text("2B · быстрая").tag(BrainChoice.compact.rawValue)
                        if BrainChoice.supportsSmart { Text("4B · более умная").tag(BrainChoice.smart.rawValue) }
                    }
                    Text("4B требует ещё около 2,74 ГБ, может отвечать медленнее. Старая модель сохраняется. Изменения после следующей активации.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Picker("Язык речи", selection: $language) {
                        ForEach(SpeechLanguage.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
                    }
                    Picker("Распознавание", selection: $quality) {
                        Text("Точное").tag(SpeechQuality.accurate.rawValue)
                        Text("Экономное").tag(SpeechQuality.compact.rawValue)
                    }
                    Text("Точный режим использует улучшенный Whisper при достаточной памяти; при первом запуске может скачать до 632 МБ. Для английского выбери Auto или English.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Будильники и таймеры") {
                    Picker("Мелодия новых будильников", selection: $alarmSound) {
                        Text("Системная").tag("system")
                        Text("Мелодия Элис").tag("chime")
                        Text("Яркая").tag("bright")
                    }
                    Button("Разрешить звуковые сигналы") { Task { await AlarmService.shared.requestAtLaunch() } }
                    Text("«Поставь будильник на семь утра», «Таймер на пять минут», «Отмени таймер». Сигнал планируется в iOS и не требует открытого приложения.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Диагностика") {
                    Toggle("Записывать лог разговора", isOn: $logEnabled)
                    Text("Событий: \(diagnostics.count). Хранятся на iPhone. Аудио не сохраняется. Проверь распознанные фразы перед отправкой.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Сформировать лог") {
                        do { logURL = try diagnostics.export(); logError = "" }
                        catch { logError = error.localizedDescription }
                    }
                    if let logURL { ShareLink(item: logURL) { Label("Поделиться логом", systemImage: "square.and.arrow.up") } }
                    if !logError.isEmpty { Text(logError).font(.footnote).foregroundStyle(.secondary) }
                    Button("Очистить лог", role: .destructive) { diagnostics.clear(); logURL = nil }
                }
                Section("Память Элис") {
                    Text(assistant.personalMemory.description.isEmpty ? "Пока нет сохранённых сведений." : assistant.personalMemory.description)
                        .font(.subheadline)
                    Text("Элис запоминает сведения, которые ты сам сообщаешь. Память остаётся на iPhone и используется в следующих разговорах.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Очистить память и историю", role: .destructive) { confirmClear = true }
                }
                Section("Доступ к iPhone") {
                    Button("Запросить все дополнительные разрешения") {
                        guard !requestingMore else { return }
                        requestingMore = true
                        Task {
                            await assistant.device.requestExtendedPermissions(shouldContinue: { true })
                            requestingMore = false
                            permissionMessage = "Запросы завершены. Отказанные разрешения можно изменить в настройках iOS."
                        }
                    }.disabled(requestingMore)
                    Button("Камера") { Task { permissionMessage = await assistant.device.extended.authorizeCamera() ? "Камера доступна." : "Камера не разрешена." } }
                    Button("Фотографии") { Task { permissionMessage = await assistant.device.extended.authorizePhotos() ? "Фото доступны полностью или частично." : "Фото не разрешены." } }
                    Button("Движение и шаги") { Task { permissionMessage = await assistant.device.extended.authorizeMotion() ? "Шагомер доступен." : "Шагомер недоступен." } }
                    Button("Музыка и медиатека") { Task { permissionMessage = await assistant.device.extended.authorizeMusic() ? "Медиатека доступна." : "Медиатека не разрешена." } }
                    Button("Распознавание речи Apple") { Task { permissionMessage = await assistant.device.extended.authorizeSpeech() ? "Apple Speech разрешён. Используется только локальное распознавание при доступности." : "Apple Speech не разрешён." } }
                    Button("Bluetooth") { Task { permissionMessage = await assistant.device.extended.authorizeBluetooth() ? "Bluetooth разрешён." : "Bluetooth не разрешён." } }
                    Button("Локальная сеть") { Task { permissionMessage = await assistant.device.extended.localDevices() } }
                    Text("Файлы выбираются в системном окне. Звонки и отправка сообщений требуют подтверждения iOS. HealthKit и HomeKit требуют подходящей подписи и не запрашиваются в этой сборке.")
                        .font(.footnote).foregroundStyle(.secondary)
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
                Section("Что умеет Элис") {
                    Text("«Какая погода?», «Где я?», «Что в календаре завтра?», «Мои напоминания», «Найди контакт Анна», «Какой заряд?», «Найди в интернете…»")
                    Text("«Стоп», «Тихо», «Замолчи» — прервать ответ. Нажатие на сферу во время ответа тоже прерывает речь.")
                    Text("Qwen сама выбирает инструмент по смыслу, без фиксированных формулировок. Погода и открытие поиска используют интернет. Данные контактов и календаря обрабатываются локально, в сохранённую историю и лог ответы с ними не попадают.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section { Text("ELIS Mobile 0.1.8").font(.footnote).foregroundStyle(.secondary) }
            }
            .confirmationDialog("Удалить сохранённые сведения и историю?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Очистить", role: .destructive) { assistant.clearPersonalMemory() }
                Button("Отмена", role: .cancel) {}
            }
            .navigationTitle("Настройки")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Готово") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }
}
