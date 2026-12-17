import AVFoundation
import Foundation

// Prefer an enhanced installed Russian female voice, without requiring a PC or a cloud service.
enum VoiceProfile {
    static func utterance(for text: String) -> AVSpeechUtterance {
        let cleaned = text
            .replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"https?://\S+"#, with: "ссылка", options: .regularExpression)
            .replacingOccurrences(of: #"(?m)^\s{0,3}(?:#{1,6}\s+|[-*]\s+)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "ELIS", with: "Элис", options: .caseInsensitive)
            .replacingOccurrences(of: #"\n+"#, with: "\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let utterance = AVSpeechUtterance(string: cleaned.isEmpty ? "Не удалось сформировать ответ." : cleaned)
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.lowercased().hasPrefix("ru") }
        let preferred = voices.max { score($0) < score($1) }
        utterance.voice = preferred ?? AVSpeechSynthesisVoice(language: "ru-RU")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.91
        utterance.pitchMultiplier = 1.0
        utterance.volume = 1.0
        return utterance
    }

    private static func score(_ voice: AVSpeechSynthesisVoice) -> Int {
        let gender = voice.gender == .female ? 100 : (voice.gender == .unspecified ? 25 : 0)
        return gender + voice.quality.rawValue * 10 + (voice.language == "ru-RU" ? 2 : 0)
    }
}
