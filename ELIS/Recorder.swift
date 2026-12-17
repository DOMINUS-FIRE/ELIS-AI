import AVFoundation
import Foundation

// All utterance state lives on the main actor. The audio tap copies samples
// before dispatching them because AVAudioPCMBuffer is reused by AVAudioEngine.
@MainActor
final class Recorder {
    private var engine: AVAudioEngine?
    private var epoch = UUID()
    private var preRoll = [Float]()
    private var utterance = [Float]()
    private var quietSamples = 0
    private var voicedSamples = 0
    private var noise: Float = 0.0025
    private var speaking = false
    private var meter = 0.0
    private let sampleRate = 16_000
    var onLevel: ((Double) -> Void)?
    var onUtterance: (([Float]) -> Void)?

    func start() throws {
        stop()
        let audioEngine = AVAudioEngine()
        let input = audioEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: format, to: target) else {
            throw ELISFailure.message("Не удалось открыть микрофон.")
        }
        let ticket = epoch
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] source, _ in
            let capacity = AVAudioFrameCount(ceil(Double(source.frameLength) * 16000 / format.sampleRate) + 32)
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var consumed = false
            var conversionError: NSError?
            let status = converter.convert(to: out, error: &conversionError) { _, state in
                if consumed { state.pointee = .noDataNow; return nil }
                consumed = true
                state.pointee = .haveData
                return source
            }
            guard status != .error, let channel = out.floatChannelData?[0], out.frameLength > 0 else { return }
            let copy = Array(UnsafeBufferPointer(start: channel, count: Int(out.frameLength)))
            DispatchQueue.main.async { [weak self] in
                guard let self, self.epoch == ticket else { return }
                self.consume(copy)
            }
        }
        engine = audioEngine
        audioEngine.prepare()
        do { try audioEngine.start() } catch { stop(); throw error }
    }

    func stop() {
        epoch = UUID()
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        preRoll.removeAll(keepingCapacity: true)
        utterance.removeAll(keepingCapacity: true)
        quietSamples = 0
        voicedSamples = 0
        speaking = false
        noise = 0.0025
        meter = 0
        onLevel?(0)
    }

    private func consume(_ samples: [Float]) {
        guard engine != nil, !samples.isEmpty else { return }
        let rms = sqrt(samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(samples.count))
        let db = 20 * log10(max(0.00001, Double(rms)))
        let rawLevel = min(1.0, max(0.0, (db + 52) / 40))
        meter = meter * 0.75 + rawLevel * 0.25
        onLevel?(meter)
        let threshold = min(Float(0.045), max(Float(0.0045), noise * 2.9 + 0.0015))
        let voice = rms > threshold * (speaking ? 0.55 : 1)
        if !speaking {
            if !voice { noise = noise * 0.96 + rms * 0.04 }
            preRoll += samples
            if preRoll.count > 9600 { preRoll.removeFirst(preRoll.count - 9600) }
            if voice { voicedSamples += samples.count } else { voicedSamples = max(0, voicedSamples - samples.count) }
            if voicedSamples >= Int(Double(sampleRate) * 0.09) {
                speaking = true
                utterance = preRoll
                quietSamples = 0
            }
            return
        }
        utterance += samples
        if voice { voicedSamples += samples.count; quietSamples = 0 }
        else { quietSamples += samples.count }

        if quietSamples >= Int(Double(sampleRate) * 1.15) || utterance.count >= sampleRate * 25 {
            let tailToTrim = max(0, quietSamples - sampleRate / 4)
            let captured = Array(utterance.dropLast(min(tailToTrim, utterance.count)))
            let enoughVoice = voicedSamples >= Int(Double(sampleRate) * 0.14)
            if enoughVoice {
                stop()
                onUtterance?(normalize(captured))
            } else {
                utterance.removeAll(keepingCapacity: true)
                preRoll.removeAll(keepingCapacity: true)
                quietSamples = 0
                voicedSamples = 0
                speaking = false
            }
        }
    }
    private func normalize(_ audio: [Float]) -> [Float] {
        guard !audio.isEmpty else { return audio }
        let mean = audio.reduce(0, +) / Float(audio.count)
        let centered = audio.map { $0 - mean }
        let rms = sqrt(centered.reduce(Float(0)) { $0 + $1 * $1 } / Float(centered.count))
        let peak = centered.map { abs($0) }.max() ?? 0
        let gain = min(4, max(1, 0.07 / max(rms, 0.00001)), 0.92 / max(peak, 0.00001))
        return centered.map { $0 * gain }
    }
}
