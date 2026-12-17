import Foundation

enum AlarmCommand: Equatable {
    case schedule(seconds: TimeInterval, timer: Bool)
    case clock(hour: Int, minute: Int, tomorrow: Bool, today: Bool)
    case list, cancel, clarify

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
