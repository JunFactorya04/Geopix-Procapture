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
    func setFocusMode(_ mode: CameraModel.FocusMode)
    func set(_ setting: CameraModel.Setting, value: String)
    func halfPress()
    func shoot(autofocus: Bool)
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
        case mode = "Mode", shutter = "Shutter", aperture = "Aperture", iso = "ISO", ev = "EV", wb = "WB"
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
            }
        }
    }

    enum PeakingColor: String, CaseIterable { case red = "Red", yellow = "Yellow", white = "White"
        var color: Color { self == .red ? .red : (self == .yellow ? .yellow : .white) }
    }

    var connection: Connection = .demo
    var focusMode: FocusMode = .mf
    /// Demo lens: 0 = closest focus, 1 = infinity.
    var focusPosition: Double = 0.42
    var focusPoint = CGPoint(x: 0.5, y: 0.55)
    var magnification: Double = 1
    var peaking = true
    var peakingColor: PeakingColor = .red
    var grid = true
    var marks: [String: Double] = [:]
    var settings: [Setting: Int] = [.mode: 0, .shutter: 14, .aperture: 2, .iso: 2, .ev: 9, .wb: 0]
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
    @ObservationIgnored private var transport: CameraTransport?

    var isDemo: Bool { connection == .demo }

    func options(_ s: Setting) -> [String] { remoteOptions[s] ?? s.options }

    func value(_ s: Setting) -> String {
        let opts = options(s)
        let i = settings[s] ?? 0
        return opts.indices.contains(i) ? opts[i] : "--"
    }

    func set(_ s: Setting, index: Int) {
        settings[s] = index
        let opts = options(s)
        if opts.indices.contains(index) { transport?.set(s, value: opts[index]) }
    }

    /// A transport reports a setting's current value and, optionally, what the camera accepts.
    func applyRemote(_ s: Setting, value: String?, ability: [String]?) {
        if let ability, !ability.isEmpty { remoteOptions[s] = ability }
        if let value, let i = options(s).firstIndex(of: value) { settings[s] = i }
    }

    // MARK: Connection

    func connect(brand: CameraBrand, host: String) {
        disconnect()
        lastError = nil
        focusSteps = 0
        marks = [:]
        let trimmed = host.trimmingCharacters(in: .whitespaces)
        switch brand {
        case .canon:
            connection = .connecting
            let t = CanonCCAPITransport(host: trimmed, model: self)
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
    }

    func disconnect() {
        transport?.stop()
        transport = nil
        connection = .demo
        frame = nil
        cameraName = ""
        remoteOptions = [:]
    }

    func connectionFailed(_ message: String) {
        disconnect()
        lastError = message
    }

    // MARK: Focus

    func step(_ step: FocusStep) {
        guard focusMode == .mf else { return }
        if isDemo {
            moveFocus(to: focusPosition + step.delta)
        } else {
            focusSteps += step.delta < 0 ? -step.weight : step.weight
        }
        transport?.focusStep(step)
    }

    /// Continuous drag from the focus ring.
    func nudgeFocus(by delta: Double) {
        guard focusMode == .mf else { return }
        if isDemo { moveFocus(to: focusPosition + delta) }
        transport?.focusNudge(delta)
    }

    func moveFocus(to value: Double) {
        focusPosition = min(max(value, 0), 1)
    }

    func setFocusMode(_ mode: FocusMode) {
        focusMode = mode
        transport?.setFocusMode(mode)
    }

    /// AF once (half press): in the demo the lens snaps to the subject under the focus point.
    func autofocusOnce() {
        transport?.halfPress()
        guard isDemo else { return }
        let target = DemoScene.depth(at: focusPoint)
        withAnimation(.smooth(duration: 0.45)) { focusPosition = target }
    }

    func mark(_ name: String) { marks[name] = isDemo ? focusPosition : Double(focusSteps) }

    func recall(_ name: String) {
        guard let v = marks[name] else { return }
        if isDemo {
            withAnimation(.smooth(duration: 0.6)) { focusPosition = v }
        } else {
            // Over the network a lens has no absolute position: replay the step difference.
            let diff = Int(v) - focusSteps
            guard diff != 0 else { return }
            transport?.focusNudge(Double(diff) * CanonCCAPITransport.nudgePerFineStep)
            focusSteps = Int(v)
        }
    }

    func shoot() {
        shots += 1
        flash.toggle()
        transport?.shoot(autofocus: focusMode != .mf)
    }

    /// Demo: distance 0.3 m … 30 m, then ∞. Real camera: fine steps moved since connecting.
    var focusDistanceText: String {
        isDemo ? Self.distanceText(focusPosition) : (focusSteps == 0 ? "0" : String(format: "%+d", focusSteps))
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
