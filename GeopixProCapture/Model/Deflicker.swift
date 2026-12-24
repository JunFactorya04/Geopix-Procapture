import Foundation

/// Evens out the brightness of a timelapse: Auto Ramp and the camera change the exposure in 1/3 stops,
/// which would show as small jumps in the video. Works on the measured brightness of each photo, in stops.
enum Deflicker: String, CaseIterable, Sendable {
    case off = "Off", soft = "Soft", strong = "Strong"

    /// Photos over which the brightness is smoothed (standard deviation). Strong is longer than the
    /// time between two changes of the exposure in slow light.
    var reach: Double {
        switch self {
        case .off: return 0
        case .soft: return 6
        case .strong: return 20
        }
    }

    /// Never more than this on one photo, in stops.
    static let limit = 1.0

    /// Exposure to add to each photo, in stops.
    func gains(_ levels: [Double]) -> [Double] {
        guard reach > 0, levels.count > 2 else { return levels.map { _ in 0 } }
        let smooth = Self.curve(levels, reach: reach)
        return zip(smooth, levels).map { min(max($0 - $1, -Self.limit), Self.limit) }
    }

    /// Straight lines fitted around every photo, so a sunset stays a slope up to its very ends. A second
    /// pass gives photos far off the curve (headlights, a person in front) little say.
    static func curve(_ y: [Double], reach: Double) -> [Double] {
        var trust = y.map { _ in 1.0 }
        var out = fit(y, trust: trust, reach: reach)
        for i in y.indices { trust[i] = 1 / (1 + pow((y[i] - out[i]) / 0.25, 2)) }
        out = fit(y, trust: trust, reach: reach)
        return out
    }

    private static func fit(_ y: [Double], trust: [Double], reach: Double) -> [Double] {
        let half = Int(reach * 3)
        let bell = (0...half).map { exp(-pow(Double($0) / reach, 2) / 2) }
        return y.indices.map { i in
            var s = 0.0, sx = 0.0, sxx = 0.0, sy = 0.0, sxy = 0.0
            for j in max(0, i - half)...min(y.count - 1, i + half) {
                let x = Double(j - i), w = bell[abs(j - i)] * trust[j]
                s += w
                sx += w * x
                sxx += w * x * x
                sy += w * y[j]
                sxy += w * x * y[j]
            }
            let d = s * sxx - sx * sx
            return abs(d) < 1e-9 ? y[i] : (sxx * sy - sx * sxy) / d
        }
    }

    /// Star Focus takes its test photos in a pause of the timelapse: a short run with a much shorter time
    /// and a higher ISO, after which the old exposure is back. They do not belong in the video.
    static func testShots(_ exposures: [ExposureRamp.Exposure?]) -> Set<Int> {
        var out = Set<Int>(), i = 1
        while i < exposures.count {
            guard let before = exposures[i - 1], let now = exposures[i], isTest(now, against: before) else {
                i += 1
                continue
            }
            var end = i
            while end < exposures.count, let e = exposures[end], isTest(e, against: before) { end += 1 }
            let back = end < exposures.count ? exposures[end] : nil
            if end - i <= 60, let back, abs(log2(back.shutter / before.shutter)) < 0.7 { out.formUnion(i..<end) }
            i = end + 1
        }
        return out
    }

    private static func isTest(_ e: ExposureRamp.Exposure, against timelapse: ExposureRamp.Exposure) -> Bool {
        log2(timelapse.shutter / e.shutter) > 1.5 && log2(e.iso / timelapse.iso) > 1
    }
}

/// Picking a long run of photos: the first and the last are enough.
enum PickRange {
    /// Everything from the first to the last picked one; nil when nothing between them is missing.
    static func filled<ID: Hashable>(_ picked: Set<ID>, in list: [ID]) -> Set<ID>? {
        guard picked.count > 1, let first = list.firstIndex(where: picked.contains),
              let last = list.lastIndex(where: picked.contains) else { return nil }
        let all = picked.union(list[first...last])
        return all.count > picked.count ? all : nil
    }
}
