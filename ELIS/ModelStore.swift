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
    let title: String
    let label: String
    init(title: String = "Скачивание Qwen", label: String = "", _ report: @escaping @Sendable (LoadStatus) -> Void) {
        self.title = title; self.label = label; self.report = report
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil
        let loaded = ByteCountFormatter.string(fromByteCount: totalBytesWritten, countStyle: .file)
        let total = expected.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        report(LoadStatus(title: title,
                          fraction: expected.map { min(1, Double(totalBytesWritten) / Double($0)) },
                          detail: label + (total.map { loaded + " / " + $0 } ?? loaded)))
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}

enum BrainChoice: String, CaseIterable {
    case compact, smart
    static let selectionKey = "elis.brain.choice.v1"
    static var supportsSmart: Bool { ProcessInfo.processInfo.physicalMemory >= 7_000_000_000 }
    static var selection: Self {
        let selected = Self(rawValue: UserDefaults.standard.string(forKey: selectionKey) ?? "") ?? .compact
        return selected == .smart && !supportsSmart ? .compact : selected
    }
    var size: String { self == .smart ? "4B" : "2B" }
    var file: String { "Qwen3.5-\(size)-Q4_K_M.gguf" }
    var label: String { "Qwen 3.5 \(size)" }
    var modelURL: URL { URL(string: "https://huggingface.co/unsloth/Qwen3.5-\(size)-GGUF/resolve/main/\(file)?download=true")! }
    var minimum: Int64 { self == .smart ? 2_300_000_000 : 1_000_000_000 }
    var free: Int64 { self == .smart ? 3_500_000_000 : 2_500_000_000 }
}

enum ModelStore {
    static func folder() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        var dir = base.appendingPathComponent("ELISModels", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var attrs = URLResourceValues()
        attrs.isExcludedFromBackup = true
        try? dir.setResourceValues(attrs)
        return dir
    }
    static func localModel(choice: BrainChoice) throws -> URL? {
        let url = try folder().appendingPathComponent(choice.file)
        return valid(url, minimum: choice.minimum) ? url : nil
    }
    static func prepare(choice: BrainChoice = .compact, progress: @escaping @Sendable (LoadStatus) -> Void) async throws -> URL {
        if let local = try localModel(choice: choice) { return local }
        let dir = try folder()
        if let bytes = try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
           bytes < choice.free {
            throw ELISFailure.message("Освободи место для выбранной модели Qwen и нажми снова.")
        }
        progress(LoadStatus(title: "Скачивание Qwen", fraction: 0, detail: "Подключение…"))
        let monitor = ModelDownloadMonitor(label: choice.label + " · ", progress)
        let (temporary, response) = try await URLSession.shared.download(from: choice.modelURL, delegate: monitor)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, valid(temporary, minimum: choice.minimum) else {
            throw ELISFailure.message("Модель не скачалась. Проверь интернет и попробуй снова.")
        }
        let destination = dir.appendingPathComponent(choice.file)
        if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
        try FileManager.default.moveItem(at: temporary, to: destination)
        progress(LoadStatus(title: "Qwen скачана", fraction: 1))
        return destination
    }
    static let supertonicFiles: [(String, Int64)] = [
        ("duration_predictor.int8.onnx", 3_000_000),
        ("text_encoder.int8.onnx", 30_000_000),
        ("vector_estimator.int8.onnx", 70_000_000),
        ("vocoder.int8.onnx", 20_000_000),
        ("tts.json", 1_000), ("unicode_indexer.bin", 100_000), ("voice.bin", 1_000)
    ]
    static func supertonicFolder() throws -> URL {
        let dir = try folder().appendingPathComponent("Supertonic3-int8-20260511", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    static func prepareSupertonic(progress: @escaping @Sendable (LoadStatus) -> Void) async throws -> URL {
        let dir = try supertonicFolder()
        let source = URL(string: "https://huggingface.co/csukuangfj2/sherpa-onnx-supertonic-3-tts-int8-2026-05-11/resolve/cca5a0e6c96e1d2c720986bf7e75fcc81dee3ae4")!
        for (index, item) in supertonicFiles.enumerated() {
            try Task.checkCancellation()
            let (name, minimum) = item
            let destination = dir.appendingPathComponent(name)
            if let count = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size]) as? NSNumber, count.int64Value >= minimum { continue }
            let label = "Файл " + String(index + 1) + " из " + String(supertonicFiles.count) + " · "
            progress(LoadStatus(title: "Скачивание нового голоса", fraction: 0, detail: label + "подключение"))
            let monitor = ModelDownloadMonitor(title: "Скачивание нового голоса", label: label, progress)
            let (temp, response) = try await URLSession.shared.download(from: source.appendingPathComponent(name), delegate: monitor)
            try Task.checkCancellation()
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let count = (try? FileManager.default.attributesOfItem(atPath: temp.path)[.size]) as? NSNumber,
                  count.int64Value >= minimum else {
                throw ELISFailure.message("Не удалось скачать новый голос.")
            }
            if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
            try FileManager.default.moveItem(at: temp, to: destination)
        }
        return dir
    }

    private static func valid(_ url: URL, minimum: Int64) -> Bool {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber,
              size.int64Value > minimum,
              let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        return (try? file.read(upToCount: 4)) == Data("GGUF".utf8)
    }
}
