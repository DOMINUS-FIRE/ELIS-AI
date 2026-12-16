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
    func prepare() async throws {
        try await lock()
        defer { busy = false }
        if pipe != nil { return }
        let base = try ModelStore.folder().appendingPathComponent("Whisper", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let marker = base.appendingPathComponent("model-location.txt")
        let cached = (try? String(contentsOf: marker, encoding: .utf8)).map { base.appendingPathComponent($0) }
        let existing = cached.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        // Prefer the existing model folder and tokenizer cache without re-downloading.
        let config = WhisperKitConfig(model: "base", downloadBase: base, modelFolder: existing?.path,
                                      tokenizerFolder: base, verbose: false, prewarm: existing == nil, load: true,
                                      download: existing == nil)
        let loaded = try await WhisperKit(config)
        if let location = loaded.modelFolder, location.path.hasPrefix(base.path + "/") {
            try? String(location.path.dropFirst(base.path.count + 1)).write(to: marker, atomically: true, encoding: .utf8)
        }
        try Task.checkCancellation()
        pipe = loaded
    }
    func recognize(_ audio: [Float]) async throws -> String {
        try await lock()
        defer { busy = false }
        guard let pipe else { throw ELISFailure.message("Распознавание речи ещё не готово.") }
        let options = DecodingOptions(task: .transcribe, language: "ru", temperature: 0, skipSpecialTokens: true, withoutTimestamps: true)
        let result: [TranscriptionResult] = try await pipe.transcribe(audioArray: audio, decodeOptions: options)
        try Task.checkCancellation()
        return result.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
