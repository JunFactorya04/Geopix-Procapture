import Foundation

/// A video made of several clips: the main track, clips over it, sounds and music.
/// The main track has no holes. Everything else is tied to the clip under it and moves along with it.
struct TimelineProject: Codable, Equatable {
    enum Canvas: String, Codable, CaseIterable {
        case wide = "16:9", tall = "9:16", square = "1:1", portrait = "4:5"
        /// Pixels in Full HD.
        var size: (width: Double, height: Double) {
            switch self {
            case .wide: return (1920, 1080)
            case .tall: return (1080, 1920)
            case .square: return (1080, 1080)
            case .portrait: return (1080, 1350)
            }
        }
    }

    /// How a clip comes in after the one before it.
    struct Transition: Codable, Hashable {
        enum Kind: String, Codable, CaseIterable { case cut = "Cut", dissolve = "Dissolve", dip = "Dip", slide = "Slide", whip = "Whip" }
        var kind = Kind.cut
        var length = 0.5
    }

    /// A slow movement of the whole picture while a clip plays.
    enum Motion: String, Codable, CaseIterable {
        case none, closer, away, left, right
        /// Enlargement, and shift as a share of the width, `share` (0…1) into the clip. No edge ever shows.
        func at(_ share: Double) -> (scale: Double, shift: Double) {
            let t = min(1, max(0, share)), most = 0.12
            switch self {
            case .none: return (1, 0)
            case .closer: return (1 + most * t, 0)
            case .away: return (1 + most * (1 - t), 0)
            case .left: return (1 + most, most / 2 * (1 - 2 * t))
            case .right: return (1 + most, most / 2 * (2 * t - 1))
            }
        }
    }

    /// A clip of the library with its own edit. `length` = seconds of the untouched file.
    struct Segment: Codable, Equatable, Identifiable {
        var id = UUID()
        var shot: UUID
        var recipe = PhotoRecipe()
        var length: Double
        var hasSound: Bool
        var sourceWidth: Double?
        var sourceHeight: Double?
        /// Its sound was taken off to a row of its own.
        var detached = false
        var into = Transition()
        var motion = Motion.none

        var from: Double { min(max(0, recipe.trimStart ?? 0), length) }
        var to: Double { max(from + 0.05, min(recipe.trimEnd ?? length, length)) }
        var map: SpeedMap { SpeedMap(start: from, length: to - from, clip: recipe.clip) }
        var duration: Double { map.duration }
        var volume: Double { hasSound && !detached ? recipe.clip?.volume ?? 1 : 0 }
    }

    /// A clip over the main track: `scale` of the canvas width, centre 0…1 from the top left.
    struct Overlay: Codable, Equatable, Identifiable {
        var clip: Segment
        var anchor: UUID
        var offset: Double
        var scale = 0.4
        var x = 0.75, y = 0.27
        var id: UUID { clip.id }
    }

    struct Sound: Codable, Equatable, Identifiable {
        enum Source: Codable, Hashable {
            /// Name of a file in the app, of a file in `ClipMusic.folder`, or the sound of a clip.
            case effect(String), file(String), clip(UUID)
        }
        var id = UUID()
        var source: Source
        var name: String
        var length: Double
        var from = 0.0
        var to: Double
        /// Only its speed is used.
        var speed: ClipEdit?
        var volume = 1.0
        /// Put there by a template, and gone with it.
        var byTemplate = false
        var anchor: UUID
        var offset: Double

        var map: SpeedMap { SpeedMap(start: from, length: max(0.05, to - from), clip: speed) }
        var duration: Double { map.duration }
    }

    struct Music: Codable, Equatable {
        var file: String
        var name: String
        var volume = 0.6
    }

    var segments: [Segment] = []
    var overlays: [Overlay] = []
    var sounds: [Sound] = []
    var music: Music?
    var canvas = Canvas.wide
    /// Clips of another shape fill the canvas, or stand in it whole.
    var fill = false

    /// Top-left coordinates shared by the selection outline and compositor.
    static func overlayRect(in canvas: CGRect, heightRatio: Double, scale: Double, x: Double, y: Double) -> CGRect {
        guard canvas.width > 0, canvas.height > 0, heightRatio.isFinite, heightRatio > 0 else { return .zero }
        let width = min(canvas.width * min(1, max(0.1, scale)), canvas.height / heightRatio)
        let height = min(canvas.height, width * heightRatio)
        let left = min(canvas.width - width, max(0, canvas.width * x - width / 2))
        let top = min(canvas.height - height, max(0, canvas.height * y - height / 2))
        return CGRect(x: canvas.minX + left, y: canvas.minY + top, width: width, height: height)
    }
    /// The music steps back while a clip can be heard.
    var duck = true
    /// All clips equally loud.
    var match = false
    var fade = true
    /// Name of the template in use.
    var template: String?

    // MARK: Where things are

    struct Place: Equatable {
        let start: Double, end: Double
        /// Seconds shared with the clip before.
        let overlap: Double
    }

    var places: [Place] {
        var out: [Place] = [], end = 0.0, last = 0.0
        for (i, s) in segments.enumerated() {
            let long = s.duration
            let overlap = i == 0 || s.into.kind == .cut ? 0 : min(s.into.length, 0.45 * min(last, long))
            let start = end - overlap
            out.append(Place(start: start, end: start + long, overlap: overlap))
            end = start + long
            last = long
        }
        return out
    }

    var duration: Double { places.last?.end ?? 0 }

    private var starts: [UUID: Double] { Dictionary(zip(segments.map(\.id), places.map(\.start))) { a, _ in a } }
    func start(of o: Overlay) -> Double { max(0, (starts[o.anchor] ?? 0) + o.offset) }
    func start(of s: Sound) -> Double { max(0, (starts[s.anchor] ?? 0) + s.offset) }

    /// The clip on the main track at `time`; in a transition the one coming in.
    func index(at time: Double) -> Int? {
        let p = places
        return p.lastIndex { $0.start <= time + 0.0001 } ?? (p.isEmpty ? nil : 0)
    }

    private func anchor(at time: Double) -> (id: UUID, offset: Double)? {
        index(at: time).map { (segments[$0].id, time - places[$0].start) }
    }

    /// Changes the main track; what sat on a clip that is gone stays at its time.
    private mutating func rearrange(_ change: (inout [Segment]) -> Void) {
        let before = Dictionary(uniqueKeysWithValues: overlays.map { ($0.id, start(of: $0)) } + sounds.map { ($0.id, start(of: $0)) })
        change(&segments)
        guard !segments.isEmpty else { overlays = []; sounds = []; return }
        let left = Set(segments.map(\.id))
        for i in overlays.indices where !left.contains(overlays[i].anchor) { place(overlay: i, at: before[overlays[i].id] ?? 0) }
        for i in sounds.indices where !left.contains(sounds[i].anchor) { place(sound: i, at: before[sounds[i].id] ?? 0) }
    }

    private mutating func place(overlay i: Int, at time: Double) {
        guard let a = anchor(at: min(max(0, time), max(0, duration - 0.1))) else { return }
        overlays[i].anchor = a.id; overlays[i].offset = a.offset
    }

    private mutating func place(sound i: Int, at time: Double) {
        guard let a = anchor(at: min(max(0, time), max(0, duration - 0.1))) else { return }
        sounds[i].anchor = a.id; sounds[i].offset = a.offset
    }

    // MARK: Changes

    /// Puts clips in after the one at `time`, or at the end.
    mutating func insert(_ new: [Segment], after time: Double?) {
        let at = time.flatMap { index(at: $0) }.map { $0 + 1 } ?? segments.count
        rearrange { $0.insert(contentsOf: new, at: at) }
    }

    mutating func addOverlay(_ clip: Segment, at time: Double) {
        guard let a = anchor(at: time) else { return }
        overlays.append(Overlay(clip: clip, anchor: a.id, offset: a.offset))
    }

    mutating func addSound(_ sound: Sound, at time: Double) {
        guard let a = anchor(at: time) else { return }
        var s = sound
        s.anchor = a.id; s.offset = a.offset
        sounds.append(s)
    }

    /// One effect at every change of clip, its loudest moment on the cut. `peak` = where that is in it, 0…1.
    mutating func addAtCuts(_ name: String, title: String, length: Double, peak: Double) {
        let p = places
        for i in segments.indices.dropFirst() {
            let at = max(-p[i].start, p[i].overlap / 2 - peak * length)
            let there = sounds.contains { $0.source == .effect(name) && $0.anchor == segments[i].id && abs($0.offset - at) < 0.05 }
            if !there {
                sounds.append(Sound(source: .effect(name), name: title, length: length, to: length, anchor: segments[i].id, offset: at))
            }
        }
    }

    mutating func move(_ id: UUID, to index: Int) {
        guard let from = segments.firstIndex(where: { $0.id == id }), from != index, segments.indices.contains(index) else { return }
        rearrange { $0.insert($0.remove(at: from), at: index) }
    }

    /// Where a dragged clip lands when its middle is at `time`.
    func slot(for id: UUID, middle time: Double) -> Int {
        guard let own = segments.firstIndex(where: { $0.id == id }) else { return 0 }
        return places.enumerated().filter { $0.offset != own && ($0.element.start + $0.element.end) / 2 < time }.count
    }

    mutating func remove(_ id: UUID) {
        overlays.removeAll { $0.id == id }
        sounds.removeAll { $0.id == id }
        if segments.contains(where: { $0.id == id }) { rearrange { $0.removeAll { $0.id == id } } }
    }

    /// Drags a clip over the main track, or a sound, to another time.
    mutating func shift(_ id: UUID, to time: Double) {
        if let i = overlays.firstIndex(where: { $0.id == id }) { place(overlay: i, at: time) }
        if let i = sounds.firstIndex(where: { $0.id == id }) { place(sound: i, at: time) }
    }

    /// Moves one end by `seconds` of the finished video. On the main track the clips behind close up.
    mutating func trim(_ id: UUID, leading: Bool, by seconds: Double) {
        func cut(_ from: Double, _ to: Double, _ length: Double, _ map: SpeedMap) -> (Double, Double) {
            let rate = (to - from) / max(map.duration, 0.01)
            let least = min(0.2 * rate, length)
            return leading ? (min(to - least, max(0, from + seconds * rate)), to) : (from, max(from + least, min(length, to + seconds * rate)))
        }
        func cut(_ s: inout Segment) {
            let (a, b) = cut(s.from, s.to, s.length, s.map)
            s.recipe.trimStart = a < 0.02 ? nil : a
            s.recipe.trimEnd = b > s.length - 0.02 ? nil : b
        }
        if let i = segments.firstIndex(where: { $0.id == id }) {
            let old = segments[i].from, rate = (segments[i].to - segments[i].from) / max(segments[i].duration, 0.01)
            cut(&segments[i])
            if leading {
                // What sits on the picture stays on the same moment of it.
                let moved = (segments[i].from - old) / rate
                for j in overlays.indices where overlays[j].anchor == id { overlays[j].offset -= moved }
                for j in sounds.indices where sounds[j].anchor == id { sounds[j].offset -= moved }
            }
        } else if let i = overlays.firstIndex(where: { $0.id == id }) {
            let end = start(of: overlays[i]) + overlays[i].clip.duration
            cut(&overlays[i].clip)
            if leading { place(overlay: i, at: end - overlays[i].clip.duration) }
        } else if let i = sounds.firstIndex(where: { $0.id == id }) {
            let s = sounds[i], end = start(of: s) + s.duration
            (sounds[i].from, sounds[i].to) = cut(s.from, s.to, s.length, s.map)
            if leading { place(sound: i, at: end - sounds[i].duration) }
        }
    }

    /// Cuts one thing in two at `time`; `nil` = the clip on the main track. Returns the second part.
    @discardableResult
    mutating func split(_ id: UUID?, at time: Double) -> UUID? {
        /// Both parts must be long enough to see.
        func inside(_ start: Double, _ long: Double) -> Bool { time > start + 0.1 && time < start + long - 0.1 }
        if let id, let i = overlays.firstIndex(where: { $0.id == id }) {
            let start = start(of: overlays[i])
            guard inside(start, overlays[i].clip.duration), let b = Self.halves(&overlays[i].clip, at: time - start) else { return nil }
            var second = overlays[i]
            second.clip = b
            overlays.insert(second, at: i + 1)
            place(overlay: i + 1, at: time)
            return b.id
        }
        if let id, let i = sounds.firstIndex(where: { $0.id == id }) {
            let s = sounds[i], start = start(of: s)
            guard inside(start, s.duration) else { return nil }
            let at = s.map.source(at: time - start)
            var second = s
            second.id = UUID(); second.from = at
            let share = (at - s.from) / max(s.to - s.from, 0.001)
            sounds[i].to = at
            sounds[i].speed = s.speed?.part(0, share)
            second.speed = s.speed?.part(share, 1)
            sounds.insert(second, at: i + 1)
            place(sound: i + 1, at: time)
            return second.id
        }
        let i = id.flatMap { id in segments.firstIndex { $0.id == id } } ?? index(at: time)
        guard let i else { return nil }
        let p = places[i]
        guard inside(p.start, p.end - p.start) else { return nil }
        var first = segments[i]
        guard var second = Self.halves(&first, at: time - p.start) else { return nil }
        second.into = Transition()
        let old = segments[i].id, half = time - p.start
        segments[i] = first
        segments.insert(second, at: i + 1)
        for j in overlays.indices where overlays[j].anchor == old && overlays[j].offset >= half {
            overlays[j].anchor = second.id; overlays[j].offset -= half
        }
        for j in sounds.indices where sounds[j].anchor == old && sounds[j].offset >= half {
            sounds[j].anchor = second.id; sounds[j].offset -= half
        }
        return second.id
    }

    private static func halves(_ s: inout Segment, at output: Double) -> Segment? {
        let at = s.map.source(at: output), from = s.from, to = s.to
        guard at > from, at < to else { return nil }
        let share = (at - from) / (to - from)
        var second = s
        second.id = UUID()
        second.recipe.trimStart = at
        second.recipe.clip = s.recipe.clip?.part(share, 1)
        second.recipe.clip?.fadeIn = false
        s.recipe.trimEnd = at
        s.recipe.clip = s.recipe.clip?.part(0, share)
        s.recipe.clip?.fadeOut = false
        return second
    }

    /// Takes the sound of a clip off to a row of its own, still in step with the picture.
    @discardableResult
    mutating func detach(_ id: UUID, name: String) -> UUID? {
        func taken(_ s: Segment, _ anchor: UUID, _ offset: Double) -> Sound {
            var speed: ClipEdit?
            if let clip = s.recipe.clip, clip.changesSpeed { speed = ClipEdit(); speed?.speed = clip.speed; speed?.ramp = clip.ramp }
            return Sound(source: .clip(s.shot), name: name, length: s.length, from: s.from, to: s.to, speed: speed,
                         volume: s.recipe.clip?.volume ?? 1, anchor: anchor, offset: offset)
        }
        let new: Sound
        if let i = segments.firstIndex(where: { $0.id == id }), segments[i].hasSound, !segments[i].detached {
            new = taken(segments[i], id, 0)
            segments[i].detached = true
        } else if let i = overlays.firstIndex(where: { $0.id == id }), overlays[i].clip.hasSound, !overlays[i].clip.detached {
            new = taken(overlays[i].clip, overlays[i].anchor, overlays[i].offset)
            overlays[i].clip.detached = true
        } else { return nil }
        sounds.append(new)
        return new.id
    }

    /// Times something else can hold on to: all ends of clips and sounds, except those of `id`.
    func edges(without id: UUID) -> [Double] {
        var out = [0, duration]
        for p in places { out += [p.start, p.end] }
        for o in overlays where o.id != id { let s = start(of: o); out += [s, s + o.clip.duration] }
        for s in sounds where s.id != id { let a = start(of: s); out += [a, a + s.duration] }
        return out
    }

    /// `time` pulled to the nearest edge within `reach`, for a thing `long` seconds long whose end may hold too.
    static func snap(_ time: Double, long: Double, to edges: [Double], reach: Double) -> (time: Double, edge: Double?) {
        var best: (time: Double, edge: Double?) = (time, nil), least = reach
        for e in edges {
            for t in [e, e - long] where abs(t - time) < least {
                least = abs(t - time)
                best = (t, e)
            }
        }
        return best
    }

    // MARK: What plays when

    struct Slice: Equatable {
        let start: Double, end: Double
        /// One clip of the main track, or two in a transition: leaving, coming.
        let main: [Int]
        let over: [Int]
    }

    /// The video in parts within which the same things are on the screen.
    var slices: [Slice] {
        let p = places, total = duration
        let over = overlays.map { o in (start(of: o), min(total, start(of: o) + o.clip.duration)) }
        var all: [Double] = [0, total]
        for place in p { all += [place.start, place.end] }
        for o in over { all += [o.0, o.1] }
        let marks: [Double] = Set(all.filter { $0 >= 0 && $0 <= total }).sorted()
        var out: [Slice] = [], from = 0.0
        for to in marks where to - from > 0.0005 {
            let middle = (from + to) / 2
            out.append(Slice(start: from, end: to, main: p.indices.filter { p[$0].start <= middle && middle < p[$0].end },
                             over: over.indices.filter { over[$0].0 <= middle && middle < over[$0].1 }))
            from = to
        }
        return out
    }

    // MARK: Smart volume

    /// Parts of a clip where something is said or happens: louder than its own quiet by 10 dB. `loud` = dB per `step` seconds.
    static func active(_ loud: [Double], step: Double = 0.1) -> [ClosedRange<Double>] {
        guard !loud.isEmpty else { return [] }
        let quiet = loud.sorted()[loud.count / 5]
        // A steady sound has no quiet of its own: all of it counts when it is loud enough.
        let floor = min(max(-45, quiet + 10), -24)
        var out: [ClosedRange<Double>] = []
        for (i, v) in loud.enumerated() where v > floor {
            let a = Double(i) * step, b = a + step
            // Short breaks belong to the talk.
            if let last = out.last, a - last.upperBound < 0.7 { out[out.count - 1] = last.lowerBound...b } else { out.append(a...b) }
        }
        return out.filter { $0.upperBound - $0.lowerBound > 0.15 }
    }

    /// Volume of the music over the video, 0…1 at points joined by straight lines.
    static func ducked(_ heard: [ClosedRange<Double>], duration: Double, low: Double = 0.25, fade: Bool) -> [(time: Double, gain: Double)] {
        let down = 0.2, up = 0.6
        var merged: [ClosedRange<Double>] = []
        for r in heard.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, r.lowerBound - last.upperBound < down + up + 0.4 {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, r.upperBound)
            } else { merged.append(r) }
        }
        var points: [(time: Double, gain: Double)] = [(0, merged.first.map { $0.lowerBound < down } == true ? low : 1)]
        func add(_ t: Double, _ g: Double) { if t > (points.last?.time ?? 0) + 0.001, t < duration { points.append((t, g)) } }
        for r in merged {
            add(r.lowerBound - down, 1); add(r.lowerBound, low)
            add(r.upperBound, low); add(r.upperBound + up, 1)
        }
        // The line at the very end, whatever it was doing.
        func gain(_ t: Double) -> Double {
            guard let r = merged.last(where: { $0.lowerBound - down <= t }) else { return 1 }
            if t < r.lowerBound { return low + (1 - low) * (r.lowerBound - t) / down }
            return t <= r.upperBound ? low : min(1, low + (1 - low) * (t - r.upperBound) / up)
        }
        points.append((duration, gain(duration)))
        guard fade, duration > 0.5 else { return points }
        let from = duration - min(1.5, duration / 3)
        var out = points.filter { $0.time < from - 0.001 }
        out.append((from, gain(from)))
        for p in points where p.time > from + 0.001 && p.time < duration - 0.001 { out.append((p.time, p.gain * (duration - p.time) / (duration - from))) }
        out.append((duration, 0))
        return out
    }
}

extension ClipEdit {
    /// The same edit for a part of the clip, 0…1 of what it covered: a ramp goes on as it was.
    func part(_ from: Double, _ to: Double) -> ClipEdit {
        guard let ramp, to - from > 0.001 else { return self }
        var out = self
        var points = [Point(at: 0, speed: speed(at: from))]
        points += ramp.filter { $0.at > from + 0.02 && $0.at < to - 0.02 }.map { Point(at: ($0.at - from) / (to - from), speed: $0.speed) }
        points.append(Point(at: 1, speed: speed(at: to)))
        // The ramp editor holds three points; a straight half still gets its middle.
        if points.count == 2 { points.insert(Point(at: 0.5, speed: speed(at: (from + to) / 2)), at: 1) }
        out.ramp = points
        return out
    }
}
