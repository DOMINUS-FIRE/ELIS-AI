import AVFoundation
import Foundation

enum VoiceChoice: String, CaseIterable, Sendable {
    case f1, f2, f3, f4, f5, irina, system
    var isSupertonic: Bool { self != .irina && self != .system }
    var speakerID: Int {
        switch self { case .f2: return 1; case .f3: return 2; case .f4: return 3; case .f5: return 4; default: return 0 }
    }
    var label: String {
        switch self {
        case .f1: return "Элис · F1"
        case .f2: return "Элис · F2"
        case .f3: return "Элис · F3"
        case .f4: return "Элис · F4"
        case .f5: return "Элис · F5"
        case .irina: return "Ирина · Piper"
        case .system: return "Системный iOS"
        }
    }
}
enum VoiceProfile {
    static let selectionKey = "elis.voice.choice.v2"
    static var selection: VoiceChoice { VoiceChoice(rawValue: UserDefaults.standard.string(forKey: selectionKey) ?? "") ?? .f1 }
    static func chunks(_ source: String) -> [String] {
        let text = spokenText(source)
        // Keep neural inference short so first audio starts sooner.
        var result: [String] = []
        var current = ""
        for word in text.split(whereSeparator: { $0.isWhitespace }) {
            if current.count + word.count > 175 && !current.isEmpty {
                result.append(current); current = ""
            }
            if !current.isEmpty { current += " " }
            current += word
            if (word.last.map { ".!?;".contains($0) } ?? false) && current.count > 32 {
                result.append(current); current = ""
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    static func preferredRussianVoice() -> AVSpeechSynthesisVoice? {
        let russian = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.lowercased().hasPrefix("ru") }
        let female = russian.filter { $0.gender == .female }
        // Prefer a downloaded premium/enhanced female voice to the compact voice.
        let pool = female.isEmpty ? russian : female
        return pool.sorted {
            if $0.quality.rawValue != $1.quality.rawValue { return $0.quality.rawValue > $1.quality.rawValue }
            let a = $0.language == "ru-RU"
            let b = $1.language == "ru-RU"
            if a != b { return a }
            return $0.identifier < $1.identifier
        }.first ?? AVSpeechSynthesisVoice(language: "ru-RU")
    }

    static func spokenText(_ source: String) -> String {
        var text = source
        // Preserve the words and punctuation, but do not read formatting aloud.
        text = text.replacingOccurrences(of: #"\[([^\]]+)\]\([^\)]+\)"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"https?://[^\s]+"#, with: " ссылка ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?m)^\s{0,3}#{1,6}\s+"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?m)^\s*[-*•]\s+"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        text = text.replacingOccurrences(of: #"\bELIS\b"#, with: "Элис", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: #"\n+"#, with: ". ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func utterance(_ source: String) -> AVSpeechUtterance {
        let utterance = AVSpeechUtterance(string: spokenText(source))
        utterance.voice = preferredRussianVoice()
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.93
        utterance.pitchMultiplier = 1.0
        utterance.volume = 1.0
        utterance.postUtteranceDelay = 0.07
        return utterance
    }
}
