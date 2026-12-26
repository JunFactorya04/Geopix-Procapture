import SwiftUI
import ImageIO
import AVFoundation
import CoreImage

/// Media › a run of photos becomes a timelapse video: sorted by the time they were taken, evened out,
/// coloured with one edit and written as 4K.
@MainActor
@Observable
final class TimelapseMovie {
    struct Frame: Sendable {
        /// Drawn on the screen.
        var proxy: URL
        /// Drawn into the video.
        var url: URL
        var raw = false
        var name: String
        var facts: PhotoFacts
        /// The photo in the library, when it came from there.
        var shot: MediaShot.ID?
    }

    /// Where the photos come from.
    enum Source {
        case shots([MediaShot])
        case log(TimelapseSession)
    }

    /// What opens the video screen.
    struct Order: Identifiable {
        let id = UUID()
        let source: Source
        var result = Result.video
    }

    enum Shape: String, CaseIterable { case wide = "16:9", photo = "3:2", tall = "9:16" }
    enum Size: String, CaseIterable { case uhd = "4K", hd = "1080p" }

    /// What the photos are made into.
    enum Result: String, CaseIterable { case video = "Video", milkyWay = "Milky Way", starTrail = "Star Trail" }

    /// What a photo of the stars is saved as. The video shows the trails grow.
    enum Format: String, CaseIterable { case jpeg = "JPEG", tiff = "TIFF", video = "Video" }

    enum State: Equatable {
        case reading(Double)
        case ready
        case failed
        /// Fetching the originals from the camera.
        case copying(Int, Int)
        case exporting(Double)
        case saved
        case error(String)
    }

    private(set) var state: State = .reading(0)
    private(set) var frames: [Frame] = []
    /// Test photos of Star Focus that were left out.
    private(set) var leftOut = 0
    private(set) var gains: [Double] = []
    var deflicker = Deflicker.strong { didSet { gains = deflicker.gains(frames.map(\.facts.level)) } }
    var fps = 25
    var shape = Shape.wide
    var size = Size.uhd
    /// The edit all photos get.
    var recipe: PhotoRecipe? {
        didSet { if case .log(let session) = source, recipe != oldValue { session.change { $0.recipe = recipe } } }
    }
    /// Some photos have a RAW beside the JPEG.
    private(set) var hasBoth = false
    private(set) var useRaw = false
    var result = Result.video { didSet { if result != oldValue, state == .saved || isError { state = .ready } } }
    var trail = StarTrail.Style.line { didSet { if trail != oldValue, state == .saved || isError { state = .ready } } }
    var format = Format.jpeg { didSet { if format != oldValue, state == .saved || isError { state = .ready } } }
    let milkyWay = MilkyWayMaker()
    private var camera: String {
        switch source {
        case .log(let session): return session.info.camera
        case .shots(let shots): return shots.first?.camera ?? ""
        case nil: return ""
        }
    }
    private var isError: Bool { if case .error = state { true } else { false } }
    @ObservationIgnored private var source: Source?
    /// The camera's card, asked for when a log needs its originals.
    @ObservationIgnored var cards: () -> [CardSource] = { [] }
    @ObservationIgnored private var export: Task<Void, Never>?

    var seconds: Double { Double(frames.count) / Double(fps) }
    var isExporting: Bool {
        switch state {
        case .exporting, .copying: return true
        default: return false
        }
    }

    var canvas: CGSize { Self.canvas(shape, size) }

    nonisolated static func canvas(_ shape: Shape, _ size: Size) -> CGSize {
        let k: CGFloat = size == .uhd ? 2 : 1
        switch shape {
        case .wide: return CGSize(width: 1920 * k, height: 1080 * k)
        case .photo: return CGSize(width: 1920 * k, height: 1280 * k)
        case .tall: return CGSize(width: 1080 * k, height: 1920 * k)
        }
    }

    // MARK: Reading

    func load(_ source: Source, library: MediaLibrary, preferRaw: Bool = false) async {
        guard self.source == nil else { return }
        self.source = source
        switch source {
        case .shots(let shots):
            recipe = shots.first { $0.edit != nil }?.edit
            useRaw = preferRaw && shots.allSatisfy(\.hasRaw)
            hasBoth = shots.contains { $0.hasRaw && $0.hasJPEG }
            await read(shots, library: library)
        case .log(let session):
            recipe = session.info.recipe
            // The log's own copies are enough for HD; 4K needs the camera.
            size = cards().isEmpty ? .hd : .uhd
            sort(session.photos().map {
                let url = session.folder.appendingPathComponent($0.file)
                return Frame(proxy: url, url: url, name: $0.name, facts: $0.data)
            })
        }
    }

    /// Develops the video from the RAW files instead of the camera's JPEGs.
    func use(raw: Bool, library: MediaLibrary) async {
        guard raw != useRaw, case .shots(let shots) = source, !isExporting else { return }
        useRaw = raw
        state = .reading(0)
        await read(shots, library: library)
    }

    /// Measures every photo and writes its small copy, four at a time.
    private func read(_ shots: [MediaShot], library: MediaLibrary) async {
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("VideoProxies", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let wanted = shots.compactMap { shot -> (MediaShot.ID, MediaFile)? in
            guard !shot.isVideo, let file = useRaw ? shot.files.first(where: \.isRaw) ?? shot.previewFile : shot.previewFile else { return nil }
            return (shot.id, file)
        }
        let jobs = wanted.map { id, file in
            Job(shot: id, url: library.url(of: file), raw: file.isRaw, name: file.name, proxy: folder.appendingPathComponent(file.storedName + ".jpg"))
        }
        var read: [Frame] = []
        var done = 0
        await withTaskGroup(of: Frame?.self) { group in
            var next = jobs.makeIterator()
            for _ in 0..<4 { if let job = next.next() { group.addTask(priority: .userInitiated) { Self.measured(job) } } }
            while let frame = await group.next() {
                done += 1
                if let frame { read.append(frame) }
                if done % 10 == 0 { state = .reading(Double(done) / Double(jobs.count)) }
                if Task.isCancelled { break }
                if let job = next.next() { group.addTask(priority: .userInitiated) { Self.measured(job) } }
            }
            group.cancelAll()
        }
        guard !Task.isCancelled else { return }
        sort(read)
    }

    private struct Job: Sendable {
        let shot: MediaShot.ID, url: URL, raw: Bool, name: String, proxy: URL
    }

    /// In the order they were taken, without the test photos.
    private func sort(_ all: [Frame]) {
        let (kept, tests) = Self.sorted(all)
        leftOut = tests
        frames = kept
        gains = deflicker.gains(kept.map(\.facts.level))
        state = kept.count > 1 ? .ready : .failed
    }

    nonisolated static func sorted(_ all: [Frame]) -> ([Frame], tests: Int) {
        let row = all.sorted {
            $0.facts.taken == $1.facts.taken ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : $0.facts.taken < $1.facts.taken
        }
        let tests = Deflicker.testShots(row.map(\.facts.exposure))
        return (row.enumerated().filter { !tests.contains($0.offset) }.map(\.element), tests.count)
    }

    nonisolated private static func measured(_ job: Job) -> Frame? {
        let old = FileManager.default.fileExists(atPath: job.proxy.path) ? PhotoProxy.facts(of: job.proxy) : nil
        guard let facts = old ?? PhotoProxy.make(from: job.url, raw: job.raw, to: job.proxy, pixels: 1280) else { return nil }
        return Frame(proxy: job.proxy, url: job.url, raw: job.raw, name: job.name, facts: facts, shot: job.shot)
    }

    // MARK: Drawing

    /// One picture of the video: the photo cut to the canvas, evened out, then the edit.
    nonisolated static func draw(_ url: URL, raw: Bool, facts: PhotoFacts, gain: Double, recipe: PhotoRecipe?, cube: LUTCube?,
                                 canvas: CGSize, time: Double = 0) -> CIImage? {
        // The copy has the photo's shape, if not its size.
        guard facts.width > 0, facts.height > 0 else { return nil }
        let fill = max(canvas.width / facts.width, canvas.height / facts.height)
        let pixels = (max(facts.width, facts.height) * fill).rounded(.up)
        guard var image = PhotoRenderer.source(url, raw: raw, maxPixels: Int(pixels)), !image.extent.isEmpty else { return nil }
        if gain != 0 { image = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: gain]) }
        if var recipe {
            // Faces found anew in every photo would flicker.
            recipe.skin = nil
            let full = max(PhotoRenderer.longSide(url, raw: raw), 1)
            // Snow, grain and leaks go on from photo to photo.
            var moment = LightMoment()
            moment.time = time
            image = PhotoRenderer.apply(recipe, to: image, cube: cube, shrink: min(pixels / full, 1), moment: moment)
        }
        image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        let scale = max(canvas.width / image.extent.width, canvas.height / image.extent.height)
        let sized = image.clampedToExtent().transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return sized
            .transformed(by: CGAffineTransform(translationX: (canvas.width - image.extent.width * scale) / 2,
                                               y: (canvas.height - image.extent.height * scale) / 2))
            .cropped(to: CGRect(origin: .zero, size: canvas))
    }

    /// A small picture for the screen.
    func preview(_ index: Int) async -> CGImage? {
        guard frames.indices.contains(index) else { return nil }
        let frame = frames[index], gain = gains[index], recipe = recipe, time = Double(index) / Double(max(fps, 1))
        let part = 960 / max(canvas.width, canvas.height)
        let small = CGSize(width: (canvas.width * part).rounded(), height: (canvas.height * part).rounded())
        let cube = await LookStore.shared.cube(for: recipe?.look)
        return await Task.detached(priority: .userInitiated) {
            autoreleasepool {
                Self.draw(frame.proxy, raw: false, facts: frame.facts, gain: gain, recipe: recipe, cube: cube, canvas: small, time: time)
                    .flatMap(PhotoRenderer.cgImage)
            }
        }.value
    }

    /// The photo to choose the colours on. A log's photo goes into a library of its own.
    func photo(toColor index: Int, library: MediaLibrary) async -> (MediaLibrary, MediaShot.ID)? {
        guard frames.indices.contains(index) else { return nil }
        if let shot = frames[index].shot { return (library, shot) }
        guard case .log(let session) = source, let data = try? Data(contentsOf: frames[index].proxy) else { return nil }
        let own = MediaLibrary(folder: session.folder.appendingPathComponent("color", isDirectory: true))
        own.remove(Set(own.shots.map(\.id)))
        guard let shot = try? await own.add(data: data, name: frames[index].name, camera: session.info.camera, source: .edited) else { return nil }
        own.setEdit(recipe, for: shot.id)
        return (own, shot.id)
    }

    // MARK: Star Trail

    /// The darkest part of the shoot, in one piece: a photo of the evening would bleach the night.
    nonisolated static func night(_ frames: [Frame]) -> [Frame] {
        let light = frames.map { $0.facts.exposure.map { log2($0.shutter * $0.iso) } }
        guard let most = light.compactMap({ $0 }).max() else { return frames }
        var best = 0..<0, start = 0
        for i in 0...frames.count {
            let dark = i < frames.count && (light[i] ?? most) > most - 1.7
            if !dark {
                if i - start > best.count { best = start..<i }
                start = i + 1
            }
        }
        return Array(frames[best])
    }

    /// The part of the time from photo to photo in which the shutter was closed.
    nonisolated static func gap(_ frames: [Frame]) -> Double {
        let dates = frames.compactMap(\.facts.date).sorted()
        let shutters = frames.compactMap(\.facts.shutter).sorted()
        guard dates.count > 2, !shutters.isEmpty else { return 0.15 }
        // The clock counts whole seconds, so the mean of the steps says more than one of them. A pause is not a step.
        let steps = zip(dates, dates.dropFirst()).map { $1.timeIntervalSince($0) }, middle = steps.sorted()[steps.count / 2]
        let usual = steps.filter { $0 <= middle * 1.5 + 1 }, step = usual.reduce(0, +) / Double(max(usual.count, 1))
        return step > 0 ? min(max(1 - shutters[shutters.count / 2] / step, 0), 0.6) : 0.15
    }

    /// `pixels`: long side at most. nil = as large as the photos are and the memory allows.
    nonisolated static func starTrail(_ frames: [Frame], style: StarTrail.Style, pixels: Int?, small: Bool = false,
                                      progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> CGImage {
        let stop = CancelFlag()
        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                guard let made = try stars(frames, style, pixels, small: small, stop, progress) else { throw CancellationError() }
                guard let image = made.image.cgImage() else { throw EditError.export }
                return image
            }.value
        } onCancel: { stop.set() }
    }

    nonisolated private static func stars(_ frames: [Frame], _ style: StarTrail.Style, _ pixels: Int?, small: Bool, _ stop: CancelFlag,
                                          _ progress: @escaping @Sendable (Double) -> Void,
                                          each: ((Bitmap) throws -> Void)? = nil) throws -> (image: Bitmap, drift: SkyDrift?)? {
        let night = night(frames)
        let files = night.map { (url: small ? $0.proxy : $0.url, raw: !small && $0.raw) }
        guard let first = night.first else { throw StarTrail.Problem.tooFew }
        let limit = min(pixels ?? .max, first.longest(bytesPerPixel: 32))
        let load: @Sendable (Int) -> Bitmap? = { i in
            autoreleasepool { Bitmap.read(files[i].url, raw: files[i].raw, maxPixels: limit) }
        }
        return try StarTrail.make(count: night.count, style: style, gap: gap(night), load: load, each: each, cancelled: { stop.isOn }, progress: progress)
    }

    /// The trails growing photo by photo. Gives the size of the video.
    nonisolated static func trailVideo(_ frames: [Frame], style: StarTrail.Style, pixels: Int, fps: Int, to url: URL,
                                       progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> CGSize {
        let stop = CancelFlag()
        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                var movie: CreateMovie?, size = CGSize.zero, count = 0
                do {
                    let made = try stars(frames, style, pixels, small: false, stop, progress) { picture in
                        guard let image = picture.cgImage() else { throw EditError.export }
                        if movie == nil {
                            // The video format takes even sizes only.
                            size = CGSize(width: picture.width / 2 * 2, height: picture.height / 2 * 2)
                            movie = try CreateMovie(url, size, fps)
                        }
                        guard let movie else { return }
                        try movie.wait()
                        let frame = CIImage(cgImage: image).cropped(to: CGRect(origin: .zero, size: size))
                        try autoreleasepool { try movie.push(frame, index: count) }
                        count += 1
                    }
                    guard made != nil, let movie else { throw CancellationError() }
                    try await movie.finish(count)
                    return size
                } catch {
                    movie?.cancel()
                    try? FileManager.default.removeItem(at: url)
                    throw error
                }
            }.value
        } onCancel: { stop.set() }
    }

    /// Made of the small copies.
    func trailPreview() async throws -> CGImage {
        try await Self.starTrail(frames, style: trail, pixels: 960, small: true)
    }

    /// Writes the photo into iPhone Photos and into Media, where it can be edited.
    func savePhoto(into library: MediaLibrary) {
        guard !isExporting, frames.count > 1 else { return }
        let needsOriginals: TimelapseSession? = if size == .uhd, case .log(let session) = source { session } else { nil }
        state = needsOriginals == nil ? .exporting(0) : .copying(0, 0)
        UIApplication.shared.isIdleTimerDisabled = true
        export = Task { [weak self] in
            guard let self else { return }
            do {
                var frames = self.frames
                if let needsOriginals {
                    frames = try await self.originals(of: needsOriginals)
                    self.state = .exporting(0)
                }
                let start = Date(), stars = self.result == .starTrail
                let tell: @Sendable (Double) -> Void = { part in Task { @MainActor [weak self] in self?.report(part) } }
                let format = stars || self.format != .video ? self.format : .jpeg, film = format == .video
                let name = Self.fileName(stars ? "STARTRAIL" : "MILKYWAY", film ? "MOV" : format == .tiff ? "TIF" : "JPG")
                let url = try MediaLibrary.exportFile(name)
                let size: CGSize
                if film {
                    size = try await Self.trailVideo(frames, style: self.trail, pixels: self.size == .uhd ? 3840 : 1920, fps: self.fps, to: url, progress: tell)
                } else {
                    let image = stars ? try await Self.starTrail(frames, style: self.trail, pixels: nil, progress: tell)
                        : try await MilkyWayMaker.make(frames, self.milkyWay.order, deep: format == .tiff, progress: tell)
                    size = CGSize(width: image.width, height: image.height)
                    let facts = frames.last?.facts
                    try await Task.detached(priority: .userInitiated) { try Self.write(image, facts: facts, to: url) }.value
                }
                let photos = stars ? Self.night(frames).count : MilkyWayMaker.pick(frames, count: self.milkyWay.count).count
                let seconds = Int(Date().timeIntervalSince(start)), pixels = "\(Int(size.width)) x \(Int(size.height))"
                CameraLog.add("\(self.result.rawValue) \(format.rawValue): \(photos) photos, \(pixels), \(seconds) s, \(Self.peakMemory()) MB at most")
                try Task.checkCancellation()
                try await self.keep(url, in: library)
                try await MediaLibrary.addToPhotos(url, video: film)
                self.state = .saved
            } catch is CancellationError {
                self.state = .ready
            } catch {
                self.state = .error(error.localizedDescription)
            }
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    /// A copy for Media: the library takes the file it is given.
    private func keep(_ url: URL, in library: MediaLibrary) async throws {
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: copy) }
        try await Task.detached { try FileManager.default.copyItem(at: url, to: copy) }.value
        _ = try await library.add(fileAt: copy, name: url.lastPathComponent, camera: camera, source: .edited)
    }

    nonisolated private static func write(_ image: CGImage, facts: PhotoFacts?, to url: URL) throws {
        let kind = url.pathExtension == "TIF" ? "public.tiff" : "public.jpeg"
        guard let out = CGImageDestinationCreateWithURL(url as CFURL, kind as CFString, 1, nil) else { throw EditError.export }
        var info: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.95,
                                     kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFSoftware: "Geopix"]]
        if let facts, !facts.taken.isEmpty {
            var exif: [CFString: Any] = [kCGImagePropertyExifDateTimeOriginal: String(facts.taken.prefix(19))]
            if let zone = facts.zone { exif[kCGImagePropertyExifOffsetTimeOriginal] = zone }
            info[kCGImagePropertyExifDictionary] = exif
        }
        CGImageDestinationAddImage(out, image, info as CFDictionary)
        guard CGImageDestinationFinalize(out) else { throw EditError.export }
    }

    /// The most memory the app has held since it was started.
    nonisolated private static func peakMemory() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return ok == KERN_SUCCESS ? Int(info.ledger_phys_footprint_peak) / 1_048_576 : 0
    }

    // MARK: Export

    /// Writes the video and puts it into iPhone Photos.
    func save() {
        guard !isExporting, frames.count > 1 else { return }
        let needsOriginals: TimelapseSession? = if size == .uhd, case .log(let session) = source { session } else { nil }
        state = needsOriginals == nil ? .exporting(0) : .copying(0, 0)
        UIApplication.shared.isIdleTimerDisabled = true
        export = Task { [weak self] in
            guard let self else { return }
            do {
                var frames = self.frames, gains = self.gains
                if let needsOriginals {
                    frames = try await self.originals(of: needsOriginals)
                    gains = self.deflicker.gains(frames.map(\.facts.level))
                    self.state = .exporting(0)
                }
                let url = try MediaLibrary.exportFile(Self.fileName("TIMELAPSE", "MOV"))
                try await self.write(frames, gains: gains, to: url)
                try await MediaLibrary.addToPhotos(url, video: true)
                self.state = .saved
            } catch is CancellationError {
                self.state = .ready
            } catch {
                self.state = .error(error.localizedDescription)
            }
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    func cancel() { export?.cancel() }

    private static func fileName(_ kind: String, _ ext: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd_HHmmss"
        return "\(kind)_\(f.string(from: Date())).\(ext)"
    }

    private func originals(of session: TimelapseSession) async throws -> [Frame] {
        let lib = MediaLibrary.shared
        if let ids = session.info.imported, ids.count >= max(session.info.shots ?? 0,session.count),
           session.info.ended != nil, session.info.endUnknown != true {
            let index = Dictionary(uniqueKeysWithValues:lib.shots.map { ($0.id,$0) })
            var local = [Frame]()
            for id in ids {
                try Task.checkCancellation()
                guard let shot = index[id],
                      let file = shot.files.first(where: { !$0.isVideo && $0.isRaw == (session.info.syncFormat == "RAW") }) else { break }
                let url = lib.url(of:file)
                let proxy = session.originals.appendingPathComponent(file.storedName + ".jpg")
                let raw = file.isRaw
                let facts = await Task.detached(priority:.utility) {
                    try? FileManager.default.createDirectory(at:proxy.deletingLastPathComponent(),withIntermediateDirectories:true)
                    return PhotoProxy.facts(of:proxy) ?? PhotoProxy.make(from:url,raw:raw,to:proxy,pixels:1280)
                }.value
                guard let facts else { break }
                local.append(Frame(proxy:proxy,url:url,raw:raw,name:file.name,facts:facts,shot:id))
                state = .copying(local.count,ids.count)
            }
            if local.count == ids.count && local.count>1 { return Self.sorted(local).0 }
        }
        guard !RunOriginals.shared.busy else { throw CreateIssue("Wait for the timelapse transfer to finish.") }
        RunOriginals.shared.videoReading = true
        defer { RunOriginals.shared.videoReading = false }
        let (card, files) = try await TimelapseOriginals.find(session.photos(), missed: session.missed, in: cards())
        state = .copying(0, files.count)
        let copies = try await TimelapseOriginals.copy(files, from: card, to: session.originals) { [weak self] n in
            self?.state = .copying(n, files.count)
        }
        let frames = Self.sorted(copies.map { Frame(proxy: $1, url: $1, name: $0.name, facts: $2) }).0
        guard frames.count > 1 else { throw TimelapseOriginals.Problem.notFound }
        return frames
    }

    func write(_ frames: [Frame], gains: [Double], to url: URL) async throws {
        let recipe = recipe, canvas = canvas, fps = fps
        let cube = try await LookStore.shared.exportCube(recipe)
        try await Self.write(frames, gains: gains, recipe: recipe, cube: cube, canvas: canvas, fps: fps, to: url) { [weak self] part in
            await self?.report(part)
        }
    }

    private func report(_ part: Double) { if isExporting { state = .exporting(part) } }

    nonisolated static func write(_ frames: [Frame], gains: [Double], recipe: PhotoRecipe?, cube: LUTCube?, canvas: CGSize, fps: Int,
                                  to url: URL, progress: @escaping @Sendable (Double) async -> Void) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        func settings(_ codec: AVVideoCodecType) -> [String: Any] {
            [AVVideoCodecKey: codec, AVVideoWidthKey: Int(canvas.width), AVVideoHeightKey: Int(canvas.height),
             AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                         AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                         AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
             // About 0.25 bit a pixel: 50 Mbit/s for 4K at 25 pictures. Every picture of a timelapse is new.
             AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: Int(canvas.width * canvas.height * Double(fps) * 0.25)]]
        }
        let hevc = settings(.hevc)
        let input = AVAssetWriterInput(mediaType: .video,
                                       outputSettings: writer.canApply(outputSettings: hevc, forMediaType: .video) ? hevc : settings(.h264))
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(canvas.width), kCVPixelBufferHeightKey as String: Int(canvas.height),
        ])
        guard writer.canAdd(input) else { throw EditError.export }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? EditError.export }
        writer.startSession(atSourceTime: .zero)

        do {
            // Reading a big JPEG takes longest: a few are read ahead.
            var ahead: [Task<CIImage?, Never>] = [], next = 0, written = 0
            defer { ahead.forEach { $0.cancel() } }
            for i in frames.indices {
                while next < frames.count, ahead.count < 3 {
                    let frame = frames[next], gain = gains[next], time = Double(next) / Double(max(fps, 1))
                    ahead.append(Task.detached(priority: .userInitiated) {
                        Task.isCancelled ? nil : autoreleasepool { draw(frame.url, raw: frame.raw, facts: frame.facts, gain: gain, recipe: recipe, cube: cube, canvas: canvas, time: time) }
                    })
                    next += 1
                }
                let image = await ahead.removeFirst().value
                try Task.checkCancellation()
                while !input.isReadyForMoreMediaData {
                    guard writer.status == .writing else { throw writer.error ?? EditError.export }
                    try await Task.sleep(for: .milliseconds(5))
                }
                // A photo that cannot be read is left out.
                guard let image else { continue }
                let ok = autoreleasepool { () -> Bool in
                    var buffer: CVPixelBuffer?
                    guard let pool = adaptor.pixelBufferPool,
                          CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { return false }
                    PhotoRenderer.context.render(image, to: buffer, bounds: CGRect(origin: .zero, size: canvas), colorSpace: PhotoRenderer.video)
                    return adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(written), timescale: CMTimeScale(fps)))
                }
                guard ok else { throw writer.error ?? EditError.export }
                written += 1
                await progress(Double(i + 1) / Double(frames.count))
            }
            guard written > 0 else { throw EditError.unreadable }
            input.markAsFinished()
            writer.endSession(atSourceTime: CMTime(value: CMTimeValue(written), timescale: CMTimeScale(fps)))
            await writer.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? EditError.export }
        } catch {
            if writer.status == .writing { writer.cancelWriting() }
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}

/// Tells work on another thread to stop.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    var isOn: Bool { lock.withLock { on } }
    func set() { lock.withLock { on = true } }
}

extension Bitmap {
    /// Size of the picture in a file, not turned.
    static func size(_ url: URL) -> (Int, Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
    }

    /// Upright, long side at most `maxPixels`.
    static func read(_ url: URL, raw: Bool, maxPixels: Int) -> Bitmap? {
        let image: CGImage?
        if raw {
            image = PhotoRenderer.source(url, raw: true, maxPixels: maxPixels).flatMap(PhotoRenderer.cgImage)
        } else {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary), let (w, h) = size(url) else { return nil }
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: min(maxPixels, max(w, h))] as CFDictionary)
        }
        return image.flatMap(Bitmap.init)
    }

    convenience init?(_ image: CGImage) {
        self.init(width: image.width, height: image.height)
        guard let context = CGContext(data: data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: PhotoRenderer.sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }

    func cgImage() -> CGImage? {
        CGContext(data: data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: PhotoRenderer.sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
    }
}
