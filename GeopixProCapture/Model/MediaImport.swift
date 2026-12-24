import SwiftUI
import PhotosUI
import CoreTransferable
import UniformTypeIdentifiers

/// A camera card the Media tab can browse: list, thumbnail, original. Canon CCAPI today; USB
/// (ImageCaptureCore) and others plug in the same way.
@MainActor private var usbReaders: [String: USBCardReader] = [:]

struct CardSource: Identifiable {
    let id: String
    /// Camera name as the library groups it.
    let camera: String
    /// "Canon · CCAPI · 172.20.10.3"
    let detail: String
    let list: (Int) async throws -> [CardFile]
    let thumbnail: (CardFile) async throws -> Data
    let original: (CardFile) async throws -> (URL, Int64?)

    var pageFactory: (@MainActor () -> CardPages)?
    var properties: (@MainActor (CardFile) async throws -> CardFile)?
    var preview: (@MainActor (CardFile) async throws -> Data)?
    var release: (@MainActor () -> Void)?
    /// Listing costs little: read the whole card, not only what is scrolled to.
    var listsAll = false
    /// Tells the camera link that the grid is open; returns what to call when it closes.
    var browse: (@MainActor () -> () -> Void)?
    /// Changes when the camera reconnects (empty while it is away): the card must be listed again.
    var link: @MainActor () -> String = { "" }
    /// The link reopens by itself after a drop, and half-copied files go on where they stopped.
    var recovers = false

    @MainActor func pages() -> CardPages {
        pageFactory?() ?? CardPages.catalog { try await list(Int.max) }
    }

    /// Same file, same key, however the camera is reached: its WiFi address or USB port may change
    /// between sessions, and an imported file must stay ticked and a pending one retryable.
    func key(_ file: CardFile) -> String { CardCache.key(camera + "|" + file.identity) }
    func group(_ file: CardFile) -> String {
        file.stem + "#" + CardCache.key(id + "|" + camera + "|" + file.group)
    }
    var queueKey: String { "PendingCard-" + CardCache.key(camera) }
    var pending: Set<String> { Set(UserDefaults.standard.stringArray(forKey: queueKey) ?? []) }

    @MainActor
    static func camera(_ slot: CameraSlot, sonySlot: UInt32? = nil) -> CardSource {
        let model = slot.model
        var source = CardSource(id: slot.storageKey, camera: model.mediaCameraName,
                          detail: sonySlot.map { "Memory card \($0)" } ?? slot.entry?.detail ?? "Camera",
                          list: { try await model.listCard(limit: $0) },
                          thumbnail: { try await model.cardImage($0, thumbnail: true) },
                          original: { try await model.cardOriginal($0) })
        if let sony = model.transport as? SonyPTPTransport {
            // The link reopens by itself after a drop: always ask for the reader of the moment.
            let reader: @MainActor () -> PTPCardReader = {
                (model.transport as? SonyPTPTransport)?.cardReader ?? sony.cardReader
            }
            source.link = { model.connection == .connected ? reader().session : "" }
            source.browse = { reader().browse() }
            source.recovers = true
            if let sonySlot {
                source.listsAll = true
                source.pageFactory = { reader().sonyPages(slot: sonySlot) }
                source.preview = { try await reader().image($0, thumbnail: false) }
            } else {
                source.pageFactory = { reader().pages() }
            }
        } else if let canon = model.transport as? CanonPTPUSBTransport {
            source.pageFactory = { canon.cardReader.pages() }
        } else if let canon = model.transport as? CanonCCAPITransport {
            source.pageFactory = { canon.pages() }
            source.properties = { try await canon.info($0) }
            source.preview = { try await canon.cardImage($0, thumbnail: false) }
        }
        return source
    }

    /// A camera on the USB-C cable (or Lightning + camera adapter), read with ImageCaptureCore.
    @MainActor
    static func detachUSB(_ id: String) {
        usbReaders.removeValue(forKey: id)?.close()
    }

    @MainActor
    static func usb(_ found: USBCameraBrowser.Found) -> CardSource? {
        guard let device = USBCameraBrowser.shared.device(id: found.id) else { return nil }
        // One reader per plugged-in camera: the views are rebuilt often, the card catalog must not be.
        let reader: USBCardReader
        if let cached = usbReaders[found.id], cached.device === device {
            reader = cached
        } else {
            reader = USBCardReader(device: device)
            usbReaders[found.id] = reader
        }
        var source = CardSource(id: "usb|" + found.id, camera: found.name,
                          detail: "\(found.brand?.rawValue ?? "Camera") · USB cable",
                          list: { try await reader.list(limit: $0) },
                          thumbnail: { try await reader.thumbnail($0) },
                          original: { try await reader.original($0) })
        source.release = { reader.close() }
        source.listsAll = true
        return source
    }

    /// Screenshots and App Review: a card of rendered demo scenes.
    static let demo: CardSource = {
        let stems = (1285...1296).reversed().map { String(format: "DSC%05d", $0) }
        let files = stems.enumerated().flatMap { i, stem -> [CardFile] in
            // Every third shot is locked on the camera, like the Protect key would.
            let jpg = CardFile(path: "/demo/100MSDCF/\(stem).JPG", protected: i % 3 == 1,
                               storage: "Slot 1", folder: "100MSDCF", bytes: 12_400_000, stamp: stem)
            let raw = CardFile(path: "/demo/100MSDCF/\(stem).ARW", protected: i % 3 == 1,
                               storage: "Slot 1", folder: "100MSDCF", bytes: 35_800_000, stamp: stem)
            return i % 4 == 3 ? [jpg] : [raw, jpg]
        }
        func render(_ file: CardFile, scale: CGFloat) async -> Data {
            let focus = Double((Int(MediaLibrary.stem(of: file.name).suffix(2)) ?? 0) * 37 % 80) / 100 + 0.1
            return await MainActor.run {
                guard let cg = CameraModel.renderDemoScene(focus: focus, scale: scale) else { return Data() }
                return UIImage(cgImage: cg).jpegData(compressionQuality: 0.8) ?? Data()
            }
        }
        var source = CardSource(id: "demo", camera: "ILCE-7M4", detail: "Demo camera · card",
                          list: { _ in files },
                          thumbnail: { await render($0, scale: 0.5) },
                          original: { file in
                              let data = await render(file, scale: 2)
                              let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".partial")
                              try data.write(to: url)
                              return (url, Int64(data.count))
                          })
        source.listsAll = true
        return source
    }()
}

/// Waiting for a camera's link during an import.
struct LinkWait {
    /// Drops forgiven for one file.
    static let drops = 5
    /// Time for the drop to be noticed, and for the camera to be reached again.
    var notice = 8.0
    var patience = 60.0
    /// Waited in vain once: the other files do not wait again.
    private var gaveUp = false

    init(notice: Double = 8, patience: Double = 60) {
        self.notice = notice
        self.patience = patience
    }

    /// True once there is another link than `old`; false when the link never dropped or stays away.
    @MainActor
    mutating func newLink(_ source: CardSource, after old: String) async -> Bool {
        let start = Date()
        while !Task.isCancelled {
            let now = source.link()
            if !now.isEmpty && now != old { return true }
            let limit = now.isEmpty ? (gaveUp ? 0 : patience) : (gaveUp ? 0 : notice)
            if Date().timeIntervalSince(start) >= limit {
                if now.isEmpty { gaveUp = true }
                return false
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return false
    }
}

extension MediaLibrary {
    func cardShot(_ file: CardFile, from source: CardSource) -> MediaShot? {
        guard file.versioned else { return nil }
        let key = source.key(file)
        return shots.first { $0.files.contains { $0.cardKey == key } }
    }

    var isImporting: Bool { transfer.map { !$0.finished } ?? false }

    /// Copies the chosen card files into the library, one at a time (Live View keeps its share of
    /// the link). Runs on after the sheet closes; files already in the library are skipped, so a
    /// stopped import continues where it left off.
    /// `forVideo`: photos are kept as 4K JPEG copies. They count as other files, so the originals can still come later.
    func importCard(_ files: [CardFile], from source: CardSource, alsoToPhotos: Bool, forVideo: Bool = false) {
        guard !isImporting, !files.isEmpty else { return }
        // One picture per shot is enough for a video.
        let files = forVideo ? TimelapseOriginals.pick(files, zone: 0) + files.filter { !$0.isJPEG && !$0.isRaw } : files
        beginTransfer("\(source.camera) · Card", total: files.count)
        Task { @MainActor in
            var done = 0, failed = 0
            var bytes: Int64 = 0
            let start = Date()
            defer { source.release?() }
            var savedShots = Set<MediaShot.ID>()
            var remaining = source.pending.union(files.map { source.key($0) })
            UserDefaults.standard.set(Array(remaining), forKey: source.queueKey)
            var completed = Set<MediaShot.ID>()
            var waiting = LinkWait()
            for file in files {
                if Task.isCancelled { break }
                let identity = source.key(file)
                if let previous = cardShot(file, from: source) {
                    completed.insert(previous.id)
                    remaining.remove(identity)
                    done += 1
                } else {
                    do {
                        let small = forVideo && (file.isJPEG || file.isRaw)
                        let smallKey = identity + "|4K"
                        if small, let previous = shots.first(where: { $0.files.contains { $0.cardKey == smallKey } }) {
                            completed.insert(previous.id)
                            remaining.remove(identity)
                            done += 1
                            continue
                        }
                        var (url, expected) = try await original(file, from: source, waiting: &waiting)
                        if small {
                            let big = url
                            if let expected, expected != (try big.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) { throw MediaError.mismatch }
                            url = try await Task.detached(priority: .utility) {
                                // Core Image tells a RAW by its name.
                                let named = big.deletingPathExtension().appendingPathExtension(file.ext)
                                try FileManager.default.moveItem(at: big, to: named)
                                defer { try? FileManager.default.removeItem(at: named) }
                                let copy = big.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".partial")
                                guard PhotoProxy.make(from: named, raw: file.isRaw, to: copy, pixels: PhotoProxy.videoPixels) != nil else { throw EditError.unreadable }
                                return copy
                            }.value
                        }
                        let shot = try await add(fileAt: url, name: small ? file.stem + ".JPG" : file.name, camera: source.camera,
                                                 source: .card, expectedBytes: small ? nil : expected ?? file.bytes,
                                                 cardKey: small ? smallKey : identity, cardGroup: source.group(file))
                        if let shot { completed.insert(shot.id) }
                        remaining.remove(identity)
                        bytes += shot?.files.first(where: { $0.cardKey == (small ? smallKey : identity) })?.bytes ?? 0
                        done += 1
                    } catch {
                        failed += 1
                        CameraLog.add("Media import \(file.name) failed: \(error.localizedDescription)")
                    }
                }
                UserDefaults.standard.set(Array(remaining), forKey: source.queueKey)
                let elapsed = max(Date().timeIntervalSince(start), 0.5)
                updateTransfer(done: done, failed: failed, bytesPerSecond: Double(bytes) / elapsed)
            }
            if alsoToPhotos {
                for shot in shots where completed.contains(shot.id) && !shot.inPhotos {
                    if (try? await saveToPhotos(shot)) != nil { savedShots.insert(shot.id) }
                }
            }
            var message = failed == 0 ? "\(done) files in Media" : "\(done) imported, \(failed) failed. Import again to retry."
            if alsoToPhotos { message += " · \(savedShots.count) to Photos" }
            endTransfer(message: message)
        }
    }

    /// One original. When the camera's link drops, waits for it to come back and goes on with the file.
    func original(_ file: CardFile, from source: CardSource, waiting: inout LinkWait) async throws -> (URL, Int64?) {
        var drops = 0
        while true {
            let link = source.link()
            do {
                return try await source.original(file)
            } catch {
                guard source.recovers, !Task.isCancelled, drops < LinkWait.drops,
                      await waiting.newLink(source, after: link) else { throw error }
                drops += 1
                CameraLog.add("Media import \(file.name): link is back, going on")
            }
        }
    }

    /// Photos picked from the iPhone library (for example after Sony Creators' App or Canon Camera
    /// Connect imported them). The original file is copied as it is, format kept.
    func importPicked(_ items: [PhotosPickerItem]) {
        guard !isImporting, !items.isEmpty else { return }
        beginTransfer("iPhone Photos", total: items.count)
        Task { @MainActor in
            var done = 0, failed = 0
            for item in items {
                do {
                    guard let picked = try await item.loadTransferable(type: PickedPhoto.self) else { throw MediaError.empty }
                    try await add(fileAt: picked.url, name: picked.name, camera: "iPhone Photos",
                                  source: .photos, byContent: true)
                    done += 1
                } catch {
                    failed += 1
                }
                updateTransfer(done: done, failed: failed, bytesPerSecond: 0)
            }
            endTransfer(message: failed == 0 ? "\(done) items in Media" : "\(done) imported, \(failed) failed")
        }
    }
}

/// A photo from the iPhone library as its original file (HEIC / JPEG / RAW / DNG kept as is).
struct PickedPhoto: Transferable {
    let url: URL
    let name: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in try copy(received.file) }
        // Clips too (copied straight away: the picker's file is gone after this call).
        FileRepresentation(importedContentType: .movie) { received in try copy(received.file) }
    }

    private static func copy(_ file: URL) throws -> PickedPhoto {
        let name = file.lastPathComponent
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".partial")
        try FileManager.default.copyItem(at: file, to: copy)
        return PickedPhoto(url: copy, name: name)
    }
}
