import SwiftUI
import ImageIO
import Observation

/// Auto Ramp: keeps a timelapse evenly lit through sunset and sunrise. Every photo the camera sends is
/// measured, and `ExposureRamp` turns the shutter and ISO. The box only fires. When the link drops it
/// keeps firing with the last settings, and the ramp goes on from the next photo that arrives.
@MainActor
@Observable
final class AutoRamp {
    enum Phase: Equatable {
        case off
        /// The next photo sets the brightness to keep.
        case waiting
        /// Handing the camera over to mode M at the same exposure.
        case switching
        /// The camera did not go to M by itself.
        case needsManual
        case running
        case limit
    }

    private(set) var phase: Phase = .off
    private(set) var ramp = ExposureRamp()
    private(set) var photos = 0
    /// The camera this ramp steers.
    private(set) weak var camera: CameraModel?

    static let isoChoices: [Double] = [800, 1600, 3200, 6400, 12800]
    var maxISO: Double = UserDefaults.standard.object(forKey: "ramp.maxISO") as? Double ?? 3200 {
        didSet { UserDefaults.standard.set(maxISO, forKey: "ramp.maxISO") }
    }

    /// Max ISO, or the one the person started with when that is higher (Milky Way starts at 6400).
    private(set) var startISO = 0.0
    var isoCeiling: Double { max(maxISO, startISO) }

    /// How long the camera gets to report a change of mode.
    @ObservationIgnored var modePatience: Duration = .seconds(6)
    @ObservationIgnored private var interval: () -> Double = { 5 }
    @ObservationIgnored private var measuring = false
    @ObservationIgnored private var switching: Task<Void, Never>?
    @ObservationIgnored private var sleepTimer: Task<Void, Never>?
    @ObservationIgnored private var reconnecting: Task<Void, Never>?
    @ObservationIgnored private var demo: Task<Void, Never>?

    var isOn: Bool { phase != .off }
    var currentInterval: Double { interval() }

    /// The person's correction of the brightness, in 1/3 stops.
    func nudge(brighter: Bool) {
        ramp.offset = min(max(ramp.offset + (brighter ? 1 : -1) * ExposureRamp.step, -3), 3)
    }

    func start(_ model: CameraModel, interval: @escaping () -> Double, reconnect: @escaping () -> Void) {
        stop()
        camera = model
        self.interval = interval
        ramp = ExposureRamp()
        photos = 0
        startISO = 0
        phase = .waiting
        model.onPhoto = { [weak self] data in self?.arrived(data) }
        CameraLog.add("Auto Ramp on")
        keepAwake()
        // The camera link gives up after a few tries; a timelapse has hours, so keep asking.
        reconnecting = Task { [weak self, weak model] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, self?.isOn == true, let model else { return }
                if model.isOffline, model.stranger == nil { reconnect() }
            }
        }
        if model.isSimulated { demo = Task { [weak self] in await self?.runDemo() } }
    }

    func stop() {
        guard isOn else { return }
        phase = .off
        camera?.onPhoto = nil
        for task in [switching, sleepTimer, reconnecting, demo] { task?.cancel() }
        allowSleep()
        CameraLog.add("Auto Ramp off after \(photos) photos")
    }

    // MARK: Photos

    private func arrived(_ data: Data) {
        // A burst arrives faster than it is measured: the next photo is as good.
        guard isOn, !measuring else { return }
        measuring = true
        Task { [weak self] in
            let reading = await Task.detached(priority: .userInitiated) { PhotoMeter.read(data) }.value
            guard let self else { return }
            self.measuring = false
            if let reading { self.take(reading) }
        }
    }

    func take(_ reading: ExposureRamp.Reading) {
        guard isOn, phase != .switching, let camera else { return }
        photos += 1
        keepAwake()
        guard ramp.reference != nil else {
            guard let now = reading.exposure ?? exposure(of: camera) else { return }
            let offset = ramp.offset
            ramp.start(with: reading, at: now)
            ramp.offset = offset
            startISO = now.iso
            CameraLog.add("Auto Ramp: first photo, level \(Self.text(reading.level))")
            takeOver(at: now)
            return
        }
        guard CameraRecipe.isMode(camera.value(.mode), "M") else {
            if let now = reading.exposure ?? exposure(of: camera) { takeOver(at: now) }
            return
        }
        guard let now = exposure(of: camera) else { return }
        switch ramp.add(reading, camera: now, range: range(of: camera), interval: interval()) {
        case .skipped: break
        case .hold: phase = .running
        case .limit: phase = .limit
        case .change(let next):
            phase = .running
            let before = Self.settings(of: camera)
            set(next, on: camera)
            CameraLog.add("Auto Ramp: \(Self.text(ramp.error)) stops off, \(before) to \(Self.settings(of: camera))")
        }
    }

    /// Mode M with the exposure of the photo the brightness was taken from.
    private func takeOver(at now: ExposureRamp.Exposure) {
        guard let camera else { return }
        if CameraRecipe.isMode(camera.value(.mode), "M"), exposure(of: camera) != nil {
            phase = .running
            return
        }
        phase = .switching
        switching = Task { [weak self, modePatience] in
            if !CameraRecipe.isMode(camera.value(.mode), "M") {
                guard let i = camera.options(.mode).firstIndex(where: { CameraRecipe.isMode($0, "M") }) else {
                    self?.phase = .needsManual
                    return
                }
                camera.set(.mode, index: i)
                // The app shows the new mode at once; a camera whose dial says otherwise reports the old one back.
                try? await Task.sleep(for: modePatience)
            }
            guard !Task.isCancelled, let self, self.isOn else { return }
            guard CameraRecipe.isMode(camera.value(.mode), "M") else {
                self.phase = .needsManual
                return
            }
            self.set(now, on: camera)
            self.phase = .running
        }
    }

    // MARK: The camera's values

    /// nil while the ISO is on Auto or the shutter on Bulb.
    func exposure(of camera: CameraModel) -> ExposureRamp.Exposure? {
        guard let s = CameraRecipe.seconds(camera.value(.shutter)), let iso = Double(camera.value(.iso)) else { return nil }
        return .init(shutter: s, iso: iso)
    }

    private func range(of camera: CameraModel) -> ExposureRamp.Range {
        .init(shutters: camera.options(.shutter).compactMap(CameraRecipe.seconds),
              isos: camera.options(.iso).compactMap { Double($0) },
              maxShutter: ExposureRamp.maxShutter(interval: interval()), maxISO: isoCeiling)
    }

    /// Sends only what differs.
    private func set(_ next: ExposureRamp.Exposure, on camera: CameraModel) {
        let shutters = camera.options(.shutter), isos = camera.options(.iso)
        if let i = CameraRecipe.nearest(next.shutter, in: shutters, CameraRecipe.seconds), camera.value(.shutter) != shutters[i] {
            camera.set(.shutter, index: i)
        }
        if let i = CameraRecipe.nearest(next.iso, in: isos, { Double($0) }), camera.value(.iso) != isos[i] {
            camera.set(.iso, index: i)
        }
    }

    private static func settings(of camera: CameraModel) -> String {
        "\(camera.value(.shutter)) ISO \(camera.value(.iso))"
    }

    private static func text(_ stops: Double) -> String { String(format: "%+.2f", stops) }

    // MARK: Screen

    /// iOS closes the camera link when the iPhone locks, so the screen stays on while photos keep coming.
    private func keepAwake() {
        UIApplication.shared.isIdleTimerDisabled = true
        sleepTimer?.cancel()
        let patience = max(120, interval() * 4)
        sleepTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(patience))
            if !Task.isCancelled { self?.allowSleep() }
        }
    }

    private func allowSleep() { UIApplication.shared.isIdleTimerDisabled = false }

    // MARK: Demo

    /// The simulated camera has no sunset: feed the ramp one that loses a stop every 10 photos.
    private func runDemo() async {
        var n = 0.0
        while !Task.isCancelled, let camera {
            if phase != .switching, let now = exposure(of: camera) {
                take(.init(level: -2.5 - n / 10 + now.stops + 7, clipped: 0, exposure: now))
                n += 1
            }
            try? await Task.sleep(for: .milliseconds(600))
        }
    }
}

/// Brightness and exposure of a JPEG, read from a small copy.
enum PhotoMeter {
    static func read(_ data: Data) -> ExposureRamp.Reading? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 256] as CFDictionary),
              var reading = read(image) else { return nil }
        let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let exif = info?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        if let shutter = exif?[kCGImagePropertyExifExposureTime] as? Double, shutter > 0,
           let iso = (exif?[kCGImagePropertyExifISOSpeedRatings] as? [Double])?.first, iso > 0 {
            reading.exposure = .init(shutter: shutter, iso: iso)
        }
        return reading
    }

    static func read(_ image: CGImage) -> ExposureRamp.Reading? {
        let width = 128, height = 84
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2),
                  let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: space, bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        // The log keeps the sun and street lamps from deciding for the whole frame.
        let table = (0...255).map { log2(max(pow(Double($0) / 255, 2.2), 0.002)) }
        var sum = 0.0, clipped = 0
        for p in pixels {
            sum += table[Int(p)]
            if p >= 250 { clipped += 1 }
        }
        let count = Double(pixels.count)
        return .init(level: sum / count, clipped: Double(clipped) / count, exposure: nil)
    }
}
