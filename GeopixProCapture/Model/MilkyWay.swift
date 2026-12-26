import Foundation

/// Lays photos from a tripod on top of each other, star on star: the noise goes down, the stars stay points.
/// The land, which does not turn with the sky, is the mean of the photos as they are.
enum MilkyWay {
    enum Problem: LocalizedError {
        case tooFew, noStars
        var errorDescription: String? {
            switch self {
            case .tooFew: return "Milky Way needs at least \(MilkyWay.fewest) photos of the same size."
            case .noStars: return "Too few stars to line the photos up."
            }
        }
    }

    static let fewest = 4
    static let most = 120

    /// 16 bit a colour, 256 steps for each step of a JPEG.
    final class Picture: @unchecked Sendable {
        let width: Int, height: Int
        let data: UnsafeMutablePointer<UInt16>

        init(width: Int, height: Int) {
            (self.width, self.height) = (width, height)
            data = .allocate(capacity: width * height * 3)
            data.initialize(repeating: 0, count: width * height * 3)
        }

        deinit { data.deallocate() }

        /// Lifted until six of ten pixels are below a middle grey.
        func asByDay() -> Bitmap {
            var some: [UInt16] = []
            for i in stride(from: 1, to: width * height * 3, by: max(width * height / 20000, 1) * 3) { some.append(data[i]) }
            some.sort()
            let k = max(110 * 256 / Float(max(some[some.count * 6 / 10], 1)), 1), out = Bitmap(width: width, height: height)
            for p in 0..<width * height {
                for c in 0..<3 { out.data[p * 4 + c] = UInt8(min(Float(data[p * 3 + c]) * k / 256, 255)) }
                out.data[p * 4 + 3] = 255
            }
            return out
        }

        func bitmap() -> Bitmap {
            let out = Bitmap(width: width, height: height), w = width
            inBands(height) { rows in
                for y in rows {
                    // Rounding up and down in turns hides the steps of a smooth sky.
                    var random = UInt32(truncatingIfNeeded: y &* 7919 &+ 12345)
                    for x in 0..<w {
                        let i = y * w + x
                        random = random &* 1664525 &+ 1013904223
                        let dither = UInt32(random >> 24)
                        for c in 0..<3 { out.data[i * 4 + c] = UInt8(min((UInt32(data[i * 3 + c]) + dither) >> 8, 255)) }
                        out.data[i * 4 + 3] = 255
                    }
                }
            }
            return out
        }
    }

    /// What the first look at the photos gives.
    struct Survey: @unchecked Sendable {
        let width: Int, height: Int
        /// The photo the others are laid on, and those that are used, itself included.
        let reference: Int
        let used: [Int]
        /// Where the stars of the reference are in each used photo. The reference stands still.
        let ways: [Int: SkyDrift]
        /// Usual miss of a star, in pixels.
        let miss: Double
        /// Mean of the used photos, not turned.
        let land: Picture
    }

    // MARK: First look

    /// `times`: when the photos were taken, in any unit. nil = cancelled.
    static func survey(count n: Int, reference wanted: Int? = nil, times: [Double]? = nil, load: @escaping @Sendable (Int) -> Bitmap?,
                       cancelled: () -> Bool = { false }, progress: (Double) -> Void = { _ in }) throws -> Survey? {
        guard n >= fewest else { throw Problem.tooFew }
        let reader = PhotoReader(load)
        var stars = [[SkyStars.Point]](repeating: [], count: n), shapes = [Double](repeating: .infinity, count: n)
        var w = 0, h = 0, sums: [UInt32] = []
        for i in 0..<n {
            if cancelled() { return nil }
            guard let image = reader.get(i, then: i + 1 < n ? i + 1 : nil) else { continue }
            if w == 0 { (w, h, sums) = (image.width, image.height, [UInt32](repeating: 0, count: image.width * image.height * 3)) }
            guard image.width == w, image.height == h else { continue }
            stars[i] = SkyStars.find(image, limit: 4000)
            shapes[i] = stretch(image, stars[i])
            progress(Double(i + 1) / Double(n) * 0.9)
            let width = w
            sums.withUnsafeMutableBufferPointer { s in
                nonisolated(unsafe) let s = s.baseAddress!
                inBands(h) { rows in
                    var to = s + rows.lowerBound * width * 3, from = image.data + rows.lowerBound * width * 4
                    for _ in 0..<rows.count * width {
                        to[0] += UInt32(from[0]); to[1] += UInt32(from[1]); to[2] += UInt32(from[2])
                        to += 3; from += 4
                    }
                }
            }
        }
        // A photo shaken by the wind has long stars, one behind a cloud has few.
        let readable = (0..<n).filter { shapes[$0] < .infinity }
        guard readable.count >= fewest else { throw stars.contains { !$0.isEmpty } ? Problem.tooFew : Problem.noStars }
        let usual = readable.map { shapes[$0] }.sorted()[readable.count / 2]
        let spread = readable.map { abs(shapes[$0] - usual) }.sorted()[readable.count / 2] * 1.4826
        let many = readable.map { stars[$0].count }.sorted()[readable.count / 2]
        let good = readable.filter { shapes[$0] <= usual + max(5 * spread, 0.12) && stars[$0].count * 2 >= many }
        guard good.count >= fewest else { throw Problem.tooFew }
        let middle = wanted ?? good[good.count / 2]
        let reference = good.min { abs($0 - middle) < abs($1 - middle) }!
        let ways = follow(stars, good, reference, times ?? (0..<n).map(Double.init), w, h)
        let used = good.filter { $0 == reference || ways[$0] != nil }
        guard used.count >= fewest else { throw Problem.noStars }

        // The photos left out go out of the mean of the land, too.
        let land = Picture(width: w, height: h)
        for i in readable where !used.contains(i) {
            if cancelled() { return nil }
            guard let image = load(i) else { continue }
            let width = w
            sums.withUnsafeMutableBufferPointer { s in
                nonisolated(unsafe) let s = s.baseAddress!
                inBands(h) { rows in
                    for p in rows.lowerBound * width..<rows.upperBound * width {
                        for c in 0..<3 { s[p * 3 + c] -= UInt32(image.data[p * 4 + c]) }
                    }
                }
            }
        }
        let total = sums, scale = 256 / Float(used.count), width = w
        inBands(h) { rows in
            for p in rows.lowerBound * width * 3..<rows.upperBound * width * 3 { land.data[p] = UInt16(min(Float(total[p]) * scale, 65535)) }
        }
        progress(1)
        let misses = ways.values.map(\.miss).sorted()
        return Survey(width: w, height: h, reference: reference, used: used, ways: ways, miss: misses[misses.count / 2], land: land)
    }

    /// How long the brighter stars are against their width. 1 = round.
    private static func stretch(_ image: Bitmap, _ stars: [SkyStars.Point]) -> Double {
        let r = max(4, max(image.width, image.height) / 900)
        var all: [Double] = []
        for star in stars.prefix(400) {
            let x0 = Int(star.x.rounded()), y0 = Int(star.y.rounded())
            guard x0 > r, y0 > r, x0 < image.width - r - 1, y0 < image.height - r - 1 else { continue }
            func light(_ x: Int, _ y: Int) -> Double { Double(image.data[(y * image.width + x) * 4 + 1]) }
            var edge: [Double] = []
            for k in -r...r { edge += [light(x0 + k, y0 - r), light(x0 + k, y0 + r), light(x0 - r, y0 + k), light(x0 + r, y0 + k)] }
            let sky = edge.sorted()[edge.count / 2]
            let floor = sky + max((light(x0, y0) - sky) * 0.15, 2)
            var s = 0.0, sx = 0.0, sy = 0.0, xx = 0.0, yy = 0.0, xy = 0.0
            for y in -r...r {
                for x in -r...r {
                    let v = light(x0 + x, y0 + y) - floor
                    guard v > 0 else { continue }
                    let u = Double(x), t = Double(y)
                    s += v; sx += v * u; sy += v * t; xx += v * u * u; yy += v * t * t; xy += v * u * t
                }
            }
            guard s > 0 else { continue }
            let mx = sx / s, my = sy / s, a = xx / s - mx * mx + 0.08, b = yy / s - my * my + 0.08, c = xy / s - mx * my
            let root = (((a - b) / 2) * ((a - b) / 2) + c * c).squareRoot(), mean = (a + b) / 2
            all.append(((mean + root) / max(mean - root, 0.02)).squareRoot())
        }
        guard all.count >= 12 else { return .infinity }
        all.sort()
        return all[all.count / 2]
    }

    /// From the reference outwards, photo by photo: where a star should be by now, then where it is.
    private static func follow(_ stars: [[SkyStars.Point]], _ good: [Int], _ reference: Int, _ times: [Double], _ w: Int, _ h: Int) -> [Int: SkyDrift] {
        let scale = max(Double(max(w, h)) / 3600, 1), home = stars[reference]
        var ways: [Int: SkyDrift] = [:]
        // One pair of photos has too few stars under a bright sky; all steps together show the way of one step.
        let steps = zip(good, good.dropFirst()).filter { $1 == $0 + 1 }, pace = steps.map { times[$1] - times[$0] }.sorted()
        lazy var usual = SkyDrift.fit(steps.map { (stars[$0], stars[$1]) }, width: w, height: h, reach: max(14, Double(max(w, h)) / 200))
        for side in [good.filter { $0 > reference }, good.filter { $0 < reference }.reversed()] {
            var last: (time: Double, way: SkyDrift)?, before: (time: Double, way: SkyDrift)?
            for i in side {
                let grid = Grid(stars[i], cell: 6 * scale)
                var found: SkyDrift?
                if let last {
                    // Seen from the reference (which did not move) or from the last two photos.
                    let t0 = before?.time ?? times[reference], step = last.time - t0
                    let k = step == 0 ? 1 : (times[i] - t0) / step
                    found = match(home, grid, last.way.stretched(from: before?.way, by: k), scale, w, h)
                }
                if found == nil, let first = SkyDrift.fit([(home, stars[i])], width: w, height: h, reach: max(20, Double(max(w, h)) / 90)) {
                    found = match(home, grid, first, scale, w, h)
                }
                if found == nil, let step = pace.isEmpty ? nil : pace[pace.count / 2], step > 0, let usual {
                    found = match(home, grid, usual.stretched(from: nil, by: (times[i] - times[reference]) / step), scale, w, h)
                }
                guard let found else { continue }
                ways[i] = found
                (before, last) = (last, (times[i], found))
            }
        }
        return ways
    }

    private struct Grid {
        let cell: Double
        var places: [Int: [SkyStars.Point]]
        init(_ stars: [SkyStars.Point], cell: Double) {
            self.cell = cell
            places = Dictionary(grouping: stars) { Int($0.y / cell) << 20 | Int($0.x / cell) }
        }
        func nearest(_ x: Double, _ y: Double, within: Double) -> (star: SkyStars.Point, distance: Double)? {
            guard x >= 0, y >= 0 else { return nil }
            var best: (SkyStars.Point, Double)?
            let gx = Int(x / cell), gy = Int(y / cell)
            for v in max(gy - 1, 0)...gy + 1 {
                for u in max(gx - 1, 0)...gx + 1 {
                    for q in places[v << 20 | u] ?? [] {
                        let d = hypot(q.x - x, q.y - y)
                        if d < min(within, best?.1 ?? .infinity) { best = (q, d) }
                    }
                }
            }
            return best
        }
    }

    private static func match(_ home: [SkyStars.Point], _ grid: Grid, _ guess: SkyDrift, _ scale: Double, _ w: Int, _ h: Int) -> SkyDrift? {
        var way = guess
        let far = max(hypot(guess.cx[0], guess.cy[0]), 1)
        for (near, terms) in [(5.0, 6), (2.0, 10), (1.0, 10), (0.8, 10)] {
            var from: [(x: Double, y: Double)] = [], move: [(x: Double, y: Double)] = [], misses: [Double] = []
            for p in home {
                let d = way.at(p.x, p.y)
                guard let (q, miss) = grid.nearest(p.x + d.dx, p.y + d.dy, within: near * scale) else { continue }
                // What stands still is a lamp or a hot pixel.
                if far > 2, hypot(q.x - p.x, q.y - p.y) < 0.4 { continue }
                from.append((p.x, p.y))
                move.append((q.x - p.x, q.y - p.y))
                misses.append(miss)
            }
            guard from.count >= max(30, home.count / 12) else { return nil }
            // A few stars do not hold a curve at the edges.
            guard var next = SkyDrift.solve(from, move, nil, terms: from.count < 60 ? min(terms, 6) : terms, Double(w), Double(h)) else { return nil }
            misses.sort()
            next.miss = misses[misses.count / 2]
            next.stars = from.count
            way = next
        }
        return way.miss < 0.6 * scale ? way : nil
    }

    // MARK: Stack

    /// `sky`: 255 where the sky is, one byte a pixel; what is not clearly sky counts as land. nil = all sky.
    /// Gives the picture, 16 bit. nil = cancelled.
    static func stack(_ survey: Survey, sky: [UInt8]?, load: @escaping @Sendable (Int) -> Bitmap?,
                      cancelled: () -> Bool = { false }, progress: (Double) -> Void = { _ in }) throws -> Picture? {
        let w = survey.width, h = survey.height, size = w * h
        let reader = PhotoReader(load)
        guard let home = load(survey.reference) else { throw Problem.tooFew }
        // Sum, brightest and number of the values at each pixel.
        nonisolated(unsafe) let sum = UnsafeMutablePointer<Float>.allocate(capacity: size * 3)
        nonisolated(unsafe) let top = UnsafeMutablePointer<UInt16>.allocate(capacity: size * 3)
        nonisolated(unsafe) let number = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        defer { sum.deallocate(); top.deallocate(); number.deallocate() }
        sum.initialize(repeating: 0, count: size * 3)
        top.initialize(repeating: 0, count: size * 3)
        number.initialize(repeating: 0, count: size)

        var noise: [Float] = [], noises: Float = 0, before: Bitmap?
        for (k, i) in survey.used.enumerated() {
            if cancelled() { return nil }
            guard let image = reader.get(i, then: k + 1 < survey.used.count ? survey.used[k + 1] : nil), image.width == w, image.height == h else { continue }
            if let before, noises < 6 {
                let differs = StarTrail.difference(before, image)
                noise = noise.isEmpty ? differs : zip(noise, differs).map { $0 + $1 }
                noises += 1
            }
            before = noises < 6 ? image : nil
            let field = survey.ways[i].map { StarTrail.Field($0, w, h) }
            let light = Haze(of: image, against: home, field, sky)
            add(image, field, light, sky, sum, top, number)
            progress(Double(k + 1) / Double(survey.used.count))
        }
        before = nil

        let out = Picture(width: w, height: h), sigma = noise.map { max($0 / max(noises, 1), 0.6) }, cell = StarTrail.cell, across = StarTrail.parts(w)
        inBands(h) { rows in
            for y in rows {
                for x in 0..<w {
                    let p = y * w + x, i = p * 3, n = Float(number[p]), part = sky.map { Float($0[p]) / 255 } ?? 1
                    // Where hardly a photo has sky the land's mean takes over.
                    let share = part * min(max((n - 1) / 3, 0), 1), s = sigma.isEmpty ? 1 : sigma[y / cell * across + x / cell]
                    for c in 0..<3 {
                        var value = Float(survey.land.data[i + c])
                        if share > 0 {
                            var mean = sum[i + c] / max(n, 1)
                            if n >= 4 {
                                // An aircraft or satellite is there once only: far above the others.
                                let high = Float(top[i + c]) / 128 - 32, rest = (sum[i + c] - high) / (n - 1)
                                if high - rest > 4 * s + 0.2 * max(rest, 0) { mean = rest }
                            }
                            value += (min(max(mean, 0), 255) * 256 - value) * share
                        }
                        out.data[i + c] = UInt16(min(max(value, 0), 65535))
                    }
                }
            }
        }
        return out
    }

    /// How a photo's sky differs in brightness from the reference: dusk, thin cloud, another exposure. Smooth, a curve
    /// of second order for each colour, so that no noise of the reference comes in.
    private struct Haze: Sendable {
        var c = [[Float]](repeating: [0, 0, 0, 0, 0, 0], count: 3)
        let width: Float, height: Float

        init(of image: Bitmap, against home: Bitmap, _ field: StarTrail.Field?, _ sky: [UInt8]?) {
            let w = image.width, h = image.height
            (width, height) = (Float(w), Float(h))
            guard let field else { return }
            let cell = max(max(w, h) / 24, 16), step = max(cell / 14, 1)
            var at: [(x: Double, y: Double)] = [], differs = [[Double]](repeating: [], count: 3)
            for gy in 0..<h / cell {
                for gx in 0..<w / cell {
                    var values = [[Int]](repeating: [], count: 3)
                    for y in stride(from: gy * cell, to: (gy + 1) * cell, by: step) {
                        for x in stride(from: gx * cell, to: (gx + 1) * cell, by: step) where sky.map({ $0[y * w + x] > 250 }) ?? true {
                            let d = field.at(x, y), u = Int((Float(x) + d.0).rounded()), v = Int((Float(y) + d.1).rounded())
                            guard u >= 0, v >= 0, u < w, v < h, sky.map({ $0[v * w + u] > 250 }) ?? true else { continue }
                            for c in 0..<3 { values[c].append(Int(home.data[(y * w + x) * 4 + c]) - Int(image.data[(v * w + u) * 4 + c])) }
                        }
                    }
                    guard values[0].count >= 60 else { continue }
                    at.append(((Double(gx) + 0.5) * Double(cell), (Double(gy) + 0.5) * Double(cell)))
                    for c in 0..<3 {
                        let row = values[c].sorted(), middle = row[row.count / 4..<row.count * 3 / 4]
                        differs[c].append(Double(middle.reduce(0, +)) / Double(middle.count))
                    }
                }
            }
            let terms = at.count >= 24 ? 6 : at.count >= 8 ? 3 : 1
            guard at.count >= 3 else { return }
            for c in 0..<3 {
                let values = differs[c].map { (x: $0, y: 0.0) }
                guard let fit = SkyDrift.solve(at, values, nil, terms: terms, Double(w), Double(h)) else { continue }
                self.c[c] = fit.cx.prefix(6).map(Float.init)
            }
        }

        @inline(__always) func at(_ x: Int, _ y: Int) -> SIMD4<Float> {
            let u = (Float(x) - width / 2) / width, v = (Float(y) - height / 2) / width
            func value(_ c: [Float]) -> Float { c[0] + u * (c[1] + u * c[3] + v * c[4]) + v * (c[2] + v * c[5]) }
            return SIMD4(value(c[0]), value(c[1]), value(c[2]), 0)
        }
    }

    /// Lanczos over six pixels, for 64 places between two pixels.
    private static let lanczos: [Float] = (0..<65).flatMap { (k: Int) -> [Float] in
        let f = Double(k) / 64
        let row = (0..<6).map { (i: Int) -> Double in
            let x = f + 2 - Double(i)
            guard abs(x) > 1e-9 else { return 1 }
            guard abs(x) < 3 else { return 0 }
            return 3 * sin(.pi * x) * sin(.pi * x / 3) / (.pi * .pi * x * x)
        }
        let whole = row.reduce(0, +)
        return row.map { Float($0 / whole) }
    }

    /// One photo's sky, turned back onto the reference.
    private static func add(_ image: Bitmap, _ field: StarTrail.Field?, _ light: Haze, _ sky: [UInt8]?, _ sum: UnsafeMutablePointer<Float>,
                            _ top: UnsafeMutablePointer<UInt16>, _ number: UnsafeMutablePointer<UInt8>) {
        let w = image.width, h = image.height
        nonisolated(unsafe) let sum = sum, top = top, number = number
        lanczos.withUnsafeBufferPointer { table in
            nonisolated(unsafe) let table = table.baseAddress!
            inBands(h) { rows in
                for y in rows {
                    var bright = SIMD4<Float>(), slope = SIMD4<Float>()
                    for x in 0..<w {
                        if x & 15 == 0 {
                            bright = light.at(x, y)
                            slope = (light.at(x + 16, y) - bright) / 16
                        }
                        let p = y * w + x
                        if let sky, sky[p] == 0 { continue }
                        var value: SIMD4<Float>
                        if let field {
                            let d = field.at(x, y), u = Float(x) + d.0, v = Float(y) + d.1
                            guard u >= 2, v >= 2, u < Float(w - 3), v < Float(h - 3) else { continue }
                            let x0 = Int(u), y0 = Int(v)
                            // What was land in that photo is no sky here.
                            if let sky, sky[y0 * w + x0] < 250 { continue }
                            let across = table + Int((u - Float(x0)) * 64 + 0.5) * 6, down = table + Int((v - Float(y0)) * 64 + 0.5) * 6
                            value = SIMD4<Float>()
                            for r in 0..<6 {
                                let q = image.data + ((y0 + r - 2) * w + x0 - 2) * 4
                                var line = SIMD4<Float>()
                                for c in 0..<6 { line += SIMD4<Float>(Float(q[c * 4]), Float(q[c * 4 + 1]), Float(q[c * 4 + 2]), 0) * across[c] }
                                value += line * down[r]
                            }
                        } else {
                            let q = image.data + p * 4
                            value = SIMD4<Float>(Float(q[0]), Float(q[1]), Float(q[2]), 0)
                        }
                        value += bright + slope * Float(x & 15)
                        number[p] = number[p] &+ 1
                        for c in 0..<3 {
                            sum[p * 3 + c] += value[c]
                            top[p * 3 + c] = max(top[p * 3 + c], UInt16(min(max((value[c] + 32) * 128, 0), 65535)))
                        }
                    }
                }
            }
        }
    }
}

extension SkyDrift {
    /// The way at another time: `k` times as far as from `start` to this one. No start = from standing still.
    func stretched(from start: SkyDrift?, by k: Double) -> SkyDrift {
        var out = self
        for i in cx.indices {
            let a = start?.cx[i] ?? 0, b = start?.cy[i] ?? 0
            out.cx[i] = a + (cx[i] - a) * k
            out.cy[i] = b + (cy[i] - b) * k
        }
        return out
    }
}
