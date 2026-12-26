import Foundation

/// Puts photos from a tripod together so that the stars draw their way over the sky. The land comes from
/// the mean of all photos. A star's light is kept only when the photo before or after has the star one
/// step further on, which leaves out aircraft, satellites and hot pixels.
enum StarTrail {
    enum Style: String, CaseIterable, Sendable { case line = "Line", comet = "Comet", reversed = "Reversed" }

    enum Problem: LocalizedError {
        case tooFew
        var errorDescription: String? { "Star Trail needs at least \(StarTrail.fewest) photos of the same size." }
    }

    static let fewest = 5
    /// Part of the sky measured as one: its brightness and its noise.
    static let cell = 64

    /// Brightness of the parts of one photo against the mean: clouds, the moon, another exposure.
    private struct Light: Sendable {
        var width: Int, height: Int, values: [Float]

        /// Three colours at each pixel of row `y` in part `gx`, smooth from part to part.
        func fill(_ gx: Int, _ count: Int, _ y: Int, into out: UnsafeMutablePointer<Float>) {
            let cell = Float(StarTrail.cell), middle = StarTrail.cell / 2
            let v = min(max((Float(y) + 0.5) / cell - 0.5, 0), Float(height - 1)), y0 = Int(v), y1 = min(y0 + 1, height - 1), fy = v - Float(y0)
            for c in 0..<3 {
                func column(_ x: Int) -> Float {
                    let x = min(max(x, 0), width - 1)
                    return values[(y0 * width + x) * 3 + c] * (1 - fy) + values[(y1 * width + x) * 3 + c] * fy
                }
                let left = column(gx - 1), here = column(gx), right = column(gx + 1)
                var to = out + c, x = 0
                while x < count {
                    let far = (Float(x) + 0.5) / cell - 0.5
                    to[0] = x < middle ? here + (here - left) * far : here + (right - here) * far
                    x += 1; to += 3
                }
            }
        }
    }

    /// `gap`: the part of the time from photo to photo in which the shutter was closed; the trails are closed over it.
    /// `load` gives photo number i, nil when it cannot be read. nil = cancelled.
    /// `each` gets the picture after every photo, for a video; there a comet's tail fades behind it.
    static func make(count n: Int, style: Style, gap: Double, load: @escaping @Sendable (Int) -> Bitmap?, each: ((Bitmap) throws -> Void)? = nil,
                     cancelled: () -> Bool = { false }, progress: (Double) -> Void = { _ in }) throws -> (image: Bitmap, drift: SkyDrift?)? {
        guard n >= fewest else { throw Problem.tooFew }
        // The comet's head is where the stars are last; reversed, where they are first.
        let ordered: @Sendable (Int) -> Bitmap? = { i in load(style == .reversed ? n - 1 - i : i) }
        let reader = PhotoReader(ordered)
        let halfLife = Float(min(max(n / 8, 4), 30))
        let fade: Float = each != nil && style != .line ? pow(0.5, 1 / halfLife) : 1

        // First the mean of up to 250 photos, taken in pairs, and the way of the stars from photo to photo.
        let pairs = min(n / 2, 125)
        var picks = [Int](0..<n)
        if pairs * 2 < n - 1 {
            picks = (0..<pairs).flatMap { (pair: Int) -> [Int] in
                let first = pair * (n - 1) / pairs
                return [first, first + 1]
            }
        }
        let rounds = Double(picks.count + n)
        var sum: [UInt16] = [], w = 0, h = 0, used = 0
        var stars: [([SkyStars.Point], [SkyStars.Point])] = [], last: (index: Int, stars: [SkyStars.Point])?
        var spread: [Float] = [], spreads = 0, before: (index: Int, image: Bitmap)?
        let looks = max(picks.count / 24, 1) * 2
        for (k, i) in picks.enumerated() {
            if cancelled() { return nil }
            guard let image = reader.get(i, then: k + 1 < picks.count ? picks[k + 1] : nil) else { continue }
            if used == 0 {
                (w, h) = (image.width, image.height)
                sum = [UInt16](repeating: 0, count: w * h * 3)
                spread = [Float](repeating: 0, count: parts(w) * parts(h))
            }
            guard image.width == w, image.height == h else { continue }
            if used < 257 {
                let width = w
                sum.withUnsafeMutableBufferPointer { s in
                    nonisolated(unsafe) let s = s.baseAddress!
                    inBands(h) { rows in
                        var to = s + rows.lowerBound * width * 3, from = image.data + rows.lowerBound * width * 4
                        for _ in 0..<rows.count * width {
                            to[0] += UInt16(from[0]); to[1] += UInt16(from[1]); to[2] += UInt16(from[2])
                            to += 3; from += 4
                        }
                    }
                }
                used += 1
            }
            if k % looks < 2 {
                let now = SkyStars.find(image)
                if let last, last.index == i - 1 { stars.append((last.stars, now)) }
                last = (i, now)
                if let before, before.index == i - 1 {
                    let differs = difference(before.image, image)
                    for p in spread.indices { spread[p] += differs[p] }
                    spreads += 1
                }
                before = (i, image)
            } else {
                before = nil
            }
            progress(Double(k + 1) / rounds)
        }
        before = nil
        guard used >= fewest else { throw Problem.tooFew }
        let drift = SkyDrift.fit(stars, width: w, height: h, reach: max(14, Double(max(w, h)) / 200))
        let noise = spread.map { max($0 / Float(max(spreads, 1)), 0.6) }

        // Then photo by photo what is brighter than the mean.
        let field = drift.map { Field($0, w, h) }
        let steps = field.map { max(Int((Float($0.longest) * Float(gap) / 1.2).rounded(.up)), 0) } ?? 0
        var trails = [UInt8](repeating: 0, count: w * h * 3), light = trails
        var previous: (Bitmap, Light)?, current: (Bitmap, Light)?
        func photo(_ i: Int) -> (Bitmap, Light)? {
            guard i < n, let image = reader.get(i, then: i + 1 < n ? i + 1 : nil), image.width == w, image.height == h else { return nil }
            return (image, brightness(image, sum, Float(used)))
        }
        current = photo(0)
        for i in 0..<n {
            if cancelled() { return nil }
            let next = photo(i + 1)
            if let now = current {
                let lit = pick(now, previous, next, sum, Float(used), noise, field, into: &light)
                let strength = style == .line || fade < 1 ? 1 : pow(Float(i + 1) / Float(n), 1.7)
                if fade < 1 { dim(&trails, fade) }
                draw(light, lit, strength, field, gap: Float(gap), steps: steps, w, h, into: &trails)
            }
            try each?(compose(trails, sum, Float(used), w, h))
            (previous, current) = (current, next)
            progress((Double(picks.count) + Double(i + 1)) / rounds)
        }

        return (compose(trails, sum, Float(used), w, h), drift)
    }

    private static func dim(_ trails: inout [UInt8], _ part: Float) {
        let table = (0..<256).map { UInt8(Float($0) * part) }, count = trails.count
        trails.withUnsafeMutableBufferPointer { t in
            nonisolated(unsafe) let t = t.baseAddress!
            inBands(count) { part in for i in part where t[i] > 0 { t[i] = table[Int(t[i])] } }
        }
    }

    /// The trails on the mean of all photos.
    private static func compose(_ all: [UInt8], _ total: [UInt16], _ used: Float, _ width: Int, _ height: Int) -> Bitmap {
        let out = Bitmap(width: width, height: height), scale = 1 / used
        inBands(height) { rows in
            for p in rows.lowerBound * width..<rows.upperBound * width {
                let x = p % width, y = p / width, inside = x > 0 && y > 0 && x < width - 1 && y < height - 1
                for c in 0..<3 {
                    let i = p * 3 + c
                    var mean = Float(total[i]) * scale
                    if inside {
                        // A hot pixel stands still in all photos and alone among its neighbours.
                        var most: UInt16 = 0, around: Float = 0
                        for row in [i - width * 3, i, i + width * 3] {
                            for at in [row - 3, row, row + 3] where at != i {
                                most = max(most, total[at])
                                around += Float(total[at])
                            }
                        }
                        if mean - Float(most) * scale > 8 { mean = around * scale / 8 }
                    }
                    let value: Float = mean + Float(all[i]) + 0.5
                    out.data[p * 4 + c] = UInt8(min(value, 255))
                }
                out.data[p * 4 + 3] = 255
            }
        }
        return out
    }

    static func parts(_ size: Int) -> Int { (size + cell - 1) / cell }

    /// The way of the stars on a grid of every 16th pixel: quick to read.
    struct Field: Sendable {
        let columns: Int, x: [Float], y: [Float], longest: Double

        init(_ drift: SkyDrift, _ w: Int, _ h: Int) {
            columns = w / 16 + 2
            var x: [Float] = [], y: [Float] = [], longest = 0.0
            for r in 0..<h / 16 + 2 {
                for c in 0..<columns {
                    let d = drift.at(Double(c * 16), Double(r * 16))
                    x.append(Float(d.dx))
                    y.append(Float(d.dy))
                    longest = max(longest, hypot(d.dx, d.dy))
                }
            }
            (self.x, self.y, self.longest) = (x, y, longest)
        }

        @inline(__always) func at(_ px: Int, _ py: Int) -> (Float, Float) {
            let i = (py >> 4) * columns + px >> 4, fx = Float(px & 15) / 16, fy = Float(py & 15) / 16
            let a = (1 - fx) * (1 - fy), b = fx * (1 - fy), c = (1 - fx) * fy, d = fx * fy
            return (x[i] * a + x[i + 1] * b + x[i + columns] * c + x[i + columns + 1] * d,
                    y[i] * a + y[i + 1] * b + y[i + columns] * c + y[i + columns + 1] * d)
        }
    }

    /// Noise of each part of the picture, from two photos in a row.
    static func difference(_ a: Bitmap, _ b: Bitmap) -> [Float] {
        let gw = parts(a.width), gh = parts(a.height)
        var out = [Float](repeating: 0, count: gw * gh)
        out.withUnsafeMutableBufferPointer { o in
            nonisolated(unsafe) let o = o.baseAddress!
            inBands(gh) { rows in
                var values: [Int32] = []
                for gy in rows {
                    for gx in 0..<gw {
                        values.removeAll(keepingCapacity: true)
                        for y in stride(from: gy * cell, to: min((gy + 1) * cell, a.height), by: 4) {
                            for x in stride(from: gx * cell, to: min((gx + 1) * cell, a.width), by: 4) {
                                let p = (y * a.width + x) * 4 + 1
                                values.append(Int32(b.data[p]) - Int32(a.data[p]))
                            }
                        }
                        values.sort()
                        // 16 % to 84 % of a difference is two sigma, of two photos.
                        o[gy * gw + gx] = Float(values[values.count * 84 / 100] - values[values.count * 16 / 100]) / 2 / 1.414
                    }
                }
            }
        }
        return out
    }

    private static func brightness(_ image: Bitmap, _ sum: [UInt16], _ used: Float) -> Light {
        let gw = parts(image.width), gh = parts(image.height), w = image.width, h = image.height
        var out = [Float](repeating: 0, count: gw * gh * 3)
        out.withUnsafeMutableBufferPointer { o in
            nonisolated(unsafe) let o = o.baseAddress!
            inBands(gh) { rows in
                var values: [Float] = []
                for gy in rows {
                    for gx in 0..<gw {
                        for c in 0..<3 {
                            values.removeAll(keepingCapacity: true)
                            for y in stride(from: gy * cell, to: min((gy + 1) * cell, h), by: 5) {
                                for x in stride(from: gx * cell, to: min((gx + 1) * cell, w), by: 5) {
                                    values.append(Float(image.data[(y * w + x) * 4 + c]) - Float(sum[(y * w + x) * 3 + c]) / used)
                                }
                            }
                            values.sort()
                            // The middle half: finer than whole steps of brightness.
                            let quarter = values.count / 4, middle = values[quarter..<max(values.count - quarter, quarter + 1)]
                            o[(gy * gw + gx) * 3 + c] = middle.reduce(0, +) / Float(middle.count)
                        }
                    }
                }
            }
        }
        return Light(width: gw, height: gh, values: out)
    }

    /// The light of the stars of one photo. Gives the parts of the picture that have any.
    private static func pick(_ now: (Bitmap, Light), _ previous: (Bitmap, Light)?, _ next: (Bitmap, Light)?, _ sum: [UInt16], _ used: Float,
                             _ noise: [Float], _ field: Field?, into out: inout [UInt8]) -> [Bool] {
        let w = now.0.width, h = now.0.height, gw = parts(w), scale = 1 / used
        var rowsLit = [Bool](repeating: false, count: h * gw)
        rowsLit.withUnsafeMutableBufferPointer { lit in
            nonisolated(unsafe) let lit = lit.baseAddress!
            out.withUnsafeMutableBufferPointer { o in
                nonisolated(unsafe) let o = o.baseAddress!
                inBands(h) { rows in
                    let light = UnsafeMutablePointer<Float>.allocate(capacity: cell * 3)
                    defer { light.deallocate() }
                    sum.withUnsafeBufferPointer { sum in
                        // Brightest of the nine pixels around where the star was or will be.
                        func neighbour(_ photo: (Bitmap, Light)?, _ x: Float, _ y: Float, _ best: inout (Float, Float, Float)) {
                            guard let photo else { return }
                            let px = Int(x.rounded()), py = Int(y.rounded())
                            guard px >= 1, py >= 1, px < w - 1, py < h - 1 else { return }
                            let g = (py / cell * gw + px / cell) * 3
                            for q in py - 1...py + 1 {
                                for p in px - 1...px + 1 {
                                    let i = q * w + p
                                    best.0 = max(best.0, Float(photo.0.data[i * 4]) - Float(sum[i * 3]) * scale - photo.1.values[g])
                                    best.1 = max(best.1, Float(photo.0.data[i * 4 + 1]) - Float(sum[i * 3 + 1]) * scale - photo.1.values[g + 1])
                                    best.2 = max(best.2, Float(photo.0.data[i * 4 + 2]) - Float(sum[i * 3 + 2]) * scale - photo.1.values[g + 2])
                                }
                            }
                        }
                        func star(_ x: Int, _ y: Int) {
                            let i = y * w + x, l = (x - x / cell * cell) * 3
                            let sigma = noise[y / cell * gw + x / cell]
                            var r = Float(now.0.data[i * 4]) - Float(sum[i * 3]) * scale - light[l]
                            var g = Float(now.0.data[i * 4 + 1]) - Float(sum[i * 3 + 1]) * scale - light[l + 1]
                            var b = Float(now.0.data[i * 4 + 2]) - Float(sum[i * 3 + 2]) * scale - light[l + 2]
                            if max(r, g, b) > 1.6 * sigma, let field {
                                let d = field.at(x, y)
                                var best: (Float, Float, Float) = (0, 0, 0)
                                neighbour(previous, Float(x) - d.0, Float(y) - d.1, &best)
                                neighbour(next, Float(x) + d.0, Float(y) + d.1, &best)
                                r = min(r, 1.3 * best.0 + 0.5 * sigma)
                                g = min(g, 1.3 * best.1 + 0.5 * sigma)
                                b = min(b, 1.3 * best.2 + 0.5 * sigma)
                            }
                            // Comes in softly above the noise.
                            let part = min(max((max(r, g, b) - 1.6 * sigma) / (1.5 * sigma), 0), 1)
                            let red = UInt8(min(max(r * part, 0), 255)), green = UInt8(min(max(g * part, 0), 255)), blue = UInt8(min(max(b * part, 0), 255))
                            (o[i * 3], o[i * 3 + 1], o[i * 3 + 2]) = (red, green, blue)
                            if red | green | blue > 0 { lit[y * gw + x / cell] = true }
                        }
                        let mean = sum.baseAddress!
                        for y in rows {
                            for gx in 0..<gw {
                                let end = min((gx + 1) * cell, w), low = 1.6 * noise[y / cell * gw + gx]
                                now.1.fill(gx, end - gx * cell, y, into: light)
                                var x = gx * cell - 1, from = now.0.data + (y * w + x) * 4, at = mean + (y * w + x) * 3, to = o + (y * w + x) * 3, l = light - 3
                                while x + 1 < end {
                                    x += 1; from += 4; at += 3; to += 3; l += 3
                                    // Most of the picture is not above the noise.
                                    if Float(from[0]) - Float(at[0]) * scale - l[0] <= low, Float(from[1]) - Float(at[1]) * scale - l[1] <= low,
                                       Float(from[2]) - Float(at[2]) * scale - l[2] <= low {
                                        to[0] = 0; to[1] = 0; to[2] = 0
                                        continue
                                    }
                                    star(x, y)
                                }
                            }
                        }
                    }
                }
            }
        }
        var lit = [Bool](repeating: false, count: parts(h) * gw)
        for y in 0..<h { for gx in 0..<gw where rowsLit[y * gw + gx] { lit[y / cell * gw + gx] = true } }
        return lit
    }

    /// Adds one photo's stars to the trails, moved on over the time the shutter was closed.
    private static func draw(_ light: [UInt8], _ lit: [Bool], _ strength: Float, _ field: Field?, gap: Float, steps: Int, _ w: Int, _ h: Int, into trails: inout [UInt8]) {
        // Parts without a star near enough to reach them are left out.
        let gw = parts(w), gh = parts(h), reach = (Int((field?.longest ?? 0) * Double(gap)) + 2 + cell) / cell
        var near = [Bool](repeating: false, count: gw * gh)
        for gy in 0..<gh {
            for gx in 0..<gw where lit[gy * gw + gx] {
                for y in max(gy - reach, 0)...min(gy + reach, gh - 1) { for x in max(gx - reach, 0)...min(gx + reach, gw - 1) { near[y * gw + x] = true } }
            }
        }
        let wanted = near
        trails.withUnsafeMutableBufferPointer { t in
            nonisolated(unsafe) let t = t.baseAddress!
            inBands(h) { rows in
                light.withUnsafeBufferPointer { light in
                    let light = light.baseAddress!
                    for y in rows {
                        for gx in 0..<gw where wanted[y / cell * gw + gx] {
                            for x in gx * cell..<min((gx + 1) * cell, w) { blend(light, field, gap, steps, strength, x, y, w, h, t) }
                        }
                    }
                }
            }
        }
    }

    @inline(__always) private static func blend(_ light: UnsafePointer<UInt8>, _ field: Field?, _ gap: Float, _ steps: Int, _ strength: Float,
                                                _ x: Int, _ y: Int, _ w: Int, _ h: Int, _ t: UnsafeMutablePointer<UInt8>) {
        let i = (y * w + x) * 3
        var r = Float(light[i]), g = Float(light[i + 1]), b = Float(light[i + 2])
        if steps > 0, let field {
            let d = field.at(x, y)
            for s in 1...steps {
                let part: Float = gap * Float(s) / Float(steps)
                let u: Float = Float(x) - part * d.0, v: Float = Float(y) - part * d.1
                guard u >= 0, v >= 0, u < Float(w - 1), v < Float(h - 1) else { continue }
                let x0 = Int(u), y0 = Int(v)
                let top = light + (y0 * w + x0) * 3, low = top + w * 3
                // Most of the sky is empty.
                var any: UInt8 = 0
                for k in 0..<6 { any |= top[k] | low[k] }
                if any == 0 { continue }
                let fx = u - Float(x0), fy = v - Float(y0)
                func mix(_ c: Int) -> Float {
                    let a: Float = Float(top[c]) * (1 - fx) + Float(top[c + 3]) * fx
                    let b: Float = Float(low[c]) * (1 - fx) + Float(low[c + 3]) * fx
                    return a * (1 - fy) + b * fy
                }
                r = max(r, mix(0))
                g = max(g, mix(1))
                b = max(b, mix(2))
            }
        }
        t[i] = max(t[i], UInt8(r * strength))
        t[i + 1] = max(t[i + 1], UInt8(g * strength))
        t[i + 2] = max(t[i + 2], UInt8(b * strength))
    }
}

/// Reads the next photo while this one is worked on.
final class PhotoReader: @unchecked Sendable {
    private let load: @Sendable (Int) -> Bitmap?
    private let queue = DispatchQueue(label: "photos.read", qos: .userInitiated)
    private var ahead: (index: Int, group: DispatchGroup, box: Box)?
    private final class Box: @unchecked Sendable { var image: Bitmap? }

    init(_ load: @escaping @Sendable (Int) -> Bitmap?) { self.load = load }

    func get(_ i: Int, then next: Int?) -> Bitmap? {
        var image: Bitmap?
        if let ahead, ahead.index == i {
            ahead.group.wait()
            image = ahead.box.image
        } else {
            image = load(i)
        }
        ahead = nil
        if let next {
            let group = DispatchGroup(), box = Box(), load = load
            queue.async(group: group) { box.image = load(next) }
            ahead = (next, group, box)
        }
        return image
    }
}
