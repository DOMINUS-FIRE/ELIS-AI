import Foundation

// Deterministic routing for common spoken paraphrases and relative follow-ups.
enum CommandRouting {
    static func clean(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "ё", with: "е")
            .replacingOccurrences(of: #"[^а-яa-z0-9\s]"#, with: " ", options: .regularExpression)
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
    static func withoutName(_ s: String) -> String {
        var t = clean(s)
        for prefix in ["элис ", "елис ", "алис ", "elis ", "alice "] where t.hasPrefix(prefix) {
            t = String(t.dropFirst(prefix.count)); break
        }
        for suffix in [" элис", " елис", " elis", " alice"] where t.hasSuffix(suffix) {
            t = String(t.dropLast(suffix.count)); break
        }
        return t
    }
    static func isWeather(_ s: String, followup: Bool = false) -> Bool {
        let t = withoutName(s)
        let exclusions = ["угол", "треугольник", "геометр", "круг", "духовк", "кип", "замерзает вода", "температура тела", "процессор", "в морозилке", "temperature of water", "degrees in a circle", "oven temperature"]
        if exclusions.contains(where: t.contains) { return false }
        let direct = ["погод", "температур", "сколько градус", "скольк градусов", "градусов сейчас", "градусов на улице", "градусов сегодня", "на улице градусов", "сколько тепла", "сколько холода", "холодно ли", "тепло ли", "что на улице", "прогноз", "будет дожд", "будет снег", "идет дожд", "будет ли дожд", "будет ли снег", "weather", "temperature", "how many degrees", "how hot", "how cold", "will it rain", "forecast"]
        if direct.contains(where: t.contains) { return true }
        return followup && ["а завтра", "а сегодня", "а сейчас", "а послезавтра", "а вечером", "а утром", "а ночью", "а ветер", "а осадки", "а как ощущается", "как ощущается", "а сколько градусов", "что завтра", "and tomorrow", "and today", "feels like", "what about tomorrow"].contains(t)
    }
    static func wantsTemperature(_ s: String) -> Bool {
        let t = clean(s)
        return ["градус", "температур", "how hot", "how cold", "temperature", "degrees", "ощущается", "feels like"].contains(where: t.contains)
    }
    static func isAlarm(_ s: String) -> Bool {
        let t = withoutName(s)
        let noun = ["будильник", "таймер", "alarm", "timer"].contains(where: t.contains)
        let wake = ["разбуди меня", "разбуди", "wake me", "зазвони через", "позвони через"].contains(where: t.contains)
        return noun || wake
    }
}

enum AlarmCommand: Equatable {
    case schedule(seconds: TimeInterval, timer: Bool)
    case clock(hour: Int, minute: Int, tomorrow: Bool, today: Bool)
    case list, cancel, clarify

    private static let numberWords: [String: Int] = [
        "ноль":0,"один":1,"одна":1,"одну":1,"одной":1,"одного":1,"два":2,"две":2,"двух":2,"три":3,"трех":3,"четыре":4,"четырех":4,"пять":5,"пяти":5,"шесть":6,"шести":6,"семь":7,"семи":7,"восемь":8,"восьми":8,"девять":9,"девяти":9,"десять":10,"десяти":10,"одиннадцать":11,"двенадцать":12,"тринадцать":13,"четырнадцать":14,"пятнадцать":15,"шестнадцать":16,"семнадцать":17,"восемнадцать":18,"девятнадцать":19,"двадцать":20,"тридцать":30,"сорок":40,"пятьдесят":50,"шестьдесят":60,"семьдесят":70,"восемьдесят":80,"девяносто":90,"сто":100,"двести":200,
        "zero":0,"one":1,"two":2,"three":3,"four":4,"five":5,"six":6,"seven":7,"eight":8,"nine":9,"ten":10,"eleven":11,"twelve":12,"thirteen":13,"fourteen":14,"fifteen":15,"sixteen":16,"seventeen":17,"eighteen":18,"nineteen":19,"twenty":20,"thirty":30,"forty":40,"fifty":50,"sixty":60
    ]
    private static func value(_ words: ArraySlice<String>) -> Int? {
        guard !words.isEmpty else { return nil }
        var result = 0
        for w in words {
            guard let value = Int(w) ?? numberWords[w], value >= 0, value <= 86_400 else { return nil }
            result += value
        }
        return result
    }
    private static func capture(_ pattern: String, _ text: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<m.numberOfRanges).map { i in Range(m.range(at: i), in: text).map { String(text[$0]) } ?? "" }
    }
    static func parse(_ raw: String) -> AlarmCommand? {
        guard CommandRouting.isAlarm(raw) else { return nil }
        let text = CommandRouting.withoutName(raw)
        if ["отмен", "удали", "выключи", "сбрось", "останови таймер", "cancel", "delete", "stop timer"].contains(where: text.contains) { return .cancel }
        if ["какие", "сколько", "покажи", "проверь", "когда", "есть ли", "список", "list", "show", "how much", "how long"].contains(where: text.contains) { return .list }
        // Never set an alarm for a general question ("что такое будильник").
        let explicit = ["постав", "установ", "заведи", "создай", "будильник на", "таймер на", "будильник через", "таймер через", "разбуди", "зазвони", "позвони через", "set ", "start ", "wake me", "alarm at", "timer for", "timer in"]
        guard explicit.contains(where: text.contains) else { return nil }
        let timer = text.contains("таймер") || text.contains("timer")
        let relative = (text.contains("минут") && text.contains(" на ") && !text.contains("часов") && !text.contains(" утра") && !text.contains(" вечера")) || text.contains("секунд") || timer || text.contains("через") || text.contains(" in ") || text.contains(" for ")
        if relative {
            if text.contains("полчаса") || text.contains("half an hour") { return .schedule(seconds: 1800, timer: timer) }
            if text.contains("полторы минуты") || text.contains("полтора минут") { return .schedule(seconds: 90, timer: timer) }
            let tokens = text.split(separator: " ").map(String.init)
            var seconds = 0
            var start: Int? = nil
            for i in tokens.indices {
                let w = tokens[i]
                if Int(w) != nil || numberWords[w] != nil {
                    if start == nil { start = i }
                    continue
                }
                let unit: Int?
                if w.hasPrefix("секунд") || w.hasPrefix("second") || w == "сек" { unit = 1 }
                else if w.hasPrefix("минут") || w.hasPrefix("minute") || w == "мин" { unit = 60 }
                else if w.hasPrefix("час") || w.hasPrefix("hour") { unit = 3600 }
                else if ["день","дня","дней","day","days"].contains(w) { unit = 86400 }
                else { unit = nil }
                if let unit {
                    if let begin = start, let v = value(tokens[begin..<i]) { seconds += v * unit }
                    else if ["час","минута","минуту","секунда","секунду","день"].contains(w) { seconds += unit }
                }
                start = nil
            }
            if seconds > 0 && seconds <= 7 * 86400 { return .schedule(seconds: TimeInterval(seconds), timer: timer) }
            return .clarify
        }
        // Keep punctuation for HH:MM; cleaned tokens are used for spoken hours.
        if let m = capture(#"(?<!\d)([01]?\d|2[0-3])\s*[:.]\s*([0-5]\d)(?!\d)"#, raw),
           let h = Int(m[0]), let minute = Int(m[1]) {
            return .clock(hour: h, minute: minute, tomorrow: text.contains("завтра") || text.contains("tomorrow"), today: text.contains("сегодня") || text.contains("today"))
        }
        let tokens = text.split(separator: " ").map(String.init)
        let anchor = tokens.lastIndex(where: { ["в","на","at"].contains($0) })
        let rest = anchor.map { Array(tokens.dropFirst($0 + 1)) } ?? []
        let nums = Array(rest.prefix(while: { Int($0) != nil || numberWords[$0] != nil }))
        var hour: Int? = nil; var minute = 0
        if let first = nums.first, let h = Int(first), nums.count == 2, let m = Int(nums[1]), m < 60 { hour = h; minute = m }
        else if !nums.isEmpty {
            // "семь тридцать" / "двадцать один тридцать".
            for split in stride(from: min(nums.count, 3), through: 1, by: -1) {
                guard let h = value(nums.prefix(split)), h < 24 else { continue }
                if split == nums.count { hour = h; break }
                if let m = value(nums.dropFirst(split)), m < 60 { hour = h; minute = m; break }
            }
        }
        guard var h = hour, h >= 0, h < 24 else { return .clarify }
        if (text.contains("вечера") || text.contains("вечером") || text.contains(" pm")) && h < 12 { h += 12 }
        if (text.contains("утра") || text.contains(" am")) && h == 12 { h = 0 }
        return .clock(hour: h, minute: minute, tomorrow: text.contains("завтра") || text.contains("tomorrow"), today: text.contains("сегодня") || text.contains("today"))
    }

    func date(now: Date = Date(), calendar: Calendar = .current) -> Date? {
        switch self {
        case .schedule(let seconds, _): return now.addingTimeInterval(seconds)
        case .clock(let hour, let minute, let tomorrow, let today):
            let start = calendar.startOfDay(for: now)
            let base = tomorrow ? calendar.date(byAdding: .day, value: 1, to: start) ?? start : start
            guard var candidate = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: base) else { return nil }
            if candidate <= now {
                if today { return nil }
                guard let next = calendar.date(byAdding: .day, value: 1, to: candidate) else { return nil }
                candidate = next
            }
            return candidate
        default: return nil
        }
    }
    var isTimer: Bool {
        if case .schedule(_, let timer) = self { return timer }
        return false
    }
}
