import Foundation

/// Light added to a photo or a clip: a filter in front of the lens, streaks, rays or a leak.
/// An edit holds at most one of each kind; they work together.
struct LightEffect: Codable, Hashable, Identifiable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case blackMist = "Black Mist", lightMist = "Light Mist", anamorphic = "Anamorphic", rays = "Rays", star = "Star", leak = "Leak"
        case film = "Film", tape = "VHS", glitch = "Glitch", dust = "Dust"
        case snow = "Snow", rain = "Rain", embers = "Embers", bokeh = "Bokeh"
        var id: String { rawValue }

        enum Page: String, CaseIterable { case light = "Light", retro = "Retro", particles = "Particles" }
        var page: Page {
            switch self {
            case .blackMist, .lightMist, .anamorphic, .rays, .star, .leak: return .light
            case .film, .tape, .glitch, .dust: return .retro
            case .snow, .rain, .embers, .bokeh: return .particles
            }
        }
        /// Tape and torn lines have no light of their own.
        var takesTint: Bool { self != .tape && self != .glitch }

        /// A light can be put somewhere in the picture, and follow a thing there.
        var takesPoint: Bool { [.anamorphic, .rays, .star].contains(self) }
        /// Rays always come from somewhere; the others also work on the lights already in the picture.
        var needsPoint: Bool { self == .rays }
        var sizeName: String { self == .anamorphic || self == .rays ? "Length" : "Size" }
    }

    enum Tint: String, Codable, CaseIterable, Identifiable {
        case white = "White", gold = "Gold", blue = "Blue", pink = "Pink", green = "Green"
        var id: String { rawValue }
        /// Red, green and blue in linear light.
        var rgb: (r: Double, g: Double, b: Double) {
            switch self {
            case .white: return (1, 1, 1)
            case .gold: return (1, 0.62, 0.25)
            case .blue: return (0.18, 0.45, 1)
            case .pink: return (1, 0.28, 0.55)
            case .green: return (0.3, 1, 0.55)
            }
        }
    }

    /// A place in the untouched picture, 0…1 from its top left corner.
    struct Spot: Codable, Hashable {
        var x: Double, y: Double
        static let start = Spot(x: 0.5, y: 0.3)
        var inside: Spot { Spot(x: min(1, max(0, x)), y: min(1, max(0, y))) }
    }

    /// Where the followed thing is at a second of the untouched clip.
    struct Key: Codable, Hashable {
        var t: Double, x: Double, y: Double
    }

    var kind: Kind
    /// 0…100 each.
    var amount = 50.0
    var size = 50.0
    /// nil = the colour that belongs to the effect.
    var tint: Tint?
    var spot: Spot?
    /// Sorted by time. The light goes out where the thing was lost.
    var track: [Key]?

    var id: Kind { kind }

    init(_ kind: Kind) {
        self.kind = kind
        if kind.needsPoint { spot = .start }
    }

    var ownTint: Tint {
        switch kind {
        case .blackMist, .lightMist, .star, .tape, .glitch, .dust, .snow, .rain: return .white
        case .anamorphic: return .blue
        case .rays, .leak, .film, .embers, .bokeh: return .gold
        }
    }

    /// Seconds a light takes to go out before and after the part it follows.
    static let fade = 0.4

    /// Where the light is at `time`, and how bright 0…1. nil = no light of its own.
    func light(at time: Double) -> (spot: Spot, strength: Double)? {
        kind.takesPoint ? Self.place(track, spot, at: time) : nil
    }

    static func place(_ track: [Key]?, _ spot: Spot?, at time: Double) -> (spot: Spot, strength: Double)? {
        guard let track, let first = track.first, let last = track.last else { return spot.map { ($0, 1) } }
        if time <= first.t { return (Spot(x: first.x, y: first.y), max(0, 1 - (first.t - time) / fade)) }
        if time >= last.t { return (Spot(x: last.x, y: last.y), max(0, 1 - (time - last.t) / fade)) }
        var low = 0, high = track.count - 1
        while high - low > 1 {
            let middle = (low + high) / 2
            if track[middle].t <= time { low = middle } else { high = middle }
        }
        let a = track[low], b = track[high]
        let share = b.t > a.t ? (time - a.t) / (b.t - a.t) : 0
        return (Spot(x: a.x + (b.x - a.x) * share, y: a.y + (b.y - a.y) * share), 1)
    }

    /// Takes the shaking out of a track without letting it lag behind.
    static func smooth(_ keys: [Key], reach: Int = 2) -> [Key] {
        keys.indices.map { i in
            // The same reach on both sides, so that the ends stay where they are.
            let r = min(reach, i, keys.count - 1 - i)
            let near = keys[(i - r)...(i + r)]
            func round(_ v: Double) -> Double { (v * 10000).rounded() / 10000 }
            return Key(t: (keys[i].t * 1000).rounded() / 1000,
                       x: round(near.reduce(0) { $0 + $1.x } / Double(near.count)),
                       y: round(near.reduce(0) { $0 + $1.y } / Double(near.count)))
        }
    }
}

extension Array where Element == LightEffect {
    subscript(kind: LightEffect.Kind) -> LightEffect? {
        get { first { $0.kind == kind } }
        set {
            removeAll { $0.kind == kind }
            if let newValue { append(newValue) }
            // One order, whatever was tapped first: two edits that look the same are the same.
            let order = LightEffect.Kind.allCases
            sort { order.firstIndex(of: $0.kind) ?? 0 < order.firstIndex(of: $1.kind) ?? 0 }
        }
    }
}
