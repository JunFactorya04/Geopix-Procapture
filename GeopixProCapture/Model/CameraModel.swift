import SwiftUI
import Observation

/// One camera maker's remote-control link. The Live View UI only talks to `CameraModel`; each brand
/// plugs in its own transport (Canon CCAPI first, then Sony, Ricoh, …).
@MainActor
protocol CameraTransport: AnyObject {
    func start()
    func stop()
    func focusStep(_ step: CameraModel.FocusStep)
    /// Continuous focus-ring movement (fraction of the full range); the transport turns it into steps.
    func focusNudge(_ delta: Double)
    /// The finger left the ring: drop the movement that has not been sent.
    func focusNudgeEnded()
    /// Move by a known number of fine steps (back to a mark); nothing is dropped.
    func focusMove(steps: Int)
    /// Star Focus: `count` equal motor commands (negative = near); returns when the camera took them all.
    func focusDrive(strength: Int, count: Int) async
    /// Star Focus: the camera's own magnifier around a unit point, nil = off. false = not offered.
    func magnify(at point: CGPoint?) async -> Bool
    func setFocusMode(_ mode: CameraModel.FocusMode)
    func set(_ setting: CameraModel.Setting, value: String)
    func halfPress()
    func shoot(autofocus: Bool)
    /// Canon: list and download files on the card (see CameraPhotos.swift for the defaults).
    var canBrowseCard: Bool { get }
    func listCard(limit: Int) async throws -> [CardFile]
    func cardImage(_ file: CardFile, thumbnail: Bool) async throws -> Data
    /// The original file (full size, RAW too) downloaded to a temporary file, with its expected size.
    func cardOriginal(_ file: CardFile) async throws -> (URL, Int64?)
    /// Video: switch the body to movie mode where the remote API allows it (Canon WiFi + USB; Sony records from Photo via its MOVIE button), start / stop recording.
    func setMovieMode(_ on: Bool)
    func record(_ start: Bool)
    /// Smaller live pictures for more of them a second (only where the camera offers it).
    func setSmoothLiveView(_ on: Bool)
    /// Video: change what the camera records (file format, frame rate, quality, picture profile).
    func setMovie(_ setting: CameraModel.MovieSetting, value: String)
    /// Touch AF: move the camera's AF frame to a unit point on the live picture (see TouchAF.swift).
    func moveAFFrame(to point: CGPoint, thenFocus: Bool)
}

/// Camera makers. Canon is first (official CCAPI); the others plug in later as their own transport.
enum CameraBrand: String, CaseIterable, Identifiable {
    case canon = "Canon", sony = "Sony", ricoh = "Ricoh GR", nikon = "Nikon", fujifilm = "Fujifilm"
    var id: String { rawValue }
    var available: Bool { self == .canon || self == .sony }
}

/// Camera state for the Live View tab. With no camera linked it runs a demo lens, so the UI can be
/// used and tested without hardware.
@MainActor
@Observable
final class CameraModel {
    enum Connection: Equatable { case demo, connecting, connected }
    enum FocusMode: String, CaseIterable { case mf = "MF", afs = "AF-S", afc = "AF-C" }

    /// Sony-style focus drive: three step sizes towards near or far.
    enum FocusStep: CaseIterable {
        case nearLarge, nearMedium, nearSmall, farSmall, farMedium, farLarge

        var delta: Double {
            switch self {
            case .nearLarge: return -0.06
            case .nearMedium: return -0.015
            case .nearSmall: return -0.003
            case .farSmall: return 0.003
            case .farMedium: return 0.015
            case .farLarge: return 0.06
            }
        }

        var symbol: String {
            switch self {
            case .nearLarge: return "chevron.left.2"
            case .nearMedium: return "chevron.left"
            case .nearSmall: return "minus"
            case .farSmall: return "plus"
            case .farMedium: return "chevron.right"
            case .farLarge: return "chevron.right.2"
            }
        }

        /// Fine steps each button is worth (for the step counter on a real lens).
        var weight: Int {
            switch self {
            case .nearSmall, .farSmall: return 1
            case .nearMedium, .farMedium: return 5
            case .nearLarge, .farLarge: return 20
            }
        }

        var label: String {
            switch self {
            case .nearLarge: return "Near, large step"
            case .nearMedium: return "Near, medium step"
            case .nearSmall: return "Near, fine step"
            case .farSmall: return "Far, fine step"
            case .farMedium: return "Far, medium step"
            case .farLarge: return "Far, large step"
            }
        }
    }

    enum Setting: String, CaseIterable, Identifiable {
        case mode = "Mode", shutter = "Shutter", aperture = "Aperture", iso = "ISO", ev = "EV", wb = "WB", drive = "Drive"
        var id: String { rawValue }

        var options: [String] {
            switch self {
            case .mode: return ["M", "A", "S", "P"]
            case .shutter: return ["30\"", "15\"", "8\"", "4\"", "2\"", "1\"", "1/2", "1/4", "1/8", "1/15", "1/30", "1/60",
                                   "1/125", "1/250", "1/500", "1/1000", "1/2000", "1/4000", "1/8000"]
            case .aperture: return ["f/1.4", "f/2", "f/2.8", "f/4", "f/5.6", "f/8", "f/11", "f/16", "f/22"]
            case .iso: return ["Auto", "100", "200", "400", "800", "1600", "3200", "6400", "12800"]
            case .ev: return stride(from: -9, through: 9, by: 1).map { $0 == 0 ? "±0" : String(format: "%+.1f", Double($0) / 3) }
            case .wb: return ["Auto", "Daylight", "Shade", "Cloudy", "Tungsten", "Fluor.", "Flash"]
            case .drive: return ["Single", "Cont. Lo", "Cont. Mid", "Cont. Hi", "Timer 2s", "Timer 10s"]
            }
        }
    }

    enum PeakingColor: String, CaseIterable { case red = "Red", yellow = "Yellow", white = "White", blue = "Blue"
        var color: Color { Color(red: Double(rgb.0) / 255, green: Double(rgb.1) / 255, blue: Double(rgb.2) / 255) }
        var rgb: (UInt8, UInt8, UInt8) {
            switch self {
            case .red: return (255, 40, 40)
            case .yellow: return (255, 225, 0)
            case .white: return (255, 255, 255)
            case .blue: return (40, 140, 255)
            }
        }
    }

    /// Peaking sensitivity, as on Sony/Canon bodies: how many of the strongest edges get painted.
    enum PeakingLevel: String, CaseIterable { case low = "Low", mid = "Mid", high = "High"
        var fraction: Float { self == .low ? 0.04 : (self == .mid ? 0.08 : 0.14) }
    }

    var connection: Connection = .demo {
        didSet { if connection == .connected, oldValue != .connected { connectedAt = Date() } }
    }
    var focusMode: FocusMode = .mf
    /// Demo lens: 0 = closest focus, 1 = infinity.
    var focusPosition: Double = 0.42
    var focusPoint = CGPoint(x: 0.5, y: 0.55) {
        didSet { assist.resetPeak(); refreshAssist() }
    }
    var magnification: Double = 1
    /// Why a tap could not move the camera's AF frame (shown briefly over the live picture).
    var touchAFHint: String?
    /// Sum of Near/Far step-button moves, so the on-screen focus ring can roll with them.
    var ringKick: Double = 0
    /// Photos pulled from the camera after each shot (newest last), for review.
    var photos: [CameraPhoto] = []
    /// Auto Ramp measures every new photo.
    @ObservationIgnored var onPhoto: ((Data) -> Void)?
    var peaking = true { didSet { refreshAssist() } }
    var peakingColor: PeakingColor = .red { didSet { refreshAssist() } }
    var peakingLevel: PeakingLevel = .mid { didSet { refreshAssist() } }
    var zebra = false { didSet { refreshAssist() } }
    /// Zebra threshold in percent of full brightness.
    var zebraLevel = 95 { didSet { refreshAssist() } }
    var showHistogram = true
    /// Picture-in-picture ×4 loupe around the focus point while the full frame stays visible.
    var loupe = false
    var grid = true
    var marks: [String: Double] = [:]
    var settings: [Setting: Int] = [.mode: 0, .shutter: 14, .aperture: 2, .iso: 2, .ev: 9, .wb: 0, .drive: 0]

    // MARK: Photo / video

    enum CaptureMode: String, CaseIterable { case photo = "Photo", video = "Video" }
    var captureMode: CaptureMode = .photo
    var recording = false
    var recordStart: Date?
    /// "4K 25p" etc. when the camera reports it.
    var movieFormat: String?
    /// What the camera records in Video, and the values it accepts right now (see MovieSettings.swift).
    var movieValues: [MovieSetting: String] = [:]
    var movieOptions: [MovieSetting: [String]] = [:]
    @ObservationIgnored var pendingMovie: [MovieSetting: Task<Void, Never>] = [:]
    /// When REC was last pressed here, until the camera confirms it.
    @ObservationIgnored var recPressedAt: Date?
    /// Look on the live picture in Video (preview only).
    let lut = LiveLUT()
    /// The body itself is set to movie. false only when the app cannot switch it and REC would not work (Canon body switch); nil = unknown / not needed.
    var cameraInMovieMode: Bool?
    /// Digital zoom steps of the live picture.
    static let zoomLevels: [Double] = [1, 2, 5, 10]
    /// The camera's own clock against the real time (see CameraClock.swift).
    var clock: CameraClock.State = .unknown
    /// Compared on this link already.
    @ObservationIgnored var clockChecked = false
    /// A timelapse or another long shoot runs: its photos must not jump in time.
    @ObservationIgnored var shootRuns: () -> Bool = { false }
    func clockHeld() -> Bool { recording || transfers > 0 || shootRuns() }
    var shots = 0
    var flash = false
    /// Latest live-view frame from a real camera (nil in demo).
    var frame: UIImage?
    var cameraName = ""
    var lastError: String?
    /// Focus steps sent since connecting (a real lens reports no distance over the network).
    var focusSteps = 0
    /// Values the camera says it accepts, per setting (replaces the built-in lists).
    var remoteOptions: [Setting: [String]] = [:]
    @ObservationIgnored private(set) var transport: CameraTransport?
    /// Peaking, zebra, histogram and the sharpness meter, computed from the live frames.
    let assist = FocusAssist()
    @ObservationIgnored private var demoRenderQueued = false

    /// False for a real camera slot: when its link drops it shows "offline" instead of the demo lens.
    var demoAllowed = true
    /// Live-view frames per second actually shown (updated once a second).
    var fps: Double = 0
    /// The camera's live-view picture size: true = small and smoother, false = large; nil = no choice offered.
    var smoothLiveView: Bool?
    /// Peaking/zebra/histogram analysis runs only while this camera's monitor is on screen.
    @ObservationIgnored var analysisEnabled = true
    /// Viewfinders showing this camera right now.
    @ObservationIgnored var viewers = 0
    @ObservationIgnored private var lastAnalysis = Date.distantPast
    /// The assists need no more than this, however fast the pictures come.
    static let analysisGap = 0.07
    @ObservationIgnored private var fpsCount = 0
    @ObservationIgnored private var pendingSend: [Setting: Task<Void, Never>] = [:]
    @ObservationIgnored private var fpsWindowStart = Date()

    init() {}

    /// Screenshots: three demo photos to review (the old `-demoReview` launch argument).
    func loadDemoReviewPhotos() {
        for (n, f) in [0.24, DemoScene.middle.depth, DemoScene.foreground.depth].enumerated() {
            focusPosition = f
            shots = n + 1
            addDemoPhoto()
        }
        focusPosition = 0.42
        shots = 0
    }

    var analysisOptions: FocusAnalyzer.Options {
        var o = FocusAnalyzer.Options()
        o.peaking = peaking
        o.peakingFraction = peakingLevel.fraction
        o.peakingRGB = peakingColor.rgb
        o.zebra = zebra
        o.zebraLevel = Float(zebraLevel) / 100
        o.region = CGRect(x: focusPoint.x - 0.075, y: focusPoint.y - 0.11, width: 0.15, height: 0.22)
        return o
    }

    /// Transports hand every decoded live-view frame here.
    /// `raw` = the camera's own picture when `image` has a look on it: the assists measure that one.
    func showFrame(_ image: UIImage, raw: CGImage? = nil) {
        frame = image
        rawFrame = raw ?? image.cgImage
        lastFrameAt = Date()
        everConnected = true
        if linkHealth == .reconnecting {
            CameraLog.add("Live picture back after \(reconnectAttempt) reconnect(s)")
            linkHealth = .good
        }
        reconnectAttempt = 0
        countFrame()
        if analysisEnabled, Date().timeIntervalSince(lastAnalysis) >= Self.analysisGap, let cg = rawFrame {
            lastAnalysis = Date()
            assist.submit(cg, options: analysisOptions)
        }
    }

    @ObservationIgnored private var decoding = false
    @ObservationIgnored private var pendingInput: LiveInput?
    /// Newest picture without a look.
    @ObservationIgnored private(set) var rawFrame: CGImage?

    enum LiveInput: @unchecked Sendable { case jpeg(Data), image(UIImage) }

    /// Live-view JPEG from a transport: decoded off the main thread while the next frame is fetched.
    /// If frames arrive faster than they decode, the older waiting one is dropped (always show the newest).
    /// In Video the chosen look is applied in the same step.
    func showJPEG(_ data: Data) { show(.jpeg(data)) }

    func show(_ input: LiveInput) {
        guard !decoding else {
            pendingInput = input
            return
        }
        let cube = captureMode == .video ? lut.cube : nil
        if case .image(let image) = input, cube == nil {
            showFrame(image)
            return
        }
        decoding = true
        Task { @MainActor [weak self] in
            let (image, raw) = await Self.decodeFrame(input, cube: cube)
            guard let self else { return }
            self.decoding = false
            if let image, self.transport != nil { self.showFrame(image, raw: raw) }
            if let next = self.pendingInput {
                self.pendingInput = nil
                self.show(next)
            }
        }
    }

    /// The picture to show and, when a look was applied, the one without it.
    nonisolated static func decodeFrame(_ input: LiveInput, cube: LUTCube?) async -> (UIImage?, raw: CGImage?) {
        await Task.detached(priority: .userInitiated) {
            let image: UIImage?
            switch input {
            case .jpeg(let data): image = UIImage(data: data)?.preparingForDisplay()
            case .image(let ready): image = ready
            }
            guard let cube, let raw = image?.cgImage, let looked = LiveLUTMath.apply(cube, to: raw) else { return (image, nil) }
            return (UIImage(cgImage: looked), raw)
        }.value
    }

    /// The camera answered with the picture already on screen: the link is alive, but it is not a new frame.
    func repeatedFrame() {
        lastFrameAt = Date()
        countFrame(new: false)
    }

    func setSmoothLiveView(_ on: Bool) {
        smoothLiveView = on
        transport?.setSmoothLiveView(on)
    }

    private func countFrame(new: Bool = true) {
        if new { fpsCount += 1 }
        let elapsed = Date().timeIntervalSince(fpsWindowStart)
        if elapsed >= 1 {
            fps = Double(fpsCount) / elapsed
            fpsCount = 0
            fpsWindowStart = Date()
        }
    }

    func refreshAssist() {
        assist.refresh(options: analysisOptions)
    }

    /// Demo lens: render the simulated scene to pixels (throttled) so the assists run on a real image.
    func scheduleDemoRender() {
        guard isDemo, demoAllowed, !demoRenderQueued else { return }
        demoRenderQueued = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(70))
            guard let self else { return }
            self.demoRenderQueued = false
            guard self.isDemo, let image = Self.renderDemoScene(focus: self.focusPosition, scale: 4 / 3) else { return }
            self.assist.submit(image, options: self.analysisOptions)
        }
    }

    /// The demo scene as pixels: 360 × 240 pt (the on-screen viewfinder size) times `scale`.
    static func renderDemoScene(focus: Double, scale: CGFloat) -> CGImage? {
        let renderer = ImageRenderer(content: DemoSceneView(focus: focus, peaking: false, peakingColor: .clear)
            .frame(width: 360, height: 240))
        renderer.scale = scale
        renderer.isOpaque = true
        return renderer.cgImage
    }

    func startSimulatedCamera(name: String) {
        disconnect()
        let t = SimulatedCameraTransport(model: self)
        transport = t
        cameraName = name
        identified = true
        clock = .right
        connection = .connected
        focusPosition = DemoScene.foreground.depth
        if name.contains("Sony") {
            applyMovie(values: [.file: "XAVC S 4K", .rate: "25p", .quality: "140M 4:2:2 10bit", .profile: "Off"],
                       options: [.file: ["XAVC HS 4K", "XAVC S 4K", "XAVC S HD", "XAVC S-I 4K", "XAVC S-I HD"],
                                 .rate: ["50p", "25p"], .quality: ["140M 4:2:2 10bit", "100M 4:2:0 8bit", "60M 4:2:0 8bit"],
                                 .profile: ["Off"] + (1...11).map { "PP\($0)" }])
            if name.contains("FX30") {
                let list = ["200", "250", "320", "400", "500", "640", "800", "1000", "1250", "1600", "2000", "2500", "3200"]
                applyMovie(values: movieValues.merging([.ei: "800"]) { $1 }, options: movieOptions.merging([.ei: list]) { $1 })
            }
        }
        t.start()
    }

    var isDemo: Bool { connection == .demo }
    /// A real camera whose link is down (it never shows the demo lens or its values).
    var isOffline: Bool { isDemo && !demoAllowed }
    /// "24.8 fps", "offline" or "demo".
    var statusText: String { isOffline ? "offline" : (isDemo ? "demo" : String(format: "%.1f fps", fps)) }

    func options(_ s: Setting) -> [String] { remoteOptions[s] ?? s.options }

    func value(_ s: Setting) -> String {
        // A real camera that has reported nothing yet: the built-in lists are not its values.
        if !demoAllowed, connection != .connected, remoteOptions.isEmpty { return "--" }
        let opts = options(s)
        let i = settings[s] ?? 0
        return opts.indices.contains(i) ? opts[i] : "--"
    }

    var hasPendingExposureEdit: Bool {
        pendingSend[.iso] != nil || pendingSend[.shutter] != nil || pendingSend[.aperture] != nil || pendingSend[.mode] != nil
    }

    func set(_ s: Setting, index: Int) {
        settings[s] = index
        let opts = options(s)
        settling[s] = nil
        reported[s] = nil
        edits += 1
        if opts.indices.contains(index) { transport?.set(s, value: opts[index]) }
    }

    /// What the camera itself said since the last value was sent with `set`; nil = nothing yet.
    @ObservationIgnored private(set) var reported: [Setting: String] = [:]
    /// Grows with every value set, by the app or by hand.
    @ObservationIgnored private(set) var edits = 0

    /// What was sent and is not confirmed yet. A camera goes on reporting the old value for a moment.
    @ObservationIgnored private var settling: [Setting: String] = [:]
    /// What the camera said meanwhile.
    @ObservationIgnored private var heard: [Setting: String] = [:]
    @ObservationIgnored private var settleTasks: [Setting: Task<Void, Never>] = [:]
    static let settleTime = 1.5

    private func settle(_ s: Setting, on value: String) {
        settling[s] = value
        heard[s] = nil
        settleTasks[s]?.cancel()
        settleTasks[s] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.settleTime))
            guard !Task.isCancelled, let self else { return }
            // Not taken by the camera: its own value counts again.
            self.settling[s] = nil
            if let value = self.heard.removeValue(forKey: s), self.pendingSend[s] == nil { self.show(s, value) }
        }
    }

    private func show(_ s: Setting, _ value: String) {
        // Written only when it changes: every write draws all the cells and the ring again.
        if let i = options(s).firstIndex(of: value), settings[s] != i { settings[s] = i }
    }

    /// Dial turns: show the new value at once, send it to the camera once the dial rests (300 ms).
    func setSoon(_ s: Setting, index: Int) {
        let opts = options(s)
        guard opts.indices.contains(index) else { return }
        settings[s] = index
        edits += 1
        pendingSend[s]?.cancel()
        pendingSend[s] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            self.pendingSend[s] = nil
            if self.transport != nil { self.settle(s, on: opts[index]) }
            self.transport?.set(s, value: opts[index])
        }
    }

    /// A transport reports a setting's current value and, optionally, what the camera accepts.
    func applyRemote(_ s: Setting, value: String?, ability: [String]?) {
        if let ability, !ability.isEmpty, remoteOptions[s] != ability {
            // Another list: the value on screen keeps its name, not its place.
            let now = settings[s].flatMap { options(s).indices.contains($0) ? options(s)[$0] : nil }
            remoteOptions[s] = ability
            if let now { show(s, now) }
        }
        if let value { reported[s] = value }
        guard let value, pendingSend[s] == nil else { return } // the dial is being turned: the finger wins
        if let sent = settling[s] {
            guard value == sent else {
                heard[s] = value
                return
            }
            settling[s] = nil
            heard[s] = nil
            settleTasks[s]?.cancel()
        }
        show(s, value)
    }

    // MARK: Connection

    /// Asked as soon as a WiFi camera says who it is, before any other command goes to it.
    @ObservationIgnored var identify: ((_ name: String, _ id: String?) -> Bool)?
    /// The camera on this link is the expected one (or was accepted as new).
    private(set) var identified = false
    /// Another camera answered at the remembered address. Nothing is sent to it until the user says so.
    private(set) var stranger: CameraIdentity?

    /// A transport reports who answered. false = stop here; the link is already closed.
    func accepts(name: String, id: String?) -> Bool {
        guard identify?(name, id) ?? true else {
            refuse(CameraIdentity(name: name, id: id))
            return false
        }
        cameraName = name
        identified = true
        return true
    }

    func refuse(_ other: CameraIdentity) {
        disconnect()
        stranger = other
        lastError = "\(CameraCatalog.friendlyName(other.name)) answered here. It is not the camera you linked before. Tap Reconnect to use it."
    }

    /// Before the camera's IP is known: "Connecting…" while the app looks for it.
    func beginSearch() {
        disconnect()
        lastError = nil
        connection = .connecting
    }

    func connect(brand: CameraBrand, host: String) { connect(brand: brand, host: host, fresh: true) }

    /// `fresh` = the user asked for this camera; false = the app reopening a link it lost or parked.
    private func connect(brand: CameraBrand, host: String, fresh: Bool) {
        disconnect(resetRecovery: fresh)
        lastError = nil
        focusSteps = 0
        marks = [:]
        let trimmed = host.trimmingCharacters(in: .whitespaces)
        CameraLog.add("Connect \(brand.rawValue) host \"\(trimmed)\"")
        switch brand {
        case .canon where CameraEntry.cable(trimmed):
            guard let device = USBCameraBrowser.shared.device(host: trimmed, brand: brand) else {
                lastError = "No camera on the USB-C port. Plug in a data cable and turn the camera on (Wi-Fi off)."
                return
            }
            connection = .connecting
            let t = CanonPTPUSBTransport(usbDevice: PTPUSBClient(device: device), model: self)
            transport = t
            t.start()
        case .canon:
            connection = .connecting
            let t = CanonCCAPITransport(host: trimmed, model: self)
            transport = t
            t.start()
        case .sony where CameraEntry.cable(trimmed):
            guard let device = USBCameraBrowser.shared.device(host: trimmed, brand: brand) else {
                lastError = "No camera on the USB-C port. Plug in the cable and set the camera's USB mode to Remote Shooting."
                return
            }
            connection = .connecting
            let t = SonyPTPTransport(usbDevice: PTPUSBClient(device: device), model: self)
            transport = t
            t.start()
        case .sony:
            connection = .connecting
            let t = SonyPTPTransport(host: trimmed, model: self)
            transport = t
            t.start()
        default:
            lastError = "\(brand.rawValue) is not supported yet"
        }
        linkBrand = brand
        linkHost = trimmed
        openedAt = Date()
        if transport != nil { startWatchdog() }
    }

    /// When the last live-view frame arrived (to spot a link that died while the app was away).
    @ObservationIgnored private(set) var lastFrameAt: Date?
    var isSimulated: Bool { transport is SimulatedCameraTransport }

    /// Live means frames are still arriving; a socket that iOS froze in the background stops them.
    var isLive: Bool {
        connection == .connected && (lastFrameAt.map { Date().timeIntervalSince($0) < 2 } ?? false)
    }

    /// App going away for a while: close the session cleanly so the camera accepts us again,
    /// but keep the last picture and settings on screen.
    func suspend() {
        reconnectTask?.cancel()
        reconnectTask = nil
        watchdog?.cancel()
        watchdog = nil
        linkHealth = .good
        guard !isSimulated, transport != nil else { return }
        CameraLog.add("Suspend link (app in background)")
        transport?.stop()
        transport = nil
        identified = false
        connection = .connecting
        fps = 0
    }

    /// App back on screen: open a new session to the same IP (no scan). The last frame stays
    /// until the first new one, so the monitor looks live at once.
    func resume(brand: CameraBrand, host: String) {
        guard !isSimulated else { return }
        reconnectAttempt = 0
        reopen(brand: brand, host: host)
        CameraLog.add("Resume link to \(host)")
    }

    /// New session to the same camera, keeping the picture, name, marks and settings on screen.
    private func reopen(brand: CameraBrand, host: String) {
        let keep = (frame, cameraName, marks, focusSteps, remoteOptions)
        connect(brand: brand, host: host, fresh: false)
        frame = keep.0
        cameraName = keep.1
        marks = keep.2
        focusSteps = keep.3
        remoteOptions = keep.4
        // The camera is gone for now (cable out, …): count it as a failed attempt.
        if transport == nil { connectionFailed(lastError ?? "camera not found") }
    }

    func disconnect() { disconnect(resetRecovery: true) }

    private func disconnect(resetRecovery: Bool) {
        watchdog?.cancel()
        watchdog = nil
        if resetRecovery {
            reconnectTask?.cancel()
            reconnectTask = nil
            reconnectAttempt = 0
            everConnected = false
            linkHealth = .good
            linkBrand = nil
            suggestCable = false
        }
        lastFrameAt = nil
        lastActivity = nil
        clock = .unknown
        clockChecked = false
        identified = false
        stranger = nil
        transport?.stop()
        transport = nil
        connection = .demo
        frame = nil
        rawFrame = nil
        pendingInput = nil
        movieOptions = [:]
        if resetRecovery {
            movieValues = [:]
            movieFormat = nil
        }
        recPressedAt = nil
        assist.clear()
        scheduleDemoRender()
        cameraName = ""
        remoteOptions = [:]
        smoothLiveView = nil
        fps = 0
    }

    /// A transport gave up. A camera that was already showing pictures gets a few quiet retries
    /// (last picture stays, "Reconnecting" on top) before the slot goes offline.
    func connectionFailed(_ message: String) {
        if everConnected, linkBrand != nil, !isSimulated, reconnectAttempt < Self.maxReconnects {
            scheduleReconnect(reason: message)
            return
        }
        if reconnectAttempt > 0 { CameraLog.add("Gave up after \(reconnectAttempt) reconnects: \(message)") }
        disconnect()
        lastError = message
    }

    // MARK: Link health

    enum LinkHealth: Equatable { case good, weak, reconnecting }

    /// Good, weak (slow or gappy picture) or reconnecting; drives the status dot and hints.
    var linkHealth: LinkHealth = .good
    /// Retry number while reconnecting (1…maxReconnects).
    var reconnectAttempt = 0
    /// Sony over WiFi has stayed slow for a while: suggest the USB-C cable.
    var suggestCable = false
    static let maxReconnects = 4
    /// No new picture for this long (after pictures were coming) = the link is stuck.
    static let stallSeconds = 4.0
    /// First picture after connecting may take longer (camera starts its live view).
    static let firstFrameSeconds = 10.0

    @ObservationIgnored private var everConnected = false
    @ObservationIgnored private var linkBrand: CameraBrand?
    @ObservationIgnored private var linkHost = ""
    @ObservationIgnored private var connectedAt: Date?
    @ObservationIgnored private var openedAt: Date?
    /// A session that has not opened after this long is stuck (cable session that never answers).
    static let openSeconds = 20.0
    /// Sony over WiFi may be waiting for the user to choose OK on its pairing question.
    static func openLimit(brand: CameraBrand?, host: String) -> Double {
        brand == .sony && !CameraEntry.cable(host) ? PTPIPClient.pairingSeconds + 10 : openSeconds
    }
    @ObservationIgnored private var lastActivity: Date?
    @ObservationIgnored private var transfers = 0
    @ObservationIgnored private var weakSince: Date?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?

    /// Tests: run `t` as if `connect` had made it for this camera.
    func attachForTesting(_ t: CameraTransport, brand: CameraBrand, host: String) {
        disconnect()
        transport = t
        linkBrand = brand
        linkHost = host
        openedAt = Date()
        connection = .connecting
    }

    /// A transport pauses live view for a big download (a shot from the card): no stall alarm meanwhile.
    func beginTransfer() { transfers += 1 }

    func endTransfer() {
        transfers = max(transfers - 1, 0)
        lastActivity = Date()
    }

    /// Status dot colour shared by the console, the grid and the full-screen monitor.
    func statusColor(offline: Bool) -> Color {
        if offline { return .red }
        if isDemo { return .green }
        if connection == .connecting || linkHealth != .good { return .orange }
        return .green
    }

    private func startWatchdog() {
        watchdog?.cancel()
        watchdog = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.checkLink()
            }
        }
    }

    /// Once a second: spots a frozen picture (iOS left the camera's WiFi, a read that never came back,
    /// a hung cable session) and reopens the link instead of leaving a still image on screen.
    private func checkLink() {
        guard transport != nil, !isSimulated else { return }
        let now = Date()
        if connection == .connecting, let openedAt, now.timeIntervalSince(openedAt) > Self.openLimit(brand: linkBrand, host: linkHost) {
            connectionFailed("the camera did not open a session")
            return
        }
        guard connection == .connected else { return }
        let since = [lastFrameAt, lastActivity, connectedAt].compactMap { $0 }.max() ?? now
        let age = now.timeIntervalSince(since)
        let hadFrame = lastFrameAt.map { $0 >= (connectedAt ?? .distantPast) } ?? false
        if transfers == 0, age > (hadFrame ? Self.stallSeconds : Self.firstFrameSeconds) {
            connectionFailed(hadFrame ? "no live picture for \(Int(age)) s" : "the camera sent no live picture")
            return
        }
        if age > 2 { fps = 0 }
        let weak = transfers == 0 && hadFrame && (age > 1.5 || fps < 6)
        if weak {
            if weakSince == nil { weakSince = now }
        } else {
            weakSince = nil
        }
        let health: LinkHealth = weak ? .weak : .good
        if linkHealth != health { linkHealth = health }
        let cable = linkBrand == .sony && !CameraEntry.cable(linkHost)
            && (weakSince.map { now.timeIntervalSince($0) > 6 } ?? false)
        if suggestCable != cable { suggestCable = cable }
    }

    private func scheduleReconnect(reason: String) {
        guard let brand = linkBrand else { return }
        let host = linkHost
        reconnectAttempt += 1
        let attempt = reconnectAttempt
        CameraLog.add("Link lost (\(reason)); reconnect \(attempt)/\(Self.maxReconnects)")
        watchdog?.cancel()
        watchdog = nil
        transport?.stop()
        transport = nil
        identified = false
        connection = .connecting
        linkHealth = .reconnecting
        fps = 0
        reconnectTask?.cancel()
        reconnectTask = Task { @MainActor [weak self] in
            // 1, 2, 4, 8 s: give iOS time to rejoin the WiFi or the camera time to free its session.
            try? await Task.sleep(for: .seconds(min(pow(2, Double(attempt - 1)), 8)))
            guard !Task.isCancelled, let self, self.linkHealth == .reconnecting else { return }
            self.reopen(brand: brand, host: host)
        }
    }

    // MARK: Focus

    func step(_ step: FocusStep) {
        guard focusMode == .mf, !isOffline else { return }
        ringKick += step.delta
        if isDemo {
            moveFocus(to: focusPosition + step.delta)
        } else {
            focusSteps += step.delta < 0 ? -step.weight : step.weight
        }
        transport?.focusStep(step)
    }

    /// Continuous drag from the focus ring.
    func nudgeFocus(by delta: Double) {
        guard focusMode == .mf, !isOffline else { return }
        if isDemo { moveFocus(to: focusPosition + delta) }
        transport?.focusNudge(delta)
    }

    func endFocusNudge() { transport?.focusNudgeEnded() }

    /// How much the MF ring moves the lens (Fine / Normal / Fast), remembered on this phone.
    var ringFeel = FocusRingFeel.saved { didSet { FocusRingFeel.saved = ringFeel } }

    func moveFocus(to value: Double) {
        focusPosition = min(max(value, 0), 1)
        scheduleDemoRender()
    }

    func setFocusMode(_ mode: FocusMode) {
        focusMode = mode
        transport?.setFocusMode(mode)
    }

    /// AF once (half press): in the demo the lens snaps to the subject under the focus point.
    func autofocusOnce() {
        guard !isOffline else { return }
        transport?.halfPress()
        guard isDemo else { return }
        let target = DemoScene.depth(at: focusPoint)
        withAnimation(.smooth(duration: 0.45)) { focusPosition = target }
        scheduleDemoRender()
    }

    func mark(_ name: String) { marks[name] = isDemo ? focusPosition : Double(focusSteps) }

    func recall(_ name: String) {
        guard let v = marks[name] else { return }
        if isDemo {
            withAnimation(.smooth(duration: 0.6)) { focusPosition = v }
            scheduleDemoRender()
        } else {
            // Over the network a lens has no absolute position: replay the step difference.
            let diff = Int(v) - focusSteps
            guard diff != 0 else { return }
            transport?.focusMove(steps: diff)
            focusSteps = Int(v)
        }
    }

    func setCaptureMode(_ mode: CaptureMode) {
        guard mode != captureMode else { return }
        // Only a recording made here is stopped; one the camera reports while in Photo is left alone.
        if recording, captureMode == .video { toggleRecording() }
        captureMode = mode
        transport?.setMovieMode(mode == .video)
    }

    /// Video: REC button. Demo / no transport just runs the timer.
    func toggleRecording() {
        guard recording || !isOffline, canCommand else { return }
        recording.toggle()
        recordStart = recording ? Date() : nil
        recPressedAt = Date()
        flash.toggle()
        transport?.record(recording)
    }

    /// Zoom −/+ through 1×, 2×, 5×, 10×.
    func zoom(_ direction: Int) {
        let levels = Self.zoomLevels
        let i = levels.lastIndex { $0 <= magnification } ?? 0
        magnification = levels[min(max(i + direction, 0), levels.count - 1)]
    }

    /// While the link is being opened again a command would go nowhere: no shot counted, no flash.
    var canCommand: Bool { connection != .connecting }

    func shoot() {
        guard !isOffline, canCommand else { return }
        shots += 1
        flash.toggle()
        transport?.shoot(autofocus: focusMode != .mf)
        if transport == nil, isDemo { addDemoPhoto() }
        if transport != nil, !isSimulated { watchForShot() }
    }

    // MARK: Shot feedback

    /// Why the last shot did not show up for review (camera setting, RAW only …); nil when fine.
    var shotHint: String?
    /// The last shot came without a JPEG, so nothing can be measured.
    var rawOnly = false
    @ObservationIgnored private var shotWatch: Task<Void, Never>?
    static let shotWaitSeconds = 8.0

    /// After the app's own shutter: if no picture arrives in time, say what to check on the camera.
    private func watchForShot() {
        let before = photos.count
        shotWatch?.cancel()
        shotWatch = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.shotWaitSeconds))
            guard !Task.isCancelled, let self, self.photos.count == before, self.connection == .connected else { return }
            CameraLog.add("No picture \(Int(Self.shotWaitSeconds)) s after the shot")
            self.shotHint = Self.missingShotHint(self.linkBrand)
        }
    }

    static func missingShotHint(_ brand: CameraBrand?) -> String {
        switch brand {
        case .sony:
            return "No picture came back. On the camera: Network › Transfer/Remote › PC Remote Function › Still Img. Save Dest. › PC+Camera, RAW+J PC Save Img › JPEG Only, and shoot JPEG or RAW+JPEG."
        case .canon:
            return "No picture came back. Check the camera has a card and is in photo mode."
        default:
            return "No picture came back from the camera."
        }
    }

    /// The camera sent a RAW file only: there is no JPEG to show.
    func receivedRawOnly() {
        rawOnly = true
        CameraLog.add("Shot is RAW only: no preview")
        shotHint = "RAW shot: no preview here. Shoot RAW+JPEG and set PC Remote Function › RAW+J PC Save Img › JPEG Only."
    }

    /// Demo: distance 0.3 m … 30 m, then ∞. Real camera: fine steps moved since connecting.
    var focusDistanceText: String {
        isOffline ? "--" : isDemo ? Self.distanceText(focusPosition) : (focusSteps == 0 ? "0" : String(format: "%+d", focusSteps))
    }

    static func markText(_ value: Double, demo: Bool) -> String {
        demo ? distanceText(value) : String(format: "%+d", Int(value))
    }

    static func distanceText(_ p: Double) -> String {
        if p >= 0.985 { return "∞" }
        let m = 0.3 * pow(100, p)
        return m < 10 ? String(format: "%.2f m", m) : String(format: "%.0f m", m)
    }
}

/// The demo viewfinder scene: three layers at different depths so manual focus visibly works.
enum DemoScene {
    struct Layer { let depth: Double; let name: String }
    static let foreground = Layer(depth: 0.32, name: "runner")
    static let middle = Layer(depth: 0.6, name: "track")
    static let background = Layer(depth: 0.93, name: "hills")

    static func depth(at point: CGPoint) -> Double {
        if point.y < 0.42 { return background.depth }
        if abs(point.x - 0.5) < 0.16 && point.y > 0.35 { return foreground.depth }
        return middle.depth
    }
}

/// Stands in for a camera in screenshots: renders the demo scene at live-view resolution and feeds
/// it through `showFrame`, and drives the demo lens from the focus buttons, like a real transport.
@MainActor
final class SimulatedCameraTransport: CameraTransport {
    private weak var model: CameraModel?
    private var queued = false

    init(model: CameraModel) { self.model = model }

    private var loop: Task<Void, Never>?
    private var lastFrame: (focus: Double, image: UIImage)?

    /// Frames keep coming like a real live view (~15 fps), so the fps readout is real too.
    func start() {
        loop = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.render()
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }
    func stop() { loop?.cancel() }

    func focusStep(_ step: CameraModel.FocusStep) {
        move(by: Double(step.delta < 0 ? -step.weight : step.weight) * 0.003)
    }

    func focusNudge(_ delta: Double) { move(by: delta) }
    func setFocusMode(_ mode: CameraModel.FocusMode) {}
    func set(_ setting: CameraModel.Setting, value: String) {}
    func halfPress() {}
    func shoot(autofocus: Bool) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            self?.model?.addDemoPhoto()
        }
    }

    private func move(by delta: Double) {
        guard let model else { return }
        model.focusPosition = min(max(model.focusPosition + delta, 0), 1)
        render()
    }

    /// About the size of a Sony live-view JPEG (1024 × 680), throttled to ~15 fps.
    private func render() {
        guard !queued else { return }
        queued = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard let self, let model = self.model else { return }
            self.queued = false
            // Same focus as the last frame: resend it (a camera streams even when nothing changes).
            if let last = self.lastFrame, last.focus == model.focusPosition {
                model.show(.image(last.image))
            } else if let cg = CameraModel.renderDemoScene(focus: model.focusPosition, scale: 1024 / 360) {
                let image = UIImage(cgImage: cg)
                self.lastFrame = (model.focusPosition, image)
                model.show(.image(image))
            }
        }
    }
}
