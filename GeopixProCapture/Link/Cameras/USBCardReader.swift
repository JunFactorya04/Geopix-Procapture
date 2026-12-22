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
    private var generation = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var files: [String: ICCameraFile] = [:]

    init(device: ICCameraDevice) {
        self.device = device
        super.init()
    }

    /// Opens the session (if no one else has), waits for the full card catalog (up to 40 s for a big
    /// card) and returns the still photos, newest first. Paths are "/usb/<PTP handle>/<name>".
    func list(limit: Int) async throws -> [CardFile] {
        guard !device.hasOpenSession || device.delegate === self else {
            throw Failure.download("USB is in use. Disconnect Live View first.")
        }
        if !device.hasOpenSession {
            resetCatalog()
            device.delegate = self
            try await withTimeout(22, "USB card session") {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                    self.device.requestOpenSession(options: nil) { error in
                        if let error { c.resume(throwing: error) } else { c.resume() }
                    }
                }
            }
            await waitForCatalog(seconds: 40)
        }
        try Task.checkCancellation()
        guard device.hasOpenSession, device.delegate === self else { throw Failure.noFile }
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
        var next: [String: ICCameraFile] = [:]
        for file in sorted.prefix(limit) {
            guard let name = file.name, !name.contains("/"), !name.contains("\\") else { continue }
            var levels: [String] = []
            var parent = file.parentFolder
            while let f = parent, levels.count < 12 {
                if let label = f.name, !label.isEmpty { levels.insert(label, at: 0) }
                parent = f.parentFolder
            }
            let folder = levels.joined(separator: "/")
            let path = "/usb/\(folder)/\(file.ptpObjectHandle)/\(name)"
            next[path] = file
            let date = file.exifCreationDate ?? file.fileCreationDate
            out.append(CardFile(path: path, protected: file.isLocked,
                                storage: levels.first ?? "USB", folder: folder,
                                bytes: file.fileSize > 0 ? Int64(file.fileSize) : nil,
                                stamp: date.map { String($0.timeIntervalSince1970) } ?? ""))
        }
        replaceFiles(next)
        CameraLog.add("USB card: \(items.count) items, \(photos.count) photos")
        if out.isEmpty { throw Failure.emptyCatalog }
        return out
    }

    func thumbnail(_ card: CardFile) async throws -> Data {
        try await withTimeout(15, "USB thumbnail") { try await self.fetchThumbnail(card) }
    }

    private func fetchThumbnail(_ card: CardFile) async throws -> Data {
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
        if card.versioned, let size = card.bytes, size > 2_097_152 {
            let key = (device.uuidString ?? device.name ?? "USB") + "|" + card.identity
            let part = try await CardCache.shared.url(key, ext: "usb")
            do {
                let done = try await CardChunks.download(to: part, size: size) { offset, count in
                    try await withTimeout(30, "USB block") {
                        try await self.readBlock(card, offset: offset, count: count)
                    }
                }
                return (done, size)
            } catch {
                try Task.checkCancellation()
                if error is PTPError { throw error }
                guard device.hasOpenSession, device.delegate === self else { throw error }
                let have = (try? part.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                if have > 0 { throw error }
                CameraLog.add("USB block read unavailable. Trying standard download.")
                try? FileManager.default.removeItem(at: part)
            }
        }
        return try await withTimeout(max(90, Double(file.fileSize) / 250_000), "USB original") {
            try await self.wholeFile(card)
        }
    }

    private func wholeFile(_ card: CardFile) async throws -> (URL, Int64?) {
        guard let file = file(for: card) else { throw Failure.noFile }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("usb-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let name = card.name
        let options: [ICDownloadOption: Any] = [
            .downloadsDirectoryURL: folder,
            .saveAsFilename: name,
            .overwrite: true,
        ]
        let saved: String = try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
            _ = file.requestDownload(options: options) { filename, error in
                if let filename, error == nil { c.resume(returning: filename) } else {
                    c.resume(throwing: Failure.download(error?.localizedDescription ?? "unknown error"))
                }
            }
        }
        let downloaded = folder.appendingPathComponent((saved as NSString).lastPathComponent)
        let partial = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".partial")
        try FileManager.default.moveItem(at: downloaded, to: partial)
        return (partial, file.fileSize > 0 ? Int64(file.fileSize) : nil)
    }

    private func readBlock(_ card: CardFile, offset: Int64, count: Int) async throws -> Data {
        guard let file = file(for: card) else { throw Failure.noFile }
        return try await withCheckedThrowingContinuation { c in
            file.requestReadData(atOffset: offset, length: Int64(count)) { data, error in
                if let data, error == nil { c.resume(returning: data) }
                else { c.resume(throwing: error ?? Failure.noFile) }
            }
        }
    }

    private func replaceFiles(_ next: [String: ICCameraFile]) {
        lock.lock(); defer { lock.unlock() }
        files = next
    }

    private func resetCatalog() {
        lock.lock(); defer { lock.unlock() }
        generation += 1
        catalogReady = false
        files.removeAll()
    }

    func close() {
        guard device.hasOpenSession, device.delegate === self else { return }
        device.requestCloseSession(options: nil) { _ in }
    }

    private func file(for card: CardFile) -> ICCameraFile? {
        lock.lock(); defer { lock.unlock() }
        return device.hasOpenSession && device.delegate === self ? files[card.path] : nil
    }

    private func waitForCatalog(seconds: Double) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            lock.lock()
            if catalogReady { lock.unlock(); c.resume(); return }
            waiting.append(c)
            let token = generation
            lock.unlock()
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [weak self] in self?.markReady(token) }
        }
    }

    private func markReady(_ token: Int? = nil) {
        lock.lock()
        if let token, token != generation { lock.unlock(); return }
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
    func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) { replaceFiles([:]); markReady() }
    func didRemove(_ device: ICDevice) { replaceFiles([:]); markReady() }
    func deviceDidBecomeReady(_ device: ICDevice) {}

    // ICCameraDeviceDelegate
    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) { markReady() }
    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {
        let removed = Set(items.map { ObjectIdentifier($0) })
        lock.lock(); defer { lock.unlock() }
        files = files.filter { !removed.contains(ObjectIdentifier($0.value)) }
    }
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: (any Error)?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: (any Error)?) {}
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
}
