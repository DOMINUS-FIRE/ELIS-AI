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
    static let selectionKey = "elis.voice.choice.v3"
    static func installDefaultIfNeeded() {
        // 0.1.4 explicitly defaults to F5, user selections made afterwards persist.
        if UserDefaults.standard.string(forKey: selectionKey) == nil {
            UserDefaults.standard.set(VoiceChoice.f5.rawValue, forKey: selectionKey)
        }
    }
    static var selection: VoiceChoice { VoiceChoice(rawValue: UserDefaults.standard.string(forKey: selectionKey) ?? "") ?? .f5 }
    static func chunks(_ source: String) -> [String] {
        let text = spokenText(source)
        // Keep neural inference short so first audio starts sooner.
        var result: [String] = []
        var current = ""
        for word in text.split(whereSeparator: { $0.isWhitespace }) {
            if current.count + word.count > 120 && !current.isEmpty {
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

    static func language(_ text: String) -> String {
        let cyrillic = text.unicodeScalars.filter { (0x0400...0x052F).contains(Int($0.value)) }.count
        let latin = text.unicodeScalars.filter { (65...90).contains(Int($0.value)) || (97...122).contains(Int($0.value)) }.count
        return latin > cyrillic && latin >= 2 ? "en" : "ru"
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
        if language(text) == "ru" { text = text.replacingOccurrences(of: #"\bELIS\b"#, with: "Элис", options: [.regularExpression, .caseInsensitive]) }
        text = text.replacingOccurrences(of: #"\n+"#, with: ". ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
        let stripped = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return language(stripped) == "ru" ? RussianSpeech.normalize(stripped) : stripped
    }

    static func utterance(_ source: String) -> AVSpeechUtterance {
        let utterance = AVSpeechUtterance(string: spokenText(source))
        utterance.voice = language(source) == "en" ? (AVSpeechSynthesisVoice(language: "en-US")) : preferredRussianVoice()
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.93
        utterance.pitchMultiplier = 1.0
        utterance.volume = 1.0
        utterance.postUtteranceDelay = 0.07
        return utterance
    }
}
