import Foundation
import ImageCaptureCore

/// Reads a camera's card over the USB-C (or Lightning + camera adapter) cable with ImageCaptureCore,
/// the same public API the Photos app uses to import from a camera. Works for Sony and Canon (and
/// most PTP/MTP cameras) when the camera's USB mode is a transfer mode, not Remote Shooting:
/// Sony: Menu › Setup › USB › USB Connection Mode › MTP (or "Select on Connection" → MTP);
/// Canon: plug in with no remote app running (the body offers its card to the phone).
final class USBCardReader: NSObject, ICCameraDeviceDelegate, @unchecked Sendable {
    enum Failure: LocalizedError {
        case emptyCatalog, noFile, download(String)
        var errorDescription: String? {
            switch self {
            case .emptyCatalog:
                return "The camera shows no photos over the cable. Set its USB mode to MTP (Sony: Menu › Setup › USB › USB Connection Mode), not Remote Shooting, then plug it in again."
            case .noFile: return "That file is no longer on the card."
            case .download(let why): return "Download stopped: \(why)"
            }
        }
    }

    let device: ICCameraDevice
    private let lock = NSLock()
    private var catalogReady = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var files: [String: ICCameraFile] = [:]

    init(device: ICCameraDevice) {
        self.device = device
        super.init()
    }

    /// Opens the session (if no one else has), waits for the full card catalog (up to 40 s for a big
    /// card) and returns the still photos, newest first. Paths are "/usb/<PTP handle>/<name>".
    func list(limit: Int) async throws -> [CardFile] {
        if !device.hasOpenSession {
            device.delegate = self
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                device.requestOpenSession(options: nil) { error in
                    if let error { c.resume(throwing: error) } else { c.resume() }
                }
            }
            await waitForCatalog(seconds: 40)
        }
        let items = (device.mediaFiles ?? []).compactMap { $0 as? ICCameraFile }
        let photos = items.filter { file in
            let ext = ((file.name ?? "") as NSString).pathExtension.uppercased()
            return ["JPG", "JPEG", "HEIF", "HIF", "HEIC", "TIF", "TIFF"].contains(ext) || MediaFile.rawExtensions.contains(ext)
                || MediaFile.videoExtensions.contains(ext)
        }
        let sorted = photos.sorted {
            ($0.exifCreationDate ?? $0.fileCreationDate ?? .distantPast) > ($1.exifCreationDate ?? $1.fileCreationDate ?? .distantPast)
        }
        var out: [CardFile] = []
        lock.lock()
        files = [:]
        for file in sorted.prefix(limit) {
            let path = "/usb/\(file.ptpObjectHandle)/\(file.name ?? "IMG")"
            files[path] = file
            out.append(CardFile(path: path, protected: file.isLocked))
        }
        lock.unlock()
        CameraLog.add("USB card: \(items.count) items, \(photos.count) photos")
        if out.isEmpty { throw Failure.emptyCatalog }
        return out
    }

    func thumbnail(_ card: CardFile) async throws -> Data {
        guard let file = file(for: card) else { throw Failure.noFile }
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<Data, Error>) in
            file.requestThumbnailData(options: nil) { data, error in
                if let data { c.resume(returning: data) } else { c.resume(throwing: error ?? Failure.noFile) }
            }
        }
    }

    /// The original file, byte for byte, into a temporary folder; returns it with the size the
    /// camera reported, which the library checks.
    func original(_ card: CardFile) async throws -> (URL, Int64?) {
        guard let file = file(for: card) else { throw Failure.noFile }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("usb-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = file.name ?? card.name
        let options: [ICDownloadOption: Any] = [
            .downloadsDirectoryURL: folder,
            .saveAsFilename: name,
            .overwrite: true,
        ]
        let saved: String = try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
            _ = file.requestDownload(options: options) { filename, error in
                if let filename { c.resume(returning: filename) } else {
                    c.resume(throwing: Failure.download(error?.localizedDescription ?? "unknown error"))
                }
            }
        }
        let downloaded = folder.appendingPathComponent((saved as NSString).lastPathComponent)
        let partial = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".partial")
        try FileManager.default.moveItem(at: downloaded, to: partial)
        try? FileManager.default.removeItem(at: folder)
        return (partial, file.fileSize > 0 ? Int64(file.fileSize) : nil)
    }

    func close() {
        guard device.hasOpenSession, device.delegate === self else { return }
        device.requestCloseSession(options: nil) { _ in }
    }

    private func file(for card: CardFile) -> ICCameraFile? {
        lock.lock(); defer { lock.unlock() }
        return files[card.path]
    }

    private func waitForCatalog(seconds: Double) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            lock.lock()
            if catalogReady { lock.unlock(); c.resume(); return }
            waiting.append(c)
            lock.unlock()
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [weak self] in self?.markReady() }
        }
    }

    private func markReady() {
        lock.lock()
        catalogReady = true
        let list = waiting
        waiting.removeAll()
        lock.unlock()
        list.forEach { $0.resume() }
    }

    // ICDeviceDelegate
    func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {
        if let error { CameraLog.add("USB card session error: \(error.localizedDescription)") }
    }
    func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) {}
    func didRemove(_ device: ICDevice) { markReady() }
    func deviceDidBecomeReady(_ device: ICDevice) {}

    // ICCameraDeviceDelegate
    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) { markReady() }
    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: (any Error)?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: (any Error)?) {}
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
}
