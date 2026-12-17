import Foundation
import SwiftUI

@MainActor
final class DiagnosticLog: ObservableObject {
    static let shared = DiagnosticLog()
    static let enabledKey = "elis.diagnostics.enabled.v1"
    private let storage = "elis.diagnostics.log.v1"
    private struct Entry: Codable {
        let timestamp: Date
        let stage: String
        let detail: String
    }
    private var entries: [Entry] = []
    @Published private(set) var count = 0

    init() {
        if let data = UserDefaults.standard.data(forKey: storage), let previous = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = Array(previous.suffix(300)); count = entries.count
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(entries) { UserDefaults.standard.set(data, forKey: storage) }
        count = entries.count
    }

    func add(_ stage: String, _ detail: String) {
        guard UserDefaults.standard.object(forKey: Self.enabledKey) == nil || UserDefaults.standard.bool(forKey: Self.enabledKey) else { return }
        // Never keep raw audio or credentials. Local device tool responses can contain contacts.
        let lower = detail.lowercased()
        let sensitive = ["пароль", "пин-код", "код из смс", "код подтверждения", "номер карты", "cvv", "password", "passcode", "security code"].contains(where: lower.contains)
        let safe = sensitive ? "[скрыто: возможные конфиденциальные данные]" : String(detail.prefix(2500))
        entries.append(Entry(timestamp: Date(), stage: stage, detail: safe))
        if entries.count > 300 { entries.removeFirst(entries.count - 300) }
        persist()
    }

    func clear() { entries.removeAll(); persist() }

    // The exported text is the exact local diagnostic record. Nothing is sent
    // automatically; exporting is a separate, user-initiated iOS Share action.
    func export() throws -> URL {
        let f = ISO8601DateFormatter()
        let header = [
            "ELIS Mobile \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")",
            "iOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "RAM: \(ProcessInfo.processInfo.physicalMemory / 1_000_000) MB",
            "Экспорт: \(f.string(from: Date()))",
            "События: \(entries.count)",
            "Содержит распознанные фразы и ответы; проверь перед отправкой.",
            ""
        ].joined(separator: "\n")
        let lines = entries.map { "[\(f.string(from: $0.timestamp))] \($0.stage) | \($0.detail)" }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ELIS-LOG-\(Int(Date().timeIntervalSince1970)).txt")
        try (header + "\n" + lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
