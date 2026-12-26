import SwiftUI
import Photos
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

/// One file of a shot as stored in the app (the camera's bytes, unchanged).
struct MediaFile: Codable, Hashable, Identifiable {
    /// Name on the camera ("DSC01284.ARW").
    var name: String
    /// File name inside the library folder (unique).
    var storedName: String
    var bytes: Int64
    var sha256: String
    var inPhotos = false
    /// Identity on the camera's card (storage, folder, name, size, date), nil for other sources.
    var cardKey: String?

    var id: String { storedName }
    var ext: String { (name as NSString).pathExtension.uppercased() }
    var isRaw: Bool { MediaFile.rawExtensions.contains(ext) }
    var isVideo: Bool { MediaFile.videoExtensions.contains(ext) }
    static let videoExtensions: Set<String> = ["MP4", "MOV", "M4V"]
    static let rawExtensions: Set<String> = ["ARW", "CR3", "CR2", "NEF", "RAF", "DNG", "ORF", "RW2", "SRW"]
}

/// One press of the shutter: usually a JPEG, a RAW or both (same name stem, same camera).
struct MediaShot: Codable, Hashable, Identifiable {
    enum Source: String, Codable { case camera, card, photos, demo, edited, ftp }

    var id = UUID()
    /// Camera name as reported ("ILCE-7M4", "Canon EOS R6m2"), or "iPhone Photos".
    var camera: String
    var source: Source
    /// "DSC01284": shots with the same camera and stem are one shot.
    var stem: String
    /// When it arrived in the app (camera EXIF dates are kept inside the files).
    var date: Date
    var files: [MediaFile]
    /// The look and adjustments the person set in the editor (the files stay as the camera wrote them).
    var edit: PhotoRecipe?
    /// For an exported edit: the shot it was made from.
    var parentID: UUID?

    /// Name to show: the camera's file stem ("DSC01284").
    var title: String { String(stem.split(separator: "#").first ?? Substring(stem)) }
    var hasRaw: Bool { files.contains { $0.isRaw } }
    var hasJPEG: Bool { files.contains { !$0.isRaw && !$0.isVideo } }
    var isVideo: Bool { files.contains(where: \.isVideo) }
    var inPhotos: Bool { !files.isEmpty && files.allSatisfy(\.inPhotos) }
    var bytes: Int64 { files.reduce(0) { $0 + $1.bytes } }
    /// "RAW+JPG", "ARW", "JPG" for the tile badge.
    var badge: String {
        let raws = files.filter(\.isRaw).map(\.ext)
        let others = files.filter { !$0.isRaw }.map { $0.ext == "JPEG" ? "JPG" : $0.ext }
        switch (raws.first, others.first) {
        case let (r?, o?): return "\(r)+\(o)"
        case let (r?, nil): return r
        case let (nil, o?): return o
        default: return ""
        }
    }
    /// The file to show: the JPEG when there is one (fast), else the RAW's embedded preview.
    /// Changes when the picture to show does: another file, or another edit.
    var look: String { "\(previewFile?.storedName ?? "") \(edit?.hashValue ?? 0)" }
    var previewFile: MediaFile? { files.first { !$0.isRaw } ?? files.first }
}

/// A batch being copied into the library: what the transfer strip shows.
struct MediaTransfer: Equatable {
    var title: String
    var done: Int
    var total: Int
    var failed = 0
    var bytesPerSecond: Double = 0
    var finished = false
    var message: String?
}

enum MediaError: LocalizedError {
    case empty, mismatch, noAccess
    var errorDescription: String? {
        switch self {
        case .empty: return "The camera sent an empty file."
        case .mismatch: return "The file changed while it was copied. Try again."
        case .noAccess: return "Allow Photos access in Settings › Geopix."
        }
    }
}

/// The photos copied into the app: files in Documents/Geopix Media (visible in the Files app) plus a
/// manifest. A file is written as `.partial`, checked (size + SHA-256), moved into place, and only
/// then added to the manifest, so a crash never leaves a half file that looks complete.
@MainActor
@Observable
final class MediaLibrary {
    static let shared = MediaLibrary()

    private(set) var shots: [MediaShot] = []
    private(set) var transfer: MediaTransfer?
    let folder: URL
    private var manifestURL: URL { folder.appendingPathComponent(".manifest.json") }
    @ObservationIgnored private var thumbCache = NSCache<NSString, UIImage>()

    /// `folder` nil = the real library (the demo uses a throwaway one so it never touches real photos).
    init(folder: URL? = nil) {
        if let folder {
            self.folder = folder
        } else if DemoMode.launched {
            self.folder = FileManager.default.temporaryDirectory.appendingPathComponent("GeopixMediaDemo", isDirectory: true)
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            self.folder = docs.appendingPathComponent("Geopix Media", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
        load()
        if folder == nil, DemoMode.launched {
            if shots.isEmpty { addDemoShots() }
            // The clip is written in the background; a launch that ended before it finished retries.
            if !shots.contains(where: \.isVideo) { addDemoClip() }
            if UserDefaults.standard.bool(forKey: "demoTransfer") {
                transfer = MediaTransfer(title: "ILCE-7M4 · Card", done: 31, total: 50, bytesPerSecond: 18_400_000)
            }
        }
    }

    // MARK: Reading

    var totalBytes: Int64 { shots.reduce(0) { $0 + $1.bytes } }

    func url(of file: MediaFile) -> URL { folder.appendingPathComponent(file.storedName) }

    /// True when this camera file is already in the library (same camera, same name).
    func contains(camera: String, name: String) -> Bool {
        let stem = Self.stem(of: name)
        return shots.contains { $0.camera == camera && $0.stem == stem && $0.files.contains { $0.name == name } }
    }

    /// Downsampled image for a tile or the detail view (ImageIO, orientation applied, cached).
    func image(for shot: MediaShot, maxPixels: Int) async -> UIImage? {
        guard let file = shot.previewFile else { return nil }
        let key = "\(file.storedName)#\(maxPixels)" as NSString
        if let hit = thumbCache.object(forKey: key) { return hit }
        let url = url(of: file)
        let image: UIImage?
        if file.isVideo {
            image = await Self.videoFrame(url, maxPixels: maxPixels)
        } else {
            image = await Task.detached(priority: .utility) { Self.downsample(url, maxPixels: maxPixels) }.value
        }
        if let image { thumbCache.setObject(image, forKey: key) }
        return image
    }

    /// The photo as edited, for the Library. Videos and photos without an edit come as they are.
    func edited(_ shot: MediaShot, maxPixels: Int) async -> UIImage? {
        guard let edit = shot.edit, !shot.isVideo, let file = Self.edited(shot, edit) else { return await image(for: shot, maxPixels: maxPixels) }
        let key = "\(file.storedName)#\(maxPixels)#\(edit.hashValue)" as NSString
        if let hit = thumbCache.object(forKey: key) { return hit }
        let url = url(of: file), raw = file.isRaw
        let cube = await LookStore.shared.cube(for: edit.look)
        guard !Task.isCancelled else { return nil }
        let drawn = await Self.pen.draw(url, raw: raw, edit, cube, maxPixels)
        if let drawn { thumbCache.setObject(drawn, forKey: key) }
        if drawn == nil, !Task.isCancelled { return await image(for: shot, maxPixels: maxPixels) }
        return drawn
    }

    private static func edited(_ shot: MediaShot, _ edit: PhotoRecipe) -> MediaFile? {
        (edit.useRaw ? shot.files.first(where: \.isRaw) : nil) ?? shot.previewFile
    }

    /// One picture at a time, so that a page full of edited photos does not fill the memory.
    private actor Pen {
        func draw(_ url: URL, raw: Bool, _ edit: PhotoRecipe, _ cube: LUTCube?, _ maxPixels: Int) -> UIImage? {
            guard !Task.isCancelled else { return nil }
            return autoreleasepool {
                guard let photo = PhotoRenderer.source(url, raw: raw, maxPixels: maxPixels, develop: edit.develop) else { return nil }
                let shrink = PhotoRenderer.shrink(photo, of: url, raw: raw)
                return PhotoRenderer.cgImage(PhotoRenderer.apply(edit, to: photo, cube: cube, shrink: shrink)).map(UIImage.init(cgImage:))
            }
        }
    }
    private static let pen = Pen()

    nonisolated static func downsample(_ url: URL, maxPixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    // MARK: Adding

    /// Adds bytes the camera sent (a shot pulled after the shutter, a card file).
    @discardableResult
    func add(data: Data, name: String, camera: String, source: MediaShot.Source) async throws -> MediaShot? {
        guard !data.isEmpty else { throw MediaError.empty }
        let tmp = folder.appendingPathComponent(UUID().uuidString + ".partial")
        try data.write(to: tmp)
        return try await add(fileAt: tmp, name: name, camera: camera, source: source, expectedBytes: Int64(data.count))
    }

    /// Moves a downloaded file into the library. `tmp` is consumed (moved or deleted).
    @discardableResult
    /// `byContent`: duplicates are found by SHA-256 instead of by name (iPhone Photos picks, whose
    /// names are not unique), and the file becomes its own shot.
    func add(fileAt tmp: URL, name: String, camera: String, source: MediaShot.Source,
             expectedBytes: Int64? = nil, byContent: Bool = false,
             cardKey: String? = nil, cardGroup: String? = nil) async throws -> MediaShot? {
        let fm = FileManager.default
        defer { try? fm.removeItem(at: tmp) }
        if cardKey == nil, !byContent, contains(camera: camera, name: name) { return nil }
        let (bytes, hash) = try await Task.detached(priority: .utility) { try Self.digest(tmp) }.value
        guard bytes > 0 else { throw MediaError.empty }
        if let expectedBytes, expectedBytes != bytes { throw MediaError.mismatch }
        // Another copy of the same file may have finished while this one was being checked.
        if let cardKey {
            // Identical bytes under the same name are never stored twice: imported before card keys
            // existed, over the other link (WiFi / USB), or backed up to both card slots.
            for i in shots.indices where shots[i].camera == camera {
                guard let j = shots[i].files.firstIndex(where: { $0.sha256 == hash && $0.name == name }) else { continue }
                if shots[i].files[j].cardKey == nil {
                    shots[i].files[j].cardKey = cardKey
                    save()
                }
                return shots[i]
            }
        } else if byContent {
            if shots.contains(where: { $0.files.contains { $0.sha256 == hash } }) { return nil }
        } else if contains(camera: camera, name: name) {
            return nil
        }

        let ext = (name as NSString).pathExtension
        var stored = UUID().uuidString
        if !ext.isEmpty { stored += "." + ext }
        let dest = folder.appendingPathComponent(stored)
        try fm.moveItem(at: tmp, to: dest)
        let file = MediaFile(name: name, storedName: stored, bytes: bytes, sha256: hash, cardKey: cardKey)

        var stem = cardGroup ?? (byContent ? Self.stem(of: name) + "#" + String(hash.prefix(12)) : Self.stem(of: name))
        if cardKey != nil, shots.contains(where: { $0.camera == camera && $0.stem == stem && $0.files.contains { $0.name == name } }) {
            stem += "#" + String(hash.prefix(12))
        }
        let shot: MediaShot
        if let i = shots.firstIndex(where: { $0.camera == camera && $0.stem == stem }) {
            shots[i].files.append(file)
            shots[i].files.sort { $0.isRaw && !$1.isRaw }
            shot = shots[i]
        } else {
            shot = MediaShot(camera: camera, source: source, stem: stem, date: Date(), files: [file])
            shots.insert(shot, at: 0)
        }
        save()
        return shot
    }

    /// Size and SHA-256 of a file, read in 256 KB chunks (big RAW files never sit in memory).
    nonisolated static func digest(_ url: URL) throws -> (Int64, String) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var count: Int64 = 0
        while let chunk = try handle.read(upToCount: 262_144), !chunk.isEmpty {
            hasher.update(data: chunk)
            count += Int64(chunk.count)
        }
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (count, hex)
    }

    nonisolated static func stem(of name: String) -> String {
        ((name as NSString).lastPathComponent as NSString).deletingPathExtension.uppercased()
    }

    // MARK: Transfer strip

    func beginTransfer(_ title: String, total: Int) {
        transfer = MediaTransfer(title: title, done: 0, total: total)
    }

    func updateTransfer(done: Int, failed: Int, bytesPerSecond: Double) {
        guard var t = transfer else { return }
        t.done = done
        t.failed = failed
        t.bytesPerSecond = bytesPerSecond
        transfer = t
    }

    func endTransfer(message: String?) {
        guard var t = transfer else { return }
        t.finished = true
        t.message = message
        transfer = t
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if self?.transfer?.finished == true { self?.transfer = nil }
        }
    }

    // MARK: Export and removal

    /// Adds an exported file to iPhone Photos under its own name.
    nonisolated static func addToPhotos(_ file: URL, video: Bool) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw MediaError.noAccess }
        try await PHPhotoLibrary.shared().performChanges {
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = file.lastPathComponent
            PHAssetCreationRequest.forAsset().addResource(with: video ? .video : .photo, fileURL: file, options: options)
        }
    }

    /// Copies a shot into iPhone Photos (add-only permission). A RAW+JPEG pair becomes one photo with
    /// the RAW attached, like the Camera app's RAW+JPEG. The app keeps its own copy.
    func saveToPhotos(_ shot: MediaShot) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw MediaError.noAccess }
        let jpeg = shot.files.first { !$0.isRaw }
        let raw = shot.files.first { $0.isRaw }
        let jpegURL = jpeg.map(url(of:))
        let rawURL = raw.map(url(of:))
        let videoURL = shot.files.first(where: \.isVideo).map(url(of:))
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.shouldMoveFile = false
            if let videoURL {
                request.addResource(with: .video, fileURL: videoURL, options: options)
            } else if let jpegURL {
                request.addResource(with: .photo, fileURL: jpegURL, options: options)
                if let rawURL { request.addResource(with: .alternatePhoto, fileURL: rawURL, options: options) }
            } else if let rawURL {
                request.addResource(with: .photo, fileURL: rawURL, options: options)
            }
        }
        if let i = shots.firstIndex(where: { $0.id == shot.id }) {
            for j in shots[i].files.indices { shots[i].files[j].inPhotos = true }
            save()
        }
    }

    /// Deletes the app's copy only (never anything on the camera or in Photos).
    func remove(_ ids: Set<MediaShot.ID>) {
        for shot in shots where ids.contains(shot.id) {
            for file in shot.files { try? FileManager.default.removeItem(at: url(of: file)) }
        }
        shots.removeAll { ids.contains($0.id) }
        save()
    }

    struct EditChange {
        let id: MediaShot.ID
        let before: PhotoRecipe?
        let after: PhotoRecipe?
    }

    /// Persist once, and only publish the new state after the atomic write succeeds.
    func pasteGlobal(_ copied: PhotoRecipe, to ids: Set<MediaShot.ID>) throws -> [EditChange] {
        var next = shots
        var changes = [EditChange]()
        for i in next.indices where ids.contains(next[i].id) && !next[i].isVideo {
            let shot = next[i]
            let raw = shot.hasRaw && (!shot.hasJPEG || (shot.edit?.useRaw ?? copied.useRaw))
            var pasted = copied.forPaste(raw: raw)
            pasted.regions = shot.edit?.regions ?? [:]
            pasted.gradients = shot.edit?.gradients ?? []
            let value: PhotoRecipe? = pasted.isNeutral && !raw ? nil : pasted
            guard shot.edit != value else { continue }
            changes.append(EditChange(id:shot.id,before:shot.edit,after:value))
            next[i].edit = value
        }
        if !changes.isEmpty {
            try JSONEncoder().encode(next).write(to: manifestURL,options:.atomic)
            shots = next
        }
        return changes
    }

    func undoPaste(_ changes: [EditChange]) throws -> Int {
        var next = shots
        let byID = Dictionary(uniqueKeysWithValues: changes.map { ($0.id,$0) })
        var count = 0
        for i in next.indices {
            guard let change = byID[next[i].id], next[i].edit == change.after else { continue }
            next[i].edit = change.before
            count += 1
        }
        if count > 0 {
            try JSONEncoder().encode(next).write(to:manifestURL,options:.atomic)
            shots = next
        }
        return count
    }

    /// Changes one shot's entry in the manifest.
    func updateShot(_ id: MediaShot.ID, _ change: (inout MediaShot) -> Void) {
        guard let i = shots.firstIndex(where: { $0.id == id }) else { return }
        change(&shots[i])
        save()
    }

    // MARK: Manifest

    private func load() {
        let fm = FileManager.default
        if let data = try? Data(contentsOf: manifestURL),
           let list = try? JSONDecoder().decode([MediaShot].self, from: data) {
            shots = list
        }
        // Reconcile with the files really there: drop entries whose file is gone (deleted in the
        // Files app), throw away half-written files, and keep unknown files aside, never overwritten.
        var known = Set<String>()
        var changed = false
        for i in shots.indices.reversed() {
            let before = shots[i].files.count
            shots[i].files.removeAll { !fm.fileExists(atPath: url(of: $0).path) }
            if shots[i].files.count != before { changed = true }
            if shots[i].files.isEmpty { shots.remove(at: i) } else { known.formUnion(shots[i].files.map(\.storedName)) }
        }
        let names = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where !name.hasPrefix(".") && !known.contains(name) {
            let path = folder.appendingPathComponent(name)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path.path, isDirectory: &isDir), !isDir.boolValue else { continue }
            if name.hasSuffix(".partial") {
                try? fm.removeItem(at: path)
            } else {
                let aside = folder.appendingPathComponent("Unlisted", isDirectory: true)
                try? fm.createDirectory(at: aside, withIntermediateDirectories: true)
                try? fm.moveItem(at: path, to: aside.appendingPathComponent(name))
            }
        }
        if changed { save() }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(shots) else { return }
        try? data.write(to: manifestURL, options: .atomic)
    }

    // MARK: Demo

    /// Demo library for screenshots and App Review: rendered scenes from the demo lens.
    private func addDemoShots() {
        let plan: [(String, String, Double, Bool, Bool)] = [
            ("ILCE-7M4", "DSC01284", 0.42, true, false), ("ILCE-7M4", "DSC01283", 0.24, true, false),
            ("ILCE-7M4", "DSC01282", 0.62, true, false), ("ILCE-7M4", "DSC01281", 0.80, false, false),
            ("ILCE-7M4", "DSC01280", 0.33, true, false), ("ILCE-7M4", "DSC01279", 0.55, false, false),
            ("Canon EOS R6m2", "IMG_0642", 0.50, true, true), ("Canon EOS R6m2", "IMG_0641", 0.15, false, true),
            ("Canon EOS R6m2", "IMG_0640", 0.70, false, true),
        ]
        var date = Date()
        var made: [MediaShot] = []
        for (camera, stem, focus, raw, inPhotos) in plan {
            guard let cg = CameraModel.renderDemoScene(focus: focus, scale: 2),
                  let jpeg = UIImage(cgImage: cg).jpegData(compressionQuality: 0.85) else { continue }
            var files: [MediaFile] = []
            let jpgName = UUID().uuidString + ".JPG"
            guard (try? jpeg.write(to: folder.appendingPathComponent(jpgName))) != nil else { continue }
            files.append(MediaFile(name: stem + ".JPG", storedName: jpgName, bytes: Int64(jpeg.count), sha256: "", inPhotos: inPhotos))
            if raw {
                let ext = camera.hasPrefix("Canon") ? "CR3" : "ARW"
                let rawName = UUID().uuidString + "." + ext
                guard (try? jpeg.write(to: folder.appendingPathComponent(rawName))) != nil else { continue }
                files.insert(MediaFile(name: "\(stem).\(ext)", storedName: rawName, bytes: Int64(jpeg.count) * 4, sha256: "", inPhotos: inPhotos), at: 0)
            }
            made.append(MediaShot(camera: camera, source: .demo, stem: stem, date: date, files: files))
            date = date.addingTimeInterval(camera.hasPrefix("Canon") ? -90_000 : -40)
        }
        shots = made
        save()
    }

    /// One clip, for the video editor's screenshots and test.
    private func addDemoClip() {
        let clip = folder.appendingPathComponent(UUID().uuidString + ".MP4")
        Task { @MainActor in
            guard await DemoVideo.make(at: clip),
                  let size = (try? FileManager.default.attributesOfItem(atPath: clip.path)[.size] as? Int64) ?? nil else { return }
            let file = MediaFile(name: "C0042.MP4", storedName: clip.lastPathComponent, bytes: size, sha256: "")
            shots.insert(MediaShot(camera: "ILCE-7M4", source: .demo, stem: "C0042", date: Date(), files: [file]), at: 0)
            save()
        }
    }
}


@MainActor
@Observable
final class PhotoClipboard {
    static let shared = PhotoClipboard()
    var recipe: PhotoRecipe?
}
