import Foundation

/// Decides the exposure of a timelapse that runs through sunset or sunrise. Pure arithmetic: photo
/// brightness in, shutter and ISO out. `AutoRamp` connects it to a camera.
struct ExposureRamp {
    /// What one photo looks like.
    struct Reading: Equatable, Sendable {
        /// Mean of log2(linear luminance): one unit is about one stop.
        var level: Double
        /// Part of the frame that is blown out, 0...1.
        var clipped: Double
        /// The exposure written in the photo itself, when it has one.
        var exposure: Exposure?
    }

    struct Exposure: Equatable, Sendable {
        var shutter: Double
        var iso: Double
        /// Stops above 1 s at ISO 100.
        var stops: Double { log2(shutter * iso / 100) }
    }

    /// What the camera offers, cut to what the timelapse allows; both lists ascending.
    struct Range: Equatable {
        var shutters: [Double]
        var isos: [Double]

        init(shutters: [Double], isos: [Double], maxShutter: Double, maxISO: Double) {
            let times = Set(shutters).sorted()
            let kept = times.filter { $0 <= maxShutter + 0.001 }
            self.shutters = kept.isEmpty ? Array(times.prefix(1)) : kept
            // Below ISO 100 is a pushed-down 100 on most bodies: less highlight room, no gain.
            let real = Set(isos).filter { $0 >= 100 }.sorted()
            let quiet = real.filter { $0 <= maxISO }
            self.isos = quiet.isEmpty ? Array(real.prefix(1)) : quiet
        }

        var isUsable: Bool { !shutters.isEmpty && !isos.isEmpty }
    }

    enum Decision: Equatable {
        /// The photo was taken before the last change arrived at the camera.
        case skipped
        case hold
        case change(Exposure)
        /// Wrong brightness, and nothing left to turn.
        case limit
    }

    /// Errors under this are left alone. More than half a 1/3 stop step on a contrasty picture style,
    /// or the exposure would swing back and forth.
    static let tolerance = 0.3
    /// Sunset and sunrise go one way: go on with the usual tolerance, turn back only for a clear reason.
    /// Takes away most of the back and forth that clouds and headlights cause; tuned on simulated twilight
    /// at 2 to 60 s intervals.
    static let toleranceBack = 0.6
    /// Right after Brighter or Darker: less than the 1/3 stop of one tap.
    static let toleranceAsked = 0.2
    /// A photo this far off the last ones counts only when the next one agrees.
    static let oddPhoto = 0.6
    static let step = 1.0 / 3
    /// Biggest move after one reading. Catching up after a lost link takes several photos on purpose.
    static let maxStep = 2.0 / 3
    /// Night may look like night: the target drops by this much per stop the scene has lost.
    static let nightDrop = 0.1
    static let maxNightDrop = 1.5
    /// More blown-out area than the first photo, beyond this: no brightening.
    static let clipRoom = 0.03
    /// Photos that disagree with the camera's reported exposure are skipped, but not forever.
    static let maxSkips = 6

    /// Bulb times to take the usual one from.
    static let keptTimes = 5
    /// The usual bulb time moves only for more than this, in stops: a faster group of runners is not dusk.
    static let otherTime = 0.5

    private(set) var reference: Reading?
    private var referenceStops = 0.0
    /// The person's own correction of the target, in stops.
    var offset = 0.0 {
        // Asked for by hand: a third of a stop has to count in either direction.
        didSet { asked = true }
    }
    /// Average distance to the target, in stops; positive = too bright.
    private(set) var error = 0.0
    private var recent: [Double] = []
    private var skips = 0
    private var justChanged = false
    /// Direction of the last change: +1 = more exposure, −1 = less, 0 = none yet.
    private var trend = 0.0
    private var odd: Double?
    private var asked = false
    /// Bulb only: how long the last exposures were, and the usual one of them.
    private var times: [Double] = []
    private var usualTime = 0.0

    mutating func start(with reading: Reading, at exposure: Exposure) {
        self = ExposureRamp()
        reference = reading
        referenceStops = exposure.stops
        usualTime = exposure.shutter
        times = [exposure.shutter]
    }

    /// Bulb: a runner ends the exposure, so only the ISO can follow the light. Each photo is judged as if it
    /// had been open for the usual time; a fast or slow runner says nothing about the light.
    mutating func add(bulb reading: Reading, iso: Double, isos: [Double], maxISO: Double, interval: Double) -> Decision {
        guard reference != nil else { return .hold }
        let time = reading.exposure?.shutter ?? usualTime
        times.append(time)
        if times.count > Self.keptTimes { times.removeFirst() }
        let middle = times.sorted()[times.count / 2]
        let usual = times.count == Self.keptTimes && abs(log2(middle / usualTime)) > Self.otherTime ? middle : usualTime
        // The same photos, seen from another usual time.
        let shift = log2(usual / usualTime)
        recent = recent.map { $0 + shift }
        odd = odd.map { $0 + shift }
        error += shift
        usualTime = usual

        var even = reading
        even.level -= log2(time / usual)
        even.exposure = reading.exposure.map { Exposure(shutter: usual, iso: $0.iso) }
        return add(even, camera: Exposure(shutter: usual, iso: iso),
                   range: Range(shutters: [usual], isos: isos, maxShutter: usual, maxISO: maxISO),
                   // Never fewer than two photos: runners and their lamps differ.
                   interval: min(interval, 10))
    }

    /// Longest shutter time that still leaves the camera time to store the photo.
    static func maxShutter(interval: Double) -> Double {
        max(interval - min(max(interval * 0.25, 1), 3), interval * 0.4)
    }

    /// Photos to average: about 20 s of them, so a cloud or a car does not turn the exposure.
    static func window(interval: Double) -> Int {
        min(max(Int((20 / max(interval, 0.5)).rounded()), 1), 5)
    }

    mutating func add(_ reading: Reading, camera: Exposure, range: Range, interval: Double) -> Decision {
        guard let reference, range.isUsable else { return .hold }
        // A new, shorter interval: the shutter has to give way at once, ISO makes up for it.
        if let longest = range.shutters.last, camera.shutter > longest * 1.05 {
            let iso = Self.nearest(camera.shutter * camera.iso / longest, in: range.isos)
            return changed(to: Exposure(shutter: longest, iso: iso))
        }
        if let taken = reading.exposure {
            if abs(taken.stops - camera.stops) > 0.2, skips < Self.maxSkips {
                skips += 1
                return .skipped
            }
        } else if justChanged {
            justChanged = false
            return .skipped
        }
        skips = 0
        justChanged = false

        let drop = min(max((camera.stops - referenceStops) * Self.nightDrop, -Self.maxNightDrop), Self.maxNightDrop)
        let off = reading.level - (reference.level - drop + offset)
        // Headlights, a flash, someone in front of the lens: over by the next photo.
        if abs(off - error) > Self.oddPhoto, odd.map({ abs($0 - off) > Self.oddPhoto }) ?? true {
            odd = off
            return .hold
        }
        odd = nil
        recent.append(off)
        let wanted = Self.window(interval: interval)
        if recent.count > wanted { recent.removeFirst(recent.count - wanted) }
        error = recent.reduce(0, +) / Double(recent.count)
        let brighter = error < 0
        let limit = asked ? Self.toleranceAsked : trend == 0 || brighter == (trend > 0) ? Self.tolerance : Self.toleranceBack
        guard recent.count == wanted, abs(error) > limit else { return .hold }

        if brighter, reading.clipped > reference.clipped + Self.clipRoom, offset <= 0 { return .hold }
        let move = min(max(abs(error) * 0.8, Self.step), Self.maxStep)
        guard let next = Self.turn(camera, by: brighter ? move : -move, in: range) else { return .limit }
        // A camera set to 1/2 or whole stops: wait until the step helps more than it overshoots.
        guard abs(next.stops - camera.stops) < abs(error) * 1.8 else { return .hold }
        trend = brighter ? 1 : -1
        asked = false
        return changed(to: next)
    }

    private mutating func changed(to exposure: Exposure) -> Decision {
        recent = []
        justChanged = true
        return .change(exposure)
    }

    /// Darker scene: longer shutter first, ISO when that is used up. Brighter scene: the other way round.
    /// nil = already at the end.
    static func turn(_ now: Exposure, by stops: Double, in range: Range) -> Exposure? {
        let target = now.stops + stops
        var next = now
        while abs(target - next.stops) > 0.1 {
            let before = next.stops
            if stops > 0 {
                if let s = range.shutters.first(where: { $0 > next.shutter * 1.05 }) { next.shutter = s }
                else if let i = range.isos.first(where: { $0 > next.iso * 1.05 }) { next.iso = i }
                else { break }
            } else {
                if let i = range.isos.last(where: { $0 < next.iso * 0.95 }) { next.iso = i }
                else if let s = range.shutters.last(where: { $0 < next.shutter * 0.95 }) { next.shutter = s }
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
