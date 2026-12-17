import Foundation
import UIKit
import AVFoundation
import Photos
import Vision
import PDFKit
import UniformTypeIdentifiers
import CoreMotion
import CoreBluetooth
import Network
import MediaPlayer
import MessageUI
import Speech

// All data stays on this device. The user chooses camera frames/files in system UI.
@MainActor
final class ExtendedDeviceTools: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate,
    UIDocumentPickerDelegate, MFMessageComposeViewControllerDelegate, MFMailComposeViewControllerDelegate,
    CBCentralManagerDelegate {
    private let pedometer = CMPedometer()
    private var central: CBCentralManager?
    private var discovered = Set<String>()
    private var modal: CheckedContinuation<String, Never>?
    private var activeBrowser: NWBrowser?
    private var serviceNames = Set<String>()
    private var networkState = "unknown"

    func authorizeCamera() async -> Bool {
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            return await AVCaptureDevice.requestAccess(for: .video)
        }
        return AVCaptureDevice.authorizationStatus(for: .video) == .authorized
    }
    func authorizePhotos() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return status == .authorized || status == .limited
    }
    func authorizeMusic() async -> Bool {
        await withCheckedContinuation { c in MPMediaLibrary.requestAuthorization { c.resume(returning: $0 == .authorized) } }
    }
    func authorizeSpeech() async -> Bool {
        await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) } }
    }
    func authorizeMotion() async -> Bool {
        if !CMPedometer.isStepCountingAvailable() { return false }
        if CMPedometer.authorizationStatus() == .notDetermined { _ = await steps() }
        return CMPedometer.authorizationStatus() == .authorized
    }
    func authorizeBluetooth() async -> Bool {
        if central == nil { central = CBCentralManager(delegate: self, queue: nil) }
        for _ in 0..<120 {
            if CBManager.authorization != .notDetermined { break }
            if Task.isCancelled { return false }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return CBManager.authorization == .allowedAlways
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {}
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        if let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name, !name.isEmpty {
            discovered.insert(String(name.prefix(80)))
        }
    }
    func bluetoothDevices() async -> String {
        guard await authorizeBluetooth(), let central else { return "Доступ к Bluetooth не разрешён." }
        for _ in 0..<20 {
            if central.state != .unknown && central.state != .resetting { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard central.state == .poweredOn else { return "Bluetooth выключен или недоступен." }
        discovered.removeAll()
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        central.stopScan()
        let names = discovered.sorted().prefix(12)
        return names.isEmpty ? "Поблизости не обнаружила именованных BLE-устройств." : "Обнаруженные BLE-устройства: " + names.joined(separator: ", ") + ". Подключение не выполнялось."
    }
    func steps() async -> String {
        guard CMPedometer.isStepCountingAvailable() else { return "Датчик шагов недоступен." }
        let start = Calendar.current.startOfDay(for: Date())
        return await withCheckedContinuation { c in
            pedometer.queryPedometerData(from: start, to: Date()) { data, error in
                guard let data else { c.resume(returning: "Не получила данные шагомера: " + (error?.localizedDescription ?? "доступ не разрешён")); return }
                var answer = "Сегодня шагов: \(data.numberOfSteps.intValue)."
                if let distance = data.distance { answer += " Расстояние: \(Int(distance.doubleValue.rounded())) м." }
                if let floors = data.floorsAscended { answer += " Подъёмов на этаж: \(floors.intValue)." }
                c.resume(returning: answer)
            }
        }
    }

    // Browsing just the ELIS service prompts for local-network access. No port scans.
    func localDevices() async -> String {
        activeBrowser?.cancel(); serviceNames.removeAll(); networkState = "unknown"
        let browser = NWBrowser(for: .bonjour(type: "_elis._tcp", domain: "local."), using: .tcp)
        activeBrowser = browser
        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.activeBrowser === browser else { return }
                switch state {
                case .ready: self.networkState = "ready"
                case .waiting(let error): self.networkState = error.localizedDescription
                case .failed(let error): self.networkState = error.localizedDescription
                default: break
                }
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let names = results.compactMap { result -> String? in
                if case let .service(name, _, _, _) = result.endpoint { return name }
                return nil
            }
            Task { @MainActor in
                guard let self, self.activeBrowser === browser else { return }
                self.serviceNames = Set(names)
            }
        }
        browser.start(queue: DispatchQueue(label: "elis.local.discovery"))
        for _ in 0..<40 {
            if Task.isCancelled { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        browser.cancel()
        if activeBrowser === browser { activeBrowser = nil }
        if !serviceNames.isEmpty { return "Сервисы ELIS в локальной сети: " + serviceNames.sorted().prefix(12).joined(separator: ", ") }
        return networkState == "ready" ? "Доступ к локальной сети есть, сервисы ELIS не найдены." : "Локальные сервисы не найдены. Проверь разрешение «Локальная сеть» и Wi-Fi."
    }

    private func presenter() -> UIViewController? {
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })?.windows.first(where: { $0.isKeyWindow })
        var vc = window?.rootViewController
        while let presented = vc?.presentedViewController, !presented.isBeingDismissed { vc = presented }
        return vc
    }
    private func finishModal(_ text: String) {
        let c = modal; modal = nil; c?.resume(returning: text)
    }

    nonisolated static func readImage(_ data: Data) async -> String {
        await Task.detached(priority: .userInitiated) {
            do {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true
                let supported = (try? request.supportedRecognitionLanguages()) ?? []
                let preferred = ["ru-RU", "en-US"].filter { supported.contains($0) }
                if !preferred.isEmpty { request.recognitionLanguages = preferred }
                try VNImageRequestHandler(data: data, options: [:]).perform([request])
                let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
                return text.isEmpty ? "Читаемый текст не найден. Полное визуальное описание предметов пока недоступно." : "Распознанный текст: " + String(text.prefix(3000))
            } catch { return "Не удалось распознать изображение: " + error.localizedDescription }
        }.value
    }
    func cameraRead() async -> String {
        guard await authorizeCamera() else { return "Доступ к камере не разрешён." }
        guard UIImagePickerController.isSourceTypeAvailable(.camera), let vc = presenter(), modal == nil else { return "Камера сейчас недоступна." }
        return await withCheckedContinuation { c in
            modal = c
            let picker = UIImagePickerController(); picker.sourceType = .camera; picker.delegate = self
            picker.modalPresentationStyle = .fullScreen
            vc.present(picker, animated: true)
        }
    }
    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true) { [weak self] in self?.finishModal("Съёмка отменена.") }
    }
    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        let data = (info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.8)
        picker.dismiss(animated: true) { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                guard let data else { self.finishModal("Не получила изображение."); return }
                self.finishModal(await Self.readImage(data))
            }
        }
    }
    func photoRead() async -> String {
        guard await authorizePhotos() else { return "Доступ к фотографиям не разрешён." }
        let options = PHFetchOptions()
        options.fetchLimit = 1
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        guard let asset = PHAsset.fetchAssets(with: .image, options: options).firstObject else { return "Нет доступных фотографий." }
        let data: Data? = await withCheckedContinuation { c in
            let opts = PHImageRequestOptions()
            opts.deliveryMode = .highQualityFormat
            opts.isNetworkAccessAllowed = false
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: opts) { bytes, _, _, _ in c.resume(returning: bytes) }
        }
        guard let data else { return "Последняя доступная фотография не загружена на iPhone." }
        return await Self.readImage(data)
    }
    func photoCount() async -> String {
        guard await authorizePhotos() else { return "Доступ к фотографиям не разрешён." }
        let count = PHAsset.fetchAssets(with: .image, options: nil).count
        return "Доступных Элис фотографий: \(count). При ограниченном разрешении учитываются только выбранные."
    }
    func fileRead() async -> String {
        guard let vc = presenter(), modal == nil else { return "Окно выбора файла сейчас недоступно." }
        return await withCheckedContinuation { c in
            modal = c
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.pdf, .plainText, .image, .rtf, .commaSeparatedText, .json], asCopy: true)
            picker.delegate = self; picker.allowsMultipleSelection = false
            vc.present(picker, animated: true)
        }
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finishModal("Выбор файла отменён.") }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { finishModal("Файл не выбран."); return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await Task.detached(priority: .userInitiated) { () -> String in
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                do {
                    let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    guard bytes <= 25_000_000 else { return "Файл слишком большой для локального анализа (до 25 МБ)." }
                    let data = try Data(contentsOf: url)
                    if url.pathExtension.lowercased() == "pdf", let pdf = PDFDocument(data: data) {
                        let text = (0..<min(pdf.pageCount, 12)).compactMap { pdf.page(at: $0)?.string }.joined(separator: "\n")
                        return "Файл \(url.lastPathComponent), первые страницы: " + String(text.prefix(3000))
                    }
                    if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image) { return await Self.readImage(data) }
                    if let text = String(data: data, encoding: .utf8) { return "Файл \(url.lastPathComponent): " + String(text.prefix(3000)) }
                    return "Не удалось извлечь текст из файла."
                } catch { return "Ошибка чтения файла: " + error.localizedDescription }
            }.value
            self.finishModal(result)
        }
    }
    func flashlight(_ on: Bool) -> String {
        guard let device = AVCaptureDevice.default(for: .video), device.hasTorch, device.isTorchAvailable else { return "Фонарик недоступен." }
        do {
            try device.lockForConfiguration(); defer { device.unlockForConfiguration() }
            if on { try device.setTorchModeOn(level: AVCaptureDevice.maxAvailableTorchLevel) }
            else { device.torchMode = .off }
            return on ? "Включила фонарик." : "Выключила фонарик."
        } catch { return "Не удалось изменить фонарик: " + error.localizedDescription }
    }
    func brightness(_ percent: Int) -> String {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({$0 as? UIWindowScene}).first(where: {$0.activationState == .foregroundActive}) else { return "Экран недоступен." }
        scene.screen.brightness = CGFloat(percent) / 100
        return "Яркость экрана установлена на \(percent)%."
    }
    func music(_ action: String) async -> String {
        guard await authorizeMusic() else { return "Доступ к медиатеке не разрешён." }
        let player = MPMusicPlayerController.systemMusicPlayer
        switch action {
        case "pause": player.pause(); return "Поставила музыку на паузу."
        case "resume": player.play(); return "Отправила команду воспроизведения."
        case "next": player.skipToNextItem(); return "Переключила на следующий трек."
        case "previous": player.skipToPreviousItem(); return "Переключила на предыдущий трек."
        case "now":
            guard let item = player.nowPlayingItem else { return "Сейчас нет доступного трека Apple Music." }
            return "Трек: " + (item.title ?? "без названия") + " — " + (item.artist ?? "неизвестный исполнитель")
        default: return "Неизвестная команда музыки."
        }
    }
    func musicPlay(_ query: String) async -> String {
        guard await authorizeMusic() else { return "Доступ к медиатеке не разрешён." }
        let items = MPMediaQuery.songs().items ?? []
        guard let item = items.first(where: { [ $0.title ?? "", $0.artist ?? "", $0.albumTitle ?? "" ].joined(separator: " ").localizedCaseInsensitiveContains(query) }) else {
            return "Не нашла трек в доступной медиатеке. Поиск по всему каталогу Apple Music пока не доступен."
        }
        let player = MPMusicPlayerController.systemMusicPlayer
        player.setQueue(with: MPMediaItemCollection(items: [item])); player.play()
        return "Отправила команду воспроизведения: " + (item.title ?? query) + "."
    }
    func composeMessage(number: String, text: String) async -> String {
        guard MFMessageComposeViewController.canSendText(), let vc = presenter(), modal == nil else { return "Отправка SMS сейчас недоступна." }
        return await withCheckedContinuation { c in
            modal = c
            let controller = MFMessageComposeViewController()
            controller.recipients = [number]; controller.body = text; controller.messageComposeDelegate = self
            vc.present(controller, animated: true)
        }
    }
    func messageComposeViewController(_ controller: MFMessageComposeViewController, didFinishWith result: MessageComposeResult) {
        let answer = result == .sent ? "Сообщение отправлено через iOS." : result == .cancelled ? "Отправка отменена." : "Не удалось отправить сообщение."
        controller.dismiss(animated: true) { [weak self] in self?.finishModal(answer) }
    }
    func composeMail(address: String, text: String) async -> String {
        guard MFMailComposeViewController.canSendMail(), let vc = presenter(), modal == nil else { return "Почта не настроена или недоступна." }
        return await withCheckedContinuation { c in
            modal = c
            let controller = MFMailComposeViewController()
            controller.setToRecipients([address]); controller.setSubject("Сообщение"); controller.setMessageBody(text, isHTML: false)
            controller.mailComposeDelegate = self
            vc.present(controller, animated: true)
        }
    }
    func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: Error?) {
        let answer = result == .sent ? "Письмо передано почтовому приложению." : result == .saved ? "Черновик сохранён." : result == .cancelled ? "Отправка отменена." : "Не удалось отправить письмо."
        controller.dismiss(animated: true) { [weak self] in self?.finishModal(answer) }
    }
}
