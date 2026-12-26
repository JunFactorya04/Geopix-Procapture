import SwiftUI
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
    }

    enum Shape: String, CaseIterable { case wide = "16:9", photo = "3:2", tall = "9:16" }
    enum Size: String, CaseIterable { case uhd = "4K", hd = "1080p" }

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
                let url = try MediaLibrary.exportFile(Self.fileName())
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

    private static func fileName() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd_HHmm"
        return "TIMELAPSE_\(f.string(from: Date())).MOV"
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
