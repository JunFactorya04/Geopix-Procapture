import Foundation

/// One tap for a whole timeline: shape, look, light, speed, movement, changes of clip and their sounds.
/// Everything it sets can be changed by hand afterwards.
struct VideoTemplate: Identifiable {
    let name: String
    var canvas = TimelineProject.Canvas.tall
    var look: String?
    var strength = 1.0
    var lights: [LightEffect] = []
    var speed = 1.0
    /// Fast, slow, fast within each piece.
    var ramp = false
    var motions: [TimelineProject.Motion] = [.none]
    var change = TimelineProject.Transition()
    /// Id and title of the sound on every cut, and where it is loudest.
    var sound: (id: String, title: String, length: Double, peak: Double)?
    /// A single clip is cut into pieces about this long in the finished video, at most `most` of them.
    var piece = 2.0
    var most = 6

    var id: String { name }

    private static func light(_ kind: LightEffect.Kind, _ amount: Double, _ size: Double = 50, _ tint: LightEffect.Tint? = nil) -> LightEffect {
        var e = LightEffect(kind)
        e.amount = amount; e.size = size; e.tint = tint
        return e
    }

    static let all: [VideoTemplate] = [
        VideoTemplate(name: "Golden", look: "cam:PORTRA400-B", lights: [light(.lightMist, 45), light(.leak, 40, 40)], speed: 0.5,
                      motions: [.closer, .right], change: .init(kind: .dissolve, length: 0.6), piece: 3, most: 5),
        VideoTemplate(name: "Night Drive", look: "cam:LLTEA", lights: [light(.blackMist, 65), light(.anamorphic, 60, 60)], ramp: true,
                      motions: [.closer, .away], change: .init(kind: .whip, length: 0.4), sound: ("sfx_whoosh_02", "Whoosh 2", 0.63, 0.54), piece: 1.6, most: 8),
        VideoTemplate(name: "Portrait", canvas: .portrait, look: "cam:AS-XE5", lights: [light(.blackMist, 50, 60)], speed: 0.5,
                      motions: [.closer], change: .init(kind: .dissolve, length: 0.5), piece: 3, most: 5),
        VideoTemplate(name: "Beat", look: "cam:NC-XE5", ramp: true, motions: [.closer, .away, .left, .right],
                      sound: ("sfx_drop_01", "Impact 1", 0.45, 0.02), piece: 0.9, most: 12),
        VideoTemplate(name: "Super 8", canvas: .square, look: "cam:Kodak_Gold200", lights: [light(.leak, 70, 60), light(.lightMist, 30)],
                      motions: [.none], change: .init(kind: .dip, length: 0.3), sound: ("sfx_glitch_01", "Glitch 1", 0.45, 0.02), piece: 1.8),
        VideoTemplate(name: "Cinema", canvas: .wide, look: "cam:Kodak_5219", lights: [light(.blackMist, 40), light(.anamorphic, 45, 80)],
                      motions: [.closer], change: .init(kind: .dip, length: 0.8), piece: 3.5, most: 6),
    ]

    /// Puts the template on; what an earlier one had set is replaced, the clips, their order and the music stay.
    func apply(to p: inout TimelineProject) {
        Self.clear(&p)
        p.template = name
        p.canvas = canvas
        p.fill = true
        let rate = ramp ? 1.6 : speed
        if p.segments.count == 1 { cut(&p, rate: rate) }
        for i in p.segments.indices {
            var r = p.segments[i].recipe
            r.look = look; r.strength = strength
            r.lights = lights
            var c = r.clip ?? ClipEdit()
            c.speed = speed
            c.ramp = ramp ? [.init(at: 0, speed: 3), .init(at: 0.5, speed: 1), .init(at: 1, speed: 3)] : nil
            // The shape comes from the canvas.
            c.shape = .free; c.crop = CropBox()
            r.clip = c == ClipEdit() ? nil : c
            p.segments[i].recipe = r
            p.segments[i].motion = motions[i % motions.count]
            p.segments[i].into = i == 0 ? .init() : change
        }
        if let sound {
            let before = Set(p.sounds.map(\.id))
            p.addAtCuts(sound.id, title: sound.title, length: sound.length, peak: sound.peak)
            for i in p.sounds.indices where !before.contains(p.sounds[i].id) { p.sounds[i].byTemplate = true }
        }
    }

    /// Takes a template off again; a clip it had cut stays in pieces (Undo puts it together).
    static func clear(_ p: inout TimelineProject) {
        guard p.template != nil else { return }
        p.template = nil
        p.sounds.removeAll(where: \.byTemplate)
        for i in p.segments.indices {
            p.segments[i].recipe.look = nil; p.segments[i].recipe.strength = 1
            p.segments[i].recipe.lights = []
            p.segments[i].recipe.clip?.speed = 1; p.segments[i].recipe.clip?.ramp = nil
            if p.segments[i].recipe.clip == ClipEdit() { p.segments[i].recipe.clip = nil }
            p.segments[i].motion = .none
            p.segments[i].into = .init()
        }
    }

    /// Pieces spread evenly over the one clip.
    private func cut(_ p: inout TimelineProject, rate: Double) {
        let whole = p.segments[0], long = whole.to - whole.from, each = piece * rate
        let count = min(most, Int(long / each))
        guard count > 1, !whole.detached else { return }
        let stride = long / Double(count)
        var pieces: [TimelineProject.Segment] = []
        for i in 0..<count {
            var s = whole
            // The first keeps its id, so what sits on it stays.
            if i > 0 { s.id = UUID() }
            let from = whole.from + stride * Double(i) + (stride - each) / 2
            s.recipe.trimStart = from; s.recipe.trimEnd = from + each
            pieces.append(s)
        }
        p.segments = pieces
    }
}
