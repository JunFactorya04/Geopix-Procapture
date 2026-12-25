import Foundation

/// Retouching of the faces in a photo, 0…100 each.
struct SkinEdit: Codable, Hashable, Sendable {
    /// Evens out patches between the size of a pore and the shape of the face.
    var smooth = 0.0
    /// How much of the pores and fine lines stays while smoothing.
    var texture = 40.0
    /// Brings red and yellow patches to the colour of the skin around them.
    var tone = 0.0
    var spots = 0.0
    /// Dark circles, and the white of the eyes.
    var eyes = 0.0
    var teeth = 0.0
    /// Off = the largest face only.
    var allFaces = true

    /// Nothing visible is set.
    var isIdle: Bool { [smooth, tone, spots, eyes, teeth].allSatisfy { $0 <= 0 } }

    /// All tools at once, for one tap.
    enum Preset: String, CaseIterable, Sendable {
        case light = "Light", natural = "Natural", strong = "Strong"

        var edit: SkinEdit {
            switch self {
            case .light: return SkinEdit(smooth: 55, texture: 50, tone: 35, spots: 60, eyes: 35, teeth: 20)
            case .natural: return SkinEdit(smooth: 80, texture: 30, tone: 50, spots: 85, eyes: 55, teeth: 40)
            case .strong: return SkinEdit(smooth: 100, texture: 10, tone: 70, spots: 100, eyes: 75, teeth: 60)
            }
        }
    }

    /// The preset these amounts are, whichever faces they are for.
    var preset: Preset? {
        var all = self
        all.allFaces = true
        return Preset.allCases.first { $0.edit == all }
    }

    mutating func set(_ preset: Preset?) {
        let faces = allFaces
        self = preset?.edit ?? SkinEdit()
        allFaces = faces
    }
}

/// One face cut out of the photo, about 320 pixels wide, and what each tool would change in it.
/// All changes are slow ones: they end up as a gain per channel, so pores, hair and grain of the
/// full-size photo stay as they are. Frequency separation with a guided filter; colours are measured
/// on this face, so it works the same for every skin.
struct SkinMap: Sendable {
    struct Point: Sendable, Equatable { var x, y: Double }
    /// Outlines in pixels of the cut, from the top left.
    struct Face: Sendable {
        /// Left edge, right edge, eyebrows and chin.
        var left, right, top, bottom: Double
        var eyes: [[Point]] = []
        var brows: [[Point]] = []
        var outerLips: [Point] = []
        var innerLips: [Point] = []
        var nose: [Point] = []
        var width: Double { max(1, right - left) }
    }

    let width: Int, height: Int
    /// 0…1: how much a pixel is skin.
    let skin: [Float]
    /// The cut without its pores: three planes in display values.
    private let mid: [[Float]]
    private let smooth: [[Float]], tone: [[Float]], spots: [[Float]], eyes: [[Float]], teeth: [[Float]]
    private let isSpot: [Float]

    /// `pixels`: RGBA, top row first.
    init?(pixels: [UInt8], width w: Int, height h: Int, face f: Face) {
        let n = w * h
        guard w > 8, h > 8, pixels.count >= n * 4, f.width > 8 else { return nil }
        width = w; height = h
        let size = f.width
        let raw = (0..<3).map { c in (0..<n).map { Float(pixels[$0 * 4 + c]) / 255 } }
        let mid = raw.map { Self.blur($0, w, h, max(1, Int((size * 0.008).rounded()))) }
        let y = Self.luma(mid), cb = Self.chroma(mid[2], y, 1.772), cr = Self.chroma(mid[0], y, 1.402)

        // Eyes, brows, lips and nostrils are not skin.
        var features = [Float](repeating: 0, count: n)
        for (shape, grow) in f.eyes.map({ ($0, 0.01) }) + f.brows.map({ ($0, 0.02) }) + [(f.outerLips, 0.02)] {
            Self.fill(shape, grow: size * grow, soft: size * 0.03, w, h, into: &features)
        }
        // The colour of this skin, from the middle of the face.
        var level = [Float](), blues = [Float](), reds = [Float]()
        let inX = Int(f.left + size * 0.18)...Int(f.right - size * 0.18), inY = Int(f.top + size * 0.1)...max(Int(f.top + size * 0.1), Int(f.bottom - size * 0.12))
        for row in stride(from: max(0, inY.lowerBound), through: min(h - 1, inY.upperBound), by: 2) {
            for x in stride(from: max(0, inX.lowerBound), through: min(w - 1, inX.upperBound), by: 2) where features[row * w + x] < 0.01 {
                let i = row * w + x
                level.append(y[i]); blues.append(cb[i]); reds.append(cr[i])
            }
        }
        guard level.count > 30 else { return nil }
        level.sort(); blues.sort(); reds.sort()
        let middle = level[level.count / 2], blue = blues[blues.count / 2], red = reds[reds.count / 2]

        var mask = [Float](repeating: 0, count: n)
        let cx = Float(f.left + f.right) / 2, cy = Float(f.top + f.bottom) / 2 - Float(size) * 0.05
        // From the hairline to the neck.
        let rx = Float(size) * 0.74, ry = Float(max(f.bottom - f.top, size * 0.8)) * 1.05
        for row in 0..<h {
            for x in 0..<w {
                let i = row * w + x
                let dx = (Float(x) - cx) / rx, dy = (Float(row) - cy) / ry
                let near = 1 - Self.step(0.75, 1, dx * dx + dy * dy)
                guard near > 0 else { continue }
                let away = ((cb[i] - blue) * (cb[i] - blue) + (cr[i] - red) * (cr[i] - red)).squareRoot()
                let colour = 1 - Self.step(0.045, 0.095, away)
                let light = Self.step(0.35 * middle, 0.6 * middle, y[i])
                mask[i] = near * colour * light * (1 - features[i])
            }
        }
        // A spot is redder or darker than skin: small holes of the mask are skin too.
        let closed = Self.closing(mask, w, h, max(1, Int(size * 0.025)))
        // A little smaller than the skin, so that no hair or background is mixed into its edge.
        let m = Self.blur(Self.erode(zip(closed, features).map { $0 * (1 - $1) }, w, h, max(1, Int(size * 0.014))), w, h, max(1, Int(size * 0.008)))

        // Spots: small and round, darker or redder than what lies on every side of them.
        let reach = max(2, Int(size * 0.035))
        let dark = Self.blobs(y, w, h, reach), redder = Self.blobs(cr.map { -$0 }, w, h, reach)
        var found = [Float](repeating: 0, count: n)
        for i in 0..<n where m[i] > 0.01 {
            // Darker by a third is a nostril or hair, not a spot.
            let deep = 1 - Self.step(0.3, 0.45, dark[i] / max(0.05, y[i] + dark[i]))
            found[i] = max(Self.step(0.018, 0.05, dark[i]), Self.step(0.012, 0.03, redder[i])) * deep
        }
        var noseMask = [Float](repeating: 0, count: n)
        if let low = f.nose.map(\.y).max(), let l = f.nose.map(\.x).min(), let r = f.nose.map(\.x).max() {
            Self.ellipse((l + r) / 2, low - size * 0.01, (r - l) * 0.6, size * 0.055, soft: size * 0.03, w, h, into: &noseMask)
        }
        for i in 0..<n { found[i] *= 1 - noseMask[i] }
        let p = Self.blur(Self.dilate(found, w, h, max(1, Int(size * 0.016))), w, h, max(1, Int(size * 0.008)))
        skin = m; isSpot = p; self.mid = mid
        let clean = zip(m, p).map { $0 * (1 - $1) + 0.0001 }
        let around = Self.means(mid, clean, w, h, max(2, Int(size * 0.06)))
        spots = (0..<3).map { c in (0..<n).map { (around[c][$0] - mid[c][$0]) * p[$0] * m[$0] } }

        // Smooth: a guided filter that only sees skin, so neither hair nor lips bleed in. Edges such
        // as the nose differ more than patches do and stay.
        let r = max(2, Int(size * 0.05))
        smooth = mid.map { plane in
            let low = Self.guided(plane, clean, w, h, r, 0.005)
            return (0..<n).map { (low[$0] - plane[$0]) * m[$0] }
        }

        // Tone: the colour of a wide surrounding with the brightness of the place.
        let wide = Self.means([cb, cr], clean, w, h, max(3, Int(size * 0.3)))
        var db = [Float](repeating: 0, count: n), dr = db
        for i in 0..<n {
            db[i] = ((0.6 * wide[0][i] + 0.4 * blue) - cb[i]) * 0.75 * m[i]
            dr[i] = ((0.6 * wide[1][i] + 0.4 * red) - cr[i]) * 0.75 * m[i]
        }
        tone = Self.rgb(luma: nil, db, dr)

        // Eyes: the skin under them takes brightness and colour of the cheek below.
        var ey = [Float](repeating: 0, count: n), eb = ey, er = ey
        let slow = Self.means([y, cb, cr], clean, w, h, max(2, Int(size * 0.03)))
        for eye in f.eyes where eye.count > 2 {
            let l = eye.map(\.x).min()!, r = eye.map(\.x).max()!, low = eye.map(\.y).max()!
            let mx = (l + r) / 2, wide = r - l
            var under = [Float](repeating: 0, count: n)
            Self.ellipse(mx, low + size * 0.06, wide * 0.68, size * 0.095, soft: size * 0.05, w, h, into: &under)
            var sum: Float = 0, sy: Float = 0, sb: Float = 0, sr: Float = 0
            for row in stride(from: max(0, Int(low + size * 0.18)), through: min(h - 1, Int(low + size * 0.3)), by: 1) {
                for x in stride(from: max(0, Int(l)), through: min(w - 1, Int(r)), by: 1) {
                    let i = row * w + x, k = clean[i]
                    sum += k; sy += k * y[i]; sb += k * cb[i]; sr += k * cr[i]
                }
            }
            if sum > 5 {
                for i in 0..<n where under[i] > 0 {
                    let k = under[i] * m[i]
                    ey[i] += max(0, min(0.18, sy / sum - slow[0][i])) * k
                    eb[i] += (sb / sum - slow[1][i]) * 0.9 * k
                    er[i] += (sr / sum - slow[2][i]) * 0.9 * k
                }
            }
            // The white of the eye: bright and without colour.
            var inside = [Float](repeating: 0, count: n)
            Self.fill(eye, grow: 0, soft: size * 0.012, w, h, into: &inside)
            for i in 0..<n where inside[i] > 0 {
                let grey = 1 - Self.step(0.05, 0.12, (cb[i] * cb[i] + cr[i] * cr[i]).squareRoot())
                let k = inside[i] * grey * Self.step(0.5 * middle, 0.85 * middle, y[i])
                ey[i] += 0.07 * k * (1 - Self.step(0.8, 1, y[i]))
                eb[i] -= cb[i] * 0.5 * k; er[i] -= cr[i] * 0.5 * k
            }
        }
        eyes = Self.rgb(luma: ey, eb, er)

        // Teeth: what is bright and hardly red between the lips loses its yellow.
        var ty = [Float](repeating: 0, count: n), tb = ty, tr = ty
        if f.innerLips.count > 2 {
            var inside = [Float](repeating: 0, count: n)
            Self.fill(f.innerLips, grow: size * 0.005, soft: size * 0.012, w, h, into: &inside)
            for i in 0..<n where inside[i] > 0 {
                let k = inside[i] * Self.step(0.45 * middle, 0.75 * middle, y[i]) * (1 - Self.step(0.05, 0.1, cr[i]))
                ty[i] = 0.08 * k * (1 - Self.step(0.8, 1, y[i]))
                tb[i] = -cb[i] * 0.7 * k; tr[i] = -cr[i] * 0.5 * k
            }
        }
        teeth = Self.rgb(luma: ty, tb, tr)
    }

    /// Gain per channel for linear light, RGBA, top row first; 1 where nothing changes.
    func gains(_ s: SkinEdit) -> [Float] {
        let n = width * height
        func share(_ v: Double) -> Float { Float(min(100, max(0, v)) / 100) }
        let a = share(s.smooth), b = share(s.tone), c = share(s.spots), d = share(s.eyes), e = share(s.teeth)
        var out = [Float](repeating: 1, count: n * 4)
        for i in 0..<n {
            // What Spots has taken away is not there for Smooth to take away again.
            let left = 1 - c * isSpot[i]
            for k in 0..<3 {
                let change = c * spots[k][i] + left * (a * smooth[k][i] + b * tone[k][i]) + d * eyes[k][i] + e * teeth[k][i]
                guard change != 0 else { continue }
                let was = mid[k][i], new = min(1, max(0, was + change))
                out[i * 4 + k] = min(3, max(0.33, (Self.linear(new) + 0.002) / (Self.linear(was) + 0.002)))
            }
        }
        return out
    }

    // MARK: Building blocks

    static func linear(_ v: Float) -> Float { v <= 0.04045 ? v / 12.92 : powf((v + 0.055) / 1.055, 2.4) }

    private static func luma(_ p: [[Float]]) -> [Float] { p[0].indices.map { 0.299 * p[0][$0] + 0.587 * p[1][$0] + 0.114 * p[2][$0] } }
    private static func chroma(_ c: [Float], _ y: [Float], _ k: Float) -> [Float] { c.indices.map { (c[$0] - y[$0]) / k } }

    /// A change of brightness, blue and red difference as a change of red, green and blue.
    private static func rgb(luma: [Float]?, _ b: [Float], _ r: [Float]) -> [[Float]] {
        let y = luma ?? [Float](repeating: 0, count: b.count)
        return [b.indices.map { y[$0] + 1.402 * r[$0] }, b.indices.map { y[$0] - 0.344 * b[$0] - 0.714 * r[$0] }, b.indices.map { y[$0] + 1.772 * b[$0] }]
    }

    private static func step(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    /// Mean of a square, edges repeated.
    private static func box(_ v: [Float], _ w: Int, _ h: Int, _ r: Int) -> [Float] {
        var a = [Float](repeating: 0, count: w * h), out = a
        let k = 1 / Float(2 * r + 1)
        v.withUnsafeBufferPointer { v in a.withUnsafeMutableBufferPointer { a in out.withUnsafeMutableBufferPointer { out in
            for y in 0..<h {
                let o = y * w
                var sum: Float = v[o] * Float(r)
                for x in 0..<r { sum += v[o + min(x, w - 1)] }
                for x in 0..<w {
                    sum += v[o + min(x + r, w - 1)]
                    a[o + x] = sum * k
                    sum -= v[o + max(x - r, 0)]
                }
            }
            for x in 0..<w {
                var sum: Float = a[x] * Float(r)
                for y in 0..<r { sum += a[min(y, h - 1) * w + x] }
                for y in 0..<h {
                    sum += a[min(y + r, h - 1) * w + x]
                    out[y * w + x] = sum * k
                    sum -= a[max(y - r, 0) * w + x]
                }
            }
        } } }
        return out
    }

    /// Two passes of a square are close to a round blur.
    private static func blur(_ v: [Float], _ w: Int, _ h: Int, _ r: Int) -> [Float] { box(box(v, w, h, r), w, h, r) }

    /// Blurred planes in which every pixel counts by its weight.
    private static func means(_ planes: [[Float]], _ weight: [Float], _ w: Int, _ h: Int, _ r: Int) -> [[Float]] {
        let sum = blur(weight, w, h, r)
        return planes.map { p in
            let b = blur(zip(p, weight).map(*), w, h, r)
            return b.indices.map { b[$0] / max(1e-6, sum[$0]) }
        }
    }

    private static func guided(_ v: [Float], _ weight: [Float], _ w: Int, _ h: Int, _ r: Int, _ noise: Float) -> [Float] {
        let m = means([v, zip(v, v).map(*)], weight, w, h, r)
        let keep = v.indices.map { i -> Float in
            let spread = max(0, m[1][i] - m[0][i] * m[0][i])
            return spread / (spread + noise)
        }
        let soft = means([keep, v.indices.map { m[0][$0] * (1 - keep[$0]) }], weight, w, h, r)
        return v.indices.map { soft[0][$0] * v[$0] + soft[1][$0] }
    }

    /// How far a small round dark place lies below its surroundings. Closed along four lines; a fold
    /// or a hair is open along its own line and does not count.
    private static func blobs(_ v: [Float], _ w: Int, _ h: Int, _ r: Int) -> [Float] {
        var least = [Float](repeating: .infinity, count: v.count)
        let slant = max(1, Int((Double(r) * 0.71).rounded()))
        for (dx, dy, reach) in [(1, 0, r), (0, 1, r), (1, 1, slant), (1, -1, slant)] {
            let c = line(line(v, w, h, dx, dy, reach, max), w, h, dx, dy, reach, min)
            for i in v.indices { least[i] = min(least[i], c[i] - v[i]) }
        }
        return least.map { max(0, $0) }
    }

    /// Largest or smallest value within `r` along one direction.
    private static func line(_ v: [Float], _ w: Int, _ h: Int, _ dx: Int, _ dy: Int, _ r: Int, _ pick: (Float, Float) -> Float) -> [Float] {
        // By doubling: the reach grows with every pass.
        var out = v, done = 0
        while done < r {
            let s = min(max(1, done), r - done)
            var next = out
            for y in 0..<h {
                for x in 0..<w {
                    let i = y * w + x
                    let ax = x + dx * s, ay = y + dy * s, bx = x - dx * s, by = y - dy * s
                    var k = out[i]
                    if ax >= 0, ax < w, ay >= 0, ay < h { k = pick(k, out[ay * w + ax]) }
                    if bx >= 0, bx < w, by >= 0, by < h { k = pick(k, out[by * w + bx]) }
                    next[i] = k
                }
            }
            out = next; done += s
        }
        return out
    }

    private static func dilate(_ v: [Float], _ w: Int, _ h: Int, _ r: Int) -> [Float] { line(line(v, w, h, 1, 0, r, max), w, h, 0, 1, r, max) }
    private static func closing(_ v: [Float], _ w: Int, _ h: Int, _ r: Int) -> [Float] {
        erode(dilate(v, w, h, r), w, h, r)
    }
    private static func erode(_ v: [Float], _ w: Int, _ h: Int, _ r: Int) -> [Float] { line(line(v, w, h, 1, 0, r, min), w, h, 0, 1, r, min) }

    /// 1 inside an outline grown by `grow`, falling to 0 over `soft`; the larger value stays.
    private static func fill(_ shape: [Point], grow: Double, soft: Double, _ w: Int, _ h: Int, into plane: inout [Float]) {
        guard shape.count > 2 else { return }
        let reach = grow + soft + 1
        let x0 = max(0, Int(shape.map(\.x).min()! - reach)), x1 = min(w - 1, Int(shape.map(\.x).max()! + reach))
        let y0 = max(0, Int(shape.map(\.y).min()! - reach)), y1 = min(h - 1, Int(shape.map(\.y).max()! + reach))
        guard x0 <= x1, y0 <= y1 else { return }
        for y in y0...y1 {
            for x in x0...x1 {
                let px = Double(x), py = Double(y)
                var inside = false, best = Double.infinity
                var a = shape[shape.count - 1]
                for b in shape {
                    if (a.y > py) != (b.y > py), px < (b.x - a.x) * (py - a.y) / (b.y - a.y) + a.x { inside.toggle() }
                    let vx = b.x - a.x, vy = b.y - a.y, l = vx * vx + vy * vy
                    let t = l > 0 ? min(1, max(0, ((px - a.x) * vx + (py - a.y) * vy) / l)) : 0
                    let ex = px - a.x - t * vx, ey = py - a.y - t * vy
                    best = min(best, ex * ex + ey * ey)
                    a = b
                }
                let away = inside ? -best.squareRoot() : best.squareRoot()
                let value = Float(min(1, max(0, 1 - (away - grow) / max(0.5, soft))))
                plane[y * w + x] = max(plane[y * w + x], value)
            }
        }
    }

    private static func ellipse(_ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double, soft: Double, _ w: Int, _ h: Int, into plane: inout [Float]) {
        let points = (0..<24).map { i -> Point in
            let a = Double(i) / 24 * 2 * .pi
            return Point(x: cx + cos(a) * (rx - soft / 2), y: cy + sin(a) * (ry - soft / 2))
        }
        fill(points, grow: 0, soft: soft, w, h, into: &plane)
    }
}
