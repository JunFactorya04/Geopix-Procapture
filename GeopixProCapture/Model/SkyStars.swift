import Foundation

/// A picture in memory: 8 bit sRGB, four bytes a pixel, row by row.
final class Bitmap: @unchecked Sendable {
    let width: Int, height: Int
    let data: UnsafeMutablePointer<UInt8>
    var count: Int { width * height * 4 }

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        data = .allocate(capacity: width * height * 4)
        data.initialize(repeating: 0, count: width * height * 4)
    }

    deinit { data.deallocate() }
}

/// Runs over the rows of a picture on all cores.
func inBands(_ height: Int, _ body: @Sendable (Range<Int>) -> Void) {
    let bands = min(max(ProcessInfo.processInfo.activeProcessorCount * 4, 1), max(height, 1))
    DispatchQueue.concurrentPerform(iterations: bands) { b in
        body(height * b / bands..<height * (b + 1) / bands)
    }
}

/// Places of the stars all over a picture. The way of finding them (sky and noise from a grid, a Gaussian
/// with its own mean taken off, local maxima above the noise, centre of light) follows StarKit's
/// `detect.rs`, MIT licence, see ThirdParty/starkit.
enum SkyStars {
    struct Point: Equatable, Sendable {
        var x: Double, y: Double, flux: Double
    }

    /// Grey, at most about `side` pixels long. `step`: how many pixels of the picture make one.
    static func grey(_ image: Bitmap, side: Int = 3600) -> (pixels: [Float], width: Int, height: Int, step: Int) {
        let step = max((max(image.width, image.height) + side - 1) / side, 1)
        let w = image.width / step, h = image.height / step
        var out = [Float](repeating: 0, count: w * h)
        let scale = 1 / Float(step * step * 4)
        out.withUnsafeMutableBufferPointer { p in
            nonisolated(unsafe) let p = p.baseAddress!
            inBands(h) { rows in
                for y in rows {
                    if step == 1 {
                        var at = image.data + y * w * 4, to = p + y * w
                        for _ in 0..<w {
                            to[0] = Float(Int32(at[0]) + 2 * Int32(at[1]) + Int32(at[2])) * scale
                            to += 1; at += 4
                        }
                        continue
                    }
                    for x in 0..<w {
                        var sum: Int32 = 0
                        for v in 0..<step {
                            var at = image.data + ((y * step + v) * image.width + x * step) * 4
                            for _ in 0..<step { sum += Int32(at[0]) + 2 * Int32(at[1]) + Int32(at[2]); at += 4 }
                        }
                        p[y * w + x] = Float(sum) * scale
                    }
                }
            }
        }
        return (out, w, h, step)
    }

    /// Brightest first, in pixels of the picture.
    static func find(_ image: Bitmap, limit: Int = 2500, signal: Float = 5) -> [Point] {
        let (grey, w, h, step) = grey(image)
        guard w >= 64, h >= 64 else { return [] }
        // Sky level and noise on a grid: median and spread below it, where no star is.
        let cell = 64, gw = (w + cell - 1) / cell, gh = (h + cell - 1) / cell
        var level = [Float](repeating: 0, count: gw * gh), noise = level
        level.withUnsafeMutableBufferPointer { l in
            noise.withUnsafeMutableBufferPointer { n in
                nonisolated(unsafe) let l = l.baseAddress!, n = n.baseAddress!
                inBands(gh) { rows in
                    var part: [Float] = []
                    for gy in rows {
                        for gx in 0..<gw {
                            part.removeAll(keepingCapacity: true)
                            for y in stride(from: gy * cell, to: min((gy + 1) * cell, h), by: 2) {
                                for x in stride(from: gx * cell, to: min((gx + 1) * cell, w), by: 2) { part.append(grey[y * w + x]) }
                            }
                            part.sort()
                            let middle = part[part.count / 2]
                            l[gy * gw + gx] = middle
                            n[gy * gw + gx] = max(middle - part[part.count * 16 / 100], 0.35)
                        }
                    }
                }
            }
        }
        // Gaussian, 3.2 pixels wide at half height, minus the mean under it: finds what stands out of its neighbourhood.
        let sigma: Float = 3.2 / 2.3548, radius = 5, size = 2 * radius + 1
        var kernel = (-radius...radius).map { exp(-0.5 * Float($0 * $0) / (sigma * sigma)) }
        let whole = kernel.reduce(0, +)
        kernel = kernel.map { $0 / whole }
        let k2 = kernel.map { $0 * $0 }.reduce(0, +)
        let gain = max(k2 * k2 - 1 / Float(size * size), 1e-6).squareRoot()
        var across = [Float](repeating: 0, count: w * h), boxed = across, filtered = across
        // Along the rows, then down the columns. The kernel is the same on both sides of its middle, and the
        // plain mean goes on from pixel to pixel by one in and one out.
        let half = Array(kernel[radius...])
        across.withUnsafeMutableBufferPointer { a in
            boxed.withUnsafeMutableBufferPointer { b in
                nonisolated(unsafe) let a = a.baseAddress!, b = b.baseAddress!
                grey.withUnsafeBufferPointer { grey in
                    nonisolated(unsafe) let grey = grey.baseAddress!
                    inBands(h) { rows in
                        let (k0, k1, k2, k3, k4, k5) = (half[0], half[1], half[2], half[3], half[4], half[5])
                        for y in rows {
                            var p = grey + y * w + radius, to = a + y * w + radius, mean = b + y * w + radius
                            var m: Float = 0
                            for k in 0..<size { m += p[k - radius] }
                            var x = radius
                            while x < w - radius {
                                let near: Float = p[0] * k0 + (p[-1] + p[1]) * k1 + (p[-2] + p[2]) * k2
                                let far: Float = (p[-3] + p[3]) * k3 + (p[-4] + p[4]) * k4 + (p[-5] + p[5]) * k5
                                to[0] = near + far
                                mean[0] = m
                                if x + 1 < w - radius { m += p[radius + 1] - p[-radius] }
                                x += 1; p += 1; to += 1; mean += 1
                            }
                        }
                    }
                }
            }
        }
        let rowSums = across, rowMeans = boxed
        filtered.withUnsafeMutableBufferPointer { f in
            nonisolated(unsafe) let f = f.baseAddress!
            rowSums.withUnsafeBufferPointer { sums in
                rowMeans.withUnsafeBufferPointer { means in
                    nonisolated(unsafe) let sums = sums.baseAddress!, means = means.baseAddress!
                    inBands(h) { rows in
                        let (k0, k1, k2, k3, k4, k5) = (half[0], half[1], half[2], half[3], half[4], half[5]), area = 1 / Float(size * size)
                        for y in rows where y >= radius && y < h - radius {
                            var p = sums + y * w + radius, q = means + y * w + radius, to = f + y * w + radius
                            var x = radius
                            while x < w - radius {
                                let near: Float = p[0] * k0 + (p[-w] + p[w]) * k1 + (p[-2 * w] + p[2 * w]) * k2
                                let far: Float = (p[-3 * w] + p[3 * w]) * k3 + (p[-4 * w] + p[4 * w]) * k4 + (p[-5 * w] + p[5 * w]) * k5
                                let above: Float = q[-5 * w] + q[-4 * w] + q[-3 * w] + q[-2 * w] + q[-w]
                                let below: Float = q[5 * w] + q[4 * w] + q[3 * w] + q[2 * w] + q[w]
                                to[0] = near + far - (above + below + q[0]) * area
                                x += 1; p += 1; q += 1; to += 1
                            }
                        }
                    }
                }
            }
        }
        let lock = NSLock(), clear = filtered, sky = level, rms = noise
        nonisolated(unsafe) var found: [Point] = []
        inBands(h) { rows in
            var part: [Point] = []
            for y in rows where y > radius && y < h - radius - 1 {
                for x in radius + 1..<w - radius - 1 {
                    let i = y * w + x, v = clear[i], g = y / cell * gw + x / cell
                    guard v > signal * rms[g] * gain,
                          v > clear[i - 1], v >= clear[i + 1], v > clear[i - w], v >= clear[i + w],
                          v > clear[i - w - 1], v > clear[i - w + 1], v >= clear[i + w - 1], v >= clear[i + w + 1] else { continue }
                    var sum: Float = 0, sx: Float = 0, sy: Float = 0
                    for dy in -4...4 {
                        for dx in -4...4 {
                            let light = grey[i + dy * w + dx] - sky[g] - rms[g]
                            guard light > 0 else { continue }
                            sum += light
                            sx += light * Float(dx)
                            sy += light * Float(dy)
                        }
                    }
                    guard sum > 0 else { continue }
                    let half = Double(step - 1) / 2
                    part.append(Point(x: (Double(x) + Double(sx / sum)) * Double(step) + half,
                                      y: (Double(y) + Double(sy / sum)) * Double(step) + half, flux: Double(sum)))
                }
            }
            lock.withLock { found += part }
        }
        return Array(found.sorted { ($0.flux, $0.y, $0.x) > ($1.flux, $1.y, $1.x) }.prefix(limit))
    }
}

/// How far the sky moves between two photos from a tripod, at every place of the picture: a smooth
/// curve of third order in x and y, which also takes in what a wide lens bends.
struct SkyDrift: Sendable {
    let width: Double, height: Double
    /// Ten numbers for x, ten for y.
    var cx: [Double], cy: [Double]
    /// Usual distance of a star from where the curve puts it, and how many stars were used.
    var miss = 0.0, stars = 0

    static func terms(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> [Double] {
        let u = (x - width / 2) / width, v = (y - height / 2) / width
        return [1, u, v, u * u, u * v, v * v, u * u * u, u * u * v, u * v * v, v * v * v]
    }

    func at(_ x: Double, _ y: Double) -> (dx: Double, dy: Double) {
        let u = (x - width / 2) / width, v = (y - height / 2) / width
        func value(_ c: [Double]) -> Double {
            c[0] + u * (c[1] + u * (c[3] + u * c[6] + v * c[7]) + v * (c[4] + v * c[8])) + v * (c[2] + v * (c[5] + v * c[9]))
        }
        return (value(cx), value(cy))
    }

    /// `pairs`: stars of a photo and of the next one. Every pair of photos moves alike, so all are
    /// put together. nil = too few stars, or none that move.
    static func fit(_ pairs: [([SkyStars.Point], [SkyStars.Point])], width: Int, height: Int, reach: Double) -> SkyDrift? {
        let w = Double(width), h = Double(height)
        var from: [(x: Double, y: Double)] = [], move: [(x: Double, y: Double)] = []
        for (a, b) in pairs {
            let grid = Dictionary(grouping: b) { Int($0.y / reach) << 20 | Int($0.x / reach) }
            for p in a {
                let gx = Int(p.x / reach), gy = Int(p.y / reach)
                for y in max(gy - 1, 0)...gy + 1 {
                    for x in max(gx - 1, 0)...gx + 1 {
                        for q in grid[y << 20 | x] ?? [] {
                            let dx = q.x - p.x, dy = q.y - p.y, d = hypot(dx, dy)
                            // What stands still is a lamp, a hot pixel or the land.
                            if d > 0.4, d < reach {
                                from.append((p.x, p.y))
                                move.append((dx, dy))
                            }
                        }
                    }
                }
            }
        }
        // Each part of the picture votes for its own movement.
        let across = 6, down = 4, bins = Int(reach * 4)
        var votes = [[Float]](repeating: [Float](repeating: 0, count: bins * bins), count: across * down)
        for (p, d) in zip(from, move) {
            let part = min(Int(p.y / h * Double(down)), down - 1) * across + min(Int(p.x / w * Double(across)), across - 1)
            let bx = Int((d.x + reach) * 2), by = Int((d.y + reach) * 2)
            for y in max(by - 1, 0)...min(by + 1, bins - 1) {
                for x in max(bx - 1, 0)...min(bx + 1, bins - 1) { votes[part][y * bins + x] += (x == bx ? 2 : 1) * (y == by ? 2 : 1) }
            }
        }
        var centres: [(x: Double, y: Double)] = [], moves: [(x: Double, y: Double)] = []
        for (part, field) in votes.enumerated() {
            guard let top = field.max(), top >= 24, top > 6 * field.reduce(0, +) / Float(field.count), let i = field.firstIndex(of: top) else { continue }
            centres.append(((Double(part % across) + 0.5) * w / Double(across), (Double(part / across) + 0.5) * h / Double(down)))
            moves.append(((Double(i % bins) + 0.5) / 2 - reach, (Double(i / bins) + 0.5) / 2 - reach))
        }
        guard centres.count >= 4 else { return nil }
        var weights = [Double](repeating: 1, count: centres.count)
        var fit: SkyDrift?
        for _ in 0..<20 {
            guard let next = solve(centres, moves, weights, terms: 3, w, h) else { return nil }
            weights = zip(centres, moves).map { p, d in
                let at = next.at(p.x, p.y)
                return 1 / max(hypot(at.dx - d.x, at.dy - d.y), 0.2)
            }
            fit = next
        }
        // Then star by star, closer each time.
        let scale = max(w, h) / 3600
        for (near, terms) in [(2.0, 3), (1.2, 6), (0.8, 10)] {
            guard let now = fit else { return nil }
            var ps: [(x: Double, y: Double)] = [], ds: [(x: Double, y: Double)] = [], misses: [Double] = []
            for (p, d) in zip(from, move) {
                let at = now.at(p.x, p.y), miss = hypot(at.dx - d.x, at.dy - d.y)
                if miss < near * max(scale, 1) { ps.append(p); ds.append(d); misses.append(miss) }
            }
            guard ps.count >= 40, var next = solve(ps, ds, nil, terms: terms, w, h) else { return nil }
            misses.sort()
            next.miss = misses[misses.count / 2]
            next.stars = ps.count
            fit = next
        }
        guard let fit, fit.isTrue(from, move, near: 0.8 * max(scale, 1), reach: reach) else { return nil }
        return fit
    }

    /// Edges and patterns of a picture without stars match each other here and there, in any direction as often as in
    /// this one, and the curve runs wild between them. Stars match in one direction, and none moves farther than looked for.
    private func isTrue(_ from: [(x: Double, y: Double)], _ move: [(x: Double, y: Double)], near: Double, reach: Double) -> Bool {
        var longest = 0.0
        for y in 0...8 {
            for x in 0...8 {
                let d = at(width * Double(x) / 8, height * Double(y) / 8)
                longest = max(longest, hypot(d.dx, d.dy))
            }
        }
        guard longest <= reach else { return false }
        guard longest > 1.5 else { return true }
        let backwards = zip(from, move).filter { p, d in
            let at = at(p.x, p.y)
            return hypot(at.dx + d.x, at.dy + d.y) < near
        }.count
        return Double(stars) > 1.5 * Double(backwards)
    }

    /// Least squares over the first `terms` terms.
    static func solve(_ at: [(x: Double, y: Double)], _ to: [(x: Double, y: Double)], _ weights: [Double]?, terms n: Int,
                      _ w: Double, _ h: Double) -> SkyDrift? {
        guard at.count >= n else { return nil }
        var m = [[Double]](repeating: [Double](repeating: 0, count: n + 2), count: n)
        for i in at.indices {
            let t = terms(at[i].x, at[i].y, w, h), weight = weights?[i] ?? 1
            for r in 0..<n {
                for c in 0..<n { m[r][c] += weight * t[r] * t[c] }
                m[r][n] += weight * t[r] * to[i].x
                m[r][n + 1] += weight * t[r] * to[i].y
            }
        }
        for c in 0..<n {
            guard let best = (c..<n).max(by: { abs(m[$0][c]) < abs(m[$1][c]) }), abs(m[best][c]) > 1e-12 else { return nil }
            m.swapAt(c, best)
            for r in 0..<n where r != c {
                let f = m[r][c] / m[c][c]
                if f != 0 { for k in c..<n + 2 { m[r][k] -= f * m[c][k] } }
            }
        }
        let empty = [Double](repeating: 0, count: 10 - n)
        return SkyDrift(width: w, height: h, cx: (0..<n).map { m[$0][n] / m[$0][$0] } + empty, cy: (0..<n).map { m[$0][n + 1] / m[$0][$0] } + empty)
    }
}
