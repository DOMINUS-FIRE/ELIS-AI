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
    var isActive: Bool { phase != .idle && phase != .failed }

    private let brain = LocalBrain()
    private let speech = LocalSpeech()
    private let recorder = Recorder()
    private let speaker = AVSpeechSynthesizer()
    private var task: Task<Void, Never>?
    private var pulse: Task<Void, Never>?
    private var epoch = UUID()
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
            self.level = self.level * 0.55 + rms * 0.45
        }
        recorder.onUtterance = { [weak self] samples in self?.process(samples) }
    }

    func toggle() {
        isActive ? stop() : start()
    }

    private func start() {
        stop()
        let ticket = epoch
        phase = .preparing
        message = "Подготовка Элис…"
        task = Task { [weak self] in
            guard let self else { return }
            do {
                guard await AVAudioApplication.requestRecordPermission() else {
                    throw ELISFailure.message("Разреши доступ к микрофону в настройках iPhone.")
                }
                try self.check(ticket)
                if try ModelStore.localModel() == nil {
                    self.message = "Первый запуск: скачивание Qwen (1,28 ГБ). Оставь приложение открытым."
                }
                let url = try await ModelStore.prepare()
                try self.check(ticket)
                self.message = "Загрузка локальной нейросети…"
                try await self.brain.load(url)
                try self.check(ticket)
                self.message = "Подготовка офлайн-распознавания речи…"
                try await self.speech.prepare()
                try self.check(ticket)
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
        task?.cancel()
        task = nil
        pulse?.cancel()
        pulse = nil
        currentUtterance = nil
        speaker.stopSpeaking(at: .immediate)
        recorder.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        phase = .idle
        level = 0
        message = nil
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
        phase = .listening
        message = nil
        level = 0
        try recorder.start()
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
                let lower = trimmed.lowercased().trimmingCharacters(in: .punctuationCharacters)
                if trimmed.isEmpty || ["[музыка]", "[тишина]", "продолжение следует", "субтитры", "спасибо за просмотр"].contains(lower) {
                    try self.listen()
                    return
                }
                if ["элис выключись", "выключись", "элис отключись", "стоп элис"].contains(lower.replacingOccurrences(of: ",", with: "")) {
                    self.stop()
                    return
                }
                let answer = try await self.brain.answer(trimmed, history: self.history)
                try self.check(ticket)
                self.history.append(DialogueTurn(user: trimmed, assistant: answer))
                self.history = Array(self.history.suffix(24))
                if let data = try? JSONEncoder().encode(self.history) {
                    UserDefaults.standard.set(data, forKey: self.historyKey)
                }
                self.say(answer)
            } catch {
                if self.epoch == ticket && !Task.isCancelled { self.fail(error) }
            }
        }
    }

    private func say(_ text: String) {
        recorder.stop()
        phase = .speaking
        message = nil
        let cleaned = text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        let utterance = AVSpeechUtterance(string: cleaned)
        // V0.1 uses the installed Russian iOS system voice; Silero is not bundled.
        utterance.voice = AVSpeechSynthesisVoice(language: "ru-RU")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.94
        utterance.pitchMultiplier = 1.02
        currentUtterance = utterance
        speaker.speak(utterance)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance) {
        let identity = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, self.phase == .speaking, let current = self.currentUtterance, ObjectIdentifier(current) == identity else { return }
            self.level = min(0.85, 0.38 + Double(characterRange.length) * 0.032)
            self.pulse?.cancel()
            self.pulse = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 160_000_000)
                if !Task.isCancelled { self?.level = 0.12 }
            }
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let identity = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, self.phase == .speaking, let current = self.currentUtterance, ObjectIdentifier(current) == identity else { return }
            self.currentUtterance = nil
            self.pulse?.cancel()
            do { try self.listen() } catch { self.fail(error) }
        }
    }
}
