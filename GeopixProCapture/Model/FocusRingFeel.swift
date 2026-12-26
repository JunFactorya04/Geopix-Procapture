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

/// Settings only. Measure from touch-down so event rate cannot change the count.
struct SettingDetents {
    static let pitch = 27.0
    private(set) var count = 0
    mutating func move(points: Double) -> Int {
        guard points.isFinite, abs(points) < 1_000_000 else { return 0 }
        let next = Int((points / Self.pitch).rounded(.toNearestOrAwayFromZero))
        let delta = next - count
        count = next
        return delta
    }

    static func value(_ current: Double, clicks: Int, step: Double, range: ClosedRange<Double>) -> Double {
        let tick = (current / step).rounded() + Double(clicks)
        let result = (tick * step * 100).rounded() / 100
        return min(range.upperBound, max(range.lowerBound, result))
    }
}
