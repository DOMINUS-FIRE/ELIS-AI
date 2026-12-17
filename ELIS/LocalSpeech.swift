import Foundation
import WhisperKit

actor LocalSpeech {
    private var pipe: WhisperKit?
    private var busy = false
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
        if pipe != nil { return }
        let root = try ModelStore.folder()
        // Use the compact multilingual Small model on memory-capable phones.
        // Fall back to the original Base cache if Small cannot be prepared.
        if ProcessInfo.processInfo.physicalMemory >= 7_000_000_000 {
            do {
                pipe = try await open(model: "small_216MB", base: root.appendingPathComponent("WhisperSmall", isDirectory: true), progress: progress)
                return
            } catch {
                try Task.checkCancellation()
            }
        }
        pipe = try await open(model: "base", base: root.appendingPathComponent("Whisper", isDirectory: true), progress: progress)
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

    func recognize(_ audio: [Float], interruption: Bool = false) async throws -> String {
        try await lock()
        defer { busy = false }
        guard let pipe else { throw ELISFailure.message("Распознавание речи ещё не готово.") }
        guard audio.count >= 2000 else { return "" }
        // Whisper's own no-speech gate complements microphone voice detection.
        let options = DecodingOptions(task: .transcribe, language: interruption ? "ru" : nil, temperature: 0,
                                      temperatureFallbackCount: 1, usePrefillPrompt: true,
                                      detectLanguage: !interruption, skipSpecialTokens: true,
                                      withoutTimestamps: true, compressionRatioThreshold: 2.4,
                                      logProbThreshold: -1.15, noSpeechThreshold: 0.65)
        let result: [TranscriptionResult] = try await pipe.transcribe(audioArray: audio, decodeOptions: options)
        try Task.checkCancellation()
        let segments = result.flatMap(\.segments)
        let text: String
        if segments.isEmpty {
            text = result.map(\.text).joined(separator: " ")
        } else {
            text = segments.filter { ($0.noSpeechProb < 0.70 || $0.avgLogprob > -0.85) && $0.compressionRatio < 2.6 }
                .map(\.text).joined(separator: " ")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
