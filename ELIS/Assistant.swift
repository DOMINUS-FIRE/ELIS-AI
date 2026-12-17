import AVFoundation
import SwiftUI
import UIKit

@MainActor
final class Assistant: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    enum Phase: Equatable {
        case idle, preparing, listening, thinking, speaking, failed
        var label: String {
            switch self {
            case .idle: return "Выключена"
            case .preparing: return "Подготовка"
            case .listening: return "Слушаю"
            case .thinking: return "Думаю"
            case .speaking: return "Отвечаю"
            case .failed: return "Ошибка"
            }
        }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var level = 0.0
    @Published private(set) var message: String?
    @Published private(set) var loading: LoadStatus?
    @Published private(set) var lastHeard: String?
    private var actualBrain: BrainChoice = .compact
    var isActive: Bool { phase != .idle && phase != .failed }

    lazy var device = DeviceTools()
    private var initialPermissionsTask: Task<Void, Never>?
    private var initialPermissionsAttempted = false
    private let brain = LocalBrain()
    private let speech = LocalSpeech()
    private let neural = PiperVoice()
    private let recorder = Recorder()
    private lazy var speaker: AVSpeechSynthesizer = {
        let synth = AVSpeechSynthesizer()
        synth.delegate = self
        return synth
    }()
    @Published private(set) var actualVoice: VoiceChoice = VoiceProfile.selection
    private var nextAudio: Task<VoicePacket, Error>?
    private var systemSpeechActive = false
    private var task: Task<Void, Never>?
    private var interruptTask: Task<Void, Never>?
    private var pulse: Task<Void, Never>?
    private var epoch = UUID()
    private var progressEpoch = UUID()
    private var currentUtterance: AVSpeechUtterance?
    @Published private(set) var personalMemory = PersonalMemory.load()
    private var history = [DialogueTurn]()
    private let historyKey = "elis.local.dialogue.v1"

    override init() {
        super.init()
        if let data = UserDefaults.standard.data(forKey: historyKey),
           let saved = try? JSONDecoder().decode([DialogueTurn].self, from: data) {
            history = Array(saved.suffix(24))
        }
        recorder.onLevel = { [weak self] rms in
            guard let self, self.phase == .listening else { return }
            self.level += (rms - self.level) * 0.32
        }
        recorder.onPlaybackLevel = { [weak self] value in
            guard let self, self.phase == .speaking else { return }
            self.level += (value - self.level) * 0.5
        }
        recorder.onUtterance = { [weak self] samples in
            guard let self else { return }
            if self.phase == .speaking { self.detectInterruption(samples) }
            else { self.process(samples) }
        }
    }

    func clearPersonalMemory() {
        personalMemory.clear()
        history.removeAll()
        UserDefaults.standard.removeObject(forKey: historyKey)
    }

    private func memoryResponse(_ text: String) -> String? {
        let command = Self.command(text)
        if ["забудь все обо мне", "очисти память", "удали мою память", "forget everything about me", "clear memory"].contains(command) {
            clearPersonalMemory(); return "Я очистила память и историю разговоров."
        }
        if ["как меня зовут", "ты помнишь мое имя", "what is my name"].contains(command) {
            return personalMemory.name.map { "Тебя зовут " + $0 + "." } ?? "Ты ещё не называл своё имя. Можешь представиться, и я запомню."
        }
        if ["как ко мне обращаться", "как ты должна ко мне обращаться", "what should you call me"].contains(command) {
            return (personalMemory.address ?? personalMemory.name).map { "Я буду обращаться к тебе так: " + $0 + "." } ?? "Ты ещё не сказал, как к тебе обращаться."
        }
        if ["что ты обо мне помнишь", "что ты обо мне знаешь", "что ты запомнила", "what do you remember about me"].contains(command) {
            return personalMemory.description.isEmpty ? "Пока я ничего не запомнила о тебе." : "Вот что я запомнила. " + personalMemory.description
        }
        return nil
    }

    func requestStartupPermissions() {
        guard !initialPermissionsAttempted, initialPermissionsTask == nil, !isActive else { return }
        initialPermissionsTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.initialPermissionsTask = nil }
            // Let the first screen settle and ask only while it is actually in use.
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled, UIApplication.shared.applicationState == .active, !self.isActive else { return }
            self.initialPermissionsAttempted = true
            await self.device.requestInitialPermissions(shouldContinue: { [weak self] in
                self?.isActive == false && UIApplication.shared.applicationState != .background
            })
        }
    }

    func toggle() { isActive ? stop() : start() }
    // A separate physical touch bypasses ASR if the audio route cannot cancel echo.
    func orbTapped() {
        if phase == .speaking { hush() }
        else { toggle() }
    }

    private func reporter(ticket: UUID) -> @Sendable (LoadStatus) -> Void {
        progressEpoch = UUID()
        let stage = progressEpoch
        return { [weak self] status in
            Task { @MainActor in
                guard let self, self.epoch == ticket, self.progressEpoch == stage, self.phase == .preparing else { return }
                self.loading = status
            }
        }
    }

    private func start() {
        stop()
        let ticket = epoch
        phase = .preparing
        loading = LoadStatus(title: "Подготовка Элис", fraction: nil)
        task = Task { [weak self] in
            guard let self else { return }
            do {
                self.loading = LoadStatus(title: "Доступ к микрофону", fraction: nil)
                guard await self.device.authorizeMicrophone() else {
                    throw ELISFailure.message("Микрофон не разрешён. Разреши доступ в системном окне или настройках iPhone.")
                }
                try self.check(ticket)
                var selectedBrain = BrainChoice.selection
                var brainNotice: String?
                do {
                    let url = try await ModelStore.prepare(choice: selectedBrain, progress: self.reporter(ticket: ticket))
                    try self.check(ticket)
                    self.progressEpoch = UUID()
                    self.loading = LoadStatus(title: "Загрузка Qwen в память", fraction: nil, detail: selectedBrain.label)
                    try await self.brain.load(url)
                } catch {
                    try self.check(ticket)
                    guard selectedBrain == .smart else { throw error }
                    DiagnosticLog.shared.add("brain-fallback", error.localizedDescription)
                    selectedBrain = .compact
                    brainNotice = "Qwen 4B недоступна. Использую Qwen 2B."
                    let url = try await ModelStore.prepare(choice: .compact, progress: self.reporter(ticket: ticket))
                    try self.check(ticket)
                    self.progressEpoch = UUID()
                    self.loading = LoadStatus(title: "Резервная Qwen 2B", fraction: nil)
                    try await self.brain.load(url)
                }
                try self.check(ticket)
                self.actualBrain = selectedBrain
                DiagnosticLog.shared.add("brain", selectedBrain.label)
                self.loading = LoadStatus(title: "Подготовка распознавания", fraction: nil)
                try await self.speech.prepare(progress: self.reporter(ticket: ticket))
                try self.check(ticket)
                var selected = VoiceProfile.selection
                var voiceNotice: String?
                do {
                    if selected.isSupertonic {
                        _ = try await ModelStore.prepareSupertonic(progress: self.reporter(ticket: ticket))
                        try self.check(ticket)
                    }
                    self.progressEpoch = UUID()
                    if selected != .system {
                        self.loading = LoadStatus(title: "Подготовка голоса", fraction: nil, detail: selected.label)
                        try await self.neural.warm(selected)
                        try self.check(ticket)
                    }
                } catch {
                    try self.check(ticket)
                    selected = .irina
                    voiceNotice = "Новый голос пока недоступен. Использую Ирину."
                    self.loading = LoadStatus(title: "Подготовка резервного голоса", fraction: nil)
                    do { try await self.neural.warm(.irina) }
                    catch { selected = .system; voiceNotice = "Использую системный голос iOS." }
                    try self.check(ticket)
                }
                self.actualVoice = selected
                self.progressEpoch = UUID()
                self.loading = nil
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
                try session.setActive(true)
                try self.listen()
                let notices = [brainNotice, voiceNotice].compactMap { $0 }.joined(separator: " ")
                self.message = notices.isEmpty ? nil : notices
                DiagnosticLog.shared.add("session", "Готова · " + selected.label)
            } catch {
                if self.epoch == ticket && !Task.isCancelled { self.fail(error) }
            }
        }
    }

    func stop() {
        if isActive { DiagnosticLog.shared.add("session", "Остановлена") }
        lastHeard = nil
        epoch = UUID()
        progressEpoch = UUID()
        task?.cancel(); task = nil
        interruptTask?.cancel(); interruptTask = nil
        pulse?.cancel(); pulse = nil
        currentUtterance = nil
        if systemSpeechActive { speaker.stopSpeaking(at: .immediate) }
        systemSpeechActive = false
        nextAudio?.cancel(); nextAudio = nil
        recorder.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        phase = .idle
        level = 0
        message = nil
        loading = nil
    }

    private func check(_ ticket: UUID) throws {
        try Task.checkCancellation()
        guard ticket == epoch else { throw CancellationError() }
    }

    private func fail(_ error: Error) {
        DiagnosticLog.shared.add("error", error.localizedDescription)
        stop()
        phase = .failed
        message = error.localizedDescription + " Нажми, чтобы повторить."
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }

    private func listen() throws {
        interruptTask?.cancel(); interruptTask = nil
        recorder.pauseCapture()
        phase = .listening
        message = nil
        loading = nil
        level = 0
        try recorder.start()
    }

    private static func command(_ input: String) -> String {
        var normalized = DeviceTools.clean(input)
        if normalized.hasPrefix("элис ") { normalized = String(normalized.dropFirst(5)) }
        if normalized.hasSuffix(" элис") { normalized = String(normalized.dropLast(5)) }
        return normalized
    }
    private static func isHush(_ text: String) -> Bool {
        let words = command(text)
        let commands = ["стоп", "тихо", "тишина", "замолчи", "помолчи", "молчи", "хватит", "остановись", "прекрати", "перестань говорить", "стоп стоп", "тихо тихо", "пожалуйста тихо", "стоп пожалуйста", "тише", "stop", "quiet", "shut up"]
        return commands.contains(words)
    }
    private static func isOff(_ text: String) -> Bool {
        ["выключись", "отключись", "выключи себя", "останови разговор"].contains(command(text))
    }

    private func process(_ audio: [Float]) {
        guard phase == .listening else { return }
        phase = .thinking
        level = 0.1
        let ticket = epoch
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let recognized = try await self.speech.recognize(audio)
                try self.check(ticket)
                DiagnosticLog.shared.add("asr", recognized.detail)
                let trimmed = recognized.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let lower = DeviceTools.clean(trimmed)
                if trimmed.isEmpty || ["музыка", "продолжение следует", "субтитры", "спасибо за просмотр", "конец субтитров"].contains(lower) {
                    try self.listen(); return
                }
                self.lastHeard = String(trimmed.prefix(160))
                DiagnosticLog.shared.add("user", trimmed)
                if Self.isOff(trimmed) { self.stop(); return }
                if Self.isHush(trimmed) { try self.listen(); return }
                let started = Date()
                if let reply = self.memoryResponse(trimmed) { DiagnosticLog.shared.add("route", "memory"); self.say(reply, logText: false); return }
                let learned = self.personalMemory.learn(trimmed)
                if learned && (Self.command(trimmed).hasPrefix("запомни ") || Self.command(trimmed).hasPrefix("remember ")) {
                    self.say(VoiceProfile.language(trimmed) == "en" ? "I’ll remember that." : "Хорошо, я запомнила."); return
                }
                if let result = await self.device.handle(trimmed) {
                    try self.check(ticket)
                    let route = self.device.lastRoute
                    DiagnosticLog.shared.add("route", route + String(format: " · %.2fs", Date().timeIntervalSince(started)))
                    self.say(result, logText: !["contacts", "calendar", "reminders", "location"].contains(route)); return
                }
                let rawAnswer = try await self.brain.answer(trimmed, history: self.history, personal: self.personalMemory.prompt)
                try self.check(ticket)
                let answer = RussianSpeech.feminine(rawAnswer)
                DiagnosticLog.shared.add("route", self.actualBrain.label + String(format: " · %.2fs", Date().timeIntervalSince(started)))
                self.history.append(DialogueTurn(user: trimmed, assistant: answer))
                self.history = Array(self.history.suffix(24))
                if let data = try? JSONEncoder().encode(self.history) { UserDefaults.standard.set(data, forKey: self.historyKey) }
                self.say(answer)
            } catch {
                if self.epoch == ticket && !Task.isCancelled { self.fail(error) }
            }
        }
    }

    private func armInterruption() {
        guard phase == .speaking else { return }
        do { try recorder.start(interruption: true) }
        catch { message = "Нажми на сферу, чтобы прервать речь." }
    }

    private func detectInterruption(_ audio: [Float]) {
        guard phase == .speaking else { return }
        let ticket = epoch
        interruptTask?.cancel()
        interruptTask = Task { [weak self] in
            guard let self else { return }
            let report = try? await self.speech.recognize(audio, interruption: true)
            let recognized = report?.text ?? ""
            guard !Task.isCancelled, self.epoch == ticket, self.phase == .speaking else { return }
            if Self.isOff(recognized) { self.stop(); return }
            if Self.isHush(recognized) { DiagnosticLog.shared.add("interrupt", recognized); self.hush(); return }
            self.armInterruption()
        }
    }

    private func hush() {
        guard phase == .speaking else { return }
        epoch = UUID()
        task?.cancel(); task = nil
        interruptTask?.cancel(); interruptTask = nil
        currentUtterance = nil
        if systemSpeechActive { speaker.stopSpeaking(at: .immediate) }
        systemSpeechActive = false
        nextAudio?.cancel(); nextAudio = nil
        recorder.stopPlayback()
        pulse?.cancel()
        do { try listen() } catch { fail(error) }
    }

    private func say(_ text: String, logText: Bool = true) {
        DiagnosticLog.shared.add("assistant", logText ? text : "[личные данные скрыты]")
        let ttsStarted = Date()
        recorder.pauseCapture()
        phase = .speaking
        message = nil
        if actualVoice == .system { armInterruption(); speakSystem(text); return }
        let ticket = epoch
        let voice = actualVoice
        task = Task { [weak self] in
            guard let self else { return }
            let chunks = VoiceProfile.chunks(text)
            var completed = 0
            do {
                guard !chunks.isEmpty else { try self.listen(); return }
                // During preparation of the first phrase no ASR competes with the TTS.
                // The next phrase is synthesized on a dedicated worker while the current one plays.
                self.message = "Готовлю ответ…"
                let neural = self.neural
                var queue: Task<VoicePacket, Error>? = Task { try await neural.render(chunks[0], choice: voice) }
                self.nextAudio = queue
                for index in chunks.indices {
                    try self.check(ticket)
                    guard let pending = queue else { break }
                    let data = try await pending.value
                    try self.check(ticket)
                    if index + 1 < chunks.count {
                        let next = chunks[index + 1]
                        queue = Task { try await neural.render(next, choice: voice) }
                    } else { queue = nil }
                    self.nextAudio = queue
                    if index == 0 { DiagnosticLog.shared.add("tts", voice.label + String(format: " · first audio %.2fs", Date().timeIntervalSince(ttsStarted))); self.message = nil; self.armInterruption() }
                    try await self.recorder.play(data)
                    completed = index + 1
                }
                try self.check(ticket)
                self.nextAudio = nil
                try self.listen()
            } catch {
                guard self.epoch == ticket, !Task.isCancelled else { return }
                self.nextAudio?.cancel(); self.nextAudio = nil
                self.recorder.stopPlayback()
                DiagnosticLog.shared.add("tts-error", error.localizedDescription)
                self.actualVoice = .system
                self.message = "Нейроголос недоступен. Использую системный."
                self.armInterruption()
                self.speakSystem(chunks.dropFirst(completed).joined(separator: " "))
            }
        }
    }

    private func speakSystem(_ text: String) {
        let utterance = VoiceProfile.utterance(text)
        systemSpeechActive = true
        currentUtterance = utterance
        speaker.speak(utterance)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance) {
        let identity = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, self.phase == .speaking, let current = self.currentUtterance,
                  ObjectIdentifier(current) == identity else { return }
            let target = min(0.72, 0.22 + Double(characterRange.length) * 0.026)
            self.level += (target - self.level) * 0.52
            self.pulse?.cancel()
            self.pulse = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 240_000_000)
                if !Task.isCancelled { self?.level = 0.10 }
            }
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let identity = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, self.phase == .speaking, let current = self.currentUtterance,
                  ObjectIdentifier(current) == identity else { return }
            self.currentUtterance = nil
            self.systemSpeechActive = false
            self.pulse?.cancel()
            do { try self.listen() } catch { self.fail(error) }
        }
    }
}
