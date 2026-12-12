import SwiftUI
import Observation

/// Camera control for the Live View tab.
///
/// No camera link exists yet: `CameraModel` runs a built-in demo so the whole UI (live view, manual
/// focus, exposure) can be designed and tested now. A real transport (Sony remote over WiFi/BLE, or a
/// relay through the Geopix box) plugs in later by implementing `CameraTransport`.
protocol CameraTransport: AnyObject {
    func focusStep(_ step: CameraModel.FocusStep)
    func setFocusPosition(_ position: Double)
    func setFocusMode(_ mode: CameraModel.FocusMode)
    func set(_ setting: CameraModel.Setting, index: Int)
    func halfPress()
    func shoot()
}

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
    /// 0 = closest focus, 1 = infinity.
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
    @ObservationIgnored weak var transport: CameraTransport?

    var isDemo: Bool { connection == .demo }

    func value(_ s: Setting) -> String {
        let opts = s.options
        let i = settings[s] ?? 0
        return opts.indices.contains(i) ? opts[i] : "--"
    }

    func set(_ s: Setting, index: Int) {
        settings[s] = index
        transport?.set(s, index: index)
    }

    func step(_ step: FocusStep) {
        guard focusMode == .mf else { return }
        moveFocus(to: focusPosition + step.delta)
        transport?.focusStep(step)
    }

    /// Continuous drag from the focus ring.
    func nudgeFocus(by delta: Double) {
        guard focusMode == .mf else { return }
        moveFocus(to: focusPosition + delta)
        transport?.setFocusPosition(focusPosition)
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

    func mark(_ name: String) { marks[name] = focusPosition }

    func recall(_ name: String) {
        guard let v = marks[name] else { return }
        withAnimation(.smooth(duration: 0.6)) { focusPosition = v }
        transport?.setFocusPosition(v)
    }

    func shoot() {
        shots += 1
        flash.toggle()
        transport?.shoot()
    }

    /// Distance shown on the focus scale: 0.3 m … 30 m, then ∞.
    var focusDistanceText: String { Self.distanceText(focusPosition) }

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
