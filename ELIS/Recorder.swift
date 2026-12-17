import AVFoundation
import Foundation

@MainActor
final class Recorder {
    private var engine: AVAudioEngine?
    private var epoch = UUID()
    private var preRoll = [Float]()
    private var utterance = [Float]()
    private var quietSamples = 0
    private var voicedSamples = 0
    private var onsetSamples = 0
    private var noise: Float = 0.0025
    private var meter = 0.0
    private var speaking = false
    private var interruptionMode = false
    private let sampleRate = 16_000
    var onLevel: ((Double) -> Void)?
    var onUtterance: (([Float]) -> Void)?

    func start(interruption: Bool = false) throws {
        stop()
        interruptionMode = interruption
        let audioEngine = AVAudioEngine()
        let input = audioEngine.inputNode
        // Voice processing removes the assistant's own playback from microphone input.
        // If a route cannot enable echo cancellation, do not listen to its speaker feedback.
        if interruption { try input.setVoiceProcessingEnabled(true) }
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
            // Serial main-queue delivery preserves sample order from the audio tap.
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
        resetUtterance()
        noise = 0.0025
        meter = 0
        onLevel?(0)
    }

    private func resetUtterance() {
        preRoll.removeAll(keepingCapacity: true)
        utterance.removeAll(keepingCapacity: true)
        quietSamples = 0
        voicedSamples = 0
        onsetSamples = 0
        speaking = false
    }

    private func consume(_ samples: [Float]) {
        guard engine != nil, !samples.isEmpty else { return }
        let mean = samples.reduce(Float(0), +) / Float(samples.count)
        let rms = sqrt(samples.reduce(Float(0)) { $0 + ($1 - mean) * ($1 - mean) } / Float(samples.count))
        guard rms.isFinite else { return }
        let db = 20 * log10(max(0.0001, Double(rms)))
        let target = min(1.0, max(0, (db + 52) / 40))
        let speed = target > meter ? 0.32 : 0.12
        meter += (target - meter) * speed
        onLevel?(meter)

        // Hysteresis: speech starts above the high threshold, and quieter
        // syllables remain speech using the lower threshold after onset.
        let startThreshold = min(Float(0.045), max(Float(interruptionMode ? 0.0065 : 0.0045), noise * 2.9 + 0.0015))
        let holdThreshold = max(Float(0.003), startThreshold * 0.55)
        let voice = rms > (speaking ? holdThreshold : startThreshold)
        if !speaking {
            // Track quiet ambient noise without learning spoken words as noise.
            if !voice { noise = max(0.0008, noise * 0.97 + rms * 0.03) }
            preRoll += samples
            let preRollLength = sampleRate * 6 / 10
            if preRoll.count > preRollLength { preRoll.removeFirst(preRoll.count - preRollLength) }
            onsetSamples = voice ? onsetSamples + samples.count : max(0, onsetSamples - samples.count * 2)
            if onsetSamples >= sampleRate * 9 / 100 {
                speaking = true
                utterance = preRoll
                voicedSamples = onsetSamples
                quietSamples = 0
            }
            return
        }

        utterance += samples
        if voice {
            voicedSamples += samples.count
            quietSamples = 0
        } else {
            quietSamples += samples.count
        }

        // Accept brief replies such as "да" but allow natural mid-sentence pauses.
        if quietSamples >= Int(Double(sampleRate) * (interruptionMode ? 0.32 : 1.15)) || utterance.count >= sampleRate * (interruptionMode ? 3 : 25) {
            let enoughVoice = voicedSamples >= sampleRate * 14 / 100
            if enoughVoice {
                let trailing = min(quietSamples, interruptionMode ? sampleRate / 5 : sampleRate * 9 / 10)
                let count = max(1, utterance.count - trailing)
                let captured = Self.normalize(Array(utterance.prefix(count)))
                stop()
                onUtterance?(captured)
            } else {
                resetUtterance()
            }
        }
    }

    // Remove DC and lift quiet phrases, without clipping or normalizing silence.
    private static func normalize(_ input: [Float]) -> [Float] {
        guard !input.isEmpty else { return [] }
        let mean = input.reduce(Float(0), +) / Float(input.count)
        let centered = input.map { $0.isFinite ? $0 - mean : 0 }
        let sum = centered.reduce(Float(0)) { $0 + $1 * $1 }
        let rms = sqrt(sum / Float(centered.count))
        let peak = centered.reduce(Float(0)) { max($0, abs($1)) }
        guard rms.isFinite, rms > 0.0008, peak > 0 else { return centered }
        let gain = min(4.0, max(1.0, 0.045 / rms), 0.92 / peak)
        return centered.map { min(0.98, max(-0.98, $0 * gain)) }
    }
}
