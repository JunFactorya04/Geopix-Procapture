import Foundation

/// One shoot as Auto Ramp measured it: small enough to keep, complete enough to run it again.
struct RampShoot: Codable, Identifiable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case timelapse, trail, multi
        var title: String {
            switch self {
            case .timelapse: return "Timelapse"
            case .trail: return "Trail"
            case .multi: return "Multi Box"
            }
        }
    }

    struct Sample: Codable, Sendable {
        /// Seconds since the first photo.
        var t: Double
        var level: Double
        var clipped: Double
        var shutter: Double
        var iso: Double
        /// Change of the live view since the photo before.
        var live: Double?
        /// The person's EV when it was taken.
        var ev: Double
        /// The person kept the shutter time.
        var held: Bool? = nil
        /// The aperture the ramp chose, see `ExposureRamp.Exposure.opening`.
        var opening: Double? = nil

        var stops: Double { log2(shutter * iso / 100) + (opening ?? 0) }
        /// The light itself, whatever the camera was set to.
        var scene: Double { level - stops }
    }

    var id = UUID()
    var kind: Kind
    var started = Date()
    var interval: Double
    var maxISO: Double
    var shutters: [Double]
    var isos: [Double]
    var tuning: ExposureRamp.Tuning
    var samples: [Sample] = []
}

/// Learns from the person's own shoots: runs each one again with other values, on the light that was
/// measured then, and keeps what stays closest to the target without turning back and forth. How dark
/// night may be is a matter of taste, so that comes from the EV the person chose when it got dark.
enum RampTuner {
    struct Score: Equatable, Sendable {
        /// Mean distance from the target, in stops.
        var off = 0.0
        var turns = 0
        var photos = 0
        /// One turn in 100 photos weighs as much as 0.03 stop.
        var cost: Double { off + 3 * Double(turns) / Double(max(photos, 1)) }
    }

    struct Suggestion: Equatable, Sendable {
        var tuning: ExposureRamp.Tuning
        var before: Score
        var after: Score
    }

    static let fewestPhotos = 60
    /// Shoots looked at, newest first; older ones may be from another place and lens.
    static let shoots = 6
    static let better = 0.95, worse = 1.1

    static let seconds: [Double] = [45, 30, 20, 12, 8]
    static let tolerances: [Double] = [0.2, 0.25, 0.3, 0.35, 0.45]
    static let steps: [Double] = [1.0 / 3, 2.0 / 3, 1]
    static let nights = 0...8
    static let nightStep = 0.025

    /// The shoot again, with another tuning.
    static func replay(_ shoot: RampShoot, _ tuning: ExposureRamp.Tuning) -> Score {
        guard let first = shoot.samples.first else { return Score() }
        var ramp = ExposureRamp(), camera = ExposureRamp.Exposure(shutter: first.shutter, iso: first.iso)
        ramp.tuning = tuning
        ramp.start(with: .init(level: first.level, clipped: first.clipped, exposure: camera), at: camera)
        ramp.offset = first.ev
        let range = ExposureRamp.Range(shutters: shoot.shutters, isos: shoot.isos,
                                       maxShutter: ExposureRamp.maxShutter(interval: shoot.interval), maxISO: shoot.maxISO)
        var score = Score(), sum = 0.0, last = 0.0
        for sample in shoot.samples.dropFirst() {
            if ramp.offset != sample.ev { ramp.offset = sample.ev }
            // In Trail and Multi Box the runner decided the time, now as then.
            if shoot.kind != .timelapse { camera.shutter = sample.shutter }
            var range = range
            // The aperture as it was then: only shutter and ISO are tried anew.
            camera.opening = sample.opening
            if sample.held == true {
                camera.shutter = sample.shutter
                range.hold(sample.shutter)
            }
            let photo = ExposureRamp.Reading(level: sample.scene + camera.stops, clipped: sample.clipped, exposure: camera)
            let decision = shoot.kind == .timelapse
                ? ramp.add(photo, camera: camera, range: range, interval: shoot.interval, live: sample.live)
                : ramp.add(bulb: photo, iso: camera.iso, range: range, interval: shoot.interval, live: sample.live)
            sum += abs(ramp.lastOff)
            score.photos += 1
            guard case .change(let next) = decision else { continue }
            let move = shoot.kind == .timelapse ? next.stops - camera.stops : log2(next.iso / camera.iso)
            if move * last < 0 { score.turns += 1 }
            if move != 0 { last = move }
            if shoot.kind == .timelapse { camera = next } else { camera.iso = next.iso }
        }
        score.off = sum / Double(max(score.photos, 1))
        return score
    }

    static func total(_ scores: [Score]) -> Score {
        let photos = scores.reduce(0) { $0 + $1.photos }
        return Score(off: scores.reduce(0) { $0 + $1.off * Double($1.photos) } / Double(max(photos, 1)),
                     turns: scores.reduce(0) { $0 + $1.turns }, photos: photos)
    }

    /// nil = too little to learn from, or nothing clearly better.
    static func suggest(_ all: [RampShoot], now: ExposureRamp.Tuning) -> Suggestion? {
        let shoots = Array(all.prefix(Self.shoots))
        guard shoots.reduce(0, { $0 + $1.samples.count }) >= fewestPhotos else { return nil }
        let own = shoots.map { replay($0, now) }, before = total(own)
        var best = now, after = before
        for seconds in seconds {
            for tolerance in tolerances {
                for step in steps {
                    if Task.isCancelled { return nil }
                    var tuning = now
                    tuning.seconds = seconds
                    tuning.tolerance = tolerance
                    tuning.maxStep = step
                    let scores = shoots.map { replay($0, tuning) }, sum = total(scores)
                    // Good on average is not enough: no shoot may get clearly worse.
                    guard sum.cost < min(after.cost, before.cost * better),
                          zip(scores, own).allSatisfy({ $0.cost <= $1.cost * worse + 0.01 }) else { continue }
                    best = tuning
                    after = sum
                }
            }
        }
        var candidate = best
        candidate.night = night(shoots, now: now.night)
        if candidate != best {
            let scores = shoots.map { replay($0, candidate) }
            let sum = total(scores)
            if sum.cost < before.cost * better,
               zip(scores, own).allSatisfy({ $0.cost <= $1.cost * worse + 0.01 }) {
                best = candidate
                after = sum
            }
        }
        return best == now ? nil : Suggestion(tuning: best, before: before, after: after)
    }

    /// A shoot left at the same EV votes for the night it had.
    static func night(_ shoots: [RampShoot], now: Double) -> Double {
        let votes = shoots.compactMap { shoot -> Double? in
            guard let first = shoot.samples.first else { return nil }
            // Light lost since the first photo, in stops; negative in a sunrise.
            let lost = shoot.samples.map { (first.scene - $0.scene, $0.ev) }
            let far = lost.filter { abs($0.0) >= 3 }
            guard far.count >= 10 else { return nil }
            let near = lost.filter { abs($0.0) < 1 }.map(\.1)
            let usual = near.isEmpty ? 0 : near.reduce(0, +) / Double(near.count)
            let pull = far.reduce(0) { $0 + ($1.1 - usual) / $1.0 } / Double(far.count)
            return shoot.tuning.night - pull
        }
        guard !votes.isEmpty else { return now }
        let steps = (votes.reduce(0, +) / Double(votes.count) / nightStep).rounded()
        let wanted = min(max(steps, Double(nights.lowerBound)), Double(nights.upperBound)) * nightStep
        return abs(wanted - now) < nightStep * 0.9 ? now : wanted
    }
}
