import Foundation

extension CameraTransport {
    func focusNudgeEnded() {}
    func focusMove(steps: Int) { focusNudge(Double(steps) * CanonCCAPITransport.nudgePerFineStep) }
}

/// How the on-screen MF ring drives a real lens. Turned slowly, one tooth is one of the camera's
/// finest focus steps; turned fast, each tooth is worth up to six. The lens stops with the finger:
/// no coasting, and steps the camera has not taken yet are dropped.
enum FocusRingFeel: String, CaseIterable {
    case fine = "Fine", normal = "Normal", fast = "Fast"

    private static let key = "live.focusRing"
    static var saved: FocusRingFeel {
        get { UserDefaults.standard.string(forKey: key).flatMap { FocusRingFeel(rawValue: $0) } ?? .normal }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }

    var factor: Double {
        switch self {
        case .fine: return 0.5
        case .normal: return 1
        case .fast: return 2
        }
    }

    /// Ring speed in points a second: below `slow` the ring is at its finest, from `quick` on at its coarsest.
    static let slow = 150.0, quick = 1000.0, maxGain = 6.0

    static func gain(speed: Double) -> Double {
        let t = min(max((abs(speed) - slow) / (quick - slow), 0), 1)
        return 1 + (maxGain - 1) * t * t * (3 - 2 * t)
    }

    /// Fine focus steps for a drag of `points` at `speed`.
    func steps(points: Double, speed: Double, tooth: Double) -> Double {
        points / tooth * factor * Self.gain(speed: speed)
    }
}

/// Ring steps waiting for the camera, at most one command's worth, so the lens never runs behind the finger.
struct FocusRingQueue {
    /// Largest step the camera takes in one command.
    static let command = 7
    private(set) var pending = 0

    mutating func add(_ steps: Int) {
        if pending.signum() * steps.signum() < 0 { pending = 0 } // turned back: forget the old direction
        pending = max(-Self.command, min(Self.command, pending + steps))
    }

    mutating func take() -> Int {
        defer { pending = 0 }
        return pending
    }

    /// Finger up: at most the last fine step still goes out.
    mutating func release() { pending = pending.signum() }
}

/// Settings only. Counted from touch-down, so the rate of touch events cannot change the count.
struct SettingDetents {
    static let pitch = 27.0
    /// A click falls past the middle between two teeth, and going back needs as much again: a finger that
    /// rests or lifts on the edge cannot make the value jump to and fro.
    static let grip = 0.62
    private(set) var count = 0
    /// How many values are left on either side; the ring stops there.
    var room: ClosedRange<Int>?
    private var origin = 0.0
    private var place = 0.0

    /// Points from one value to the next.
    private let travel: Double

    init(room: ClosedRange<Int>? = nil, travel: Double = SettingDetents.pitch) {
        self.room = room
        self.travel = travel
    }

    mutating func move(points: Double) -> Int {
        guard points.isFinite, abs(points) < 1_000_000 else { return 0 }
        place = (points - origin) / travel
        if let room {
            // Past the last value the finger slides over the ring, so turning back counts at once.
            let end = min(Double(room.upperBound) + Self.grip, max(Double(room.lowerBound) - Self.grip, place))
            origin += (place - end) * travel
            place = end
        }
        var next = count
        // The smallest slack keeps a finger exactly on the edge from depending on rounding.
        while place - Double(next) >= Self.grip - 1e-9 { next += 1 }
        while Double(next) - place >= Self.grip - 1e-9 { next -= 1 }
        if let room { next = min(room.upperBound, max(room.lowerBound, next)) }
        let delta = next - count
        count = next
        return delta
    }

    /// Pushed against the last value.
    var isAtEnd: Bool {
        guard let room else { return false }
        return (count == room.upperBound && place - Double(count) > 0.5) || (count == room.lowerBound && Double(count) - place > 0.5)
    }

    /// Where the ring is drawn, in points: it holds on to its tooth, then gives way to the next one.
    var shown: Double {
        let away = place - Double(count)
        return (Double(count) + away * (0.35 + 0.65 * min(1, abs(away) / Self.grip))) * travel
    }

    /// Clicks left below and above `value`.
    static func room(_ value: Double, step: Double, range: ClosedRange<Double>) -> ClosedRange<Int> {
        let down = Int(((value - range.lowerBound) / step - 1e-6).rounded(.up)), up = Int(((range.upperBound - value) / step - 1e-6).rounded(.up))
        return -max(0, down)...max(0, up)
    }

    /// The value to engrave `k` clicks from `current`: every second one, as all of them would touch.
    static func mark(_ current: Double, _ k: Int, step: Double, range: ClosedRange<Double>) -> Double? {
        if k == 0 { return current }
        let tick = Int((current / step).rounded()) + k
        let value = Double(tick) * step
        guard tick % 2 == 0, value > range.lowerBound - step / 2, value < range.upperBound + step / 2 else { return nil }
        return value
    }

    static func value(_ current: Double, clicks: Int, step: Double, range: ClosedRange<Double>) -> Double {
        let tick = (current / step).rounded() + Double(clicks)
        let result = (tick * step * 100).rounded() / 100
        return min(range.upperBound, max(range.lowerBound, result))
    }
}
