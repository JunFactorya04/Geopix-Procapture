import Foundation

/// Decides the exposure of a timelapse that runs through sunset or sunrise. Pure arithmetic: photo
/// brightness in, shutter and ISO out. `AutoRamp` connects it to a camera.
struct ExposureRamp: Codable, Sendable {
    enum ISOAction { case discard, wait, send }
    static func isoAction(active: Bool, open: Bool) -> ISOAction {
        guard active else { return .discard }
        return open ? .wait : .send
    }

    static func bulbOpen(trail: Bool, state: Int?) -> Bool? {
        guard let state, (trail ? 0...2 : 1...4).contains(state) else { return nil }
        return state == (trail ? 1 : 3)
    }

    /// What one photo looks like.
    struct Reading: Codable, Equatable, Sendable {
        /// Mean of log2(linear luminance): one unit is about one stop.
        var level: Double
        /// Part of the frame that is blown out, 0...1.
        var clipped: Double
        /// The exposure written in the photo itself, when it has one.
        var exposure: Exposure?
        /// The same mean for every part of the frame, row by row.
        var zones: [Double]? = nil
        /// The f-number written in the photo.
        var aperture: Double? = nil
    }

    struct Exposure: Codable, Equatable, Sendable {
        var shutter: Double
        var iso: Double
        /// How many stops the aperture is wider than the person's own; nil = it is not turned.
        var opening: Double? = nil
        /// Stops above 1 s at ISO 100 with the person's aperture.
        var stops: Double { log2(shutter * iso / 100) + (opening ?? 0) }
    }

    /// What the camera offers, cut to what the timelapse allows; both lists ascending.
    struct Range: Equatable {
        var shutters: [Double]
        var isos: [Double]
        /// Apertures the ramp may use, see `Exposure.opening`; empty = it stays.
        var openings: [Double] = []

        init(shutters: [Double], isos: [Double], maxShutter: Double, maxISO: Double) {
            let times = Set(shutters).sorted()
            let kept = times.filter { $0 <= maxShutter + 0.001 }
            self.shutters = kept.isEmpty ? Array(times.prefix(1)) : kept
            // Below ISO 100 is a pushed-down 100 on most bodies: less highlight room, no gain.
            let real = Set(isos).filter { $0 >= 100 }.sorted()
            let quiet = real.filter { $0 <= maxISO }
            self.isos = quiet.isEmpty ? Array(real.prefix(1)) : quiet
        }

        /// Only this shutter time, unless the interval is too short for it.
        mutating func hold(_ shutter: Double) {
            guard let longest = shutters.last, shutter <= longest * 1.05 else { return }
            shutters = [shutter]
        }

        var isUsable: Bool { !shutters.isEmpty && !isos.isEmpty }
    }

    /// What Control › Auto Ramp AI can turn. The plain values were tuned on simulated twilight.
    struct Tuning: Codable, Equatable, Sendable {
        /// Photos are averaged over this many seconds.
        var seconds = 20.0
        /// Errors under this are left alone.
        var tolerance = 0.3
        /// Biggest move after one reading.
        var maxStep = 2.0 / 3
        /// The target drops by this much per stop the scene has lost.
        var night = 0.1
        /// How far the target may drop while more is blown out than in the first photo.
        var protect = 0.0
    }

    enum Decision: Equatable {
        /// The photo may be from before the last change, and does not say.
        case skipped
        case hold
        case change(Exposure)
        /// Wrong brightness, and nothing left to turn.
        case limit
    }

    /// Sunset and sunrise go one way: go on with the usual tolerance, turn back only for this many times more.
    /// Takes away most of the back and forth that clouds and headlights cause; tuned on simulated twilight
    /// at 2 to 60 s intervals.
    static let turnBack = 2.0
    /// Right after Brighter or Darker: less than the 1/3 stop of one tap.
    static let toleranceAsked = 0.2
    /// A photo this far off the last ones counts only when the next one agrees.
    static let oddPhoto = 0.6
    static let step = 1.0 / 3
    /// Stops of lost light over which night gets darker.
    static let nightStops = 15.0
    /// Photos in a row before the highlights count, and before they are over.
    static let guardPhotos = 3
    /// More blown-out area than the first photo, beyond this: no brightening.
    static let clipRoom = 0.03
    /// Photos in a row taken with other settings than the camera reports are converted, but not forever:
    /// then the camera did not take the change.
    static let maxLate = 12

    static let usualResponse = 1.2
    /// A part of the frame that moves this much more than the rest is someone passing, for at most this long.
    static let strangeZone = 0.6
    static func passing(interval: Double) -> Int { min(max(Int((30 / max(interval, 0.5)).rounded()), 3), 12) }
    /// Photos to see after a change before the next one.
    static let settle = 3
    /// The light's own speed is worth at most this much, in stops.
    static let furthestLead = 0.3

    /// Bulb times to take the usual one from.
    static let keptTimes = 5
    /// The usual bulb time moves only for more than this, in stops: a faster group of runners is not dusk.
    static let otherTime = 0.5

    var tuning = Tuning()
    private(set) var reference: Reading?
    private(set) var referenceStops = 0.0
    /// The person's own correction of the target, in stops.
    var offset = 0.0 {
        // Asked for by hand: a third of a stop has to count in either direction.
        didSet { asked = true }
    }
    /// Average distance to the target, in stops; positive = too bright.
    private(set) var error = 0.0
    /// How far the last measured photo was from the target.
    private(set) var lastOff = 0.0
    /// Stops the target is lowered now to save the highlights.
    private(set) var guarded = 0.0
    private var blown = 0
    /// Distance to the target of the last photos, oldest first, all as if taken with the settings of now.
    private var recent: [Double] = []
    /// Photos since the last change.
    private var fresh = 0
    /// The light in every part of the frame without what only passes by, and for how many photos a part
    /// has not followed the rest.
    private var calm: [Double] = []
    private var strange: [Int] = []
    /// How much brighter a photo gets for one stop more: the camera's JPEG curve makes it more than one in a
    /// dark picture. Learned from the ramp's own changes.
    private(set) var response = Self.usualResponse
    private var learned = Learned()
    private var before: Before?
    /// Levels of the photos taken with the same settings, the last few.
    private var same: [Double] = []
    private var sameStops: Double?
    /// The last changes: when (in photos) and how many stops.
    private var moves: [Move] = []
    private var count = 0

    private struct Learned: Codable, Sendable { var up = 0.0, down = 0.0 }
    private struct Before: Codable, Sendable { var level: Double, stops: Double, photo: Double }
    private struct Move: Codable, Sendable { var photo: Int, stops: Double }
    private var late = 0
    private var justChanged = false
    /// Direction of the last change: +1 = more exposure, −1 = less, 0 = none yet.
    private var trend = 0.0
    private var odd: Double?
    private var asked = false
    /// Bulb only: how long the last exposures were, and the usual one of them.
    private var times: [Double] = []
    private var usualTime = 0.0

    /// A black or white first photo (lens cap, a test) is no brightness to keep.
    static func canStart(with reading: Reading) -> Bool { reading.level > -10 && reading.clipped < 0.5 }

    mutating func start(with reading: Reading, at exposure: Exposure) {
        let tuning = tuning
        self = ExposureRamp()
        self.tuning = tuning
        reference = reading
        reference?.zones = nil
        referenceStops = exposure.stops
        _ = steady(reading, stops: exposure.stops)
        usualTime = exposure.shutter
        times = [exposure.shutter]
    }

    /// Bulb: a runner ends the exposure, so only the ISO can follow the light. Each photo is judged as if it
    /// had been open for the usual time; a fast or slow runner says nothing about the light.
    mutating func add(bulb reading: Reading, iso: Double, isos: [Double], maxISO: Double, interval: Double,
                      live: Double? = nil) -> Decision {
        add(bulb: reading, iso: iso, range: Range(shutters: [1], isos: isos, maxShutter: 1, maxISO: maxISO), interval: interval, live: live)
    }

    /// The shutters of `range` do not matter.
    mutating func add(bulb reading: Reading, iso: Double, range: Range, interval: Double, live: Double? = nil) -> Decision {
        guard reference != nil else { return .hold }
        let time = reading.exposure?.shutter ?? usualTime
        times.append(time)
        if times.count > Self.keptTimes { times.removeFirst() }
        let middle = times.sorted()[times.count / 2]
        let usual = times.count == Self.keptTimes && abs(log2(middle / usualTime)) > Self.otherTime ? middle : usualTime
        // The same photos, seen from another usual time.
        let shift = response * log2(usual / usualTime)
        recent = recent.map { $0 + shift }
        odd = odd.map { $0 + shift }
        error += shift
        usualTime = usual

        var even = reading
        let held = response * log2(time / usual)
        even.level -= held
        even.zones = reading.zones.map { $0.map { $0 - held } }
        even.exposure = reading.exposure.map { Exposure(shutter: usual, iso: $0.iso) }
        var range = range
        range.shutters = [usual]
        return add(even, camera: Exposure(shutter: usual, iso: iso), range: range,
                   // Never fewer than two photos: runners and their lamps differ.
                   interval: min(interval, tuning.seconds / 2), live: live)
    }

    /// Longest shutter time that still leaves the camera time to store the photo.
    static func maxShutter(interval: Double) -> Double {
        max(interval - min(max(interval * 0.25, 1), 3), interval * 0.4)
    }

    /// Photos to average, so a cloud or a car does not turn the exposure.
    static func window(interval: Double, seconds: Double) -> Int {
        min(max(Int((seconds / max(interval, 0.5)).rounded()), 1), 5)
    }

    /// `live`: how much brighter the live view got since the photo before, when it can tell.
    mutating func add(_ reading: Reading, camera: Exposure, range: Range, interval: Double, live: Double? = nil) -> Decision {
        guard let reference, range.isUsable else { return .hold }
        // A new, shorter interval: the shutter has to give way at once, ISO makes up for it.
        if let longest = range.shutters.last, camera.shutter > longest * 1.05 {
            var next = camera
            next.iso = Self.nearest(camera.shutter * camera.iso / longest, in: range.isos)
            next.shutter = longest
            return changed(to: next)
        }
        // Taken before the last change, on a slow link even several photos ago: what it would look like now.
        count += 1
        var level = steady(reading, stops: (reading.exposure ?? camera).stops, passing: Self.passing(interval: interval))
        if let taken = reading.exposure {
            learn(level, stops: taken.stops)
            let since = camera.stops - taken.stops
            late = abs(since) > 0.2 ? late + 1 : 0
            if late <= Self.maxLate { level += response * since }
        } else if justChanged {
            justChanged = false
            recent = []
            return .skipped
        }
        justChanged = false
        fresh += 1

        protectHighlights(reading.clipped, usual: reference.clipped)
        let drop = min(max(camera.stops - referenceStops, -Self.nightStops), Self.nightStops) * tuning.night
        let off = level - (reference.level - drop + offset - guarded)
        lastOff = off
        // Headlights, a flash, someone in front of the lens: over by the next photo.
        // The live view that saw the same change makes a second photo unnecessary.
        let seen = live.map { $0 * (off - error) > 0 && abs($0) > Self.oddPhoto / 2 } ?? false
        if !seen, abs(off - error) > Self.oddPhoto, odd.map({ abs($0 - off) > Self.oddPhoto }) ?? true {
            odd = off
            return .hold
        }
        odd = nil
        recent.append(off)
        let wanted = Self.window(interval: interval, seconds: tuning.seconds)
        if recent.count > wanted { recent.removeFirst(recent.count - wanted) }
        error = recent.reduce(0, +) / Double(recent.count) - lead()
        let brighter = error < 0
        let limit = asked ? Self.toleranceAsked : trend == 0 || brighter == (trend > 0) ? tuning.tolerance : tuning.tolerance * Self.turnBack
        guard recent.count == wanted, fresh >= min(Self.settle, wanted), abs(error) > limit else { return .hold }

        if brighter, reading.clipped > reference.clipped + Self.clipRoom, offset <= 0 { return .hold }
        let move = min(max(abs(error) * 0.8 / response, Self.step), max(tuning.maxStep, Self.step))
        guard let next = Self.turn(camera, by: brighter ? move : -move, in: range) else { return .limit }
        // A camera set to 1/2 or whole stops: wait until the step helps more than it overshoots.
        guard abs(next.stops - camera.stops) * response < abs(error) * 1.8 else { return .hold }
        trend = brighter ? 1 : -1
        asked = false
        return changed(to: next, from: camera)
    }

    /// The light without a runner, a car or a lamp switched on in one part of the frame: a part that moves far
    /// more than most others keeps its place among them for a few photos, and only then counts as it is.
    private mutating func steady(_ reading: Reading, stops: Double, passing: Int = 0) -> Double {
        guard let zones = reading.zones, zones.count > 8 else { return reading.level }
        guard calm.count == zones.count else {
            calm = zones.map { $0 - response * stops }
            strange = zones.map { _ in 0 }
            return reading.level
        }
        var changes: [Double] = []
        for i in zones.indices { changes.append(zones[i] - response * stops - calm[i]) }
        // Even when half the frame is covered: the light itself seldom jumps, so a third that stayed is believed.
        let still = changes.filter { abs($0) <= Self.strangeZone }
        let voters: [Double] = still.count * 3 >= changes.count ? still : changes
        let usual: Double = voters.sorted()[voters.count / 2]
        var sum: Double = 0
        for i in zones.indices {
            if abs(changes[i] - usual) > Self.strangeZone, strange[i] < passing {
                strange[i] += 1
                calm[i] += usual
            } else {
                strange[i] = 0
                calm[i] += changes[i]
            }
            sum += calm[i]
        }
        return sum / Double(zones.count) + response * stops
    }

    /// Stops a photo the light loses now, from the last changes; 0 while it is not clear.
    private var speed: Double {
        guard moves.count >= 3, let first = moves.first, moves.allSatisfy({ $0.stops * first.stops > 0 }) else { return 0 }
        let sum: Double = moves.dropFirst().reduce(0) { $0 + $1.stops }
        return sum / Double(max(count - first.photo, 1))
    }

    /// How much brighter the average of the last photos is than the next photo will be.
    private func lead() -> Double {
        let ahead = Double(recent.count - 1) / 2 + 1
        return min(max(speed * response * ahead, -Self.furthestLead), Self.furthestLead)
    }

    /// Compares the photos before and after a change with what was turned; the light went on meanwhile.
    private mutating func learn(_ level: Double, stops: Double) {
        if let now = sameStops, abs(now - stops) < 0.05 {
            same.append(level)
            if same.count > 3 { same.removeFirst() }
        } else {
            before = sameStops.map { .init(level: same.reduce(0, +) / Double(max(same.count, 1)), stops: $0,
                                           photo: Double(count) - 1 - Double(same.count - 1) / 2) }
            same = [level]
            sameStops = stops
        }
        guard same.count == 2, let old = before else { return }
        before = nil
        let turned: Double = stops - old.stops - speed * (Double(count) - 0.5 - old.photo)
        guard abs(turned) > 0.2, abs(turned) < 1.5 else { return }
        let seen: Double = (same[0] + same[1]) / 2 - old.level
        learned.up = learned.up * 0.95 + seen * turned
        learned.down = learned.down * 0.95 + turned * turned
        let known: Double = 0.5
        response = min(max((Self.usualResponse * known + learned.up) / (known + learned.down), 0.8), 1.8)
    }

    /// Lowers the target step by step while too much is blown out. Not against the person's own EV.
    private mutating func protectHighlights(_ clipped: Double, usual: Double) {
        guard tuning.protect > 0, offset <= 0 else {
            guarded = 0
            return
        }
        if clipped > usual + Self.clipRoom { blown = max(blown, 0) + 1 }
        else if clipped < usual + Self.clipRoom / 3 { blown = min(blown, 0) - 1 }
        else { blown = 0 }
        let before = guarded
        if blown >= Self.guardPhotos { guarded = min(guarded + Self.step, tuning.protect) }
        // Much slower back up, or it would swing.
        else if blown <= -Self.guardPhotos * 4 { guarded = max(guarded - Self.step, 0) }
        if guarded != before {
            blown = 0
            asked = true
        }
    }

    private mutating func changed(to exposure: Exposure, from camera: Exposure? = nil) -> Decision {
        // What was measured stays true: only the settings are others now.
        if let camera {
            let turned = exposure.stops - camera.stops
            recent = recent.map { $0 + turned * (response + tuning.night) }
            moves.append(.init(photo: count, stops: turned))
            if moves.count > 5 { moves.removeFirst() }
        } else {
            recent = []
        }
        fresh = 0
        justChanged = true
        return .change(exposure)
    }

    /// Darker scene: longer shutter first, ISO when that is used up. Brighter scene: the other way round.
    /// The aperture moves last of all, and is the first to go back to the person's own.
    /// nil = already at the end.
    static func turn(_ now: Exposure, by stops: Double, in range: Range) -> Exposure? {
        let target = now.stops + stops
        var next = now
        let wider = range.openings.sorted()
        while abs(target - next.stops) > 0.1 {
            let before = next.stops
            let open = next.opening ?? 0
            if stops > 0 {
                let up = wider.first { $0 > open + 0.05 }
                if open < -0.05, let up { next.opening = up }
                else if let s = range.shutters.first(where: { $0 > next.shutter * 1.05 }) { next.shutter = s }
                else if let i = range.isos.first(where: { $0 > next.iso * 1.05 }) { next.iso = i }
                else if let up { next.opening = up }
                else { break }
            } else {
                let down = wider.last { $0 < open - 0.05 }
                if open > 0.05, let down { next.opening = down }
                else if let i = range.isos.last(where: { $0 < next.iso * 0.95 }) { next.iso = i }
                else if let s = range.shutters.last(where: { $0 < next.shutter * 0.95 }) { next.shutter = s }
                else if let down { next.opening = down }
                else { break }
            }
            // The camera's steps are coarse: stop at the one that overshoots.
            if (next.stops - target) * stops >= 0 || next.stops == before { break }
        }
        return next == now ? nil : next
    }

    static func nearest(_ value: Double, in list: [Double]) -> Double {
        list.min { abs(log2($0 / value)) < abs(log2($1 / value)) } ?? value
    }
}
