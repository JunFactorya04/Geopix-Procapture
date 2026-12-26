import Foundation

extension MilkyWay {
    /// What is done to the stacked picture. All 0…100, 0 = nothing.
    struct Finish: Codable, Hashable, Sendable {
        /// Noise that is left goes, stars stay.
        var denoise = 40.0
        /// Stars and dust get crisp edges, noise does not.
        var sharpen = 40.0
        /// Takes the light of towns out of the sky, with its colour.
        var glow = 50.0
        /// Lifts the Milky Way off the sky around it.
        var pop = 40.0
        /// Brighter all over, up to three stops. Bright stars keep their colour.
        var light = 0.0

        static let none = Finish(denoise: 0, sharpen: 0, glow: 0, pop: 0, light: 0)
    }

    /// `sky`: as for `stack`. Glow and Milky Way change the sky only.
    static func finish(_ picture: Picture, sky: [UInt8]?, _ finish: Finish) -> Picture {
        let crisp = finish.denoise > 0 || finish.sharpen > 0 ? cleaned(picture, Float(finish.denoise / 100), Float(finish.sharpen / 100)) : picture
        var lifted = crisp
        if finish.glow > 0 || finish.pop > 0, let light = SkyLight(crisp, sky) {
            lifted = light.lifted(crisp, sky, glow: Float(finish.glow / 100), pop: Float(finish.pop / 100))
        }
        return finish.light > 0 ? brightened(lifted, stops: finish.light / 100 * 3) : lifted
    }

    /// A curve of 65536 steps: up by the stops in the dark, ending softly at white.
    private static func brightened(_ picture: Picture, stops: Double) -> Picture {
        let k = pow(2, stops), curve: [UInt16] = (0..<65536).map { i in
            let v = Double(i) / 65280, x = v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            let up = min(x * k / (1 + x * (k - 1)), 1), g = up <= 0.0031308 ? 12.92 * up : 1.055 * pow(up, 1 / 2.4) - 0.055
            return UInt16(min(g * 65280, 65535))
        }
        let out = Picture(width: picture.width, height: picture.height), row = picture.width * 3
        curve.withUnsafeBufferPointer { curve in
            nonisolated(unsafe) let curve = curve.baseAddress!
            inBands(picture.height) { rows in for i in rows.lowerBound * row..<rows.upperBound * row { out.data[i] = curve[Int(picture.data[i])] } }
        }
        return out
    }

    // MARK: Noise and edges

    /// The finest detail, within two pixels, is parted at the height of the noise: below it is taken down, above it
    /// is raised. Colour noise is coarser and taken down further.
    private static func cleaned(_ picture: Picture, _ denoise: Float, _ sharpen: Float) -> Picture {
        let w = picture.width, h = picture.height, out = Picture(width: w, height: h), edge = 6
        guard w > 2 * edge, h > 2 * edge else { return picture }
        let bands = max(h / 128, 1), next = Counter(bands)
        // As many bands at a time as there are cores: each needs room of its own.
        DispatchQueue.concurrentPerform(iterations: min(ProcessInfo.processInfo.activeProcessorCount, bands)) { _ in
            while let b = next.take() {
                let from = h * b / bands, to = h * (b + 1) / bands, top = max(from - edge, 0), rows = min(to + edge, h) - top, size = rows * w
                // Brightness and two colours, each with its blur.
                let room = UnsafeMutablePointer<Float>.allocate(capacity: size * 7)
                defer { room.deallocate() }
                let plane = { (k: Int) in room + size * k }, y0 = plane(0), u0 = plane(1), v0 = plane(2)
                var q = picture.data + top * w * 3
                for i in 0..<size {
                    let r = Float(q[0]) / 256, g = Float(q[1]) / 256, b = Float(q[2]) / 256, l = (r + 2 * g + b) / 4
                    y0[i] = l; u0[i] = r - l; v0[i] = b - l
                    q += 3
                }
                blur(y0, plane(3), plane(6), w, rows, 1.1)
                blur(u0, plane(4), plane(6), w, rows, 2.2)
                blur(v0, plane(5), plane(6), w, rows, 2.2)
                let ys = plane(3), us = plane(4), vs = plane(5), cell = 64
                var gx = 0
                while gx < w {
                    let end = min(gx + cell, w)
                    func noise(_ a: UnsafeMutablePointer<Float>, _ b: UnsafeMutablePointer<Float>) -> Float {
                        var all: [Float] = []
                        for y in stride(from: from - top, to: to - top, by: 5) { for x in stride(from: gx, to: end, by: 3) { all.append(abs(a[y * w + x] - b[y * w + x])) } }
                        all.sort()
                        return all[all.count / 2] * 1.4826
                    }
                    let ny = 2.2 * noise(y0, ys), nu = 3 * noise(u0, us), nv = 3 * noise(v0, vs)
                    for y in from - top..<to - top {
                        for x in gx..<end {
                            let i = y * w + x
                            let d = y0[i] - ys[i], low = min(max(d, -ny), ny), high = d - low
                            // Raised less downwards: no dark rings around stars.
                            let l = ys[i] + low * (1 - denoise) + high * (1 + (d > 0 ? 1.6 : 0.5) * sharpen)
                            let du = u0[i] - us[i], dv = v0[i] - vs[i], cu = min(max(du, -nu), nu), cv = min(max(dv, -nv), nv)
                            let u = us[i] + cu * (1 - denoise) + du - cu, v = vs[i] + cv * (1 - denoise) + dv - cv
                            let p = out.data + ((y + top) * w + x) * 3
                            // l = (r + 2 g + b) / 4 with r = l + u and b = l + v.
                            p[0] = whole(l + u); p[1] = whole(l - (u + v) / 2); p[2] = whole(l + v)
                        }
                    }
                    gx = end
                }
            }
        }
        return out
    }

    @inline(__always) private static func whole(_ v: Float) -> UInt16 { UInt16(min(max(v * 256, 0), 65535)) }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock(), end: Int
        private var at = 0
        init(_ end: Int) { self.end = end }
        func take() -> Int? {
            lock.withLock {
                guard at < end else { return nil }
                at += 1
                return at - 1
            }
        }
    }

    /// Gaussian, along the rows and then down.
    private static func blur(_ a: UnsafeMutablePointer<Float>, _ out: UnsafeMutablePointer<Float>, _ room: UnsafeMutablePointer<Float>, _ w: Int, _ h: Int, _ sigma: Float) {
        let r = min(Int((sigma * 2.5).rounded(.up)), 6)
        var kernel = (0...r).map { exp(-0.5 * Float($0 * $0) / (sigma * sigma)) }
        let sum = kernel[0] + 2 * kernel.dropFirst().reduce(0, +)
        kernel = kernel.map { $0 / sum }
        kernel.withUnsafeBufferPointer { kernel in
            for y in 0..<h {
                let row = a + y * w, to = room + y * w
                for x in 0..<w { to[x] = row[x] * kernel[0] }
                for k in 1...r {
                    let part = kernel[k]
                    for x in 0..<k { to[x] += (row[0] + row[x + k]) * part }
                    for x in k..<w - k { to[x] += (row[x - k] + row[x + k]) * part }
                    for x in w - k..<w { to[x] += (row[x - k] + row[w - 1]) * part }
                }
            }
            for y in 0..<h {
                let to = out + y * w, row = room + y * w
                for x in 0..<w { to[x] = row[x] * kernel[0] }
                for k in 1...r {
                    let part = kernel[k], up = room + max(y - k, 0) * w, down = room + min(y + k, h - 1) * w
                    for x in 0..<w { to[x] += (up[x] + down[x]) * part }
                }
            }
        }
    }

    // MARK: Light of the sky

    /// The sky without its stars, small: what glows over the towns and where the Milky Way is.
    private struct SkyLight: @unchecked Sendable {
        let step: Int, width: Int, height: Int
        /// Light of towns above an even dark sky, three colours, linear.
        var haze: [Float] = []
        /// How much brighter (above 0) or darker than the sky around it a place is.
        var shape: [Float] = []

        private static let linear: [Float] = (0...4096).map { i in
            let v = Float(i) / 4096 * 65535 / 65280
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }

        @inline(__always) private static func linear(_ v: UInt16, _ table: UnsafePointer<Float>) -> Float {
            let i = Int(v >> 4), f = Float(v & 15) / 16
            return table[i] * (1 - f) + table[i + 1] * f
        }

        init?(_ picture: Picture, _ sky: [UInt8]?) {
            let w = picture.width, h = picture.height, step = max(max(w, h) / 400, 2), sw = w / step, sh = h / step
            (self.step, width, height) = (step, sw, sh)
            guard sw >= 8, sh >= 8 else { return nil }
            var small = [Float](repeating: 0, count: sw * sh * 3), known = [Float](repeating: 0, count: sw * sh)
            small.withUnsafeMutableBufferPointer { s in
                known.withUnsafeMutableBufferPointer { k in
                    nonisolated(unsafe) let s = s.baseAddress!, k = k.baseAddress!
                    inBands(sh) { rows in
                        var values = [[UInt16]](repeating: [], count: 3)
                        for y in rows {
                            for x in 0..<sw {
                                for c in 0..<3 { values[c].removeAll(keepingCapacity: true) }
                                for v in 0..<step {
                                    for u in 0..<step {
                                        let p = (y * step + v) * w + x * step + u
                                        if let sky, sky[p] < 250 { continue }
                                        for c in 0..<3 { values[c].append(picture.data[p * 3 + c]) }
                                    }
                                }
                                guard values[0].count * 2 > step * step else { continue }
                                k[y * sw + x] = 1
                                for c in 0..<3 {
                                    values[c].sort()
                                    // Under the middle: stars are bright.
                                    s[(y * sw + x) * 3 + c] = Self.linear.withUnsafeBufferPointer { Self.linear(values[c][values[c].count * 2 / 5], $0.baseAddress!) }
                                }
                            }
                        }
                    }
                }
            }
            let places = known.reduce(0, +)
            guard places > Float(sw * sh) * 0.02 else { return nil }

            // A smooth surface under the sky for each colour. The Milky Way is brighter than the surface and counts little.
            var at: [(x: Double, y: Double)] = [], cells: [Int] = []
            for y in stride(from: 0, to: sh, by: 4) { for x in stride(from: 0, to: sw, by: 4) where known[y * sw + x] > 0 { at.append((Double(x), Double(y))); cells.append(y * sw + x) } }
            guard at.count >= 12 else { return nil }
            var surface = [[Double]](repeating: [], count: 3)
            for c in 0..<3 {
                let values = cells.map { (x: Double(small[$0 * 3 + c]), y: 0.0) }
                var weights = [Double](repeating: 1, count: at.count), fit: SkyDrift?
                for _ in 0..<12 {
                    guard let next = SkyDrift.solve(at, values, weights, terms: at.count > 60 ? 6 : 3, Double(sw), Double(sh)) else { return nil }
                    let away = zip(at, values).map { $1.x - next.at($0.x, $0.y).dx }
                    let usual = max(away.map(abs).sorted()[away.count / 2], 1e-6)
                    weights = away.map { $0 > 0 ? 1 / (1 + ($0 / usual) * ($0 / usual) * 4) : 1 / (1 + ($0 / usual) * ($0 / usual) * 0.1) }
                    fit = next
                }
                surface[c] = fit!.cx
            }
            // The darkest tenth of the surface is what a dark sky has here, the same in all colours.
            let model = surface.map { SkyDrift(width: Double(sw), height: Double(sh), cx: $0, cy: $0) }
            let dark = zip(at.indices, at).map { _, p in model.map { $0.at(p.x, p.y).dx }.reduce(0, +) / 3 }.sorted()[at.count / 10]
            haze = [Float](repeating: 0, count: sw * sh * 3)
            for y in 0..<sh { for x in 0..<sw { for c in 0..<3 {
                let i = (y * sw + x) * 3 + c
                // Never more than there is: under the trees the surface is only a guess.
                haze[i] = Float(model[c].at(Double(x), Double(y)).dx - dark)
                if known[y * sw + x] > 0 { haze[i] = min(haze[i], small[i] * 0.85) }
            } } }

            // Brightness without the glow, against the wide neighbourhood.
            var light = [Float](repeating: 0, count: sw * sh)
            for i in light.indices where known[i] > 0 {
                let l = (small[i * 3] - haze[i * 3] + 2 * (small[i * 3 + 1] - haze[i * 3 + 1]) + small[i * 3 + 2] - haze[i * 3 + 2]) / 4
                light[i] = log2(max(l, Float(dark) * 0.15, 1e-5))
            }
            func smooth(_ r: Int) -> [Float] {
                // Three times a box is close to a Gaussian; only sky counts.
                var a = light, n = known
                for _ in 0..<3 { a = SkyMask.boxed(a, sw, sh, r); n = SkyMask.boxed(n, sw, sh, r) }
                return zip(a, n).map { $1 > 0.02 ? $0 / $1 : .nan }
            }
            // Between the trees, where no sky was read, the nearest sky counts.
            var near = smooth(1)
            for r in [4, 12, 36] where near.contains(where: \.isNaN) { near = zip(near, smooth(r)).map { $0.isNaN ? $1 : $0 } }
            shape = zip(near, smooth(max(sw, sh) / 7)).map { $0.isNaN || $1.isNaN ? 0 : $0 - $1 }
        }

        func lifted(_ picture: Picture, _ sky: [UInt8]?, glow: Float, pop: Float) -> Picture {
            let w = picture.width, h = picture.height, out = Picture(width: w, height: h)
            Self.linear.withUnsafeBufferPointer { table in
                haze.withUnsafeBufferPointer { haze in
                    shape.withUnsafeBufferPointer { shape in
                        nonisolated(unsafe) let table = table.baseAddress!, haze = haze.baseAddress!, shape = shape.baseAddress!
                        inBands(h) { rows in for y in rows { row(y, w, picture, out, sky, glow, pop, table, haze, shape) } }
                    }
                }
            }
            return out
        }

        private func row(_ y: Int, _ w: Int, _ picture: Picture, _ out: Picture, _ sky: [UInt8]?, _ glow: Float, _ pop: Float,
                         _ table: UnsafePointer<Float>, _ haze: UnsafePointer<Float>, _ shape: UnsafePointer<Float>) {
            let v = min(max((Float(y) + 0.5) / Float(step) - 0.5, 0), Float(height - 1)), y0 = Int(v), y1 = min(y0 + 1, height - 1), fy = v - Float(y0)
            let colour = 1 + 0.5 * pop
            for x in 0..<w {
                let p = (y * w + x) * 3, from = picture.data + p, to = out.data + p, part = sky.map { Float($0[y * w + x]) / 255 } ?? 1
                guard part > 0 else {
                    to[0] = from[0]; to[1] = from[1]; to[2] = from[2]
                    continue
                }
                let u = min(max((Float(x) + 0.5) / Float(step) - 0.5, 0), Float(width - 1)), x0 = Int(u), x1 = min(x0 + 1, width - 1), fx = u - Float(x0)
                let a = y0 * width + x0, b = y0 * width + x1, c = y1 * width + x0, d = y1 * width + x1
                let wa = (1 - fx) * (1 - fy), wb = fx * (1 - fy), wc = (1 - fx) * fy, wd = fx * fy
                let before = SIMD3<Float>(Self.linear(from[0], table), Self.linear(from[1], table), Self.linear(from[2], table))
                var rgb = before
                if glow > 0 {
                    @inline(__always) func there(_ i: Int) -> SIMD3<Float> { SIMD3(haze[i * 3], haze[i * 3 + 1], haze[i * 3 + 2]) }
                    let light: SIMD3<Float> = there(a) * wa + there(b) * wb + there(c) * wc + there(d) * wd
                    rgb = Self.larger(rgb - glow * light, before * 0.12)
                }
                if pop > 0 {
                    let s: Float = shape[a] * wa + shape[b] * wb + shape[c] * wc + shape[d] * wd, l = (rgb.x + 2 * rgb.y + rgb.z) / 4
                    // Brighter places up, dark ones (dust, empty sky) a little down, and a touch of colour.
                    let gain = exp2(pop * (s > 0 ? 1.5 : 1.1) * s + pop * 0.35), grey = SIMD3<Float>(repeating: l)
                    rgb = Self.larger(grey + (rgb - grey) * colour, SIMD3(repeating: 0)) * gain
                }
                rgb = before + (rgb - before) * part
                to[0] = Self.gamma(rgb.x, from: before.x, to: from[0])
                to[1] = Self.gamma(rgb.y, from: before.y, to: from[1])
                to[2] = Self.gamma(rgb.z, from: before.z, to: from[2])
            }
        }

        @inline(__always) private static func gamma(_ v: Float, from old: Float, to kept: UInt16) -> UInt16 {
            if v == old { return kept }
            let x = min(max(v, 0), 1), g = x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1 / 2.4) - 0.055
            return UInt16(g * 65280)
        }

        @inline(__always) private static func larger(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> { a.replacing(with: b, where: a .< b) }
    }
}
