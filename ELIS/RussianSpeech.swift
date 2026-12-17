import Foundation

enum RussianSpeech {
    enum Form: Equatable { case direct, genitive, dative, instrumental, prepositional }
    private static let small = ["ноль", "один", "два", "три", "четыре", "пять", "шесть", "семь", "восемь", "девять", "десять", "одиннадцать", "двенадцать", "тринадцать", "четырнадцать", "пятнадцать", "шестнадцать", "семнадцать", "восемнадцать", "девятнадцать"]
    private static let genSmall = ["нуля", "одного", "двух", "трёх", "четырёх", "пяти", "шести", "семи", "восьми", "девяти", "десяти", "одиннадцати", "двенадцати", "тринадцати", "четырнадцати", "пятнадцати", "шестнадцати", "семнадцати", "восемнадцати", "девятнадцати"]
    private static let datSmall = ["нулю", "одному", "двум", "трём", "четырём", "пяти", "шести", "семи", "восьми", "девяти", "десяти", "одиннадцати", "двенадцати", "тринадцати", "четырнадцати", "пятнадцати", "шестнадцати", "семнадцати", "восемнадцати", "девятнадцати"]
    private static let instSmall = ["нулём", "одним", "двумя", "тремя", "четырьмя", "пятью", "шестью", "семью", "восемью", "девятью", "десятью", "одиннадцатью", "двенадцатью", "тринадцатью", "четырнадцатью", "пятнадцатью", "шестнадцатью", "семнадцатью", "восемнадцатью", "девятнадцатью"]
    private static let tens = ["", "", "двадцать", "тридцать", "сорок", "пятьдесят", "шестьдесят", "семьдесят", "восемьдесят", "девяносто"]
    private static let genTens = ["", "", "двадцати", "тридцати", "сорока", "пятидесяти", "шестидесяти", "семидесяти", "восьмидесяти", "девяноста"]
    private static let instTens = ["", "", "двадцатью", "тридцатью", "сорока", "пятьюдесятью", "шестьюдесятью", "семьюдесятью", "восемьюдесятью", "девяноста"]
    private static let hundreds = ["", "сто", "двести", "триста", "четыреста", "пятьсот", "шестьсот", "семьсот", "восемьсот", "девятьсот"]
    private static let genHundreds = ["", "ста", "двухсот", "трёхсот", "четырёхсот", "пятисот", "шестисот", "семисот", "восьмисот", "девятисот"]
    private static let datHundreds = ["", "ста", "двумстам", "трёмстам", "четырёмстам", "пятистам", "шестистам", "семистам", "восьмистам", "девятистам"]
    private static let instHundreds = ["", "ста", "двумястами", "тремястами", "четырьмястами", "пятьюстами", "шестьюстами", "семьюстами", "восемьюстами", "девятьюстами"]
    private static let prepHundreds = ["", "ста", "двухстах", "трёхстах", "четырёхстах", "пятистах", "шестистах", "семистах", "восьмистах", "девятистах"]
    static func plural(_ n: Int) -> Int {
        let v = abs(n % 100)
        if (11...14).contains(v) { return 2 }
        switch v % 10 { case 1: return 0; case 2...4: return 1; default: return 2 }
    }
    private static func under1000(_ n: Int, female: Bool, form: Form) -> String {
        var words = [String]()
        let h: [String]
        switch form {
        case .direct: h = hundreds
        case .genitive: h = genHundreds
        case .dative: h = datHundreds
        case .instrumental: h = instHundreds
        case .prepositional: h = prepHundreds
        }
        if n / 100 > 0 { words.append(h[n / 100]) }
        var rest = n % 100
        if rest >= 20 {
            let t = form == .direct ? tens : (form == .instrumental ? instTens : genTens)
            words.append(t[rest / 10]); rest %= 10
        }
        if rest > 0 {
            var word: String
            switch form {
            case .direct: word = small[rest]; if female && rest == 1 { word = "одна" }; if female && rest == 2 { word = "две" }
            case .genitive: word = genSmall[rest]; if female && rest == 1 { word = "одной" }
            case .dative: word = datSmall[rest]; if female && rest == 1 { word = "одной" }
            case .instrumental: word = instSmall[rest]; if female && rest == 1 { word = "одной" }
            case .prepositional: word = genSmall[rest]; if rest == 1 { word = female ? "одной" : "одном" }; if rest == 2 { word = "двух" }
            }
            words.append(word)
        }
        return words.joined(separator: " ")
    }
    static func number(_ n: Int, female: Bool = false, form: Form = .direct) -> String {
        if n == 0 { switch form { case .direct: return "ноль"; case .genitive: return "нуля"; case .dative: return "нулю"; case .instrumental: return "нулём"; case .prepositional: return "нуле" } }
        if n < 0 { return n == Int.min ? digitSequence(String(n)) : "минус " + number(-n, female: female, form: form) }
        if n >= 1_000_000_000_000 { return digitSequence(String(n)) }
        let scales: [[String]] = [[], ["тысяча", "тысячи", "тысяч"], ["миллион", "миллиона", "миллионов"], ["миллиард", "миллиарда", "миллиардов"]]
        let gen = [[], ["тысячи", "тысяч"], ["миллиона", "миллионов"], ["миллиарда", "миллиардов"]]
        let dat = [[], ["тысяче","тысячам"], ["миллиону","миллионам"], ["миллиарду","миллиардам"]]
        let inst = [[], ["тысячей","тысячами"], ["миллионом","миллионами"], ["миллиардом","миллиардами"]]
        let prep = [[], ["тысяче","тысячах"], ["миллионе","миллионах"], ["миллиарде","миллиардах"]]
        var remaining = n
        var groups = [String]()
        var index = 0
        while remaining > 0 {
            let v = remaining % 1000
            if v > 0 {
                var chunk = under1000(v, female: index == 1 || (index == 0 && female), form: form)
                if index > 0 {
                    let i = plural(v)
                    let unit: String
                    switch form {
                    case .direct: unit = scales[index][i]
                    case .genitive: unit = gen[index][i == 0 ? 0 : 1]
                    case .dative: unit = dat[index][i == 0 ? 0 : 1]
                    case .instrumental: unit = inst[index][i == 0 ? 0 : 1]
                    case .prepositional: unit = prep[index][i == 0 ? 0 : 1]
                    }
                    chunk += " " + unit
                }
                groups.insert(chunk, at: 0)
            }
            remaining /= 1000; index += 1
        }
        return groups.joined(separator: " ")
    }
    static func quantity(_ n: Int, forms: [String], female: Bool = false) -> String {
        number(n, female: female) + " " + forms[plural(n)]
    }
    static func digitSequence(_ text: String) -> String {
        text.compactMap { c -> String? in
            if c == "+" { return "плюс" }
            if c == "-" && text.first == "-" { return "минус" }
            guard let n = c.wholeNumberValue, n < 10 else { return nil }
            return small[n]
        }.joined(separator: " ")
    }
    private static func form(_ prefix: String) -> Form {
        let words = prefix.lowercased().split(whereSeparator: { !$0.isLetter })
        guard let last = words.last else { return .direct }
        if ["от","до","около","более","менее","из","без","после","свыше","порядка","вместо","для"].contains(String(last)) { return .genitive }
        if ["к","по"].contains(String(last)) { return .dative }
        if ["между","над","перед"].contains(String(last)) { return .instrumental }
        if ["о","об","при"].contains(String(last)) { return .prepositional }
        return .direct
    }
    private static func replacing(_ text: String, _ pattern: String, _ handler: (NSTextCheckingResult, NSString) -> String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
        let original = text as NSString
        let result = NSMutableString(string: text)
        for match in re.matches(in: text, range: NSRange(location: 0, length: original.length)).reversed() {
            result.replaceCharacters(in: match.range, with: handler(match, original))
        }
        return result as String
    }
    private static func group(_ m: NSTextCheckingResult, _ s: NSString, _ i: Int) -> String {
        let r = m.range(at: i); return r.location == NSNotFound ? "" : s.substring(with: r)
    }
    private static let months = ["января","февраля","марта","апреля","мая","июня","июля","августа","сентября","октября","ноября","декабря"]
    private static let ord = ["", "первое", "второе", "третье", "четвёртое", "пятое", "шестое", "седьмое", "восьмое", "девятое", "десятое", "одиннадцатое", "двенадцатое", "тринадцатое", "четырнадцатое", "пятнадцатое", "шестнадцатое", "семнадцатое", "восемнадцатое", "девятнадцатое", "двадцатое"]
    private static func day(_ n: Int, genitive: Bool) -> String {
        let word: String
        if n <= 20 && n > 0 { word = ord[n] }
        else if n == 30 { word = "тридцатое" }
        else if n > 20 && n < 30 { word = "двадцать " + ord[n - 20] }
        else if n == 31 { word = "тридцать первое" } else { return number(n) }
        if !genitive { return word }
        if word.hasSuffix("тье") { return String(word.dropLast(2)) + "ьего" }
        return String(word.dropLast(2)) + "ого"
    }
    private static func year(_ n: Int) -> String {
        if n >= 2000 && n < 2100 {
            let tail = n - 2000
            if tail == 0 { return "двухтысячного года" }
            if tail <= 20 { return "две тысячи " + day(tail, genitive: true) + " года" }
            if tail % 10 == 0 {
                let t = ["тридцатого","сорокового","пятидесятого","шестидесятого","семидесятого","восьмидесятого","девяностого"]
                return "две тысячи " + (tail == 20 ? "двадцатого" : t[tail / 10 - 3]) + " года"
            }
            return "две тысячи " + tens[tail / 10] + " " + day(tail % 10, genitive: true) + " года"
        }
        return number(n, form: .genitive) + " года"
    }
    static func feminine(_ source: String) -> String {
        let verbs = ["понял":"поняла", "запомнил":"запомнила", "готов":"готова", "рад":"рада", "нашёл":"нашла", "нашел":"нашла", "сделал":"сделала", "узнал":"узнала", "проверил":"проверила", "услышал":"услышала", "посмотрел":"посмотрела", "подумал":"подумала", "решил":"решила", "смог":"смогла", "был":"была", "уверен":"уверена", "согласен":"согласна", "ответил":"ответила", "забыл":"забыла", "сказал":"сказала", "хотел":"хотела", "добавил":"добавила", "загрузил":"загрузила", "сохранил":"сохранила", "увидел":"увидела", "прочитал":"прочитала", "готовый":"готовая"]
        let alternatives = verbs.keys.sorted(by: { $0.count > $1.count }).joined(separator: "|")
        return replacing(source, #"(\bя\s+(?:(?:уже|не|только что|всё|все|сейчас|бы|тоже)\s+){0,3})("# + alternatives + #")\b"#) { m,s in
            group(m,s,1) + (verbs[group(m,s,2).lowercased()] ?? group(m,s,2))
        }.replacingOccurrences(of: #"(?i)^понял(?=[,.!]|$)"#, with: "Поняла", options: .regularExpression)
         .replacingOccurrences(of: #"(?i)^готов(?=[,.!]|$)"#, with: "Готова", options: .regularExpression)
    }
    static func normalize(_ input: String) -> String {
        var text = feminine(input)
        text = replacing(text, #"(?<!\d)([0-2]?\d):([0-5]\d)(?!\d)"#) { m,s in
            guard let h = Int(group(m,s,1)), let min = Int(group(m,s,2)), h < 24 else { return group(m,s,0) }
            return quantity(h, forms: ["час","часа","часов"]) + " " + quantity(min, forms: ["минута","минуты","минут"], female: true)
        }
        text = replacing(text, #"(?<!\d)(\d{1,2})[./](\d{1,2})[./](\d{4})(?!\d)"#) { m,s in
            guard let d = Int(group(m,s,1)), let mon = Int(group(m,s,2)), let y = Int(group(m,s,3)), (1...31).contains(d), (1...12).contains(mon) else { return group(m,s,0) }
            return day(d, genitive: form(s.substring(to: m.range.location)) != .direct) + " " + months[mon-1] + " " + year(y)
        }
        text = replacing(text, #"(?<!\d)(\d{1,2})\s+("# + months.joined(separator: "|") + #")\b"#) { m,s in
            let d = Int(group(m,s,1)) ?? 0
            guard (1...31).contains(d) else { return group(m,s,0) }
            return day(d, genitive: form(s.substring(to: m.range.location)) != .direct) + " " + group(m,s,2)
        }
        text = replacing(text, #"(?<!\d)(20\d\d)\s*(?:года|г\.)"#) { m,s in year(Int(group(m,s,1)) ?? 2000) }
        let units: [([String], [String], Bool)] = [
            (["процент","процента","процентов","%"], ["процент","процента","процентов"],false),
            (["градус","градуса","градусов","°C","°"],["градус","градуса","градусов"],false),
            (["рубль","рубля","рублей","₽","руб."],["рубль","рубля","рублей"],false),
            (["доллар","доллара","долларов","USD"],["доллар","доллара","долларов"],false),
            (["евро","€","EUR"],["евро","евро","евро"],false),
            (["километр","километра","километров","км"],["километр","километра","километров"],false),
            (["метр","метра","метров","м"],["метр","метра","метров"],false),
            (["килограмм","килограмма","килограммов","кг"],["килограмм","килограмма","килограммов"],false),
            (["грамм","грамма","граммов","г"],["грамм","грамма","граммов"],false),
            (["минута","минуты","минут","мин."],["минута","минуты","минут"],true),
            (["секунда","секунды","секунд","сек."],["секунда","секунды","секунд"],true),
            (["час","часа","часов"],["час","часа","часов"],false),
            (["день","дня","дней"],["день","дня","дней"],false),
            (["год","года","лет"],["год","года","лет"],false),
            (["неделя","недели","недель"],["неделя","недели","недель"],true),
            (["тысяча","тысячи","тысяч"],["тысяча","тысячи","тысяч"],true),
            (["миллион","миллиона","миллионов"],["миллион","миллиона","миллионов"],false),
            (["яблоко","яблока","яблок"],["яблоко","яблока","яблок"],false)
        ]
        for (aliases, forms, female) in units {
            let options = aliases.sorted(by: { $0.count > $1.count }).map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
            text = replacing(text, #"(?<![\d.,])([−-]?\d{1,12})\s*("# + options + #")(?![\p{L}\d])"#) { m,s in
                guard let n = Int(group(m,s,1).replacingOccurrences(of: "−", with: "-")) else { return group(m,s,0) }
                let f = form(s.substring(to: m.range.location))
                if f == .direct {
                    let prefix = forms[0] == "яблоко" && abs(n % 100) != 11 && abs(n % 10) == 1 ? number(n).replacingOccurrences(of: "один", with: "одно") : number(n, female: female)
                    return prefix + " " + forms[plural(n)]
                }
                // Genitive plural is correct for most oblique compound quantities (от пяти градусов).
                if f == .genitive { return number(n, female: female, form: f) + " " + (plural(n) == 0 ? forms[1] : forms[2]) }
                return group(m,s,0)
            }
        }
        text = replacing(text, #"(?<![\d\p{L}])([−-]?\d+)[,.](\d{1,3})(?![\d.,])"#) { m,s in
            guard let whole = Int(group(m,s,1).replacingOccurrences(of: "−", with: "-")), let fraction = Int(group(m,s,2)) else { return group(m,s,0) }
            let tail = group(m,s,2)
            let f = [["десятая","десятых"],["сотая","сотых"],["тысячная","тысячных"]][tail.count-1]
            return number(whole, female: true) + (plural(whole) == 0 ? " целая " : " целых ") + number(fraction, female: true) + " " + f[plural(fraction) == 0 ? 0 : 1]
        }
        text = replacing(text, #"(?<![\p{L}\d])([−-]?\d{1,18})(?![\p{L}\d])"#) { m,s in
            let raw = group(m,s,1).replacingOccurrences(of: "−", with: "-")
            guard let n = Int(raw) else { return digitSequence(raw) }
            if raw.count > 9 || (raw.hasPrefix("0") && raw.count > 1) { return digitSequence(raw) }
            return number(n, form: form(s.substring(to: m.range.location)))
        }
        return text
    }
}
