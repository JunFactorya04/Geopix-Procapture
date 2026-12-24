import SwiftUI
import ImageIO
import Observation

/// Star Focus: turns the lens until a star is as small as it gets, then looks at a test photo pixel by
/// pixel. The star is measured on the live picture (through the camera's magnifier when it has one), and
/// on short test photos when the live picture is too dark to show it.
@MainActor
@Observable
final class StarFocus {
    enum Phase: Equatable {
        case ready, focusing, shooting, checking
        var isBusy: Bool { self != .ready }
    }

    enum Note: Equatable {
        case none
        case focused(Double)
        case failed(StarFocusSearch.Reason)
        case noPhoto
        /// The camera sent only its small copy, so the check is coarser.
        case smallPhoto
    }

    let camera: CameraModel
    private(set) var phase: Phase = .ready
    private(set) var note: Note = .none
    /// The star being watched, in pixels of `picture`.
    private(set) var star: Star?
    private(set) var picture: GreyImage?
    /// Measuring on test photos because the live picture shows no star.
    private(set) var usesPhotos = false
    private(set) var search: StarFocusSearch?
    private(set) var report: StarReport?
    /// Longest exposure that keeps stars round with the lens of the checked photo, in seconds.
    private(set) var longest: Double?
    /// Cut-outs of the report's sample stars.
    private(set) var samples: [StarReport.Place: CGImage] = [:]

    /// Where the person tapped, as a unit point; nil = the brightest star.
    var target: CGPoint? {
        didSet {
            star = nil
            chosen = nil
        }
    }

    /// Where the star being focused on is: once sharp it may no longer be the first choice.
    @ObservationIgnored private var chosen: CGPoint?

    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var magnified = false
    @ObservationIgnored private var lastFrame: Date?
    @ObservationIgnored private let sky: DemoSky?
    /// Lens commands per strength since the last place worth going back to.
    @ObservationIgnored private var driven: [Int: Int] = [:]

    /// Test exposure when the live picture is too dark.
    static let testSeconds = 2.0
    static let testISO = 6400.0

    init(camera: CameraModel) {
        self.camera = camera
        sky = camera.isSimulated ? DemoSky() : nil
    }

    /// Longest an unattended focus may take, in seconds.
    static let patience = 300.0

    /// Focuses without the screen, for a timelapse in the night. true = in focus.
    static func focusOnce(_ camera: CameraModel) async -> Bool {
        let focus = StarFocus(camera: camera)
        camera.viewers += 1
        defer { camera.viewers -= 1 }
        // The live picture has just been asked for.
        try? await Task.sleep(for: .seconds(focus.sky == nil ? 2 : 0))
        focus.focus()
        let end = Date().addingTimeInterval(patience)
        while focus.phase.isBusy {
            if Task.isCancelled || Date() > end || camera.connection != .connected { focus.cancel() }
            // A cancelled task does not sleep: wait outside it, the lens and the settings go back first.
            await Task { try? await Task.sleep(for: .milliseconds(200)) }.value
        }
        if case .focused = focus.note { return true }
        return false
    }

    // MARK: Watching

    /// Measures the live picture while the screen is open.
    func open() {
        guard watch == nil else { return }
        if camera.focusMode != .mf { camera.setFocusMode(.mf) }
        watch = Task { [weak self] in
            while !Task.isCancelled {
                if let self, self.phase == .ready { _ = await self.look() }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    func close() {
        watch?.cancel()
        watch = nil
        cancel()
    }

    func cancel() { work?.cancel() }

    /// One new live picture: finds or follows the star. nil = no new picture, .some(nil) = no star on it.
    private func look() async -> Star?? {
        let grey: GreyImage
        if let sky {
            grey = await sky.picture()
        } else {
            guard let at = camera.lastFrameAt, at != lastFrame, let frame = camera.rawFrame else { return nil }
            lastFrame = at
            guard let read = await Task.detached(priority: .userInitiated, operation: { GreyImage(frame) }).value else { return nil }
            grey = read
        }
        let found = await find(in: grey)
        picture = grey
        star = found
        return .some(found)
    }

    private func find(in grey: GreyImage) async -> Star? {
        let last = magnified ? nil : star
        let near = magnified ? CGPoint(x: 0.5, y: 0.5) : (chosen ?? target)
        // A tap is less exact than a measured place.
        let radius = !magnified && chosen != nil ? 0.05 : 0.15
        return await Task.detached(priority: .userInitiated) {
            // Follow the star: it drifts, and it moves a little while the lens turns.
            if let last, let again = StarMeter.measure(grey, nearX: last.x, y: last.y, maxRadius: 40),
               hypot(again.x - last.x, again.y - last.y) < 12 { return again }
            let all = StarMeter.stars(in: grey, limit: 30, maxRadius: 40)
            guard let near else { return all.first { !$0.saturated } ?? all.first }
            let x = near.x * Double(grey.width), y = near.y * Double(grey.height)
            let reach = Double(grey.width) * radius
            return all.filter { hypot($0.x - x, $0.y - y) < reach }.max { $0.flux < $1.flux }
        }.value
    }

    // MARK: Focusing

    func focus() {
        guard !phase.isBusy, camera.connection == .connected else { return }
        phase = .focusing
        note = .none
        report = nil
        search = nil
        chosen = nil
        work = Task { [weak self] in await self?.runFocus() }
    }

    private func runFocus() async {
        let before = (camera.value(.shutter), camera.value(.iso))
        CameraLog.add("Star Focus: start")
        if camera.focusMode != .mf { camera.setFocusMode(.mf) }
        usesPhotos = await measureLive() == nil
        keepStar()
        if !usesPhotos, let place = chosen {
            if await camera.magnify(at: place) {
                magnified = true
                self.star = nil
                try? await Task.sleep(for: .milliseconds(900))
                // Lost in the magnified picture: the plain one is good enough.
                if await measureLive() == nil { await unmagnify() }
            }
        }
        if usesPhotos { setTestExposure() }

        var outcome: StarFocusSearch.Action = .failed(.noStar)
        driven = [:]
        // Medium commands first. Finer ones when those jump over the best point.
        for strength in [3, 1] {
            let coarse = outcome
            outcome = await sweep(strength: strength)
            if case .done = outcome { driven = [:] } else {
                await driveBack()
                // The finer search found nothing better: the first one's place stands.
                if case .done = coarse, !Task.isCancelled { outcome = coarse }
            }
            if Task.isCancelled { break }
            if case .done = outcome, let search, search.isFine { break }
            if case .failed(.noMinimum) = outcome { break }
        }

        await unmagnify()
        if usesPhotos {
            restore(.shutter, before.0)
            restore(.iso, before.1)
        }
        if !Task.isCancelled {
            switch outcome {
            case .done(let hfd): note = .focused(hfd)
            case .failed(let reason): note = .failed(reason)
            case .move: break
            }
        }
        CameraLog.add("Star Focus: \(Task.isCancelled ? "stopped" : "\(outcome)"), \(usesPhotos ? "test photos" : "live picture")")
        star = nil
        phase = .ready
    }

    private func sweep(strength: Int) async -> StarFocusSearch.Action {
        var state = StarFocusSearch()
        var size = await measure()
        while !Task.isCancelled {
            let action = state.next(size)
            guard case .move(let count) = action else {
                search = state
                return action
            }
            await drive(strength: strength, count: count)
            if let more = state.takeSecond() { await drive(strength: strength, count: more) }
            search = state
            size = await measure()
        }
        return .failed(.noStar)
    }

    private func drive(strength: Int, count: Int) async {
        guard count != 0, !Task.isCancelled else { return }
        driven[strength, default: 0] += count
        if let sky { await sky.turn(Double(strength * count)) } else { await camera.focusDrive(strength: strength, count: count) }
    }

    /// Nothing found, or stopped half way: the lens returns to where it was.
    private func driveBack() async {
        let back = driven.filter { $0.value != 0 }
        driven = [:]
        guard !back.isEmpty else { return }
        let camera = camera, sky = sky
        // Also after Stop: a cancelled task could not send it.
        await Task {
            for (strength, count) in back {
                if let sky { await sky.turn(Double(-strength * count)) } else { await camera.focusDrive(strength: strength, count: -count) }
            }
        }.value
    }

    private func measure() async -> Double? {
        let size = usesPhotos ? await measurePhoto() : await measureLive()
        keepStar()
        return size
    }

    private func keepStar() {
        guard !magnified, chosen == nil, let star, let picture else { return }
        chosen = CGPoint(x: star.x / Double(picture.width), y: star.y / Double(picture.height))
    }

    /// Middle value of a few pictures taken after the lens came to rest; the air makes single ones jump.
    private func measureLive() async -> Double? {
        try? await Task.sleep(for: .milliseconds(sky == nil ? 500 : 20))
        lastFrame = camera.lastFrameAt
        var sizes: [Double] = [], empty = 0
        let start = Date()
        while !Task.isCancelled, sizes.count < 7, empty < 5, Date().timeIntervalSince(start) < 4 {
            if let seen = await look() {
                if let hfd = seen?.hfd { sizes.append(hfd) } else { empty += 1 }
            }
            try? await Task.sleep(for: .milliseconds(sky == nil ? 30 : 5))
        }
        return sizes.count >= 2 && sizes.count > empty ? StarMeter.median(sizes) : nil
    }

    private func measurePhoto() async -> Double? {
        guard let data = await takePhoto(), let grey = await Self.grey(data) else { return nil }
        let found = await find(in: grey)
        picture = grey
        star = found
        guard target == nil else { return found?.hfd }
        return await Task.detached(priority: .userInitiated) {
            StarMeter.fieldSize(StarMeter.stars(in: grey, limit: 30, maxRadius: 40))
        }.value ?? found?.hfd
    }

    private func setTestExposure() {
        let times = camera.options(.shutter), isos = camera.options(.iso)
        if let i = CameraRecipe.nearest(Self.testSeconds, in: times, CameraRecipe.seconds) { camera.set(.shutter, index: i) }
        if let i = CameraRecipe.nearest(Self.testISO, in: isos, { Double($0) }) { camera.set(.iso, index: i) }
    }

    private func restore(_ setting: CameraModel.Setting, _ value: String) {
        if camera.value(setting) != value, let i = camera.options(setting).firstIndex(of: value) { camera.set(setting, index: i) }
    }

    private func unmagnify() async {
        guard magnified else { return }
        magnified = false
        // Also after Stop, or the camera would stay magnified: a cancelled task could not send it.
        let camera = camera
        await Task { _ = await camera.magnify(at: nil) }.value
        try? await Task.sleep(for: .milliseconds(300))
    }

    // MARK: Pixel check

    /// Takes a photo with the settings as they are and looks at its stars at full size.
    func check() {
        guard !phase.isBusy, camera.connection == .connected else { return }
        phase = .shooting
        note = .none
        report = nil
        samples = [:]
        longest = nil
        work = Task { [weak self] in
            await self?.runCheck()
            self?.phase = .ready
        }
    }

    private func runCheck() async {
        let grey: GreyImage?
        if let sky {
            grey = await sky.photo()
        } else {
            guard let small = await takePhoto() else {
                if !Task.isCancelled { note = .noPhoto }
                return
            }
            phase = .checking
            if let full = await fullPhoto(), let read = await Self.grey(full) {
                grey = read
                longest = Self.longest(full)
            } else {
                note = .smallPhoto
                grey = await Self.grey(small)
            }
        }
        guard !Task.isCancelled else { return }
        phase = .checking
        guard let grey else {
            note = .noPhoto
            return
        }
        let (made, cuts) = await Task.detached(priority: .userInitiated) { () -> (StarReport, [StarReport.Place: CGImage]) in
            let made = StarReport.make(grey)
            var cuts: [StarReport.Place: CGImage] = [:]
            for zone in made.zones {
                guard let s = zone.sample else { continue }
                cuts[zone.place] = grey.crop(x: Int(s.x) - 14, y: Int(s.y) - 14, width: 29, height: 29).stretched().cgImage
            }
            return (made, cuts)
        }.value
        guard !Task.isCancelled else { return }
        report = made
        samples = cuts
        CameraLog.add("Star check \(grey.width)x\(grey.height): \(made.verdict), " + made.zones.map {
            String(format: "%d stars %.1f/%.2f", $0.stars, $0.hfd ?? 0, $0.stretch ?? 0)
        }.joined(separator: "; "))
    }

    private func takePhoto() async -> Data? {
        let last = camera.photos.last?.id
        let seconds = CameraRecipe.seconds(camera.value(.shutter)) ?? 1
        // The new shutter time has to arrive before the shutter does.
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return nil }
        camera.shoot()
        // Exposure, the same again for long exposure noise reduction, and the transfer.
        let deadline = Date().addingTimeInterval(seconds * 2 + 12)
        while Date() < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
            if let photo = camera.photos.last, photo.id != last { return photo.data }
        }
        return nil
    }

    /// The photo just taken in full size from the card; the camera sends only a small copy by itself.
    private func fullPhoto() async -> Data? {
        guard let files = try? await camera.listCard(limit: 6), let newest = files.first else { return nil }
        let shot = files.filter { $0.group == newest.group }
        guard let file = shot.first(where: \.isJPEG) ?? shot.first(where: { !$0.isRaw }) ?? shot.first,
              let (url, _) = try? await camera.cardOriginal(file) else { return nil }
        return try? Data(contentsOf: url, options: .mappedIfSafe)
    }

    nonisolated private static func longest(_ data: Data) -> Double? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = all[kCGImagePropertyExifDictionary] as? [CFString: Any] else { return nil }
        func number(_ from: [CFString: Any], _ key: CFString) -> Double { (from[key] as? NSNumber)?.doubleValue ?? 0 }
        let across = max(number(all, kCGImagePropertyPixelWidth), number(all, kCGImagePropertyPixelHeight))
        return StarTime.longest(aperture: number(exif, kCGImagePropertyExifFNumber), focal: number(exif, kCGImagePropertyExifFocalLength),
                                focal35: number(exif, kCGImagePropertyExifFocalLenIn35mmFilm), pixelsAcross: Int(across))
    }

    nonisolated private static func grey(_ data: Data) async -> GreyImage? {
        await Task.detached(priority: .userInitiated) { () -> GreyImage? in
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            return GreyImage(image)
        }.value
    }
}

extension GreyImage {
    init?(_ image: CGImage) {
        let w = image.width, h = image.height
        var pixels = [UInt8](repeating: 0, count: w * h)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        self.init(width: w, height: h, pixels: pixels)
    }

    var cgImage: CGImage? {
        guard width > 0, height > 0, let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Darkest pixel black, brightest white: a dim star is easy to see.
    func stretched() -> GreyImage {
        guard let low = pixels.min(), let high = pixels.max(), high > low else { return self }
        let scale = 255 / Double(high - low)
        return GreyImage(width: width, height: height, pixels: pixels.map { UInt8(Double($0 - low) * scale) })
    }
}

/// Stars for the simulated camera: a lens that starts out of focus and turns like a real one.
actor DemoSky {
    /// Motor steps away from the sharpest place.
    private var lens = 14.0
    private var round = 0

    func turn(_ steps: Double) async {
        lens += steps
        try? await Task.sleep(for: .milliseconds(30))
    }

    func picture() -> GreyImage { draw(width: 480, height: 320, count: 26, size: 1) }
    func photo() -> GreyImage { draw(width: 1200, height: 800, count: 160, size: 1) }

    private func draw(width: Int, height: Int, count: Int, size: Double) -> GreyImage {
        round += 1
        var random = SeededRandom(seed: 7)
        var noise = SeededRandom(seed: UInt64(round) &* 977)
        var light = (0..<(width * height)).map { _ in 16 + noise.next(4) }
        let blur = (1.3 * 1.3 + pow(lens * 0.16, 2)).squareRoot() * size
        for n in 0..<count {
            let x = 20 + random.next(Double(width - 40)), y = 20 + random.next(Double(height - 40))
            let flux = n == 0 ? 3000 : 300 + random.next(1500)
            let reach = Int(blur * 4) + 1
            for py in max(0, Int(y) - reach)...min(height - 1, Int(y) + reach) {
                for px in max(0, Int(x) - reach)...min(width - 1, Int(x) + reach) {
                    let d = pow(Double(px) - x, 2) + pow(Double(py) - y, 2)
                    light[py * width + px] += flux / (2 * .pi * blur * blur) * exp(-d / (2 * blur * blur))
                }
            }
        }
        return GreyImage(width: width, height: height, pixels: light.map { UInt8(min($0, 255)) })
    }
}

/// The same numbers every time, for the demo sky.
struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 2862933555777941757 &+ 3037000493 }
    mutating func next(_ limit: Double) -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 33) / Double(1 << 31) * limit
    }
}
