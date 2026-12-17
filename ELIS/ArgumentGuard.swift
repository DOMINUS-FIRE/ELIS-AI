import Foundation

// Only validates numbers and place parameters after Qwen has already chosen a tool.
enum ArgumentGuard {
    static func explicitDuration(_ text: String) -> Int? {
        let s = text.lowercased()
        let pattern = #"(?<!\d)(\d{1,5})\s*(секунд[а-я]*|сек\b|минут[а-я]*|мин\b|час[а-я]*|seconds?\b|minutes?\b|hours?\b)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        var total = 0, count = 0
        for match in regex.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let nr = Range(match.range(at: 1), in: s), let ur = Range(match.range(at: 2), in: s), let n = Int(s[nr]) else { continue }
            let unit = s[ur]
            total += n * (unit.hasPrefix("час") || unit.hasPrefix("hour") ? 3600 : unit.hasPrefix("мин") || unit.hasPrefix("minute") ? 60 : 1)
            count += 1
        }
        return count > 0 && (1...604800).contains(total) ? total : nil
    }
    static func namedPlaceMentioned(_ name: String, in utterance: String) -> Bool {
        let cleaned = utterance.lowercased().replacingOccurrences(of: "ё", with: "е")
        let tokens = name.lowercased().replacingOccurrences(of: "ё", with: "е").split(whereSeparator: { !$0.isLetter })
        guard !tokens.isEmpty else { return false }
        return tokens.allSatisfy { token in
            let prefix = token.count <= 4 ? String(token) : String(token.prefix(max(4, token.count - 2)))
            return cleaned.contains(prefix)
        }
    }
}
