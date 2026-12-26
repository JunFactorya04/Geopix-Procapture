import SwiftUI
import ImageIO
import Observation

/// Auto Ramp: keeps a timelapse evenly lit through sunset and sunrise. Every photo the camera sends is
/// measured, and `ExposureRamp` turns the shutter and ISO. The box only fires. When the link drops it
/// keeps firing with the last settings, and the ramp goes on from the next photo that arrives.
/// In Trail and Multi Box the box holds the shutter (Bulb), so there only the ISO is turned.
@MainActor
@Observable
final class AutoRamp {
    enum Phase: Equatable {
        case off
        /// The next photo sets the brightness to keep.
        case waiting
        /// Handing the camera over to mode M at the same exposure.
        case switching
        /// The camera did not go to M by itself, or is not on Bulb where the box holds the shutter.
        case needsManual
        /// The timelapse is paused while the lens is focused on the stars.
        case focusing
        case running
        case limit
    }

    private(set) var phase: Phase = .off
    private(set) var ramp = ExposureRamp()
    private(set) var photos = 0
    /// The camera this ramp steers.
    private(set) weak var camera: CameraModel?

    /// The focus on stars a day-to-night timelapse needs once.
    enum StarBreak: Equatable { case none, planned, focused, failed }
    private(set) var starBreak: StarBreak = .none

    /// The box's timelapse, as far as a break needs it.
    struct Sequence {
        /// `unknown`: the box is out of reach.
        enum State { case running, paused, stopped, unknown }
        var state: () -> State
        var pause: () -> Void
        var resume: () -> Void
    }

    /// Which shoot this is: to find it again after the app was closed.
    struct Place: Codable, Equatable {
        var mode: String
        var box: Int
        var label: String
        /// `CameraSlot.storageKey`, and who the camera is when its address changed.
        var camera: String
        var identity: String?
    }

    /// Everything a ramp needs to go on.
    struct Saved: Codable {
        var place: Place
        var ramp: ExposureRamp
        var photos: Int
        var startISO: Double
        var date = Date()
        /// The box's count of photos then: a smaller one now is another shoot.
        var shots: Int?
        var shoot: UUID?
        /// The focus on stars is still to come.
        var stars: Bool
        /// The app was closed while the box waited for it; the exposure to put back.
        var paused: ExposureRamp.Exposure?
        /// The person's own f-number.
        var aperture: Double? = nil

        static let longest: TimeInterval = 6 * 3600
    }
    private(set) var place: Place?
    @ObservationIgnored private var shots: () -> Int? = { nil }
    @ObservationIgnored private var isRunning: () -> Bool = { false }
    @ObservationIgnored private var badStarts = 0

    /// The mode in which the box holds the shutter, as far as the ramp needs it.
    struct BulbBox {
        /// The box's name for the mode: "TRAIL MODE" or "MULTI BOX".
        var mode: String
        var isRunning: () -> Bool
        /// The shutter is open now; false when the box is out of reach.
        var isOpen: () -> Bool
    }
    private(set) var bulb: BulbBox?

    var kind: RampShoot.Kind {
        switch bulb?.mode {
        case nil: return .timelapse
        case "TRAIL MODE": return .trail
        default: return .multi
        }
    }
    /// What this shoot measured so far, for Auto Ramp AI.
    private(set) var shoot: RampShoot?
    @ObservationIgnored var book = RampBook.shared
    /// The live view at the last photo, and the settings it was seen with.
    @ObservationIgnored private var lastLive: (level: Double, settings: String)?

    static let isoChoices: [Double] = [800, 1600, 3200, 6400, 12800]
    var maxISO: Double = UserDefaults.standard.object(forKey: "ramp.maxISO") as? Double ?? 3200 {
        didSet { UserDefaults.standard.set(maxISO, forKey: "ramp.maxISO") }
    }

    /// What stays as the person set it: the shutter, and then the ISO follows the light and the aperture only
    /// where the ISO ends; or else the aperture, and then the shutter and the ISO follow.
    var holdsShutter = UserDefaults.standard.bool(forKey: "ramp.holdsShutter") {
        didSet { UserDefaults.standard.set(holdsShutter, forKey: "ramp.holdsShutter") }
    }

    /// The f-number the person set, and the last ones the ramp set: any other was turned by hand.
    @ObservationIgnored private var ownAperture: Double?
    @ObservationIgnored private var turnedTo: [Double] = []
    /// Closed further, the photos get soft.
    static let smallestAperture = 16.0

    /// Max ISO, or the one the person started with when that is higher (Milky Way starts at 6400).
    private(set) var startISO = 0.0
    var isoCeiling: Double { max(maxISO, startISO) }

    /// How long the camera gets to report a change of mode.
    @ObservationIgnored var modePatience: Duration = .seconds(6)
    /// Focuses the lens on the stars; true = in focus. Tests put their own here.
    @ObservationIgnored var focusOnStars: @MainActor (CameraModel) async -> Bool = StarFocus.focusOnce
    /// Between two looks at the box during a break.
    @ObservationIgnored var beat: Duration = .seconds(1)
    @ObservationIgnored private var sequence: Sequence?
    @ObservationIgnored private var breaksLeft = 0
    @ObservationIgnored private var nextBreak = Date.distantPast
    @ObservationIgnored private var breaking: Task<Void, Never>?
    /// Exposure to go back to when the camera was away at the end of a break.
    @ObservationIgnored private var owed: ExposureRamp.Exposure?
    /// ISO waiting for the shutter to close.
    @ObservationIgnored private var turning: Task<Void, Never>?
    /// Watches that the camera takes the last change.
    @ObservationIgnored private var confirming: Task<Void, Never>?
    /// Between two looks at what the camera reports.
    @ObservationIgnored var confirmBeat: Duration = .milliseconds(250)
    @ObservationIgnored private var interval: () -> Double = { 5 }
    @ObservationIgnored private var measuring = false
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var switching: Task<Void, Never>?
    @ObservationIgnored private var sleepTimer: Task<Void, Never>?
    @ObservationIgnored private var reconnecting: Task<Void, Never>?
    @ObservationIgnored private var demo: Task<Void, Never>?

    var isOn: Bool { phase != .off }
    var currentInterval: Double { interval() }

    /// The person's correction of the brightness to keep, in 1/3 stops: ±0.3, 0.7, 1.0, 1.3, 1.7, 2.0.
    static let evChoices = Array(-6...6)
    static func evText(_ thirds: Int) -> String { thirds == 0 ? "0" : String(format: "%+.1f", Double(thirds) / 3) }
    var ev: Int {
        get { Int((ramp.offset * 3).rounded()) }
        set { if newValue != ev { ramp.offset = Double(newValue) / 3 } }
    }

    /// With `stars`, the timelapse pauses once when the sky is dark enough and the lens is focused on a star.
    /// With `bulb`, the box holds the shutter and only the ISO follows the light.
    func start(_ model: CameraModel, interval: @escaping () -> Double, stars: Sequence? = nil, bulb: BulbBox? = nil,
               place: Place? = nil, isRunning: @escaping () -> Bool = { false }, shots: @escaping () -> Int? = { nil }, resume: Saved? = nil,
               reconnect: @escaping () -> Void) {
        stop()
        camera = model
        self.interval = interval
        ramp = ExposureRamp()
        photos = 0
        startedDark = false
        shoot = nil
        lastLive = nil
        startISO = 0
        ownAperture = resume?.aperture
        turnedTo = resume?.aperture == nil ? [] : [CameraRecipe.fNumber(model.value(.aperture)) ?? 0]
        sequence = stars
        self.bulb = bulb
        self.place = place
        self.isRunning = bulb?.isRunning ?? isRunning
        self.shots = shots
        badStarts = 0
        starBreak = stars == nil ? .none : .planned
        // The Milky Way needs what its own preset has.
        if stars != nil {
            if maxISO < 6400 { maxISO = 6400 }
            // From daylight to the stars is far more than the ISO can follow.
            holdsShutter = false
        }
        breaksLeft = 3
        nextBreak = .distantPast
        owed = nil
        phase = .waiting
        if let resume {
            ramp = resume.ramp
            photos = resume.photos
            startISO = resume.startISO
            shoot = book.shoots.first { $0.id == resume.shoot }
            phase = .running
            if let keep = resume.paused, let stars {
                owed = keep
                Task { [beat] in await Self.resume(stars, beat: beat) }
            }
        }
        model.onPhoto = { [weak self] data in self?.arrived(data) }
        CameraLog.add(resume == nil ? "Auto Ramp on" : "Auto Ramp goes on after \(photos) photos")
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
        if let shoot { book.keep(shoot) }
        if let place { book.remember(nil, camera: place.camera) }
        generation = UUID()
        measuring = false
        phase = .off
        starBreak = .none
        camera?.onPhoto = nil
        for task in [switching, breaking, turning, confirming, sleepTimer, reconnecting, demo] { task?.cancel() }
        allowSleep()
        CameraLog.add("Auto Ramp off after \(photos) photos")
    }

    // MARK: Photos

    private func arrived(_ data: Data) {
        // A burst arrives faster than it is measured: the next photo is as good.
        guard isOn, !measuring, phase != .switching, phase != .focusing else { return }
        let token = generation
        measuring = true
        let frame = camera.flatMap { $0.isLive ? $0.rawFrame : nil }, settings = camera.map(Self.settings) ?? ""
        Task { [weak self] in
            let (reading, live) = await Task.detached(priority: .userInitiated) {
                (PhotoMeter.read(data), frame.flatMap { PhotoMeter.read($0)?.level })
            }.value
            guard let self, self.isOn, self.generation == token else { return }
            self.measuring = false
            // Only the change counts, and only between two looks with the same settings.
            let change = live.flatMap { now in self.lastLive.flatMap { $0.settings == settings ? now - $0.level : nil } }
            self.lastLive = live.map { ($0, settings) }
            if let reading { self.take(reading, live: change) }
        }
    }

    /// Kept for Auto Ramp AI, from the photo that set the brightness on.
    private func record(_ reading: ExposureRamp.Reading, at exposure: ExposureRamp.Exposure, live: Double?, on camera: CameraModel) {
        if shoot == nil {
            shoot = RampShoot(kind: kind, interval: interval(), maxISO: isoCeiling,
                              shutters: camera.options(.shutter).compactMap(CameraRecipe.seconds).sorted(),
                              isos: camera.options(.iso).compactMap { Double($0) }.sorted(), tuning: ramp.tuning)
        }
        guard let started = shoot?.started else { return }
        let opening = exposure.opening.flatMap { abs($0) > 0.05 ? $0 : nil }
        shoot?.samples.append(.init(t: Date().timeIntervalSince(started), level: reading.level, clipped: reading.clipped,
                                    shutter: exposure.shutter, iso: exposure.iso, live: live, ev: ramp.offset,
                                    held: kind == .timelapse && holdsShutter ? true : nil, opening: opening))
        if let shoot, shoot.samples.count % 50 == 0 { book.keep(shoot) }
    }

    private func remember(paused: ExposureRamp.Exposure? = nil) {
        guard let place, ramp.reference != nil else { return }
        book.remember(Saved(place: place, ramp: ramp, photos: photos, startISO: startISO, shots: shots(), shoot: shoot?.id,
                            stars: starBreak == .planned, paused: paused, aperture: ownAperture), camera: place.camera)
    }

    func take(_ reading: ExposureRamp.Reading, live: Double? = nil) {
        guard isOn, phase != .switching, phase != .focusing, let camera else { return }
        guard !camera.hasPendingExposureEdit else { return }
        photos += 1
        keepAwake()
        defer { if phase != .focusing { remember(paused: owed) } }
        if ramp.reference == nil, !ExposureRamp.canStart(with: reading), badStarts < 5 {
            badStarts += 1
            CameraLog.add("Auto Ramp: black or white photo, waiting for the next")
            return
        }
        // Also when it is changed during the shoot.
        ramp.tuning = book.tuning(kind)
        if let bulb {
            take(reading, held: bulb, live: live, on: camera)
            return
        }
        noticeAperture(of: camera)
        var reading = reading
        reading.exposure?.opening = opening(reading.aperture ?? CameraRecipe.fNumber(camera.value(.aperture)))
        if let owed {
            self.owed = nil
            set(owed, on: camera)
            return
        }
        guard ramp.reference != nil else {
            guard let now = reading.exposure ?? exposure(of: camera) else { return }
            let offset = ramp.offset
            ramp.start(with: reading, at: now)
            ramp.offset = offset
            startISO = now.iso
            record(reading, at: now, live: nil, on: camera)
            CameraLog.add("Auto Ramp: first photo, level \(Self.text(reading.level))")
            startedDark = Self.isDarkStart(reading, at: now)
            if startedDark { CameraLog.add("Auto Ramp: the first photo is dark, all others will be as dark") }
            takeOver(at: now)
            return
        }
        guard CameraRecipe.isMode(camera.value(.mode), "M") else {
            if let now = reading.exposure ?? exposure(of: camera) { takeOver(at: now) }
            return
        }
        guard let now = exposure(of: camera) else { return }
        record(reading, at: reading.exposure ?? now, live: live, on: camera)
        switch ramp.add(reading, camera: now, range: range(of: camera), interval: interval(), live: live) {
        case .skipped: break
        case .hold: phase = .running
        case .limit: phase = .limit
        case .change(let next):
            phase = .running
            let before = Self.settings(of: camera)
            set(next, on: camera)
            CameraLog.add("Auto Ramp: \(Self.text(ramp.error)) stops off, \(before) to \(Self.settings(of: camera))")
        }
        if starBreak == .planned, now.stops >= Self.darkEnough { takeStarBreak(at: exposure(of: camera) ?? now) }
    }

    /// The box holds the shutter: mode and shutter stay as they are, the ISO follows.
    private func take(_ reading: ExposureRamp.Reading, held bulb: BulbBox, live: Double?, on camera: CameraModel) {
        turning?.cancel()
        guard camera.isSimulated || bulb.isRunning() else { return }
        // A shutter time of its own: the camera is not on Bulb. The simulated one has no box.
        if !camera.isSimulated, CameraRecipe.seconds(camera.value(.shutter)) != nil, !CameraRecipe.isBulb(camera.value(.mode)) {
            phase = .needsManual
            return
        }
        guard let iso = Double(camera.value(.iso)) else {
            // Auto ISO: go on with the one of this photo.
            if let taken = reading.exposure?.iso { turnISO(to: taken, held: bulb, on: camera) }
            return
        }
        guard ramp.reference != nil else {
            let first = reading.exposure ?? .init(shutter: 1, iso: iso), offset = ramp.offset
            ramp.start(with: reading, at: first)
            ramp.offset = offset
            startISO = first.iso
            record(reading, at: first, live: nil, on: camera)
            phase = .running
            CameraLog.add("Auto Ramp: first photo, \(Int(first.shutter.rounded())) s ISO \(Int(first.iso)), level \(Self.text(reading.level))")
            return
        }
        if let taken = reading.exposure { record(reading, at: taken, live: live, on: camera) }
        let isos = camera.options(.iso).compactMap { Double($0) }
        switch ramp.add(bulb: reading, iso: iso, isos: isos, maxISO: isoCeiling, interval: interval(), live: live) {
        case .skipped: break
        case .hold: phase = .running
        case .limit: phase = .limit
        case .change(let next):
            phase = .running
            CameraLog.add("Auto Ramp: \(Self.text(ramp.error)) stops off, ISO \(Int(iso)) to \(Int(next.iso))")
            turnISO(to: next.iso, held: bulb, on: camera)
        }
    }

    /// Cameras refuse settings during an exposure: wait until the shutter is closed.
    private func turnISO(to iso: Double, held bulb: BulbBox, on camera: CameraModel) {
        turning?.cancel()
        let token = generation
        let original = camera.value(.iso)
        turning = Task { [weak self, weak camera] in
            while !Task.isCancelled {
                guard let self, self.isOn, self.generation == token, let camera,
                      self.camera === camera, !camera.hasPendingExposureEdit, camera.value(.iso) == original,
                      camera.isSimulated || camera.connection == .connected else { return }
                switch ExposureRamp.isoAction(active: camera.isSimulated || bulb.isRunning(), open: bulb.isOpen()) {
                case .discard: return
                case .wait: try? await Task.sleep(for: .milliseconds(200))
                case .send:
                    guard camera.isSimulated || CameraRecipe.seconds(camera.value(.shutter)) == nil
                        || CameraRecipe.isBulb(camera.value(.mode)) else { return }
                    self.setISO(iso, on: camera)
                    return
                }
            }
        }
    }

    // MARK: Stars

    /// The timelapse's own exposure at which Star Focus's test photos show stars on a dark sky and not on a
    /// blown-out one: 13 s at ISO 640 or more. A town's glow may never let it come to that.
    static let darkEnough = log2(80.0)
    /// Far below a usual photo, though the camera still has light to give: more likely a mistake than night.
    static func isDarkStart(_ reading: ExposureRamp.Reading, at exposure: ExposureRamp.Exposure) -> Bool {
        reading.level < -5 && exposure.stops < darkEnough
    }
    /// The first photo sets the brightness of the whole shoot, and it is a dark one.
    private(set) var startedDark = false
    /// Said until the person chose another EV, or let it be.
    var warnsDark: Bool { startedDark && ramp.offset <= 0 && photos <= 40 }

    private func takeStarBreak(at keep: ExposureRamp.Exposure) {
        guard let camera, let sequence, sequence.state() == .running, Date() >= nextBreak else { return }
        phase = .focusing
        keepAwake()
        remember(paused: keep)
        breaksLeft -= 1
        CameraLog.add("Auto Ramp: pause to focus on the stars")
        let token = generation
        breaking = Task { [weak self, beat, focusOnStars] in
            guard !Task.isCancelled else { return }
            sequence.pause()
            // The box says it is paused, and the exposure it may just have started is over.
            for _ in 0..<10 where sequence.state() != .paused { try? await Task.sleep(for: beat) }
            var sharp = false
            if sequence.state() == .paused, !Task.isCancelled {
                try? await Task.sleep(for: beat * Int(keep.shutter + 3))
                if !Task.isCancelled { sharp = await focusOnStars(camera) }
            }
            if self?.generation == token { self?.breakEnded(at: keep, sharp: sharp) }
            // Not part of this task: also after Auto Ramp was turned off, the timelapse has to go on.
            Task { await Self.resume(sequence, beat: beat) }
        }
    }

    /// Asks until the box says it is running, through a lost link too. A Stop on the box ends it.
    private static func resume(_ sequence: Sequence, beat: Duration) async {
        var running = 0
        for _ in 0..<700 {
            switch sequence.state() {
            case .paused: running = 0; sequence.resume()
            // Twice in a row: a slow pause may still be on its way.
            case .running: running += 1
            case .stopped: return
            case .unknown: running = 0
            }
            if running > 1 { return }
            try? await Task.sleep(for: beat * 5)
        }
    }

    private func breakEnded(at keep: ExposureRamp.Exposure, sharp: Bool) {
        guard phase == .focusing, let camera else { return }
        if camera.connection == .connected { set(keep, on: camera) } else { owed = keep }
        phase = .running
        // Clouds pass and the sky gets darker: try again later, but not all night.
        starBreak = sharp ? .focused : (breaksLeft > 0 ? .planned : .failed)
        nextBreak = Date().addingTimeInterval(20 * 60)
        remember(paused: owed)
        CameraLog.add("Auto Ramp: stars \(sharp ? "in focus" : "not found"), timelapse goes on")
        keepAwake()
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
            guard !Task.isCancelled, self?.isOn == true else { return }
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
        return .init(shutter: s, iso: iso, opening: opening(CameraRecipe.fNumber(camera.value(.aperture))))
    }

    private func opening(_ aperture: Double?) -> Double? {
        guard bulb == nil, let own = ownAperture, let aperture, aperture > 0 else { return nil }
        return 2 * log2(own / aperture)
    }

    /// An aperture the ramp did not set is the person's new one.
    private func noticeAperture(of camera: CameraModel) {
        guard let now = CameraRecipe.fNumber(camera.value(.aperture)), now > 0 else { return }
        if ownAperture == nil || (now != ownAperture && !turnedTo.contains(now)) {
            ownAperture = now
            turnedTo = []
        }
    }

    private func range(of camera: CameraModel) -> ExposureRamp.Range {
        var range = ExposureRamp.Range(shutters: camera.options(.shutter).compactMap(CameraRecipe.seconds),
                                       isos: camera.options(.iso).compactMap { Double($0) },
                                       maxShutter: ExposureRamp.maxShutter(interval: interval()), maxISO: isoCeiling)
        if holdsShutter, let now = exposure(of: camera)?.shutter {
            range.hold(now)
            let limit = max(Self.smallestAperture, ownAperture ?? 0)
            range.openings = camera.options(.aperture).compactMap(CameraRecipe.fNumber).filter { $0 > 0 && $0 <= limit }
                .compactMap(opening)
        }
        return range
    }

    /// Sends only what differs.
    private func set(_ next: ExposureRamp.Exposure, on camera: CameraModel) {
        guard !camera.hasPendingExposureEdit else { return }
        let shutters = camera.options(.shutter)
        var sent: [CameraModel.Setting: String] = [:]
        if let i = CameraRecipe.nearest(next.shutter, in: shutters, CameraRecipe.seconds), camera.value(.shutter) != shutters[i] {
            camera.set(.shutter, index: i)
            sent[.shutter] = shutters[i]
        }
        let apertures = camera.options(.aperture)
        if holdsShutter, let own = ownAperture, let opening = next.opening,
           let i = CameraRecipe.nearest(own * pow(2, -opening / 2), in: apertures, CameraRecipe.fNumber),
           camera.value(.aperture) != apertures[i], let f = CameraRecipe.fNumber(apertures[i]) {
            // A camera slow to take it still shows the one before.
            turnedTo = [CameraRecipe.fNumber(camera.value(.aperture)) ?? own, f]
            camera.set(.aperture, index: i)
            sent[.aperture] = apertures[i]
        }
        if let iso = sendISO(next.iso, on: camera) { sent[.iso] = iso }
        confirm(sent, on: camera)
    }

    private func setISO(_ iso: Double, on camera: CameraModel) {
        guard let sent = sendISO(iso, on: camera) else { return }
        confirm([.iso: sent], on: camera)
    }

    /// The value sent, or nil when the camera has it already.
    private func sendISO(_ iso: Double, on camera: CameraModel) -> String? {
        let isos = camera.options(.iso)
        guard let i = CameraRecipe.nearest(iso, in: isos, { Double($0) }), camera.value(.iso) != isos[i] else { return nil }
        camera.set(.iso, index: i)
        return isos[i]
    }

    /// A camera that is exposing or reading its card can answer OK and keep the old value. Its next report
    /// tells; then the value is sent again, until it falls between two exposures.
    private func confirm(_ sent: [CameraModel.Setting: String], on camera: CameraModel) {
        confirming?.cancel()
        guard !sent.isEmpty, !camera.isSimulated else { return }
        let token = generation, end = Date().addingTimeInterval(min(max(interval() * 2, 15), 90))
        // Counted before the task runs: a turn of the ring right after this is the person's.
        let before = camera.edits
        confirming = Task { [weak self, weak camera, confirmBeat] in
            var open = sent, tries = 0
            var edits = before
            while !open.isEmpty, Date() < end {
                try? await Task.sleep(for: confirmBeat)
                // Something else was set meanwhile, by hand or by Star Focus: that counts.
                guard !Task.isCancelled, let self, self.isOn, self.generation == token, let camera, self.camera === camera,
                      camera.connection == .connected, camera.edits == edits else { return }
                open = open.filter { camera.reported[$0.key] != $0.value }
                // The box holds the shutter: only while it is closed.
                if let bulb = self.bulb, bulb.isOpen() || !bulb.isRunning() { continue }
                for (setting, value) in open where camera.reported[setting] != nil {
                    guard let i = camera.options(setting).firstIndex(of: value) else { return }
                    camera.set(setting, index: i)
                    edits = camera.edits
                    tries += 1
                }
            }
            guard tries > 0 || !open.isEmpty, !Task.isCancelled else { return }
            let names = sent.map { "\($0.key.rawValue) \($0.value)" }.sorted().joined(separator: ", ")
            CameraLog.add(open.isEmpty ? "Auto Ramp: \(names) taken, sent again \(tries) times"
                          : "Auto Ramp: \(names) not confirmed, sent again \(tries) times")
        }
    }

    private static func settings(of camera: CameraModel) -> String {
        "\(camera.value(.shutter)) \(camera.value(.aperture)) ISO \(camera.value(.iso))"
    }

    private static func text(_ stops: Double) -> String { String(format: "%+.2f", stops) }

    // MARK: Screen

    /// iOS closes the camera link when the iPhone locks, so the screen stays on while photos keep coming.
    private func keepAwake() {
        Self.awake.insert(ObjectIdentifier(self))
        UIApplication.shared.isIdleTimerDisabled = true
        sleepTimer?.cancel()
        let patience = phase == .focusing ? StarFocus.patience + 120 : max(120, interval() * 4)
        sleepTimer = Task { [weak self] in
            // The next runner may be a long way off, or the camera link down: asleep, the app could not reconnect.
            repeat { try? await Task.sleep(for: .seconds(patience)) } while !Task.isCancelled && self?.isRunning() == true
            if !Task.isCancelled { self?.allowSleep() }
        }
    }

    /// Two cameras can ramp at once: the screen may sleep when neither needs it.
    private static var awake: Set<ObjectIdentifier> = []

    private func allowSleep() {
        Self.awake.remove(ObjectIdentifier(self))
        UIApplication.shared.isIdleTimerDisabled = !Self.awake.isEmpty
    }

    // MARK: Demo

    /// The simulated camera has no sunset: feed the ramp one that loses a stop every 10 photos.
    private func runDemo() async {
        if bulb != nil {
            await runBulbDemo()
            return
        }
        var n = 0.0
        while !Task.isCancelled, let camera {
            if phase != .switching, phase != .focusing, let now = exposure(of: camera) {
                take(.init(level: -2.5 - n / 10 + now.stops + 7, clipped: 0, exposure: now))
                // After the break it is night and stays so.
                n += starBreak == .planned ? 3 : starBreak == .none ? 1 : 0
            }
            try? await Task.sleep(for: .milliseconds(600))
        }
    }

    /// Runners of different speed while it gets dark.
    private func runBulbDemo() async {
        var n = 0
        let seconds = [6.0, 4, 9, 5, 13]
        while !Task.isCancelled, let camera {
            let now = ExposureRamp.Exposure(shutter: seconds[n % seconds.count], iso: Double(camera.value(.iso)) ?? 200)
            take(.init(level: -2.5 - Double(min(n, 25)) / 10 + now.stops - 3.6, clipped: 0, exposure: now))
            n += 1
            try? await Task.sleep(for: .milliseconds(600))
        }
    }
}

/// Brightness and exposure of a JPEG, read from a small copy.
enum PhotoMeter {
    /// Light of about 8 of 255: below it there is only noise.
    static let darkest = 0.0005

    static func read(_ data: Data) -> ExposureRamp.Reading? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { read($0) }
    }

    static func read(_ source: CGImageSource) -> ExposureRamp.Reading? {
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 256] as CFDictionary),
              var reading = read(image) else { return nil }
        let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let exif = info?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        reading.exposure = exposure(exif)
        reading.aperture = (exif?[kCGImagePropertyExifFNumber] as? Double).flatMap { $0 > 0 ? $0 : nil }
        return reading
    }

    static func exposure(_ exif: [CFString: Any]?) -> ExposureRamp.Exposure? {
        guard let shutter = exif?[kCGImagePropertyExifExposureTime] as? Double, shutter > 0,
              let iso = (exif?[kCGImagePropertyExifISOSpeedRatings] as? [Double])?.first, iso > 0 else { return nil }
        return .init(shutter: shutter, iso: iso)
    }

    static func read(_ image: CGImage) -> ExposureRamp.Reading? {
        // 12 x 8 parts of 10 x 10 points.
        let side = 10, across = 12, down = 8
        let width = side * across, height = side * down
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
        let table: [Double] = (0...255).map { log2(max(pow(Double($0) / 255, 2.2), darkest)) }
        var zones = [Double](repeating: 0, count: across * down), clipped = 0
        for y in 0..<height {
            for x in 0..<width {
                let p = Int(pixels[y * width + x])
                zones[(y / side) * across + x / side] += table[p]
                if p >= 250 { clipped += 1 }
            }
        }
        zones = zones.map { $0 / Double(side * side) }
        let level: Double = zones.reduce(0, +) / Double(zones.count)
        return .init(level: level, clipped: Double(clipped) / Double(pixels.count), exposure: nil, zones: zones)
    }
}
