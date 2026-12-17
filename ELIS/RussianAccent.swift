import Foundation
import SQLite3

// Look up stress in a read-only on-device dictionary. The SQLite pages are loaded
// on demand, not kept as a multi-million-word Swift dictionary in memory.
final class RussianAccent: @unchecked Sendable {
    static let shared = RussianAccent()
    private var db: OpaquePointer?
    private var query: OpaquePointer?
    private let lock = NSLock()
    private static let vowels = Set("аеёиоуыэюя")
    private static let fallback: [String: String] = [
        "звонит":"звони́т","позвонит":"позвони́т","перезвонит":"перезвони́т",
        "звонят":"звоня́т","позвонишь":"позвони́шь","позвоню":"позвоню́",
        "поняла":"поняла́","приняла":"приняла́","начала":"начала́","нашла":"нашла́","смогла":"смогла́",
        "договор":"догово́р","договоры":"догово́ры","каталог":"катало́г","квартал":"кварта́л",
        "торты":"то́рты","тортов":"то́ртов","красивее":"краси́вее","жалюзи":"жалюзи́",
        "облегчит":"облегчи́т","включит":"включи́т","уточнит":"уточни́т","повторит":"повтори́т",
        "средства":"сре́дства","средствами":"сре́дствами","обеспечение":"обеспе́чение",
        "ещё":"ещё","еще":"ещё","идет":"идёт","пойдет":"пойдёт","ждет":"ждёт","найдет":"найдёт",
        "трёх":"трёх","четырёх":"четырёх","пятнадцать":"пятна́дцать","шестнадцать":"шестна́дцать",
        "семнадцать":"семна́дцать","восемнадцать":"восемна́дцать","девятнадцать":"девятна́дцать",
        "двадцать":"два́дцать","тридцать":"три́дцать","сорок":"со́рок","пятьдесят":"пятьдеся́т",
        "шестьдесят":"шестьдеся́т","семьдесят":"се́мьдесят","восемьдесят":"во́семьдесят",
        "девяносто":"девяно́сто","процент":"проце́нт","процентов":"проце́нтов",
        "градус":"гра́дус","градусов":"гра́дусов","рублей":"рубле́й","километров":"киломе́тров",
        "минут":"мину́т","погода":"пого́да","сегодня":"сего́дня"
    ]

    private func openIfNeeded() {
        guard db == nil, let path = Bundle.main.path(forResource: "RussianAccent", ofType: "sqlite") else { return }
        var handle: OpaquePointer?
        let code = path.withCString { sqlite3_open_v2($0, &handle, SQLITE_OPEN_READONLY, nil) }
        guard code == SQLITE_OK, let handle else { if let handle { sqlite3_close(handle) }; return }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT pronunciation FROM accent WHERE word = ?1", -1, &statement, nil) == SQLITE_OK else { sqlite3_close(handle); return }
        db = handle; query = statement
    }
    private func lookup(_ word: String) -> String? {
        if let result = Self.fallback[word] { return result }
        guard let query else { return nil }
        sqlite3_reset(query)
        sqlite3_clear_bindings(query)
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        _ = word.withCString { sqlite3_bind_text(query, 1, $0, -1, transient) }
        guard sqlite3_step(query) == SQLITE_ROW, let value = sqlite3_column_text(query, 0) else { return nil }
        return String(cString: value)
    }
    func apply(_ text: String) -> String {
        lock.lock(); defer { lock.unlock() }
        openIfNeeded()
        guard let regex = try? NSRegularExpression(pattern: #"[А-Яа-яЁё]+(?![\u0301\p{L}])"#) else { return text }
        let source = text as NSString
        let result = NSMutableString(string: text)
        for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
            let word = source.substring(with: match.range)
            let key = word.lowercased()
            guard key.filter({ Self.vowels.contains($0) }).count >= 2,
                  let marked = lookup(key), marked != key else { continue }
            let value = word == word.uppercased() ? marked.uppercased() :
                (word.first?.isUppercase == true ? marked.prefix(1).uppercased() + marked.dropFirst() : marked)
            result.replaceCharacters(in: match.range, with: value)
        }
        return result as String
    }
    deinit { if let query { sqlite3_finalize(query) }; if let db { sqlite3_close(db) } }
}
