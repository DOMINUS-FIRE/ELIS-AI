import Foundation
import AVFoundation
import Speech

// Never sends audio to Apple's servers: both availability and the request require on-device recognition.
private final class AppleSpeechJob: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String?, Never>?
    private var task: SFSpeechRecognitionTask?
    private var last: String?
    init(_ c: CheckedContinuation<String?, Never>) { continuation = c }
    func install(_ recognition: SFSpeechRecognitionTask) {
        lock.lock()
        if continuation == nil { lock.unlock(); recognition.cancel(); return }
        task = recognition; lock.unlock()
    }
    func update(_ text: String?) { lock.lock(); last = text; lock.unlock() }
    func finish(_ useLast: Bool = false) {
        lock.lock()
        let c = continuation; continuation = nil
        let recognition = task; task = nil
        let value = useLast ? last : nil
        lock.unlock()
        recognition?.cancel()
        c?.resume(returning: value)
    }
}
enum AppleSpeechFallback {
    static func recognize(_ samples: [Float], language: String?) async -> String? {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized,
              let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language == "en" ? "en-US" : "ru-RU")),
              recognizer.supportsOnDeviceRecognition,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let destination = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { destination.update(from: base, count: samples.count) }
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        return await withCheckedContinuation { c in
            let job = AppleSpeechJob(c)
            let task = recognizer.recognitionTask(with: request) { result, error in
                if let result { job.update(result.bestTranscription.formattedString); if result.isFinal { job.finish(true); return } }
                if error != nil { job.finish(false) }
            }
            job.install(task)
            request.append(buffer); request.endAudio()
            DispatchQueue.global().asyncAfter(deadline: .now() + 3.5) { job.finish(true) }
        }
    }
}
