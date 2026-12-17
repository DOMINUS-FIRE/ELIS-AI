import Foundation

struct PersonalMemory: Codable {
    static let storageKey = "elis.personal.memory.v1"
    var name: String?
    var address: String?
    var facts: [String: String] = [:]
    var preferences: [String: String] = [:]
    var notes: [String] = []

    static func load() -> Self {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let result = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return result
    }
    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.storageKey) }
    }
    private static func capture(_ pattern: String, _ text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(m.range(at: 1), in: text) else { return nil }
        let value = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return value.isEmpty ? nil : String(value.prefix(200))
    }
    private static func safe(_ value: String) -> Bool {
        let s = value.lowercased()
        return !["пароль", "пин-код", "pin-код", "код из смс", "код подтверждения", "номер карты", "cvv", "password", "passcode", "security code"].contains(where: s.contains)
    }
    private static func title(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }
    // Only user statements are saved; model-generated guesses and tool results never enter the profile.
    @discardableResult
    mutating func learn(_ input: String) -> Bool {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased().replacingOccurrences(of: "ё", with: "е")
        guard !text.isEmpty, Self.safe(text), !text.contains("?"),
              !["как меня зовут", "помнишь", "забудь", "что ты знаешь", "что ты помнишь"].contains(where: lower.contains) else { return false }
        let old = description
        if let value = Self.capture(#"(?:^|[,.!;]\s*|(?:элис|alice)[, ]+)(?:меня зовут|мо[её] имя|мо[её] настоящее имя|my name is)\s+([\p{L}][\p{L}\- ]{0,55}?)(?=\s+и\s+|[,.!;?]|$)"#, text) {
            name = Self.title(value)
        }
        if let value = Self.capture(#"(?:^|[,.!;]\s*|(?:элис|alice)[, ]+)(?:называй меня|зови меня|обращайся ко мне(?: как)?|call me)\s+([^,.!?;]{1,65})"#, text) {
            address = Self.title(value)
        }
        let info: [(String, String)] = [
            ("Город", #"(?:^|[,.!;]\s*)(?:я живу в|я из|мой город|i live in|i am from)\s+([^,.!?;]+)"#),
            ("Возраст", #"(?:^|[,.!;]\s*)(?:мне|i am)\s+([\p{L}\d ]+(?:лет|год(?:а)?|years old))(?=[,.!?;]|$)"#),
            ("Работа", #"(?:^|[,.!;]\s*)(?:я работаю|моя работа|i work)\s+([^,.!?;]+)"#),
            ("Учёба", #"(?:^|[,.!;]\s*)(?:я учусь|i study)\s+([^,.!?;]+)"#),
            ("День рождения", #"(?:^|[,.!;]\s*)(?:мой день рождения|my birthday is)\s+([^,.!?;]+)"#),
            ("Интересы", #"(?:^|[,.!;]\s*)(?:я увлекаюсь|мо[её] хобби|my hobby is)\s+([^,.!?;]+)"#)
        ]
        for (key, pattern) in info {
            if let value = Self.capture(pattern, text) { facts[key] = value }
        }
        if let value = Self.capture(#"(?:^|[,.!;]\s*|(?:элис|alice)[, ]+)(?:мне нравится|я люблю|я предпочитаю|i like|i prefer)\s+([^,.!?;]+)"#, text) {
            append("Предпочтение: " + value)
        }
        let instructions: [(String, String)] = [
            ("Обращение", #"(?:^|[,.!;]\s*|(?:элис|alice)[, ]+)((?:обращайся (?:ко мне )?на [^,.!?;]+|говори со мной на [^,.!?;]+|не называй меня [^,.!?;]+))"#),
            ("Стиль", #"(?:^|[,.!;]\s*|(?:элис|alice)[, ]+)((?:отвечай|говори|общайся со мной|будь|веди себя|не отвечай|не говори|always answer|speak to me|be more)\s+[^,.!?;]+)"#),
            ("Инструкция", #"(?:^|[,.!;]\s*|(?:элис|alice)[, ]+)((?:всегда|впредь|отныне|с этого момента|теперь всегда|никогда|не забывай)\s+[^,.!?;]+)"#)
        ]
        for (key, pattern) in instructions {
            if let value = Self.capture(pattern, text), !["погода", "сколько", "включи", "сейчас", "завтра"].contains(where: value.lowercased().contains) {
                preferences[key] = value
            }
        }
        if let value = Self.capture(#"(?:^|[,.!;]\s*|(?:элис|alice)[, ]+)(?:запомни(?:,? что)?|remember(?: that)?)\s+(.+)"#, text) {
            append(value)
        }
        if description != old { save(); return true }
        return false
    }
    private mutating func append(_ value: String) {
        guard Self.safe(value), !notes.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) else { return }
        notes.append(value)
        notes = Array(notes.suffix(16))
    }
    var description: String {
        var lines: [String] = []
        if let name { lines.append("Имя: " + name) }
        if let address { lines.append("Как обращаться: " + address) }
        lines += facts.sorted(by: { $0.key < $1.key }).map { $0.key + ": " + $0.value }
        lines += preferences.sorted(by: { $0.key < $1.key }).map { $0.key + ": " + $0.value }
        lines += notes
        return lines.joined(separator: "\n")
    }
    var prompt: String {
        // Keep persistent context bounded. Name and preferred address come first.
        String(description.prefix(1400))
    }
    mutating func clear() { self = Self(); save() }
}
