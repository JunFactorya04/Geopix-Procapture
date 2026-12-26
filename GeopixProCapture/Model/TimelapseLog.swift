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
        /// The box's own count of photos, as last heard.
        var shots: Int?
        /// The box said it was over, but not how many photos it took meanwhile.
        var endUnknown: Bool?
        var focusTimes: [Date]?
        var syncFormat: String?
        var cameraID: String?
        var needsSync: Bool?
        var imported: [UUID]?
        var firstEXIF: String?
        var lastEXIF: String?
    }

    /// One line of `photos.jsonl`.
    struct Photo: Codable, Sendable {
        var file: String
        var name: String
        var data: PhotoFacts
        /// The box's count when the photo came in: tells how many the app missed.
        var n: Int?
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

    /// Enough for a video. The box counts too: the camera's card has what the app missed.
    var isWorthKeeping: Bool {
        (info.syncFormat != nil && count >= 2) || count >= TimelapseLog.fewest || count >= 3 && (info.shots ?? 0) >= TimelapseLog.fewest
    }

    /// Where this timelapse goes on before and after the photos the app got.
    var missed: TimelapseOriginals.Missed {
        let photos = photos()
        let after: Int? = if info.ended == nil || info.endUnknown == true { nil }
            else if let shots = info.shots, let n = photos.last?.n { max(shots - n, 0) } else { 0 }
        return .init(before: max((photos.first?.n ?? 1) - 1, 0), after: after)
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
    @ObservationIgnored weak var liveRig: CameraRig?
    private let root: URL
    private var open: TimelapseSession?
    var currentSession: TimelapseSession? { open }
    @ObservationIgnored private weak var source: CameraModel?
    @ObservationIgnored private var queue: Task<Void, Never>?
    @ObservationIgnored private var waiting = 0
    /// The box's count of photos in this timelapse, and when it last changed.
    @ObservationIgnored private var shots: Int?
    @ObservationIgnored private var counted = Date()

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

    /// Those worth showing, with the one still running: out of the box's reach nobody says that it is over.
    var finished: [TimelapseSession] { sessions.filter(\.isWorthKeeping) }
    var last: TimelapseSession? { finished.first }

    /// The box started, stopped or counted another photo. A pause belongs to the timelapse.
    func boxRuns(_ runs: Bool, shots n: Int? = nil) {
        let known = shots
        if running, let n, let known, n < known {
            if runs {
                // Another timelapse began while the box was out of reach.
                close(endUnknown: Date().timeIntervalSince(counted) > 90)
            } else {
                // Some count is lost at the end. Heard at once, the last one still holds.
                running = false
                shots = nil
                return close(endUnknown: Date().timeIntervalSince(counted) > 90)
            }
        }
        if let n, n != known {
            shots = n
            counted = Date()
            if running || runs { open?.change { $0.shots = n } }
        }
        guard runs != running else { return }
        running = runs
        if !runs {
            shots = nil
            // No word from the box itself: it may go on.
            close(endUnknown: n == nil && known != nil)
        }
    }

    private func close(endUnknown: Bool = false) {
        let session = open
        open = nil
        source = nil
        // The last photos may still be on their way into the folder.
        let queue = queue
        Task {
            await queue?.value
            guard let session, session !== open else { return }
            if session.isWorthKeeping {
                let stamps = session.photos().map(\.data.taken).filter { !$0.isEmpty }
                session.change {
                    $0.firstEXIF = stamps.min()
                    $0.lastEXIF = stamps.max()
                    $0.needsSync = !endUnknown && $0.syncFormat != nil
                    $0.ended = Date()
                    $0.endUnknown = endUnknown
                }
            } else {
                remove(session)
            }
        }
    }

    /// Every new photo of any camera comes by here.
    func take(_ data: Data, name: String, from camera: CameraModel) {
        // Slower than the photos arrive: miss one rather than fill the memory.
        guard running, waiting < 5, source == nil || source === camera, let session = session(for: camera) else { return }
        if let rig = liveRig, rig.ramps.contains(where: { $0.camera === camera && $0.phase == .focusing }) {
            if let image = CGImageSourceCreateWithData(data as CFData,nil), let date = PhotoFacts(image).date {
                session.change { $0.focusTimes = ($0.focusTimes ?? []) + [date] }
            }
            return
        }
        waiting += 1
        let file = UUID().uuidString + ".jpg"
        let out = session.folder.appendingPathComponent(file), n = shots
        queue = Task { [queue] in
            await queue?.value
            let facts = await Task.detached(priority: .utility) { PhotoProxy.make(from: data, to: out, pixels: Self.copyPixels) }.value
            waiting -= 1
            if let facts { session.add(.init(file: file, name: name, data: facts, n: n)) }
        }
    }

    private func session(for camera: CameraModel) -> TimelapseSession? {
        if let open { return open }
        source = camera
        // The app was closed meanwhile and the box went on: same timelapse.
        if let last = sessions.first, last.info.ended == nil || last.info.endUnknown == true, last.info.camera == camera.mediaCameraName,
           let touched = try? last.folder.appendingPathComponent("photos.jsonl").resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
           Self.isSame(last.photos(), away: Date().timeIntervalSince(touched), shots: shots) {
            open = last
            last.change {
                $0.shots = shots ?? $0.shots
                $0.ended = nil
                $0.endUnknown = nil
            }
            return last
        }
        guard let new = try? TimelapseSession(in: root, camera: camera.mediaCameraName) else { return nil }
        new.change {
            $0.shots = shots
            if let rig = liveRig, let slot = rig.slots.first(where: { $0.model === camera }) {
                $0.cameraID = slot.entry?.identity ?? slot.storageKey
                $0.syncFormat = RunOriginals.choice
            }
        }
        sessions.insert(new, at: 0)
        open = new
        CameraLog.add("Timelapse log: started")
        return new
    }

    /// Whether the box kept shooting all the time the app was away, however long that was.
    nonisolated static func isSame(_ photos: [TimelapseSession.Photo], away: TimeInterval, shots: Int?) -> Bool {
        guard let shots, let n = photos.last?.n, let step = TimelapseOriginals.step(photos) else { return away < 3600 }
        return shots >= n && Double(shots - n) * step >= away * 0.8 - 120
    }

    func remove(_ session: TimelapseSession) {
        if session === open { open = nil }
        try? FileManager.default.removeItem(at: session.folder)
        sessions.removeAll { $0 === session }
    }

    /// Demo: a sunset of 48 photos in 1/3 stop steps.
    func addDemo() async {
        // Left half done when the app was closed meanwhile.
        for session in sessions where session.info.ended == nil && session !== open { remove(session) }
        guard sessions.isEmpty, let scene = CameraModel.renderDemoScene(focus: 0.42, scale: 2),
              let session = try? TimelapseSession(in: root, camera: "ILCE-7M4") else { return }
        let base = CIImage(cgImage: scene)
        // Six different photos, each used eight times.
        var made: [(file: URL, facts: PhotoFacts)] = []
        for i in 0..<48 {
            let out = session.folder.appendingPathComponent(String(format: "%06d.jpg", i + 1))
            if i < 6 {
                let light = -Double(i) * 0.12
                let read = await Task.detached(priority: .userInitiated) { () -> PhotoFacts? in
                    let dimmed = base.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: light])
                    guard let cg = PhotoRenderer.cgImage(dimmed), let jpeg = UIImage(cgImage: cg).jpegData(compressionQuality: 0.8) else { return nil }
                    return PhotoProxy.make(from: jpeg, to: out, pixels: 720)
                }.value
                guard let facts = read else { return remove(session) }
                made.append((out, facts))
            } else {
                try? FileManager.default.copyItem(at: made[i % 6].file, to: out)
            }
            session.add(.init(file: out.lastPathComponent, name: out.lastPathComponent, data: made[i % 6].facts))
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

    /// How many photos the box took before the first and after the last one the app got. nil = not known.
    struct Missed: Equatable {
        var before = 0
        var after: Int? = 0
    }

    /// Usual time from one photo to the next.
    nonisolated static func step(_ photos: [TimelapseSession.Photo]) -> TimeInterval? {
        let dates = photos.compactMap(\.data.date).sorted()
        let steps = zip(dates.dropFirst(), dates).map { $0.timeIntervalSince($1) }.sorted()
        return steps.isEmpty ? nil : max(steps[steps.count / 2], 1)
    }

    /// The files of the timelapse, oldest first, one per shot: the JPEG, or the RAW when there is none.
    /// Those the app missed are found by going on from file to file in the rhythm of the timelapse.
    static func find(_ photos: [TimelapseSession.Photo], missed: Missed = .init(), in sources: [CardSource], format: String? = nil, focusTimes: [Date] = []) async throws -> (CardSource, [CardFile]) {
        guard !sources.isEmpty else { throw Problem.noCamera }
        let zone = PhotoFacts.seconds(photos.first?.data.zone)
        let dates = photos.compactMap(\.data.date)
        guard let first = dates.min(), let last = dates.max() else { throw Problem.notFound }
        // The card's time is when the file was made: after a long exposure and its noise reduction.
        // It is there before the next photo starts.
        let step = Self.step(photos)
        let span = first.addingTimeInterval(-2)...last.addingTimeInterval(step.map { max($0 - 1, 3) } ?? 65)
        let pause = step.map { 3 * $0 + 5 } ?? 0
        let earliest = span.lowerBound.addingTimeInterval(-Double(missed.before) * pause)
        let names = Set(photos.map { MediaLibrary.stem(of: $0.name) })
        var best: (CardSource, [CardFile])?, problem: Error?
        for source in sources {
            var seen: [CardFile] = []
            do {
                let pages = source.pages()
                var newestFirst: Bool?
                while true {
                    try Task.checkCancellation()
                    let page = try await pages.next()
                    let times = page.files.compactMap { $0.taken(zone: zone) }
                    if newestFirst == nil, let a = times.first, let b = times.last, a != b { newestFirst = a > b }
                    seen += page.files.filter { file in names.contains(file.stem) || file.taken(zone: zone).map { $0 >= earliest } ?? false }
                    if !page.more { break }
                    if newestFirst == true, let oldest = times.min(), oldest < earliest { break }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                problem = error
                if format != nil { continue }
            }
            // Canon sends the photos under their card names, Sony without.
            let eligible = seen.filter { file in
                guard let format else { return true }
                guard format == "RAW" ? file.isRaw : file.isJPEG else { return false }
                guard let time = file.taken(zone:zone) else { return false }
                return !focusTimes.contains { abs(time.timeIntervalSince($0)) < 1 }
            }
            let shots = pick(eligible, zone: zone), times = shots.map { $0.taken(zone: zone) }
            let sure = shots.indices.filter { i in
                if format != nil { return times[i].map(span.contains) ?? false }
                return names.contains(shots[i].stem) || times[i].map(span.contains) ?? false
            }
            guard var from = sure.first, var to = sure.last else { continue }
            func follows(_ i: Int) -> Bool {
                guard shots.indices.contains(i - 1), shots.indices.contains(i), let a = times[i - 1], let b = times[i] else { return false }
                return b.timeIntervalSince(a) <= pause
            }
            var before = missed.before, after = missed.after ?? .max
            while before > 0, follows(from) { (from, before) = (from - 1, before - 1) }
            while after > 0, follows(to + 1) { (to, after) = (to + 1, after - 1) }
            let kept = Set(sure)
            let found = shots.indices.filter { kept.contains($0) || $0 >= from && $0 < sure[0] || $0 > sure[sure.count - 1] && $0 <= to }.map { shots[$0] }
            if format != nil && found.isEmpty { continue }
            if found.count > best?.1.count ?? 0 { best = (source, found) }
        }
        guard let (source, files) = best else { throw problem ?? Problem.notFound }
        return (source, files)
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
                    if big != named { try FileManager.default.moveItem(at: big, to: named) }
                    defer { try? FileManager.default.removeItem(at: named) }
                    let half = small.appendingPathExtension(UUID().uuidString + ".partial")
                    defer { try? FileManager.default.removeItem(at: half) }
                    guard let facts = PhotoProxy.make(from: named, raw: raw, to: half, pixels: PhotoProxy.videoPixels) else { return nil }
                    if FileManager.default.fileExists(atPath: small.path) {
                        _ = try FileManager.default.replaceItemAt(small, withItemAt: half)
                    } else { try FileManager.default.moveItem(at: half, to: small) }
                    return facts
                }.value
            }
            // One photo that cannot be read does not cost the whole video.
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
