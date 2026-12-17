import AVFoundation
import Foundation

private enum CaptureMode: Sendable, Equatable { case off, listening, interruption }

// Signal processing on a dedicated serial queue, not the SwiftUI/main thread.
// Only the smoothed meter (15 Hz) and complete utterances cross back to the UI.
private final class CaptureWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "elis.capture.vad", qos: .userInitiated)
    private var mode: CaptureMode = .off
    private var graph = UUID()
    private var ticket = UUID()
    private var preRoll = [Float]()
    private var utterance = [Float]()
    private var quietSamples = 0
    private var voicedSamples = 0
    private var onsetSamples = 0
    private var noise: Float = 0.0025
    private var meter = 0.0
    private var meterSamples = 0
    private var speaking = false
    private let sampleRate = 16_000
    private var level: (@Sendable (UUID, Double) -> Void)?
    private var complete: (@Sendable (UUID, [Float]) -> Void)?

    func configure(_ mode: CaptureMode, graph: UUID, ticket: UUID,
                   level: @escaping @Sendable (UUID, Double) -> Void,
                   complete: @escaping @Sendable (UUID, [Float]) -> Void) {
        queue.async {
            self.mode = mode; self.graph = graph; self.ticket = ticket
            self.reset(); self.noise = 0.0025; self.meter = 0; self.meterSamples = 0
            self.level = level; self.complete = complete
        }
    }

    func push(_ samples: [Float], graph: UUID) {
        queue.async {
            guard self.graph == graph, self.mode != .off else { return }
            self.consume(samples)
        }
    }

    private func reset() {
        preRoll.removeAll(keepingCapacity: true)
        utterance.removeAll(keepingCapacity: true)
        quietSamples = 0; voicedSamples = 0; onsetSamples = 0; speaking = false
    }

    private func consume(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        let mean = samples.reduce(Float(0), +) / Float(samples.count)
        let rms = sqrt(samples.reduce(Float(0)) { $0 + ($1 - mean) * ($1 - mean) } / Float(samples.count))
        guard rms.isFinite else { return }
        let target = min(1.0, max(0, (20 * log10(max(0.0001, Double(rms))) + 52) / 40))
        meter += (target - meter) * (target > meter ? 0.32 : 0.12)
        meterSamples += samples.count
        if meterSamples >= sampleRate / 15 {
            meterSamples = 0
            if mode == .listening { level?(ticket, meter) }
        }
        let interruption = mode == .interruption
        let minThreshold: Float = interruption ? 0.0075 : 0.0030
        let startThreshold = min(Float(0.05), max(minThreshold, noise * 2.35 + 0.0010))
        let holdThreshold = max(Float(0.003), startThreshold * 0.55)
        let voice = rms > (speaking ? holdThreshold : startThreshold)
        if !speaking {
            if !voice { noise = max(0.0008, noise * 0.97 + rms * 0.03) }
            preRoll += samples
            let length = sampleRate * 8 / 10
            if preRoll.count > length { preRoll.removeFirst(preRoll.count - length) }
            onsetSamples = voice ? onsetSamples + samples.count : max(0, onsetSamples - samples.count * 2)
            if onsetSamples >= sampleRate * (interruption ? 10 : 7) / 100 {
                speaking = true; utterance = preRoll; voicedSamples = onsetSamples; quietSamples = 0
            }
            return
        }
        utterance += samples
        if voice { voicedSamples += samples.count; quietSamples = 0 }
        else { quietSamples += samples.count }
        if quietSamples >= Int(Double(sampleRate) * (interruption ? 0.34 : 1.35))
            || utterance.count >= sampleRate * (interruption ? 2 : 25) {
            if voicedSamples >= sampleRate * (interruption ? 14 : 11) / 100 {
                let trailing = min(quietSamples, interruption ? sampleRate / 5 : sampleRate * 11 / 10)
                let captured = Self.normalize(Array(utterance.prefix(max(1, utterance.count - trailing))))
                mode = .off
                reset()
                complete?(ticket, captured)
            } else { reset() }
        }
    }

    private static func normalize(_ input: [Float]) -> [Float] {
        guard !input.isEmpty else { return [] }
        let mean = input.reduce(Float(0), +) / Float(input.count)
        let centered = input.map { $0.isFinite ? $0 - mean : 0 }
        let sum = centered.reduce(Float(0)) { $0 + $1 * $1 }
        let rms = sqrt(sum / Float(centered.count))
        let peak = centered.reduce(Float(0)) { max($0, abs($1)) }
        guard rms.isFinite, rms > 0.0008, peak > 0 else { return centered }
        let gain = min(6.0, max(1.0, 0.055 / rms), 0.92 / peak)
        return centered.map { min(0.98, max(-0.98, $0 * gain)) }
    }
}

@MainActor
final class Recorder {
    private let worker = CaptureWorker()
    private var engine: AVAudioEngine?
    private var output: AVAudioPlayerNode?
    private var graph = UUID()
    private var captureTicket = UUID()
    private var echoEnabled = false
    private var playbackID = UUID()
    private var playback: CheckedContinuation<Void, Error>?
    private var meterTask: Task<Void, Never>?
    var onLevel: ((Double) -> Void)?
    var onPlaybackLevel: ((Double) -> Void)?
    var onUtterance: (([Float]) -> Void)?

    private func configure(_ mode: CaptureMode) {
        captureTicket = UUID()
        worker.configure(mode, graph: graph, ticket: captureTicket, level: { [weak self] ticket, value in
            Task { @MainActor in
                guard let self, self.captureTicket == ticket else { return }
                self.onLevel?(value)
            }
        }, complete: { [weak self] ticket, samples in
            Task { @MainActor in
                guard let self, self.captureTicket == ticket else { return }
                self.onUtterance?(samples)
            }
        })
    }

    // One audio graph for the entire conversation, including playback. Keeping the same
    // input/output unit lets voice processing use the actual speaker signal as its echo reference.
    private func ensureGraph(voiceProcessing: Bool = true) throws {
        if let engine, engine.isRunning { return }
        stop()
        let audioEngine = AVAudioEngine()
        let input = audioEngine.inputNode
        if voiceProcessing {
            do { try input.setVoiceProcessingEnabled(true); echoEnabled = input.isVoiceProcessingEnabled }
            catch { echoEnabled = false }
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: format, to: target),
              let playFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(VoicePacket.sampleRate), channels: 1, interleaved: false) else {
            throw ELISFailure.message("Не удалось открыть аудиоустройство.")
        }
        let node = AVAudioPlayerNode()
        audioEngine.attach(node)
        audioEngine.connect(node, to: audioEngine.mainMixerNode, format: playFormat)
        let id = graph
        let worker = self.worker
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { source, _ in
            let capacity = AVAudioFrameCount(ceil(Double(source.frameLength) * 16000 / format.sampleRate) + 32)
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var consumed = false
            var conversionError: NSError?
            let status = converter.convert(to: out, error: &conversionError) { _, flag in
                if consumed { flag.pointee = .noDataNow; return nil }
                consumed = true; flag.pointee = .haveData; return source
            }
            guard status != .error, let channel = out.floatChannelData?[0], out.frameLength > 0 else { return }
            worker.push(Array(UnsafeBufferPointer(start: channel, count: Int(out.frameLength))), graph: id)
        }
        engine = audioEngine; output = node
        audioEngine.prepare()
        do { try audioEngine.start() } catch {
            // Certain Bluetooth routes do not permit full duplex voice-processing. Retry without it.
            stop()
            if voiceProcessing { try ensureGraph(voiceProcessing: false); return }
            throw error
        }
    }

    func start(interruption: Bool = false) throws {
        try ensureGraph()
        if interruption && !echoEnabled {
            configure(.off)
            throw ELISFailure.message("На этом аудиоустройстве доступна остановка нажатием.")
        }
        configure(interruption ? .interruption : .listening)
    }

    func pauseCapture() { configure(.off) }

    func play(_ packet: VoicePacket) async throws {
        try Task.checkCancellation()
        try ensureGraph()
        guard let output, !packet.samples.isEmpty, playback == nil,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                  sampleRate: Double(VoicePacket.sampleRate), channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(packet.samples.count)),
              let destination = buffer.floatChannelData?[0] else {
            throw ELISFailure.message("Не удалось подготовить звук.")
        }
        buffer.frameLength = AVAudioFrameCount(packet.samples.count)
        packet.samples.withUnsafeBufferPointer { source in
            if let address = source.baseAddress { destination.update(from: address, count: source.count) }
        }
        let id = UUID(); playbackID = id
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                playback = continuation
                output.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { [weak self] _ in
                    Task { @MainActor in self?.finish(id, cancelled: false) }
                }
                if !output.isPlaying { output.play() }
                meterTask = Task { [weak self] in
                    for value in packet.meter {
                        guard let self, !Task.isCancelled, self.playbackID == id else { return }
                        self.onPlaybackLevel?(Double(value))
                        try? await Task.sleep(nanoseconds: 66_666_667)
                    }
                }
            }
        }, onCancel: { [weak self] in Task { @MainActor in self?.finish(id, cancelled: true) } })
    }

    private func finish(_ id: UUID, cancelled: Bool) {
        guard playbackID == id else { return }
        playbackID = UUID()
        meterTask?.cancel(); meterTask = nil
        let continuation = playback; playback = nil
        if cancelled { output?.stop(); continuation?.resume(throwing: CancellationError()) }
        else { continuation?.resume() }
        onPlaybackLevel?(0)
    }

    func stopPlayback() {
        finish(playbackID, cancelled: true)
        output?.stop()
    }

    func stop() {
        stopPlayback()
        graph = UUID()
        configure(.off)
        if let engine { engine.inputNode.removeTap(onBus: 0); engine.stop() }
        engine = nil; output = nil; echoEnabled = false
        onLevel?(0)
    }
}
