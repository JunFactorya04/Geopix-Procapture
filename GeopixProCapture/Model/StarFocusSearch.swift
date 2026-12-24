import Foundation

/// Finds the lens position with the smallest star. The star's size squared is a parabola of the lens
/// position, so a sweep across the best point and a fit find it between two motor steps, even though
/// each single measurement is noisy.
///
/// Positions count motor commands of one strength, because a camera only promises that equal commands
/// move equally far. A sweep starts on the far side and goes nearer: infinity lies close to the far end
/// stop, where commands move nothing. The way back repeats the sweep from its start, so the play of the
/// lens and the end stop have the same effect both times.
struct StarFocusSearch {
    struct Point: Equatable, Sendable {
        /// Commands towards near.
        var x: Int
        var hfd: Double
    }

    enum Action: Equatable {
        /// Turn the lens by this many commands (positive = far), then by `takeSecond`, then measure.
        case move(Int)
        /// The lens is at the best position.
        case done(hfd: Double)
        case failed(Reason)
    }

    enum Reason: Equatable { case noStar, noMinimum }

    private enum Stage { case start, sweep, verify }

    static let maxPoints = 40
    /// Places without a star before the search goes to the lens's far end and starts from there.
    static let maxMissed = 12
    static let farOut = 60

    private(set) var points: [Point] = []
    /// Fitted best position and star size, for the curve on screen.
    private(set) var fit: (centre: Double, hfd: Double, slope: Double)?
    private(set) var x = 0
    private var stage: Stage = .start
    private var stride = 1
    private var back = 6
    private var restarts = 0
    private var missed = 0
    private var triedFar = false
    /// Points since the step size last changed.
    private var flat = 0
    /// Where the current sweep began.
    private var home = 0
    private var target = 0
    /// First star of the sweep before this one.
    private var lastFirst: Double?
    private var retries = 0

    /// Give the star's size at the current position (nil = not visible), get the next thing to do.
    mutating func next(_ hfd: Double?) -> Action {
        switch stage {
        case .start:
            stage = .sweep
            return begin(at: -back)
        case .sweep: return sweep(hfd)
        case .verify: return verify(hfd)
        }
    }

    private mutating func go(_ commands: Int) -> Action {
        x += commands
        return .move(-commands)
    }

    /// Goes to the far side of the best point, to sweep across it from there.
    private mutating func begin(at position: Int) -> Action {
        points = []
        fit = nil
        missed = 0
        flat = 0
        home = position
        return go(position - x)
    }

    private mutating func sweep(_ hfd: Double?) -> Action {
        guard let hfd else {
            missed += 1
            // Far out of focus a star fades into the sky: keep going, but not for ever.
            if !points.isEmpty, missed >= 2 { return bestIsBehind ? restart() : finish() }
            if missed <= Self.maxMissed {
                // Nothing here: look around in bigger and bigger steps.
                if missed % 4 == 0, stride < 8 { stride *= 2 }
                return go(stride)
            }
            guard !triedFar else { return .failed(.noStar) }
            triedFar = true
            stride = 2
            return begin(at: home - Self.farOut)
        }
        // Found with big steps: go over this place again in small ones.
        if points.isEmpty, stride > 1, missed > 0 {
            let wide = stride
            stride = 1
            return begin(at: x - wide - 2)
        }
        missed = 0
        points.append(Point(x: x, hfd: hfd))
        flat += 1
        guard let best = points.min(by: { $0.hfd < $1.hfd }), let bestIndex = points.firstIndex(of: best) else { return go(stride) }
        let after = points.count - 1 - bestIndex
        if bestIsBehind, after >= 2, hfd > best.hfd * 1.25 { return restart() }
        if after >= 2, hfd > best.hfd * 1.5 || after >= 8 && hfd > best.hfd * 1.25 { return finish() }
        // Hardly any change over many steps: take bigger ones.
        if flat >= 8, stride < 8 {
            let recent = points.suffix(8).map(\.hfd)
            if let low = recent.min(), let high = recent.max(), high < low * 1.15 {
                stride *= 2
                flat = 0
            }
        }
        if points.count >= Self.maxPoints { return .failed(.noMinimum) }
        return go(stride)
    }

    /// The sweep never came down to its smallest star, so the real one lies before its start.
    private var bestIsBehind: Bool {
        guard let low = points.map(\.hfd).min(), let i = points.firstIndex(where: { $0.hfd == low }) else { return false }
        return (points.prefix(i).map(\.hfd).max() ?? 0) < low * 1.2
    }

    private mutating func restart() -> Action {
        guard let first = points.first else { return .failed(.noMinimum) }
        // Starting further out gave the same first star: the lens is at its far end stop, and the best
        // place it can reach is in this sweep.
        if let before = lastFirst, abs(before / first.hfd - 1) < 0.1, points.count >= 4 { return finish() }
        lastFirst = first.hfd
        guard restarts < 5 else { return .failed(.noMinimum) }
        restarts += 1
        back *= 2
        return begin(at: first.x - back)
    }

    private mutating func finish() -> Action {
        guard let best = points.min(by: { $0.hfd < $1.hfd }) else { return .failed(.noStar) }
        fit = Self.fit(Self.moving(points))
        var centre = Double(best.x)
        if let fit, abs(fit.centre - centre) <= Double(3 * stride) { centre = max(fit.centre, Double(points[0].x)) } else { fit = nil }
        target = Int(centre.rounded())
        stage = .verify
        // Back to the start of the sweep, then forward again to the best point.
        second = -(target - home)
        defer { x = target }
        return .move(x - home)
    }

    /// The return trip is two moves; the caller makes them one after the other and then measures.
    private var second: Int?

    /// Commands still to make before measuring. Call after every `move`.
    mutating func takeSecond() -> Int? {
        defer { second = nil }
        return second
    }

    private mutating func verify(_ hfd: Double?) -> Action {
        guard let best = points.map(\.hfd).min() else { return .failed(.noStar) }
        // The smallest of many noisy measurements is a lucky one: compare with the curve, and leave a
        // third of a pixel for stars hardly bigger than one.
        if let hfd, hfd <= max(best, fit?.hfd ?? 0) * 1.2 + 0.3 { return .done(hfd: hfd) }
        // Not where the curve said: something moved. Look once more around here.
        guard retries < 2 else { return .failed(.noMinimum) }
        retries += 1
        stage = .sweep
        restarts = 0
        lastFirst = nil
        stride = max(stride / 2, 1)
        back = 6 * stride
        return begin(at: target - back)
    }

    /// Enough measurements close to the best point; with fewer the motor commands were too coarse.
    var isFine: Bool {
        guard let low = points.map(\.hfd).min() else { return false }
        return points.filter { $0.hfd < low * 2 }.count >= 5
    }

    /// Without the first points while the gears took up their play: the lens had not moved yet.
    static func moving(_ points: [Point]) -> [Point] {
        var kept = points[...]
        while kept.count > 5, let first = kept.first, abs(kept[kept.startIndex + 1].hfd / first.hfd - 1) < 0.05 { kept.removeFirst() }
        return Array(kept)
    }

    /// Least squares of hfd² = a + b (x − c)², over the points within about twice the smallest size.
    static func fit(_ points: [Point]) -> (centre: Double, hfd: Double, slope: Double)? {
        guard let low = points.map(\.hfd).min() else { return nil }
        var used = points.filter { $0.hfd <= low * 2.5 }
        if used.count < 5 { used = Array(points.sorted { $0.hfd < $1.hfd }.prefix(5)) }
        guard used.count >= 4 else { return nil }
        let mid = Double(used.map(\.x).reduce(0, +)) / Double(used.count)
        // Weighted normal equations for y = p + q u + r u²; small stars are measured more exactly.
        var s = [Double](repeating: 0, count: 5), t = [Double](repeating: 0, count: 3)
        for point in used {
            let u = Double(point.x) - mid, y = point.hfd * point.hfd, weight = 1 / (y * y)
            var power = weight
            for k in 0..<5 {
                s[k] += power
                if k < 3 { t[k] += power * y }
                power *= u
            }
        }
        func det(_ m: [[Double]]) -> Double {
            m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1])
                - m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0])
                + m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0])
        }
        let rows = [[s[0], s[1], s[2]], [s[1], s[2], s[3]], [s[2], s[3], s[4]]]
        let whole = det(rows)
        guard abs(whole) > 1e-12 else { return nil }
        func solve(_ column: Int) -> Double {
            var m = rows
            for r in 0..<3 { m[r][column] = t[r] }
            return det(m) / whole
        }
        let p = solve(0), q = solve(1), r = solve(2)
        guard r > 0 else { return nil }
        let u = -q / (2 * r)
        return (mid + u, max(p - q * q / (4 * r), 0.25).squareRoot(), r.squareRoot())
    }
}
