import SwiftUI
import CoreImage
import ImageIO

/// One timelapse as the app saw it, from Start to the end: an HD copy of every photo the camera sent,
/// ready to colour, and the time span to find the originals on the card.
@MainActor
@Observable
final class TimelapseSession: Identifiable {
    struct Info: Codable {
        var id = UUID()
        var camera = ""
        var started = Date()
        var ended: Date?
        /// The colours chosen for the video.
        var recipe: PhotoRecipe?
    }

    /// One line of `photos.jsonl`.
    struct Photo: Codable, Sendable {
        var file: String
        var name: String
        var data: PhotoFacts
    }

    private(set) var info: Info
    private(set) var count = 0
    let folder: URL
    nonisolated var id: URL { folder }

    var originals: URL { folder.appendingPathComponent("originals", isDirectory: true) }
    private var infoURL: URL { folder.appendingPathComponent("info.json") }
    private var listURL: URL { folder.appendingPathComponent("photos.jsonl") }

    init(in root: URL, camera: String) throws {
        let info = Info(camera: camera)
        self.info = info
        folder = root.appendingPathComponent(info.id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        save()
    }

    init?(folder: URL) {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("info.json")),
              let info = try? JSONDecoder().decode(Info.self, from: data) else { return nil }
        self.info = info
        self.folder = folder
        count = photos().count
    }

    func photos() -> [Photo] {
        guard let text = try? String(contentsOf: listURL, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        // The app may have been closed in the middle of the last line.
        return text.split(separator: "\n").compactMap { try? decoder.decode(Photo.self, from: Data($0.utf8)) }
    }

    func add(_ photo: Photo) {
        guard var line = try? JSONEncoder().encode(photo) else { return }
        line.append(0x0A)
        if let handle = try? FileHandle(forWritingTo: listURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        } else {
            try? line.write(to: listURL)
        }
        count += 1
    }

    func change(_ edit: (inout Info) -> Void) {
        edit(&info)
        save()
    }

    private func save() {
        try? JSONEncoder().encode(info).write(to: infoURL, options: .atomic)
    }
}

/// Keeps a `TimelapseSession` for every timelapse a box runs while a camera sends its photos.
@MainActor
@Observable
final class TimelapseLog {
    static let shared = TimelapseLog()

    /// Newest first.
    private(set) var sessions: [TimelapseSession] = []
    private(set) var running = false
    private let root: URL
    @ObservationIgnored private var open: TimelapseSession?
    @ObservationIgnored private weak var source: CameraModel?
    @ObservationIgnored private var queue: Task<Void, Never>?
    @ObservationIgnored private var waiting = 0

    nonisolated static let copyPixels = 1920
    /// Fewer photos are a test, not a timelapse.
    static let fewest = 10

    init(root: URL? = nil) {
        let base = DemoMode.launched ? FileManager.default.temporaryDirectory
            : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.root = root ?? base.appendingPathComponent(DemoMode.launched ? "TimelapsesDemo" : "Timelapses", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        // Hundreds of megabytes that the camera's card still has: not for the iCloud backup.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var folder = self.root
        try? folder.setResourceValues(values)
        let folders = (try? FileManager.default.contentsOfDirectory(at: self.root, includingPropertiesForKeys: nil)) ?? []
        sessions = folders.compactMap(TimelapseSession.init(folder:)).sorted { $0.info.started > $1.info.started }
    }

    /// Those worth showing.
    var finished: [TimelapseSession] { sessions.filter { $0 !== open && $0.count >= Self.fewest } }
    var last: TimelapseSession? { finished.first }

    /// The box started or stopped. A pause belongs to the timelapse.
    func boxRuns(_ runs: Bool) {
        guard runs != running else { return }
        running = runs
        if !runs { close() }
    }

    private func close() {
        let session = open
        open = nil
        source = nil
        // The last photos may still be on their way into the folder.
        let queue = queue
        Task {
            await queue?.value
            guard let session, session !== open else { return }
            if session.count < Self.fewest { remove(session) } else { session.change { $0.ended = Date() } }
        }
    }

    /// Every new photo of any camera comes by here.
    func take(_ data: Data, name: String, from camera: CameraModel) {
        // Slower than the photos arrive: miss one rather than fill the memory.
        guard running, waiting < 5, source == nil || source === camera, let session = session(for: camera) else { return }
        waiting += 1
        let file = String(format: "%06d.jpg", session.count + waiting)
        let out = session.folder.appendingPathComponent(file)
        queue = Task { [queue] in
            await queue?.value
            let facts = await Task.detached(priority: .utility) { PhotoProxy.make(from: data, to: out, pixels: Self.copyPixels) }.value
            waiting -= 1
            if let facts { session.add(.init(file: file, name: name, data: facts)) }
        }
    }

    private func session(for camera: CameraModel) -> TimelapseSession? {
        if let open { return open }
        source = camera
        // The app was closed meanwhile and the box went on: same timelapse.
        if let last = sessions.first, last.info.ended == nil, last.info.camera == camera.mediaCameraName,
           let touched = try? last.folder.appendingPathComponent("photos.jsonl").resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
           Date().timeIntervalSince(touched) < 3600 {
            open = last
            return last
        }
        guard let new = try? TimelapseSession(in: root, camera: camera.mediaCameraName) else { return nil }
        sessions.insert(new, at: 0)
        open = new
        CameraLog.add("Timelapse log: started")
        return new
    }

    func remove(_ session: TimelapseSession) {
        try? FileManager.default.removeItem(at: session.folder)
        sessions.removeAll { $0 === session }
    }

    /// Demo: a sunset of 48 photos in 1/3 stop steps.
    func addDemo() async {
        guard sessions.isEmpty, let scene = CameraModel.renderDemoScene(focus: 0.42, scale: 2),
              let session = try? TimelapseSession(in: root, camera: "ILCE-7M4") else { return }
        let base = CIImage(cgImage: scene)
        for i in 0..<48 {
            let light = -Double(i % 6) * 0.12
            let out = session.folder.appendingPathComponent(String(format: "%06d.jpg", i + 1))
            let facts = await Task.detached(priority: .utility) { () -> PhotoFacts? in
                let dimmed = base.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: light])
                guard let cg = PhotoRenderer.cgImage(dimmed), let jpeg = UIImage(cgImage: cg).jpegData(compressionQuality: 0.8) else { return nil }
                return PhotoProxy.make(from: jpeg, to: out, pixels: 720)
            }.value
            if let facts { session.add(.init(file: out.lastPathComponent, name: out.lastPathComponent, data: facts)) }
        }
        session.change { $0.ended = Date() }
        sessions.insert(session, at: 0)
    }
}

/// What a video needs to know about a photo.
struct PhotoFacts: Codable, Sendable {
    /// Brightness in stops, as `PhotoMeter` measures it.
    var level = 0.0
    var shutter: Double?
    var iso: Double?
    /// "2026:12:25 18:03:11.250", the camera's own clock.
    var taken = ""
    /// "+08:00" when the camera writes it.
    var zone: String?
    var width = 0.0
    var height = 0.0

    var exposure: ExposureRamp.Exposure? {
        guard let shutter, let iso else { return nil }
        return .init(shutter: shutter, iso: iso)
    }

    /// Without a zone the camera is taken to show the iPhone's time.
    var date: Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        f.timeZone = TimeZone(secondsFromGMT: Self.seconds(zone)) ?? .current
        return f.date(from: String(taken.prefix(19)))
    }

    static func seconds(_ zone: String?) -> Int {
        guard let zone, zone.count == 6, let h = Int(zone.dropFirst().prefix(2)), let m = Int(zone.suffix(2)) else {
            return TimeZone.current.secondsFromGMT()
        }
        return (zone.hasPrefix("-") ? -1 : 1) * (h * 3600 + m * 60)
    }
}

extension PhotoFacts {
    init(_ source: CGImageSource) {
        let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let exif = info?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let exposure = PhotoMeter.exposure(exif)
        shutter = exposure?.shutter
        iso = exposure?.iso
        taken = exif?[kCGImagePropertyExifDateTimeOriginal] as? String ?? ""
        if !taken.isEmpty, let part = exif?[kCGImagePropertyExifSubsecTimeOriginal] as? String { taken += "." + part }
        zone = exif?[kCGImagePropertyExifOffsetTimeOriginal] as? String
        width = (info?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
        height = (info?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
        if ((info?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) > 4 { swap(&width, &height) }
    }
}

/// Small copies for the screen, and 4K copies for a video: a night's photos in full size would fill the
/// iPhone, and a RAW takes too long to develop while one looks at it.
enum PhotoProxy {
    static let videoPixels = 3840

    /// Writes the copy and measures it. nil = no picture. The facts name the size of the copy.
    static func make(from data: Data, to out: URL, pixels: Int) -> PhotoFacts? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return autoreleasepool { make(source, image: small(source, pixels), to: out) }
    }

    static func make(from file: URL, raw: Bool, to out: URL, pixels: Int) -> PhotoFacts? {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
            // A RAW is developed as the export does it, not taken from the preview inside.
            let image = raw ? PhotoRenderer.source(file, raw: true, maxPixels: pixels).flatMap(PhotoRenderer.cgImage) : small(source, pixels)
            return make(source, image: image, to: out)
        }
    }

    private static func small(_ source: CGImageSource, _ pixels: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels] as CFDictionary)
    }

    private static func make(_ source: CGImageSource, image: CGImage?, to out: URL) -> PhotoFacts? {
        guard let image, let reading = PhotoMeter.read(image),
              let target = CGImageDestinationCreateWithURL(out as CFURL, "public.jpeg" as CFString, 1, nil) else { return nil }
        var facts = PhotoFacts(source)
        facts.level = reading.level
        facts.width = Double(image.width)
        facts.height = Double(image.height)
        // The copy keeps the camera's time and exposure, so it can be read again by itself.
        var kept: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.9]
        let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        if let exif = info?[kCGImagePropertyExifDictionary] { kept[kCGImagePropertyExifDictionary] = exif }
        CGImageDestinationAddImage(target, image, kept as CFDictionary)
        return CGImageDestinationFinalize(target) ? facts : nil
    }
}

extension CardFile {
    /// When it was taken. `zone`: the camera's offset from UTC, for cards that give the camera's own clock.
    func taken(zone: Int) -> Date? {
        // Sony: "created-modified" in ms UTC.
        if let ms = stamp.split(separator: "-").first.flatMap({ Double($0) }), ms > 1e11, ms < 1e14 { return Date(timeIntervalSince1970: ms / 1000) }
        // USB: seconds.
        if let s = Double(stamp), s > 1e8, s < 1e11 { return Date(timeIntervalSince1970: s) }
        // PTP: "20261225T180311". A formatter makes a year 2000 of an empty text.
        guard stamp.count >= 15 else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd'T'HHmmss"
        f.timeZone = TimeZone(secondsFromGMT: zone)
        return f.date(from: String(stamp.prefix(15)))
    }
}

/// Finds the originals of a logged timelapse on the camera's card.
@MainActor
enum TimelapseOriginals {
    enum Problem: LocalizedError {
        case noCamera, notFound
        var errorDescription: String? {
            switch self {
            case .noCamera: return "Connect the camera for 4K, or choose 1080p."
            case .notFound: return "The originals are not on the card. Choose 1080p."
            }
        }
    }

    /// The files of the timelapse, oldest first, one per shot: the JPEG, or the RAW when there is none.
    static func find(_ photos: [TimelapseSession.Photo], in sources: [CardSource]) async throws -> (CardSource, [CardFile]) {
        guard !sources.isEmpty else { throw Problem.noCamera }
        let zone = PhotoFacts.seconds(photos.first?.data.zone)
        let dates = photos.compactMap(\.data.date)
        guard let first = dates.min(), let last = dates.max() else { throw Problem.notFound }
        // The card's time is when the file was made: after a long exposure and its noise reduction.
        let span = first.addingTimeInterval(-2)...last.addingTimeInterval(65)
        let names = Set(photos.map { MediaLibrary.stem(of: $0.name) })
        var best: (CardSource, [CardFile])?, problem: Error?
        for source in sources {
            var found: [CardFile] = []
            do {
                let pages = source.pages()
                var newestFirst: Bool?
                while true {
                    try Task.checkCancellation()
                    let page = try await pages.next()
                    let times = page.files.compactMap { $0.taken(zone: zone) }
                    if newestFirst == nil, let a = times.first, let b = times.last, a != b { newestFirst = a > b }
                    // Canon sends the photos under their card names, Sony without.
                    found += page.files.filter { file in names.contains(file.stem) || file.taken(zone: zone).map(span.contains) ?? false }
                    if !page.more { break }
                    if newestFirst == true, let oldest = times.min(), oldest < span.lowerBound { break }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                problem = error
            }
            if found.count > best?.1.count ?? 0 { best = (source, found) }
        }
        guard let (source, files) = best else { throw problem ?? Problem.notFound }
        return (source, pick(files, zone: zone))
    }

    static func pick(_ files: [CardFile], zone: Int) -> [CardFile] {
        Dictionary(grouping: files.filter { $0.isJPEG || $0.isRaw }, by: \.group).values
            .compactMap { shot in shot.first(where: \.isJPEG) ?? shot.first }
            .sorted {
                let a = $0.taken(zone: zone) ?? .distantPast, b = $1.taken(zone: zone) ?? .distantPast
                return a == b ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : a < b
            }
    }

    /// Copies them as 4K pictures, one at a time. Those of an earlier try are kept, so it goes on where it stopped.
    static func copy(_ files: [CardFile], from source: CardSource, to folder: URL,
                     progress: (Int) -> Void) async throws -> [(CardFile, URL, PhotoFacts)] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var out: [(CardFile, URL, PhotoFacts)] = [], waiting = LinkWait()
        for (n, file) in files.enumerated() {
            try Task.checkCancellation()
            let small = folder.appendingPathComponent(CardCache.key(file.identity) + ".jpg")
            var facts = await Task.detached { PhotoProxy.facts(of: small) }.value
            if facts == nil {
                let (big, size) = try await MediaLibrary.shared.original(file, from: source, waiting: &waiting)
                defer { try? FileManager.default.removeItem(at: big) }
                let raw = file.isRaw
                facts = try await Task.detached(priority: .userInitiated) { () throws -> PhotoFacts? in
                    if let size, try big.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init) != size { throw MediaError.mismatch }
                    // Core Image tells a RAW by its name.
                    let named = big.deletingPathExtension().appendingPathExtension(file.ext)
                    try FileManager.default.moveItem(at: big, to: named)
                    defer { try? FileManager.default.removeItem(at: named) }
                    let half = small.appendingPathExtension("partial")
                    guard let facts = PhotoProxy.make(from: named, raw: raw, to: half, pixels: PhotoProxy.videoPixels) else { return nil }
                    try FileManager.default.moveItem(at: half, to: small)
                    return facts
                }.value
            }
            if let facts { out.append((file, small, facts)) }
            progress(n + 1)
        }
        return out
    }
}

extension PhotoProxy {
    /// Of a copy made earlier.
    static func facts(of copy: URL) -> PhotoFacts? {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(copy as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let reading = PhotoMeter.read(source) else { return nil }
            var facts = PhotoFacts(source)
            facts.level = reading.level
            return facts
        }
    }
}
