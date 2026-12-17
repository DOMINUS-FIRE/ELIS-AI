import Foundation
import SherpaOnnx

// Local Russian VITS synthesis; audio stays on the phone.
actor PiperVoice {
    private var engine: SherpaOnnxOfflineTtsWrapper?
    private func prepare() throws -> SherpaOnnxOfflineTtsWrapper {
        if let engine { return engine }
        guard let root = Bundle.main.resourceURL?.appendingPathComponent("ELISVoice"),
              let files = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil),
              let model = files.first(where: { $0.pathExtension == "onnx" }),
              FileManager.default.fileExists(atPath: root.appendingPathComponent("tokens.txt").path),
              FileManager.default.fileExists(atPath: root.appendingPathComponent("espeak-ng-data").path) else {
            throw ELISFailure.message("Не найдена модель нейроголоса.")
        }
        let vits = sherpaOnnxOfflineTtsVitsModelConfig(model: model.path,
            tokens: root.appendingPathComponent("tokens.txt").path,
            dataDir: root.appendingPathComponent("espeak-ng-data").path,
            noiseScale: 0.5, noiseScaleW: 0.333, lengthScale: 1.0)
        let modelConfig = sherpaOnnxOfflineTtsModelConfig(vits: vits, numThreads: 2, debug: 0, provider: "cpu")
        var config = sherpaOnnxOfflineTtsConfig(model: modelConfig, maxNumSentences: 1, silenceScale: 0.22)
        let result = SherpaOnnxOfflineTtsWrapper(config: &config)
        guard result.tts != nil else { throw ELISFailure.message("Нейроголос не запустился.") }
        engine = result
        return result
    }

    func render(_ text: String) throws -> Data {
        try Task.checkCancellation()
        let engine = try prepare()
        let audio = engine.generate(text: text, sid: 0, speed: 1.03)
        try Task.checkCancellation()
        guard audio.audio != nil, audio.n > 0, audio.sampleRate > 0 else {
            throw ELISFailure.message("Нейроголос не сформировал звук.")
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: file) }
        _ = audio.save(filename: file.path)
        let data = try Data(contentsOf: file)
        guard data.count > 44 else { throw ELISFailure.message("Нейроголос не сформировал звук.") }
        return data
    }
}
