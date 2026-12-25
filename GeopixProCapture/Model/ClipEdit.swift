import Foundation

/// What Media › Video changes on one clip besides its colours: speed, framing and sound.
struct ClipEdit: Codable, Hashable {
    /// A point of the speed ramp: where in the kept part (0…1) and how fast there.
    struct Point: Codable, Hashable {
        var at: Double
        var speed: Double
    }

    enum Shape: String, Codable, CaseIterable {
        case free = "Free", wide = "16:9", portrait = "4:5", square = "1:1", tall = "9:16"
        /// Width to height; nil = any.
        var aspect: Double? {
            switch self {
            case .free: return nil
            case .wide: return 16.0 / 9
            case .portrait: return 0.8
            case .square: return 1
            case .tall: return 9.0 / 16
            }
        }
    }

    static let speeds = [0.25, 0.5, 1, 2, 4, 8]
    static let slowest = 0.25, fastest = 8.0

    var speed = 1.0
    /// First and last point stay at 0 and 1. nil = one speed for the whole clip.
    var ramp: [Point]?

    var shape = Shape.free
    var crop = CropBox()
    /// Quarter turns clockwise, 0…3.
    var turns = 0
    var mirrored = false
    /// Degrees clockwise, −15…15. The picture is enlarged so that no corner stays empty.
    var straighten = 0.0

    /// 0…1.
    var volume = 1.0
    /// File in `ClipMusic.folder`, and the name to show for it.
    var music: String?
    var musicName: String?
    var musicVolume = 0.6
    var fadeIn = false
    var fadeOut = false

    init() {}

    var changesSpeed: Bool { ramp != nil || speed != 1 }
    var framing: [Double] { [crop.x, crop.y, crop.w, crop.h, Double(turns), mirrored ? 1 : 0, straighten] }
    var sound: [Double] { [volume, musicVolume, fadeIn ? 1 : 0, fadeOut ? 1 : 0] }

    // Every key is optional when reading, so edits saved by other versions still open.
    enum CodingKeys: String, CodingKey {
        case speed, ramp, shape, crop, turns, mirrored, straighten, volume, music, musicName, musicVolume, fadeIn, fadeOut
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        speed = try c.decodeIfPresent(Double.self, forKey: .speed) ?? 1
        ramp = try c.decodeIfPresent([Point].self, forKey: .ramp)
        shape = try c.decodeIfPresent(Shape.self, forKey: .shape) ?? .free
        crop = try c.decodeIfPresent(CropBox.self, forKey: .crop) ?? CropBox()
        turns = try c.decodeIfPresent(Int.self, forKey: .turns) ?? 0
        mirrored = try c.decodeIfPresent(Bool.self, forKey: .mirrored) ?? false
        straighten = try c.decodeIfPresent(Double.self, forKey: .straighten) ?? 0
        volume = try c.decodeIfPresent(Double.self, forKey: .volume) ?? 1
        music = try c.decodeIfPresent(String.self, forKey: .music)
        musicName = try c.decodeIfPresent(String.self, forKey: .musicName)
        musicVolume = try c.decodeIfPresent(Double.self, forKey: .musicVolume) ?? 0.6
        fadeIn = try c.decodeIfPresent(Bool.self, forKey: .fadeIn) ?? false
        fadeOut = try c.decodeIfPresent(Bool.self, forKey: .fadeOut) ?? false
    }

    // MARK: Speed

    /// Speed at `at` (0…1 of the kept part). Eases from point to point, evenly in stops.
    func speed(at: Double) -> Double {
        guard let ramp, let first = ramp.first, let last = ramp.last else { return speed }
        if at <= first.at { return first.speed }
        for (a, b) in zip(ramp, ramp.dropFirst()) where at <= b.at {
            let t = (at - a.at) / max(b.at - a.at, 0.0001)
            let eased = t * t * (3 - 2 * t)
            return a.speed * pow(b.speed / a.speed, eased)
        }
        return last.speed
    }

    /// Turns the ramp on (from the speed in use, up in the middle and back) or off.
    mutating func setRamp(_ on: Bool) {
        if on {
            let peak = speed >= 4 ? speed / 4 : speed * 2
            ramp = [Point(at: 0, speed: speed), Point(at: 0.5, speed: peak), Point(at: 1, speed: speed)]
        } else {
            ramp = nil
        }
    }

    /// Moves a point of the ramp; the ends move up and down only.
    mutating func movePoint(_ i: Int, at: Double, speed: Double) {
        guard var points = ramp, points.indices.contains(i) else { return }
        // Close to normal speed it holds, so 1× can be hit with a finger.
        let held = abs(log2(speed)) < 0.12 ? 1 : speed
        points[i].speed = min(Self.fastest, max(Self.slowest, held))
        if i > 0, i < points.count - 1 {
            points[i].at = min(points[i + 1].at - 0.05, max(points[i - 1].at + 0.05, at))
        }
        ramp = points
    }

    // MARK: Framing

    /// Size of the picture after the quarter turns, before the crop.
    func turned(_ width: Double, _ height: Double) -> (width: Double, height: Double) {
        turns % 2 == 0 ? (width, height) : (height, width)
    }

    /// The shape as width to height of the crop box, whose sides count 0…1 of a `width` × `height` picture.
    func boxAspect(_ width: Double, _ height: Double) -> Double? {
        let size = turned(width, height)
        return shape.aspect.map { $0 * size.height / max(size.width, 1) }
    }

    mutating func setShape(_ new: Shape, width: Double, height: Double) {
        shape = new
        if let aspect = boxAspect(width, height) { crop = .centered(aspect) }
    }

    /// A quarter turn clockwise. A free crop keeps what it shows; a fixed shape is placed again.
    mutating func turn(width: Double, height: Double) {
        // The mirror comes after the turns, so a mirrored picture turns the other way underneath.
        turns = (turns + (mirrored ? 3 : 1)) % 4
        if let aspect = boxAspect(width, height) {
            crop = .centered(aspect)
        } else {
            crop = CropBox(x: 1 - crop.y - crop.h, y: crop.x, w: crop.h, h: crop.w)
        }
    }

    mutating func mirror() {
        mirrored.toggle()
        crop.x = 1 - crop.x - crop.w
    }

    mutating func resetFraming() {
        let plain = ClipEdit()
        shape = plain.shape; crop = plain.crop; turns = 0; mirrored = false; straighten = 0
    }

    /// Pixels of the finished clip: the crop at full size, at most `long` × `short`, never enlarged, even numbers.
    func outputSize(_ width: Double, _ height: Double, long: Double = .infinity, short: Double = .infinity) -> (width: Double, height: Double) {
        let size = turned(width, height)
        let w = size.width * crop.w, h = size.height * crop.h
        let scale = min(1, long / max(w, h, 1), short / max(min(w, h), 1))
        func even(_ v: Double) -> Double { max(2, (v * scale / 2).rounded() * 2) }
        return (even(w), even(h))
    }
}

/// Part of a picture in 0…1 of its sides, origin top left.
struct CropBox: Codable, Hashable {
    var x = 0.0, y = 0.0, w = 1.0, h = 1.0
    static let least = 0.1

    /// The largest box of this width to height (in box units), in the middle.
    static func centered(_ aspect: Double) -> CropBox {
        let w = min(1, aspect), h = min(1, 1 / aspect)
        return CropBox(x: (1 - w) / 2, y: (1 - h) / 2, w: w, h: h)
    }

    func moved(_ dx: Double, _ dy: Double) -> CropBox {
        CropBox(x: min(1 - w, max(0, x + dx)), y: min(1 - h, max(0, y + dy)), w: w, h: h)
    }

    /// One corner dragged, the opposite one stays. `aspect` keeps the shape.
    func resized(right: Bool, bottom: Bool, _ dx: Double, _ dy: Double, aspect: Double?) -> CropBox {
        let anchorX = right ? x : x + w, anchorY = bottom ? y : y + h
        let roomX = right ? 1 - anchorX : anchorX, roomY = bottom ? 1 - anchorY : anchorY
        var newW = w + (right ? dx : -dx), newH = h + (bottom ? dy : -dy)
        if let aspect {
            let widest = min(roomX, roomY * aspect)
            newW = min(widest, max(min(widest, max(Self.least, Self.least * aspect)), max(newW, newH * aspect)))
            newH = newW / aspect
        } else {
            newW = min(roomX, max(Self.least, newW))
            newH = min(roomY, max(Self.least, newH))
        }
        return CropBox(x: right ? anchorX : anchorX - newW, y: bottom ? anchorY : anchorY - newH, w: newW, h: newH)
    }
}

/// Which moment of the camera's clip plays when. A ramp is cut into short pieces of one speed each.
struct SpeedMap {
    struct Piece {
        let source: Double, sourceLength: Double
        let output: Double, outputLength: Double
    }

    let pieces: [Piece]
    var duration: Double { pieces.last.map { $0.output + $0.outputLength } ?? 0 }

    init(start: Double, length: Double, clip: ClipEdit?) {
        let clip = clip ?? ClipEdit()
        let count = clip.ramp == nil ? 1 : min(240, max(24, Int((length * 10).rounded(.up))))
        var out = 0.0
        pieces = (0..<count).map { i in
            let part = length / Double(count)
            let long = part / clip.speed(at: (Double(i) + 0.5) / Double(count))
            defer { out += long }
            return Piece(source: start + part * Double(i), sourceLength: part, output: out, outputLength: long)
        }
    }

    func source(at output: Double) -> Double {
        guard let last = pieces.last else { return 0 }
        let p = pieces.first { output < $0.output + $0.outputLength } ?? last
        return p.source + min(1, max(0, (output - p.output) / max(p.outputLength, 0.0001))) * p.sourceLength
    }

    func output(at source: Double) -> Double {
        guard let last = pieces.last else { return 0 }
        let p = pieces.first { source < $0.source + $0.sourceLength } ?? last
        return p.output + min(1, max(0, (source - p.source) / max(p.sourceLength, 0.0001))) * p.outputLength
    }
}
