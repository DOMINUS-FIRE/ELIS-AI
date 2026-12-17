import Foundation

enum ELISFailure: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): return text }
    }
}

struct LoadStatus: Equatable, Sendable {
    let title: String
    let fraction: Double?
    var detail: String? = nil
}

// URLSession reports the actual bytes downloaded, not a simulated percentage.
private final class ModelDownloadMonitor: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let report: @Sendable (LoadStatus) -> Void
    init(_ report: @escaping @Sendable (LoadStatus) -> Void) { self.report = report }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil
        let loaded = ByteCountFormatter.string(fromByteCount: totalBytesWritten, countStyle: .file)
        let total = expected.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        report(LoadStatus(title: "Скачивание Qwen",
                          fraction: expected.map { min(1, Double(totalBytesWritten) / Double($0)) },
                          detail: total.map { loaded + " / " + $0 } ?? loaded))
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}

enum ModelStore {
    static let modelURL = URL(string: "https://huggingface.co/unsloth/Qwen3.5-2B-GGUF/resolve/main/Qwen3.5-2B-Q4_K_M.gguf?download=true")!
    static func folder() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        var dir = base.appendingPathComponent("ELISModels", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var attrs = URLResourceValues()
        attrs.isExcludedFromBackup = true
        try? dir.setResourceValues(attrs)
        return dir
    }
    static func localModel() throws -> URL? {
        let url = try folder().appendingPathComponent("Qwen3.5-2B-Q4_K_M.gguf")
        return valid(url) ? url : nil
    }
    static func prepare(progress: @escaping @Sendable (LoadStatus) -> Void) async throws -> URL {
        if let local = try localModel() { return local }
        let dir = try folder()
        if let bytes = try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
           bytes < 2_500_000_000 {
            throw ELISFailure.message("Освободи не менее 2,5 ГБ памяти и нажми снова.")
        }
        progress(LoadStatus(title: "Скачивание Qwen", fraction: 0, detail: "Подключение…"))
        let monitor = ModelDownloadMonitor(progress)
        let (temporary, response) = try await URLSession.shared.download(from: modelURL, delegate: monitor)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, valid(temporary) else {
            throw ELISFailure.message("Модель не скачалась. Проверь интернет и попробуй снова.")
        }
        let destination = dir.appendingPathComponent("Qwen3.5-2B-Q4_K_M.gguf")
        if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
        try FileManager.default.moveItem(at: temporary, to: destination)
        progress(LoadStatus(title: "Qwen скачана", fraction: 1))
        return destination
    }
    private static func valid(_ url: URL) -> Bool {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber,
              size.int64Value > 1_000_000_000,
              let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        return (try? file.read(upToCount: 4)) == Data("GGUF".utf8)
    }
}
