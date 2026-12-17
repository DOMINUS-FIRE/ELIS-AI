import Foundation
import WhisperKit

enum SpeechLanguage: String, CaseIterable {
    case russian, automatic, english
    static let key = "elis.speech.language.v1"
    static var selection: Self { Self(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .russian }
    var language: String? { self == .russian ? "ru" : self == .english ? "en" : nil }
    var label: String { self == .russian ? "Русский" : self == .english ? "English" : "Автоматически" }
}
enum SpeechQuality: String, CaseIterable {
    case accurate, compact
    static let key = "elis.speech.quality.v1"
    static var selection: Self { Self(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .accurate }
}
struct RecognitionReport: Sendable {
    let text: String
    let detail: String
}
actor LocalSpeech {
    private var pipe: WhisperKit?
    private var busy = false
    private var loadedChoice: SpeechQuality?
    private var loadedBrain: BrainChoice?
    private var modelName = "base"
    private func lock() async throws {
        while busy {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try Task.checkCancellation()
        busy = true
    }
    func prepare(progress: @escaping @Sendable (LoadStatus) -> Void) async throws {
        try await lock()
        defer { busy = false }
        let choice = SpeechQuality.selection
        if pipe != nil && loadedChoice == choice && loadedBrain == BrainChoice.selection { return }
        pipe = nil
        let root = try ModelStore.folder()
        let ram = ProcessInfo.processInfo.physicalMemory
        var models: [(String, String)] = []
        if choice == .accurate && ram >= 7_000_000_000 && (BrainChoice.selection != .smart || ram >= 11_500_000_000) {
            models.append(("large-v3-v20240930_turbo_632MB", "WhisperTurbo"))
        }
        if ram >= 5_500_000_000 { models.append(("small_216MB", "WhisperSmall")) }
        models.append(("base", "Whisper"))
        for (index, item) in models.enumerated() {
            do {
                pipe = try await open(model: item.0, base: root.appendingPathComponent(item.1, isDirectory: true), progress: progress)
                modelName = item.0; loadedChoice = choice; loadedBrain = BrainChoice.selection
                return
            } catch {
                try Task.checkCancellation()
                if index == models.count - 1 { throw error }
            }
        }
    }

    private func open(model: String, base: URL, progress: @escaping @Sendable (LoadStatus) -> Void) async throws -> WhisperKit {
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let marker = base.appendingPathComponent("model-location.txt")
        let cached = (try? String(contentsOf: marker, encoding: .utf8)).map { base.appendingPathComponent($0) }
        let existing = cached.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        let location: URL
        if let existing { location = existing }
        else {
            progress(LoadStatus(title: "Скачивание Whisper", fraction: 0, detail: model))
            location = try await WhisperKit.download(variant: model, downloadBase: base) { value in
                progress(LoadStatus(title: "Скачивание Whisper", fraction: value.totalUnitCount > 0 ? min(1, max(0, value.fractionCompleted)) : nil, detail: model))
            }
        }
        try Task.checkCancellation()
        progress(LoadStatus(title: "Подготовка Whisper", fraction: nil, detail: model))
        let config = WhisperKitConfig(model: model, downloadBase: base, modelFolder: location.path,
                                      tokenizerFolder: base, verbose: false, prewarm: existing == nil, load: true,
                                      download: false)
        let loaded = try await WhisperKit(config)
        if let location = loaded.modelFolder, location.path.hasPrefix(base.path + "/") {
            try? String(location.path.dropFirst(base.path.count + 1)).write(to: marker, atomically: true, encoding: .utf8)
        }
        try Task.checkCancellation()
        return loaded
    }

    private struct Candidate {
        let text: String
        let confidence: Double
        let noSpeech: Double
    }
    private func decode(_ audio: [Float], pipe: WhisperKit, language: String?) async throws -> Candidate {
        let options = DecodingOptions(task: .transcribe, language: language, temperature: 0,
                                      temperatureFallbackCount: 1, usePrefillPrompt: true,
                                      detectLanguage: language == nil, skipSpecialTokens: true,
                                      withoutTimestamps: true, compressionRatioThreshold: 2.4,
                                      logProbThreshold: -1.15, noSpeechThreshold: 0.65)
        let result: [TranscriptionResult] = try await pipe.transcribe(audioArray: audio, decodeOptions: options)
        try Task.checkCancellation()
        let segments = result.flatMap(\.segments)
        let good = segments.filter { ($0.noSpeechProb < 0.70 || $0.avgLogprob > -0.85) && $0.compressionRatio < 2.6 }
        let text = (segments.isEmpty ? result.map(\.text) : good.map(\.text)).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let confidence = good.isEmpty ? -2.0 : good.map { Double($0.avgLogprob) }.reduce(0,+) / Double(good.count)
        let noSpeech = segments.isEmpty ? 0.0 : segments.map { Double($0.noSpeechProb) }.reduce(0,+) / Double(segments.count)
        return Candidate(text: text, confidence: confidence, noSpeech: noSpeech)
    }
    func recognize(_ audio: [Float], interruption: Bool = false) async throws -> RecognitionReport {
        try await lock()
        defer { busy = false }
        let started = Date()
        guard let pipe else { throw ELISFailure.message("Распознавание речи ещё не готово.") }
        guard audio.count >= 2000 else { return RecognitionReport(text: "", detail: "Короткий фрагмент") }
        let language = SpeechLanguage.selection.language
        var candidate = try await decode(audio, pipe: pipe, language: language)
        var retried = false
        if !interruption && (candidate.text.isEmpty || candidate.confidence < -0.85) && audio.count >= 6400 && SpeechLanguage.selection != .english {
            retried = true
            let alternative = try await decode(audio, pipe: pipe, language: language == nil ? "ru" : nil)
            if !alternative.text.isEmpty && (candidate.text.isEmpty || alternative.confidence > candidate.confidence + 0.08) { candidate = alternative }
        }
        let lower = candidate.text.lowercased()
        let blank = lower.contains("blank_audio") || lower.contains("no_speech") || candidate.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var output = candidate.text
        var usedApple = false
        if !interruption && (blank || candidate.confidence < -0.78) {
            if let apple = await AppleSpeechFallback.recognize(audio, language: language), !apple.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                output = apple; usedApple = true
            } else if blank || candidate.confidence < -0.95 { output = "" }
        }
        if blank && !usedApple { output = "" }
        let detail = String(format: "%@ | lang=%@ | audio=%.2fs | processing=%.2fs | score=%.2f | noSpeech=%.2f | retry=%@",
                            modelName, language ?? "auto", Double(audio.count)/16000, Date().timeIntervalSince(started),
                            candidate.confidence, candidate.noSpeech, retried ? "yes" : "no")
        return RecognitionReport(text: output, detail: detail + (usedApple ? " · Apple on-device" : ""))
    }
}
