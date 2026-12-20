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

    @MainActor
    static func camera(_ slot: CameraSlot) -> CardSource {
        let model = slot.model
        return CardSource(id: slot.storageKey, camera: model.mediaCameraName,
                          detail: slot.entry?.detail ?? "Camera",
                          list: { try await model.listCard(limit: $0) },
                          thumbnail: { try await model.cardImage($0, thumbnail: true) },
                          original: { try await model.cardOriginal($0) })
    }

    /// A camera on the USB-C cable (or Lightning + camera adapter), read with ImageCaptureCore.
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
        return CardSource(id: "usb|" + found.id, camera: found.name,
                          detail: "\(found.brand?.rawValue ?? "Camera") · USB cable",
                          list: { try await reader.list(limit: $0) },
                          thumbnail: { try await reader.thumbnail($0) },
                          original: { try await reader.original($0) })
    }

    /// Screenshots and App Review: a card of rendered demo scenes.
    static let demo: CardSource = {
        let stems = (1285...1296).reversed().map { String(format: "DSC%05d", $0) }
        let files = stems.enumerated().flatMap { i, stem -> [CardFile] in
            // Every third shot is locked on the camera, like the Protect key would.
            let jpg = CardFile(path: "/demo/100MSDCF/\(stem).JPG", protected: i % 3 == 1)
            let raw = CardFile(path: "/demo/100MSDCF/\(stem).ARW", protected: i % 3 == 1)
            return i % 4 == 3 ? [jpg] : [raw, jpg]
        }
        func render(_ file: CardFile, scale: CGFloat) async -> Data {
            let focus = Double((Int(MediaLibrary.stem(of: file.name).suffix(2)) ?? 0) * 37 % 80) / 100 + 0.1
            return await MainActor.run {
                guard let cg = CameraModel.renderDemoScene(focus: focus, scale: scale) else { return Data() }
                return UIImage(cgImage: cg).jpegData(compressionQuality: 0.8) ?? Data()
            }
        }
        return CardSource(id: "demo", camera: "ILCE-7M4", detail: "Demo camera · card",
                          list: { _ in files },
                          thumbnail: { await render($0, scale: 0.5) },
                          original: { file in
                              let data = await render(file, scale: 2)
                              let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".partial")
                              try data.write(to: url)
                              return (url, Int64(data.count))
                          })
    }()
}

extension MediaLibrary {
    var isImporting: Bool { transfer.map { !$0.finished } ?? false }

    /// Copies the chosen card files into the library, one at a time (Live View keeps its share of
    /// the link). Runs on after the sheet closes; files already in the library are skipped, so a
    /// stopped import continues where it left off.
    func importCard(_ files: [CardFile], from source: CardSource, alsoToPhotos: Bool) {
        guard !isImporting, !files.isEmpty else { return }
        beginTransfer("\(source.camera) · Card", total: files.count)
        Task { @MainActor in
            var done = 0, failed = 0
            var bytes: Int64 = 0
            let start = Date()
            var savedShots = Set<MediaShot.ID>()
            for file in files {
                if Task.isCancelled { break }
                if contains(camera: source.camera, name: file.name) {
                    done += 1
                } else {
                    do {
                        let (url, expected) = try await source.original(file)
                        let shot = try await add(fileAt: url, name: file.name, camera: source.camera,
                                                 source: .card, expectedBytes: expected)
                        bytes += shot?.files.first(where: { $0.name == file.name })?.bytes ?? 0
                        done += 1
                    } catch {
                        failed += 1
                        CameraLog.add("Media import \(file.name) failed: \(error.localizedDescription)")
                    }
                }
                let elapsed = max(Date().timeIntervalSince(start), 0.5)
                updateTransfer(done: done, failed: failed, bytesPerSecond: Double(bytes) / elapsed)
            }
            if alsoToPhotos {
                let stems = Set(files.map { MediaLibrary.stem(of: $0.name) })
                for shot in shots where shot.camera == source.camera && stems.contains(shot.stem) && !shot.inPhotos {
                    if (try? await saveToPhotos(shot)) != nil { savedShots.insert(shot.id) }
                }
            }
            var message = failed == 0 ? "\(done) files in Media" : "\(done) imported, \(failed) failed. Import again to retry."
            if alsoToPhotos { message += " · \(savedShots.count) to Photos" }
            endTransfer(message: message)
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
