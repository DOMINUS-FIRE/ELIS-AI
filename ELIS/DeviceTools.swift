import Foundation
import CoreLocation
import EventKit
import Contacts
import UIKit
import AVFoundation
import MapKit
import Photos
import CoreMotion
import CoreBluetooth
import MediaPlayer
import Speech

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
    func current(precise: Bool = false) async throws -> CLLocation {
        manager.desiredAccuracy = precise ? kCLLocationAccuracyBest : kCLLocationAccuracyKilometer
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
    let extended = ExtendedDeviceTools()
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
        await requestExtendedPermissions(shouldContinue: shouldContinue)
    }
    func requestExtendedPermissions(shouldContinue: @escaping @MainActor () -> Bool) async {
        guard await ready(shouldContinue) else { return }
        await boundedPermission(determined: { AVCaptureDevice.authorizationStatus(for: .video) != .notDetermined }, request: { _ = await self.extended.authorizeCamera() })
        guard await ready(shouldContinue) else { return }
        await boundedPermission(determined: { PHPhotoLibrary.authorizationStatus(for: .readWrite) != .notDetermined }, request: { _ = await self.extended.authorizePhotos() })
        guard await ready(shouldContinue) else { return }
        await boundedPermission(determined: { CMPedometer.authorizationStatus() != .notDetermined || !CMPedometer.isStepCountingAvailable() }, request: { _ = await self.extended.authorizeMotion() })
        guard await ready(shouldContinue) else { return }
        await boundedPermission(determined: { MPMediaLibrary.authorizationStatus() != .notDetermined }, request: { _ = await self.extended.authorizeMusic() })
        guard await ready(shouldContinue) else { return }
        await boundedPermission(determined: { SFSpeechRecognizer.authorizationStatus() != .notDetermined }, request: { _ = await self.extended.authorizeSpeech() })
        guard await ready(shouldContinue) else { return }
        await boundedPermission(determined: { CBManager.authorization != .notDetermined }, request: { _ = await self.extended.authorizeBluetooth() })
        guard await ready(shouldContinue) else { return }
        if !UserDefaults.standard.bool(forKey: "elis.localnetwork.requested") {
            _ = await extended.localDevices()
            UserDefaults.standard.set(true, forKey: "elis.localnetwork.requested")
        }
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
            let precipitation: Double?
        }
        struct Daily: Decodable {
            let temperature_2m_max: [Double]
            let temperature_2m_min: [Double]
            let weather_code: [Int]
            let time: [String]?
            let precipitation_probability_max: [Double?]?
            let wind_speed_10m_max: [Double?]?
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
        var request = URLRequest(url: full, timeoutInterval: 12)
        request.setValue("ELISMobile/0.1.8 (local iOS assistant)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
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
    private func weather(city requested: String, day: Int) async throws -> String {
        var latitude: Double
        var longitude: Double
        let place: String
        let name = requested.trimmingCharacters(in: .whitespacesAndNewlines)
        if name == "@previous" {
            guard let target = previousWeather else { return "Предыдущий город не определён. Уточни город." }
            latitude = target.latitude; longitude = target.longitude; place = target.place
        } else if !name.isEmpty {
            let found = try await requestJSON(SearchEnvelope.self, host: "geocoding-api.open-meteo.com", path: "/v1/search", query: [.init(name: "name", value: name), .init(name: "count", value: "1"), .init(name: "language", value: "ru")])
            if let hit = found.results?.first {
                latitude = hit.latitude; longitude = hit.longitude; place = hit.name
            } else if let mark = try? await CLGeocoder().geocodeAddressString(name).first, let fix = mark.location {
                latitude = fix.coordinate.latitude; longitude = fix.coordinate.longitude; place = mark.locality ?? name
            } else { return "Не нашла город \(name). Уточни его название." }
        } else {
            let fix = try await location.current()
            try Task.checkCancellation()
            latitude = fix.coordinate.latitude; longitude = fix.coordinate.longitude
            place = await city(fix)
        }
        // Only approximate coordinates go to the weather service.
        latitude = (latitude * 100).rounded() / 100
        longitude = (longitude * 100).rounded() / 100
        let response = try await requestJSON(WeatherEnvelope.self, host: "api.open-meteo.com", path: "/v1/forecast", query: [
            .init(name: "latitude", value: String(latitude)), .init(name: "longitude", value: String(longitude)),
            .init(name: "current", value: "temperature_2m,apparent_temperature,weather_code,wind_speed_10m,precipitation"),
            .init(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,wind_speed_10m_max"),
            .init(name: "timezone", value: "auto"), .init(name: "forecast_days", value: "7")
        ])
        previousWeather = WeatherTarget(latitude: latitude, longitude: longitude, place: place, time: Date())
        var data = ["Город: " + place]
        if day == 0, let current = response.current {
            data.append("Сейчас: \(condition(current.weather_code)), температура \(Int(current.temperature_2m.rounded())) °C, ощущается как \(Int(current.apparent_temperature.rounded())) °C, ветер \(Int(current.wind_speed_10m.rounded())) км/ч.")
            if let precipitation = current.precipitation { data.append("Текущие осадки: \(precipitation) мм.") }
        }
        if let daily = response.daily, daily.weather_code.indices.contains(day), daily.temperature_2m_min.indices.contains(day), daily.temperature_2m_max.indices.contains(day) {
            let date = daily.time.flatMap { $0.indices.contains(day) ? $0[day] : nil } ?? "день +\(day)"
            data.append("Прогноз на \(date): \(condition(daily.weather_code[day])), минимум \(Int(daily.temperature_2m_min[day].rounded())) °C, максимум \(Int(daily.temperature_2m_max[day].rounded())) °C.")
            if let chances = daily.precipitation_probability_max, chances.indices.contains(day), let chance = chances[day] { data.append("Вероятность осадков до \(Int(chance.rounded()))%.") }
            if let winds = daily.wind_speed_10m_max, winds.indices.contains(day), let wind = winds[day] { data.append("Максимальный ветер \(Int(wind.rounded())) км/ч.") }
        }
        guard data.count > 1 else { throw ELISFailure.message("Погодный сервис не вернул данные на этот день.") }
        return data.joined(separator: " ")
    }

    private func agenda(day: Int) async throws -> String {
        guard await authorizeCalendar() else { return "Нет доступа к календарю. Разреши его в настройках." }
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let start = cal.date(byAdding: .day, value: day, to: today) ?? today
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
    private func contact(_ query: String) async throws -> String {
        let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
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

    private func exactAddress() async throws -> String {
        let fix = try await location.current(precise: true)
        guard let mark = try await CLGeocoder().reverseGeocodeLocation(fix).first else { return "Адрес по координатам не найден." }
        let parts = [mark.country, mark.locality, mark.thoroughfare, mark.subThoroughfare].compactMap { $0 }
        return "Адрес по GPS: " + parts.joined(separator: ", ") + ". Точность около \(max(0, Int(fix.horizontalAccuracy.rounded()))) метров; адрес может быть приблизительным."
    }
    private func nearby(_ query: String, directions: Bool) async throws -> String {
        let fix = try await location.current(precise: true)
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.region = MKCoordinateRegion(center: fix.coordinate, latitudinalMeters: 12000, longitudinalMeters: 12000)
        let response = try await MKLocalSearch(request: request).start()
        let items = response.mapItems.sorted { a,b in
            (a.placemark.location?.distance(from: fix) ?? .greatestFiniteMagnitude) < (b.placemark.location?.distance(from: fix) ?? .greatestFiniteMagnitude)
        }
        guard let destination = items.first else { return "Места по запросу не найдены." }
        if !directions {
            return items.prefix(5).map { item in
                let distance = item.placemark.location.map { Int($0.distance(from: fix).rounded()) } ?? 0
                return (item.name ?? "Место") + " — " + (item.placemark.title ?? "") + ", примерно \(distance) м по прямой"
            }.joined(separator: "; ")
        }
        let req = MKDirections.Request()
        req.source = MKMapItem(placemark: MKPlacemark(coordinate: fix.coordinate))
        req.destination = destination; req.transportType = .walking
        let paths = try await MKDirections(request: req).calculate()
        guard let route = paths.routes.first else { return "Пеший маршрут не найден." }
        let steps = route.steps.filter { !$0.instructions.isEmpty }.prefix(8).map { "\(Int($0.distance.rounded())) м: \($0.instructions)" }.joined(separator: "; ")
        return "Маршрут пешком до " + (destination.name ?? query) + ", " + (destination.placemark.title ?? "") + ". Расстояние \(Int(route.distance.rounded())) м, примерно \(Int(ceil(route.expectedTravelTime/60))) мин. Первые шаги: " + steps
    }
    private struct WikiEnvelope: Decodable {
        struct WikiPage: Decodable { let title: String; let extract: String?; let index: Int? }
        struct Query: Decodable { let pages: [String: WikiPage]? }
        let query: Query?
    }
    private func wiki(_ query: String) async throws -> String {
        let en = query.range(of: "[А-Яа-яЁё]", options: .regularExpression) == nil
        let host = en ? "en.wikipedia.org" : "ru.wikipedia.org"
        let answer = try await requestJSON(WikiEnvelope.self, host: host, path: "/w/api.php", query: [
            .init(name:"action",value:"query"), .init(name:"generator",value:"search"), .init(name:"gsrsearch",value:query),
            .init(name:"gsrlimit",value:"3"), .init(name:"prop",value:"extracts"), .init(name:"exintro",value:"1"),
            .init(name:"explaintext",value:"1"), .init(name:"exsentences",value:"3"), .init(name:"format",value:"json")
        ])
        let pages = Array(answer.query?.pages?.values ?? Dictionary<String, WikiEnvelope.WikiPage>().values).sorted { ($0.index ?? 999) < ($1.index ?? 999) }
        let lines = pages.compactMap { page -> String? in
            guard let text = page.extract, !text.isEmpty else { return nil }
            return page.title + ": " + String(text.prefix(650))
        }
        return lines.isEmpty ? "Не нашла справочные сведения в Википедии. Это не полноценный поисковик." : "Источник: Википедия. " + lines.joined(separator: "\n")
    }
    private func numberFor(_ arg: String) async throws -> String {
        let cleaned = arg.filter { $0.isNumber || $0 == "+" }
        if arg.range(of: #"^[+0-9 ()-]{3,30}$"#, options: .regularExpression) != nil, cleaned.count >= 3 { return cleaned }
        guard await authorizeContacts() else { throw ELISFailure.message("Доступ к контактам не разрешён.") }
        let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactPhoneNumbersKey] as [CNKeyDescriptor]
        let list = try contacts.unifiedContacts(matching: CNContact.predicateForContacts(matchingName: arg), keysToFetch: keys)
        guard list.count == 1, let contact = list.first, contact.phoneNumbers.count == 1, let raw = contact.phoneNumbers.first?.value.stringValue else {
            throw ELISFailure.message("Уточни контакт и нужный номер. Не удалось однозначно определить адресата.")
        }
        return raw.filter { $0.isNumber || $0 == "+" }
    }
    private func addCalendar(_ call: ToolCall) async throws -> String {
        guard await authorizeCalendar(), let calendar = events.defaultCalendarForNewEvents else { return "Нет доступа к календарю." }
        let cal = Calendar.current
        let base = cal.date(byAdding: .day, value: call.day ?? 0, to: cal.startOfDay(for: Date())) ?? Date()
        guard let start = cal.date(bySettingHour: call.n ?? 0, minute: call.m ?? 0, second: 0, of: base), start > Date() else { return "Время события уже прошло. Уточни время." }
        let event = EKEvent(eventStore: events); event.title = call.arg ?? ""; event.calendar = calendar
        event.startDate = start; event.endDate = start.addingTimeInterval(3600)
        try Task.checkCancellation(); try events.save(event, span: .thisEvent, commit: true)
        return "Добавила событие «" + (call.arg ?? "") + "» на " + clock(start, dateStyle: .short, timeStyle: .short) + ", длительность один час."
    }

    // This dispatcher accepts only structured, validated tool calls from Qwen.
    // It never inspects the user's raw phrasing or permits arbitrary iOS APIs.
    func execute(_ call: ToolCall) async -> ToolResult {
        guard call.valid else { return ToolResult(call: call, content: "Не выполнено: некорректные параметры. Уточни запрос.") }
        let result: String
        do {
            try Task.checkCancellation()
            switch call.tool {
            case .weather:
                result = try await weather(city: call.arg ?? "", day: call.n ?? 0)
            case .address: result = try await exactAddress()
            case .location:
                let fix = try await location.current()
                result = "Текущий район: " + (await city(fix)) + "."
            case .time: result = "Местное время: " + clock(Date()) + "."
            case .date: result = "Местная дата: " + clock(Date(), dateStyle: .full, timeStyle: .none) + "."
            case .battery:
                UIDevice.current.isBatteryMonitoringEnabled = true
                let value = UIDevice.current.batteryLevel
                result = value < 0 ? "Не удалось определить заряд." : "Заряд айфона: \(RussianSpeech.quantity(Int((value * 100).rounded()), forms: ["процент", "процента", "процентов"]))."
            case .calendar: result = try await agenda(day: call.n ?? 0)
            case .calendar_add: result = try await addCalendar(call)
            case .reminders: result = try await reminders()
            case .reminder_add:
                guard await authorizeReminders(), let cal = events.defaultCalendarForNewReminders() else {
                    return ToolResult(call: call, content: "Не создано: нет доступного списка напоминаний.")
                }
                try Task.checkCancellation()
                let reminder = EKReminder(eventStore: events); reminder.title = call.arg ?? ""; reminder.calendar = cal
                try events.save(reminder, commit: true)
                result = "Создала напоминание без срока: " + (call.arg ?? "") + "."
            case .contact: result = try await contact(call.arg ?? "")
            case .timer, .alarm_after:
                result = await AlarmService.shared.handle(.schedule(seconds: TimeInterval(call.n ?? 0), timer: call.tool == .timer))
            case .alarm_at:
                result = await AlarmService.shared.handle(.clock(hour: call.n ?? 0, minute: call.m ?? 0, tomorrow: call.day == 1, today: call.day == 0))
            case .alarm_move:
                result = await AlarmService.shared.moveLast(.clock(hour: call.n ?? 0, minute: call.m ?? 0, tomorrow: call.day == 1, today: call.day == 0))
            case .alarm_sound:
                result = AlarmService.shared.selectSound(call.arg ?? "system")
            case .nearby: result = try await nearby(call.arg ?? "", directions: false)
            case .route: result = try await nearby(call.arg ?? "", directions: true)
            case .web_lookup: result = try await wiki(call.arg ?? "")
            case .camera_read: result = await extended.cameraRead()
            case .photo_read: result = await extended.photoRead()
            case .photo_count: result = await extended.photoCount()
            case .file_read: result = await extended.fileRead()
            case .steps: result = await extended.steps()
            case .bluetooth: result = await extended.bluetoothDevices()
            case .local_network: result = await extended.localDevices()
            case .flashlight: result = extended.flashlight(call.n == 1)
            case .brightness: result = extended.brightness(call.n ?? 50)
            case .music: result = await extended.music(call.arg ?? "")
            case .music_play: result = await extended.musicPlay(call.arg ?? "")
            case .phone_call:
                let number = try await numberFor(call.arg ?? "")
                guard let url = URL(string: "tel:" + number), await UIApplication.shared.open(url) else {
                    return ToolResult(call: call, content: "Не удалось открыть приложение телефона.")
                }
                result = "Открыла системный вызов. Подтверди звонок в iOS."
            case .sms: result = await extended.composeMessage(number: try await numberFor(call.arg ?? ""), text: call.text ?? "")
            case .mail:
                guard let address = call.arg, address.contains("@"), !address.contains(where: { $0.isWhitespace }) else { return ToolResult(call: call, content: "Уточни email адрес.") }
                result = await extended.composeMail(address: address, text: call.text ?? "")
            case .alarm_list:
                result = await AlarmService.shared.handle(.list)
            case .alarm_cancel:
                result = await AlarmService.shared.handle(.cancel, scope: call.arg ?? "any", all: call.all == true)
            case .web_search, .map_search:
                let isMap = call.tool == .map_search
                var url = URLComponents(); url.scheme = "https"
                url.host = isMap ? "maps.apple.com" : "www.google.com"
                url.path = isMap ? "/" : "/search"
                url.queryItems = [.init(name: "q", value: call.arg ?? "")]
                try Task.checkCancellation()
                if let full = url.url, await UIApplication.shared.open(full) {
                    result = isMap ? "Открыла поиск на карте." : "Открыла поиск в браузере. Результаты страницы не прочитаны."
                } else { result = "Не удалось открыть поиск." }
            }
        } catch { result = "Не удалось выполнить инструмент: " + error.localizedDescription }
        return ToolResult(call: call, content: result)
    }
}
