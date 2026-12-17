import Foundation
import CoreLocation
import EventKit
import Contacts
import UIKit
import AVFoundation

@MainActor
final class LocationAccess: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var waiting: CheckedContinuation<CLLocation, Error>?
    private var timeout: Task<Void, Never>?
    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }
    var status: CLAuthorizationStatus { manager.authorizationStatus }
    func ask() { if status == .notDetermined { manager.requestWhenInUseAuthorization() } }
    // Wait for the user to finish the system prompt before showing another one.
    // Request authorization only, not a location fix.
    func requestAtLaunch() async {
        guard status == .notDetermined else { return }
        ask()
        // Some iOS configurations never update authorization status after a
        // request. Never wait indefinitely for that callback.
        for _ in 0..<60 {
            guard status == .notDetermined, !Task.isCancelled else { return }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }
    func current() async throws -> CLLocation {
        guard waiting == nil else { throw ELISFailure.message("Геопозиция уже определяется.") }
        guard status != .denied && status != .restricted else {
            throw ELISFailure.message("Разреши геопозицию Элис в настройках iPhone.")
        }
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                waiting = continuation
                if status == .notDetermined { ask() } else { manager.requestLocation() }
                timeout = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 20_000_000_000)
                    if !Task.isCancelled { self?.finish(.failure(ELISFailure.message("Геопозиция не определилась. Попробуй снова."))) }
                }
            }
        }, onCancel: { Task { @MainActor [weak self] in self?.finish(.failure(CancellationError())) } })
    }
    private func finish(_ result: Result<CLLocation, Error>) {
        timeout?.cancel(); timeout = nil
        let continuation = waiting; waiting = nil
        continuation?.resume(with: result)
    }
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor [weak self] in
            guard let self, self.waiting != nil else { return }
            switch self.status {
            case .authorizedAlways, .authorizedWhenInUse: self.manager.requestLocation()
            case .denied, .restricted: self.finish(.failure(ELISFailure.message("Доступ к геопозиции не разрешён.")))
            default: break
            }
        }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        Task { @MainActor [weak self] in self?.finish(.success(location)) }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor [weak self] in self?.finish(.failure(error)) }
    }
}

@MainActor
final class DeviceTools {
    let location = LocationAccess()
    private let events = EKEventStore()
    private let contacts = CNContactStore()

    private var microphoneRequest: Task<Bool, Never>?

    func authorizeMicrophone() async -> Bool {
        if AVAudioApplication.shared.recordPermission == .granted { return true }
        if AVAudioApplication.shared.recordPermission == .denied { return false }
        // Both the opening dialog and the activation button share one request.
        if microphoneRequest == nil {
            microphoneRequest = Task { @MainActor [weak self] in
                let result = await AVAudioApplication.requestRecordPermission()
                self?.microphoneRequest = nil
                return result
            }
        }
        // No suspended system callback can hold the voice UI forever.
        for _ in 0..<80 {
            guard !Task.isCancelled else { return false }
            let status = AVAudioApplication.shared.recordPermission
            if status == .granted { return true }
            if status == .denied { return false }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return AVAudioApplication.shared.recordPermission == .granted
    }

    private func ready(_ shouldContinue: @MainActor () -> Bool) async -> Bool {
        // Read live UIKit application state, not a stale SwiftUI scene value.
        for _ in 0..<40 {
            guard !Task.isCancelled, shouldContinue() else { return false }
            if UIApplication.shared.applicationState == .active { return true }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return false
    }

    private func boundedPermission(
        determined: @escaping @MainActor () -> Bool,
        request: @escaping @MainActor () async -> Void
    ) async {
        guard !determined() else { return }
        // Do not await a potentially never-resumed OS callback directly.
        let operation = Task { @MainActor in await request() }
        for _ in 0..<60 {
            if determined() || Task.isCancelled { operation.cancel(); return }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        operation.cancel()
    }

    func requestInitialPermissions(shouldContinue: @escaping @MainActor () -> Bool) async {
        guard await ready(shouldContinue) else { return }
        _ = await authorizeMicrophone()
        guard await ready(shouldContinue) else { return }
        if location.status == .notDetermined { await location.requestAtLaunch() }
        guard await ready(shouldContinue) else { return }
        await boundedPermission(
            determined: { EKEventStore.authorizationStatus(for: .event) != .notDetermined },
            request: { [weak self] in _ = await self?.authorizeCalendar() })
        guard await ready(shouldContinue) else { return }
        await boundedPermission(
            determined: { EKEventStore.authorizationStatus(for: .reminder) != .notDetermined },
            request: { [weak self] in _ = await self?.authorizeReminders() })
        guard await ready(shouldContinue) else { return }
        await boundedPermission(
            determined: { CNContactStore.authorizationStatus(for: .contacts) != .notDetermined },
            request: { [weak self] in _ = await self?.authorizeContacts() })
        guard await ready(shouldContinue) else { return }
        await AlarmService.shared.requestAtLaunch()
    }

    func authorizeCalendar() async -> Bool { (try? await events.requestFullAccessToEvents()) == true }
    func authorizeReminders() async -> Bool { (try? await events.requestFullAccessToReminders()) == true }
    func authorizeContacts() async -> Bool { (try? await contacts.requestAccess(for: .contacts)) == true }

    static func clean(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "ё", with: "е")
            .replacingOccurrences(of: #"[^а-яa-z0-9\s]"#, with: " ", options: .regularExpression)
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private func clock(_ date: Date, dateStyle: DateFormatter.Style = .none, timeStyle: DateFormatter.Style = .short) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "ru_RU")
        f.dateStyle = dateStyle; f.timeStyle = timeStyle
        return f.string(from: date)
    }
    private func city(_ location: CLLocation) async -> String {
        let mark = try? await CLGeocoder().reverseGeocodeLocation(location).first
        return mark?.locality ?? mark?.administrativeArea ?? "текущем районе"
    }

    private struct WeatherEnvelope: Decodable {
        struct Current: Decodable {
            let temperature_2m: Double
            let apparent_temperature: Double
            let weather_code: Int
            let wind_speed_10m: Double
        }
        struct Daily: Decodable {
            let temperature_2m_max: [Double]
            let temperature_2m_min: [Double]
            let weather_code: [Int]
        }
        let current: Current?
        let daily: Daily?
    }
    private struct SearchEnvelope: Decodable {
        struct Place: Decodable { let name: String; let latitude: Double; let longitude: Double; let country: String? }
        let results: [Place]?
    }
    private func requestJSON<T: Decodable>(_ type: T.Type, host: String, path: String, query: [URLQueryItem]) async throws -> T {
        var url = URLComponents(); url.scheme = "https"; url.host = host; url.path = path; url.queryItems = query
        guard let full = url.url else { throw ELISFailure.message("Не удалось сформировать запрос.") }
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: full, timeoutInterval: 12))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ELISFailure.message("Сервис временно недоступен.") }
        return try JSONDecoder().decode(type, from: data)
    }
    private func condition(_ code: Int) -> String {
        switch code {
        case 0: return "ясно"
        case 1...2: return "переменная облачность"
        case 3: return "пасмурно"
        case 45, 48: return "туман"
        case 51...57: return "морось"
        case 61...67, 80...82: return "дождь"
        case 71...77, 85...86: return "снег"
        case 95...99: return "гроза"
        default: return "условия не уточнены"
        }
    }
    private func temperature(_ value: Double) -> String { RussianSpeech.quantity(Int(value.rounded()), forms: ["градус", "градуса", "градусов"]) }
    private struct WeatherTarget {
        let latitude: Double
        let longitude: Double
        let place: String
        let time: Date
    }
    private var previousWeather: WeatherTarget?
    private var previousWeatherDate: Date?
    private func weather(_ text: String, followup: Bool = false) async throws -> String {
        var latitude: Double
        var longitude: Double
        let place: String
        // Explicit city requests never read location. Only local weather uses permission.
        let cityWords = text.contains(" в ") ? text.components(separatedBy: " в ") : text.components(separatedBy: " in ")
        if followup, let target = previousWeather, Date().timeIntervalSince(target.time) < 600 {
            latitude = target.latitude; longitude = target.longitude; place = target.place
        } else if cityWords.count > 1 && !["моем городе", "нашем городе", "городе", "моем районе", "нашем районе", "этот момент", "данный момент"].contains(cityWords.last ?? "") {
            let suffix = cityWords.last ?? ""
            let rawName = suffix.replacingOccurrences(of: #"\b(сегодня|завтра|послезавтра|сейчас|на улице|вечером|утром|днем)\b"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            let aliases = ["москве":"Москва","петербурге":"Санкт-Петербург","санкт петербурге":"Санкт-Петербург","кирове":"Киров","риге":"Рига","алании":"Аланья","аланье":"Аланья","анталии":"Анталья","лондоне":"Лондон","париже":"Париж","берлине":"Берлин","нью йорке":"Нью-Йорк"]
            let name = aliases[rawName] ?? rawName
            guard !name.isEmpty else { return "Назови город или спроси погоду здесь." }
            let found = try await requestJSON(SearchEnvelope.self, host: "geocoding-api.open-meteo.com", path: "/v1/search", query: [.init(name: "name", value: name), .init(name: "count", value: "1"), .init(name: "language", value: "ru")])
            if let hit = found.results?.first {
                latitude = hit.latitude; longitude = hit.longitude; place = hit.name
            } else if let mark = try? await CLGeocoder().geocodeAddressString(name).first, let fix = mark.location {
                latitude = fix.coordinate.latitude; longitude = fix.coordinate.longitude; place = mark.locality ?? name
            } else { return "Не нашла город. Назови его в именительном падеже." }
        } else {
            let fix = try await location.current()
            try Task.checkCancellation()
            latitude = fix.coordinate.latitude; longitude = fix.coordinate.longitude
            place = await city(fix)
        }
        // Weather is a network feature. Use roughly one-kilometre location, not the exact address.
        latitude = (latitude * 100).rounded() / 100
        longitude = (longitude * 100).rounded() / 100
        let response = try await requestJSON(WeatherEnvelope.self, host: "api.open-meteo.com", path: "/v1/forecast", query: [
            .init(name: "latitude", value: String(latitude)), .init(name: "longitude", value: String(longitude)),
            .init(name: "current", value: "temperature_2m,apparent_temperature,weather_code,wind_speed_10m"),
            .init(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min"),
            .init(name: "timezone", value: "auto"), .init(name: "forecast_days", value: "3")
        ])
        previousWeather = WeatherTarget(latitude: latitude, longitude: longitude, place: place, time: Date())
        previousWeatherDate = Date()
        let futureDay = text.contains("послезавтра") ? 2 : ((text.contains("завтра") || text.contains("tomorrow")) ? 1 : 0)
        if futureDay > 0, let daily = response.daily, daily.weather_code.count > futureDay,
           daily.temperature_2m_min.count > futureDay, daily.temperature_2m_max.count > futureDay {
            let day = futureDay == 1 ? "завтра" : "послезавтра"
            return "Прогноз на \(day), \(place): \(condition(daily.weather_code[futureDay])), от \(RussianSpeech.number(Int(daily.temperature_2m_min[futureDay].rounded()), form: .genitive)) до \(RussianSpeech.number(Int(daily.temperature_2m_max[futureDay].rounded()), form: .genitive)) градусов."
        }
        guard let current = response.current else { throw ELISFailure.message("Не получила текущую погоду.") }
        if CommandRouting.wantsTemperature(text) {
            if text.contains("ощущается") || text.contains("feels like") { return "Ощущается как \(temperature(current.apparent_temperature))." }
            return "Сейчас на улице \(temperature(current.temperature_2m))."
        }
        return "\(place). Сейчас \(condition(current.weather_code)), \(temperature(current.temperature_2m)), ощущается как \(temperature(current.apparent_temperature)), ветер \(RussianSpeech.quantity(Int(current.wind_speed_10m.rounded()), forms: ["километр", "километра", "километров"])) в час."
    }

    private func agenda(_ text: String) async throws -> String {
        guard await authorizeCalendar() else { return "Нет доступа к календарю. Разреши его в настройках." }
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let start = text.contains("завтра") ? (cal.date(byAdding: .day, value: 1, to: today) ?? today) : today
        let end = cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
        let list = events.events(matching: events.predicateForEvents(withStart: start, end: end, calendars: nil))
            .sorted { $0.startDate < $1.startDate }.prefix(8)
        return list.isEmpty ? "На этот день в календаре ничего нет." : list.map {
            ($0.isAllDay ? "Весь день" : clock($0.startDate)) + ": " + ($0.title ?? "Событие")
        }.joined(separator: ". ")
    }
    private func reminders() async throws -> String {
        guard await authorizeReminders() else { return "Нет доступа к напоминаниям. Разреши его в настройках." }
        let predicate = events.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        let list: [EKReminder] = await withCheckedContinuation { c in
            events.fetchReminders(matching: predicate) { c.resume(returning: $0 ?? []) }
        }
        return list.isEmpty ? "Незавершённых напоминаний нет." : list.prefix(8).map { $0.title ?? "Напоминание" }.joined(separator: ". ")
    }
    private func contact(_ text: String) async throws -> String {
        let prefixes = ["найди контакт ", "контакт ", "номер телефона ", "номер контакта ", "номер "]
        guard let prefix = prefixes.first(where: { text.hasPrefix($0) }) else { return "Назови имя: например, найди контакт Анна." }
        let name = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return "Назови имя контакта." }
        guard await authorizeContacts() else { return "Нет доступа к контактам. Разреши его в настройках." }
        let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactPhoneNumbersKey] as [CNKeyDescriptor]
        let list = try contacts.unifiedContacts(matching: CNContact.predicateForContacts(matchingName: name), keysToFetch: keys)
        guard !list.isEmpty else { return "Не нашла такой контакт." }
        if list.count > 1 { return "Нашла несколько контактов: " + list.prefix(5).map { $0.givenName + " " + $0.familyName }.joined(separator: ", ") + ". Уточни имя и фамилию." }
        let person = list[0]
        guard let phone = person.phoneNumbers.first else { return "У этого контакта нет номера." }
        return person.givenName + " " + person.familyName + ". Номер: " + RussianSpeech.digitSequence(phone.value.stringValue)
    }

    // Only explicit commands read personal data; the model cannot invoke arbitrary iOS APIs.
    // These results are returned directly, never appended to AI conversation history.
    private(set) var lastRoute = "none"
    func handle(_ input: String) async -> String? {
        let text = CommandRouting.withoutName(input)
        lastRoute = "none"
        do {
            if let alarm = AlarmCommand.parse(input) {
                lastRoute = "alarm"
                previousWeatherDate = nil
                return await AlarmService.shared.handle(alarm, input: input)
            }
            let recentWeather = previousWeatherDate.map { Date().timeIntervalSince($0) < 180 } ?? false
            let followup = recentWeather && !text.contains(" в ") && (text.hasPrefix("а ") || !CommandRouting.isWeather(text)) && CommandRouting.isWeather(text, followup: true)
            if CommandRouting.isWeather(text, followup: recentWeather) {
                lastRoute = "weather"
                return try await weather(text, followup: followup)
            }
            previousWeatherDate = nil
            if ["где я", "где я нахожусь", "мое местоположение", "моя геопозиция", "в каком я городе"].contains(text) {
                lastRoute = "location"
                let fix = try await location.current()
                return "Ты находишься в районе: " + (await city(fix)) + "."
            }
            if text.contains("который час") || text.contains("сколько времени") || text == "время" { lastRoute = "clock"; return "Сейчас " + clock(Date()) + "." }
            if text.contains("какое сегодня число") || text.contains("какая сегодня дата") || text.contains("какой сегодня день") || text == "дата" { lastRoute = "date"; return "Сегодня " + clock(Date(), dateStyle: .full, timeStyle: .none) + "." }
            if text.contains("заряд") || text.contains("батаре") {
                lastRoute = "battery"
                UIDevice.current.isBatteryMonitoringEnabled = true
                let value = UIDevice.current.batteryLevel
                return value < 0 ? "Не удалось определить заряд." : "Заряд айфона: \(RussianSpeech.quantity(Int((value * 100).rounded()), forms: ["процент", "процента", "процентов"]))."
            }
            if text.contains("календар") || text.contains("мои встречи") || text.contains("мое расписание") || text.contains("что у меня сегодня") { lastRoute = "calendar"; return try await agenda(text) }
            if text.contains("мои напоминания") || text.contains("список напоминаний") || text == "напоминания" { lastRoute = "reminders"; return try await reminders() }
            if text.hasPrefix("добавь напоминание ") {
                lastRoute = "reminders"
                let title = String(text.dropFirst("добавь напоминание ".count))
                guard !title.isEmpty else { return "Уточни текст напоминания." }
                guard await authorizeReminders(), let cal = events.defaultCalendarForNewReminders() else { return "Нет доступного списка напоминаний." }
                try Task.checkCancellation()
                let reminder = EKReminder(eventStore: events); reminder.title = title; reminder.calendar = cal
                try events.save(reminder, commit: true)
                return "Добавила напоминание без даты: " + title + "."
            }
            if text.hasPrefix("найди контакт") || text.hasPrefix("контакт ") || text.hasPrefix("номер телефона") || text.hasPrefix("номер контакта") { lastRoute = "contacts"; return try await contact(text) }
            for (prefix, host, path, key) in [("найди в интернете ", "www.google.com", "/search", "q"), ("поищи в интернете ", "www.google.com", "/search", "q"), ("найди на карте ", "maps.apple.com", "/", "q")] {
                if text.hasPrefix(prefix) {
                    lastRoute = "search"
                    var url = URLComponents(); url.scheme = "https"; url.host = host; url.path = path
                    url.queryItems = [.init(name: key, value: String(text.dropFirst(prefix.count)))]
                    if let full = url.url { try Task.checkCancellation(); await UIApplication.shared.open(full) }
                    return "Открыла поиск."
                }
            }
            return nil
        } catch { return "Не удалось выполнить запрос. " + error.localizedDescription }
    }
}
