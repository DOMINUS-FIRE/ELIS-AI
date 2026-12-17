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
    var isActive: Bool { phase != .idle && phase != .failed }

    let device = DeviceTools()
    private let brain = LocalBrain()
    private let speech = LocalSpeech()
    private let neural = PiperVoice()
    private let recorder = Recorder()
    private let speaker = AVSpeechSynthesizer()
    private var player: AVAudioPlayer?
    private var task: Task<Void, Never>?
    private var interruptTask: Task<Void, Never>?
    private var pulse: Task<Void, Never>?
    private var epoch = UUID()
    private var progressEpoch = UUID()
    private var currentUtterance: AVSpeechUtterance?
    private var history = [DialogueTurn]()
    private let historyKey = "elis.local.dialogue.v1"

    override init() {
        super.init()
        speaker.delegate = self
        if let data = UserDefaults.standard.data(forKey: historyKey),
           let saved = try? JSONDecoder().decode([DialogueTurn].self, from: data) {
            history = Array(saved.suffix(24))
        }
        recorder.onLevel = { [weak self] rms in
            guard let self, self.phase == .listening else { return }
            self.level += (rms - self.level) * 0.32
        }
        recorder.onUtterance = { [weak self] samples in
            guard let self else { return }
            if self.phase == .speaking { self.detectInterruption(samples) }
            else { self.process(samples) }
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
                guard await AVAudioApplication.requestRecordPermission() else {
                    throw ELISFailure.message("Разреши доступ к микрофону в настройках iPhone.")
                }
                try self.check(ticket)
                let url = try await ModelStore.prepare(progress: self.reporter(ticket: ticket))
                try self.check(ticket)
                self.progressEpoch = UUID()
                self.loading = LoadStatus(title: "Загрузка Qwen в память", fraction: nil)
                try await self.brain.load(url)
                try self.check(ticket)
                self.loading = LoadStatus(title: "Подготовка распознавания", fraction: nil)
                try await self.speech.prepare(progress: self.reporter(ticket: ticket))
                try self.check(ticket)
                self.progressEpoch = UUID()
                self.loading = nil
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
                try session.setActive(true)
                try self.listen()
            } catch {
                if self.epoch == ticket && !Task.isCancelled { self.fail(error) }
            }
        }
    }

    func stop() {
        epoch = UUID()
        progressEpoch = UUID()
        task?.cancel(); task = nil
        interruptTask?.cancel(); interruptTask = nil
        pulse?.cancel(); pulse = nil
        currentUtterance = nil
        speaker.stopSpeaking(at: .immediate)
        player?.stop(); player = nil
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
        stop()
        phase = .failed
        message = error.localizedDescription + " Нажми, чтобы повторить."
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }

    private func listen() throws {
        interruptTask?.cancel(); interruptTask = nil
        recorder.stop()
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
                let trimmed = recognized.trimmingCharacters(in: .whitespacesAndNewlines)
                let lower = DeviceTools.clean(trimmed)
                if trimmed.isEmpty || ["музыка", "продолжение следует", "субтитры", "спасибо за просмотр", "конец субтитров"].contains(lower) {
                    try self.listen(); return
                }
                if Self.isOff(trimmed) { self.stop(); return }
                if Self.isHush(trimmed) { try self.listen(); return }
                self.message = "Услышала: «" + String(trimmed.prefix(160)) + "»"
                if let result = await self.device.handle(trimmed) {
                    try self.check(ticket)
                    self.say(result); return
                }
                let answer = try await self.brain.answer(trimmed, history: self.history)
                try self.check(ticket)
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
            let recognized = (try? await self.speech.recognize(audio)) ?? ""
            guard !Task.isCancelled, self.epoch == ticket, self.phase == .speaking else { return }
            if Self.isOff(recognized) { self.stop(); return }
            if Self.isHush(recognized) { self.hush(); return }
            self.armInterruption()
        }
    }

    private func hush() {
        guard phase == .speaking else { return }
        epoch = UUID()
        task?.cancel(); task = nil
        interruptTask?.cancel(); interruptTask = nil
        currentUtterance = nil
        speaker.stopSpeaking(at: .immediate)
        player?.stop(); player = nil
        pulse?.cancel()
        do { try listen() } catch { fail(error) }
    }

    private func say(_ text: String) {
        recorder.stop()
        phase = .speaking
        message = nil
        armInterruption()
        if VoiceProfile.useSystem { speakSystem(text); return }
        let ticket = epoch
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let chunks = VoiceProfile.chunks(text)
                guard !chunks.isEmpty else { try self.listen(); return }
                for chunk in chunks {
                    try self.check(ticket)
                    let data = try await self.neural.render(chunk)
                    try self.check(ticket)
                    let player = try AVAudioPlayer(data: data)
                    player.isMeteringEnabled = true
                    self.player = player
                    guard player.play() else { throw ELISFailure.message("Не удалось воспроизвести нейроголос.") }
                    while player.isPlaying {
                        try self.check(ticket)
                        player.updateMeters()
                        let power = max(0, min(1, (Double(player.averagePower(forChannel: 0)) + 48) / 42))
                        self.level += (power - self.level) * 0.4
                        try await Task.sleep(nanoseconds: 45_000_000)
                    }
                    self.player = nil
                }
                try self.check(ticket)
                try self.listen()
            } catch {
                guard self.epoch == ticket, !Task.isCancelled else { return }
                self.message = "Нейроголос недоступен. Использую системный."
                self.speakSystem(text)
            }
        }
    }

    private func speakSystem(_ text: String) {
        let utterance = VoiceProfile.utterance(text)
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
            self.pulse?.cancel()
            do { try self.listen() } catch { self.fail(error) }
        }
    }
}
