import Foundation
import SherpaOnnx

struct VoicePacket: Sendable {
    static let sampleRate = 24_000
    let samples: [Float]
    let meter: [Float]
}

// A dedicated serial worker keeps native synthesis off the UI and never overlaps two models.
final class PiperVoice: @unchecked Sendable {
    private let queue = DispatchQueue(label: "elis.neural.speech", qos: .userInitiated)
    private var engine: SherpaOnnxOfflineTtsWrapper?
    private var loadedSupertonic: Bool?

    private func prepare(_ choice: VoiceChoice) throws -> SherpaOnnxOfflineTtsWrapper {
        guard choice != .system else { throw ELISFailure.message("Выбран системный голос.") }
        if let engine, loadedSupertonic == choice.isSupertonic { return engine }
        engine = nil; loadedSupertonic = nil
        let config = try {
        if choice.isSupertonic {
            let root = try ModelStore.supertonicFolder()
            for (file, minimum) in ModelStore.supertonicFiles {
                guard let count = (try? FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(file).path)[.size]) as? NSNumber,
                      count.int64Value >= minimum else { throw ELISFailure.message("Новый голос не скачан.") }
            }
            func path(_ file: String) -> String { root.appendingPathComponent(file).path }
            let supertonic = sherpaOnnxOfflineTtsSupertonicModelConfig(
                durationPredictor: path("duration_predictor.int8.onnx"),
                textEncoder: path("text_encoder.int8.onnx"),
                vectorEstimator: path("vector_estimator.int8.onnx"),
                vocoder: path("vocoder.int8.onnx"),
                ttsJson: path("tts.json"), unicodeIndexer: path("unicode_indexer.bin"), voiceStyle: path("voice.bin"))
            return sherpaOnnxOfflineTtsModelConfig(numThreads: 2, debug: 0, provider: "cpu", supertonic: supertonic)
        } else {
            guard let root = Bundle.main.resourceURL?.appendingPathComponent("ELISVoice"),
                  FileManager.default.fileExists(atPath: root.appendingPathComponent("ru_RU-irina-medium.onnx").path),
                  FileManager.default.fileExists(atPath: root.appendingPathComponent("tokens.txt").path),
                  FileManager.default.fileExists(atPath: root.appendingPathComponent("espeak-ng-data").path) else {
                throw ELISFailure.message("Не найдена модель Ирины.")
            }
            let vits = sherpaOnnxOfflineTtsVitsModelConfig(model: root.appendingPathComponent("ru_RU-irina-medium.onnx").path,
                tokens: root.appendingPathComponent("tokens.txt").path, dataDir: root.appendingPathComponent("espeak-ng-data").path,
                noiseScale: 0.5, noiseScaleW: 0.333, lengthScale: 1.0)
            return sherpaOnnxOfflineTtsModelConfig(vits: vits, numThreads: 2, debug: 0, provider: "cpu")
        }
        }()
        var settings = sherpaOnnxOfflineTtsConfig(model: config, maxNumSentences: 1, silenceScale: 0.20)
        let result = SherpaOnnxOfflineTtsWrapper(config: &settings)
        guard result.tts != nil else { throw ELISFailure.message("Нейроголос не запустился.") }
        engine = result; loadedSupertonic = choice.isSupertonic
        return result
    }

    func warm(_ choice: VoiceChoice) async throws {
        if choice == .system { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do { _ = try self.prepare(choice); continuation.resume() }
                catch { continuation.resume(throwing: error) }
            }
        }
        try Task.checkCancellation()
    }

    func render(_ text: String, choice: VoiceChoice) async throws -> VoicePacket {
        try Task.checkCancellation()
        let packet: VoicePacket = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    let engine = try self.prepare(choice)
                    let audio: SherpaOnnxGeneratedAudioWrapper
                    if choice.isSupertonic {
                        var configuration = SherpaOnnxGenerationConfigSwift()
                        configuration.sid = choice.speakerID
                        configuration.numSteps = 6
                        configuration.speed = 1.02
                        let lang = VoiceProfile.language(text)
                        configuration.extra = ["lang": lang]
                        audio = engine.generateWithConfig(text: lang == "ru" ? RussianAccent.shared.apply(text) : text, config: configuration, callback: nil, arg: nil)
                    } else { audio = engine.generate(text: text, sid: 0, speed: 1.03) }
                    guard audio.audio != nil, audio.n > 0, audio.sampleRate > 0 else {
                        throw ELISFailure.message("Нейроголос не сформировал звук.")
                    }
                    // Resample to the one persistent playback graph; never write a temporary WAV.
                    let original = audio.samples
                    let sourceRate = Int(audio.sampleRate)
                    let samples: [Float]
                    if sourceRate == VoicePacket.sampleRate { samples = original }
                    else {
                        let count = Int(Double(original.count) * Double(VoicePacket.sampleRate) / Double(sourceRate))
                        let ratio = Double(sourceRate) / Double(VoicePacket.sampleRate)
                        samples = (0..<count).map { i in
                            let position = Double(i) * ratio
                            let a = min(original.count - 1, Int(position))
                            let b = min(original.count - 1, a + 1)
                            let mix = Float(position - Double(a))
                            return original[a] + (original[b] - original[a]) * mix
                        }
                    }
                    guard !samples.isEmpty else { throw ELISFailure.message("Пустая звуковая дорожка.") }
                    let interval = VoicePacket.sampleRate / 15
                    var meters = [Float]()
                    for start in stride(from: 0, to: samples.count, by: interval) {
                        let end = min(start + interval, samples.count)
                        let energy = samples[start..<end].reduce(Float(0)) { $0 + $1 * $1 }
                        let rms = sqrt(energy / Float(end - start))
                        meters.append(min(1, max(0, (20 * log10(max(0.0001, rms)) + 48) / 42)))
                    }
                    continuation.resume(returning: VoicePacket(samples: samples, meter: meters))
                } catch { continuation.resume(throwing: error) }
            }
        }
        try Task.checkCancellation()
        return packet
    }
}
