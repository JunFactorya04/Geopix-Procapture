import Foundation

/// Grey pixels, 0...255, row by row.
struct GreyImage: Sendable {
    var width: Int
    var height: Int
    var pixels: [UInt8]

    func crop(x: Int, y: Int, width w: Int, height h: Int) -> GreyImage {
        let x0 = min(max(x, 0), width), y0 = min(max(y, 0), height)
        let x1 = min(max(x + w, x0), width), y1 = min(max(y + h, y0), height)
        var out: [UInt8] = []
        out.reserveCapacity((x1 - x0) * (y1 - y0))
        for row in y0..<max(y0, y1) { out.append(contentsOf: pixels[(row * width + x0)..<(row * width + x1)]) }
        return GreyImage(width: x1 - x0, height: y1 - y0, pixels: out)
    }
}

/// One star, measured from its pixels.
struct Star: Equatable, Sendable {
    var x: Double
    var y: Double
    /// Half flux diameter in pixels: half of the star's light falls inside this circle. Smallest in
    /// focus, and unlike the width at half height it also works on big, dim, out-of-focus discs.
    var hfd: Double
    /// Light above the sky, for choosing and comparing stars.
    var flux: Double
    /// Peak above the sky in units of the sky's noise.
    var signal: Double
    /// Length over width: 1 = round.
    var stretch: Double
    /// Direction of the long axis in radians, 0 = horizontal.
    var angle: Double
    /// Blown out in the middle.
    var saturated: Bool
}

/// Finds stars and measures how sharp they are. Pure arithmetic on grey pixels.
enum StarMeter {
    static let minSignal = 6.0

    /// Sky level and noise, from the middle of the histogram so stars do not count.
    static func sky(_ image: GreyImage) -> (level: Double, noise: Double) {
        guard !image.pixels.isEmpty else { return (0, 1) }
        var bins = [Int](repeating: 0, count: 256)
        for p in image.pixels { bins[Int(p)] += 1 }
        func quantile(_ q: Double) -> Double {
            let goal = q * Double(image.pixels.count)
            var sum = 0.0
            for (value, count) in bins.enumerated() where count > 0 {
                if sum + Double(count) >= goal { return Double(value) - 0.5 + (goal - sum) / Double(count) }
                sum += Double(count)
            }
            return 255
        }
        let middle = quantile(0.5)
        // 16 % to 50 % is one sigma of the sky; the bright side would include stars.
        return (middle, max(middle - quantile(0.16), 0.7))
    }

    /// The stars in the picture, brightest first.
    static func stars(in image: GreyImage, limit: Int = 40, maxRadius: Int = 24) -> [Star] {
        let w = image.width, h = image.height
        guard w >= 16, h >= 16 else { return [] }
        let sky = sky(image)
        let floor = sky.level + minSignal * sky.noise
        // Candidates: brightest pixel of each small tile, brightest first.
        let tile = 8
        var peaks: [(value: Double, x: Int, y: Int)] = []
        for ty in stride(from: 0, to: h, by: tile) {
            for tx in stride(from: 0, to: w, by: tile) {
                var best = 0, bx = 0, by = 0
                for y in ty..<min(ty + tile, h) {
                    for x in tx..<min(tx + tile, w) where Int(image.pixels[y * w + x]) > best {
                        best = Int(image.pixels[y * w + x]); bx = x; by = y
                    }
                }
                if Double(best) > floor { peaks.append((Double(best), bx, by)) }
            }
        }
        peaks.sort { $0.value > $1.value }
        var found: [Star] = []
        for peak in peaks.prefix(limit * 12) {
            if found.contains(where: { hypot($0.x - Double(peak.x), $0.y - Double(peak.y)) < max($0.hfd * 1.5, 6) }) { continue }
            if let star = measure(image, nearX: Double(peak.x), y: Double(peak.y), sky: sky, maxRadius: maxRadius) {
                if found.contains(where: { hypot($0.x - star.x, $0.y - star.y) < max($0.hfd, 4) }) { continue }
                found.append(star)
                if found.count == limit { break }
            }
        }
        return found.sorted { $0.flux > $1.flux }
    }

    /// Measures the star around a point; nil = nothing there that behaves like a star.
    static func measure(_ image: GreyImage, nearX startX: Double, y startY: Double,
                        sky: (level: Double, noise: Double)? = nil, maxRadius: Int = 24) -> Star? {
        let w = image.width, h = image.height
        let sky = sky ?? Self.sky(image)
        var cx = startX, cy = startY
        // The star's light above the sky at a pixel. Only clear light counts, or noise far out would widen it.
        let cut = 2 * sky.noise
        func light(_ x: Int, _ y: Int) -> Double {
            guard x >= 0, y >= 0, x < w, y < h else { return 0 }
            let v = Double(image.pixels[y * w + x]) - sky.level
            return v > cut ? v : 0
        }
        // How far the star reaches: rings outwards until one is sky again.
        func reach() -> Int? {
            for r in 1...maxRadius {
                var sum = 0.0, count = 0.0
                for k in 0..<max(8, r * 6) {
                    let a = 2 * Double.pi * Double(k) / Double(max(8, r * 6))
                    let x = Int((cx + Double(r) * cos(a)).rounded()), y = Int((cy + Double(r) * sin(a)).rounded())
                    guard x >= 0, y >= 0, x < w, y < h else { continue }
                    sum += Double(image.pixels[y * w + x]) - sky.level
                    count += 1
                }
                if count == 0 || sum / count < max(sky.noise * 0.6, 0.5) { return r }
            }
            return nil
        }
        // Centre of light, then again around the new centre.
        for _ in 0..<4 {
            guard let r = reach() else { return nil }
            var sum = 0.0, sx = 0.0, sy = 0.0
            let ix = Int(cx.rounded()), iy = Int(cy.rounded())
            for y in (iy - r)...(iy + r) {
                for x in (ix - r)...(ix + r) where (x - ix) * (x - ix) + (y - iy) * (y - iy) <= r * r {
                    let v = light(x, y)
                    sum += v; sx += v * Double(x); sy += v * Double(y)
                }
            }
            guard sum > 0 else { return nil }
            let nx = sx / sum, ny = sy / sum
            let moved = hypot(nx - cx, ny - cy)
            cx = nx; cy = ny
            if moved < 0.1 { break }
        }
        guard let r = reach(), cx - Double(r) >= 0, cy - Double(r) >= 0, cx + Double(r) < Double(w), cy + Double(r) < Double(h) else { return nil }

        let ix = Int(cx.rounded()), iy = Int(cy.rounded())
        var flux = 0.0, xx = 0.0, yy = 0.0, xy = 0.0, peak = 0.0, lit = 0, top = 0
        var rings: [(distance: Double, light: Double)] = []
        for y in (iy - r)...(iy + r) {
            for x in (ix - r)...(ix + r) {
                let dx = Double(x) - cx, dy = Double(y) - cy
                let v = light(x, y), d = (dx * dx + dy * dy).squareRoot()
                guard v > 0, d <= Double(r) + 0.5 else { continue }
                flux += v; xx += v * dx * dx; yy += v * dy * dy; xy += v * dx * dy
                rings.append((d, v))
                if v > peak { peak = v }
                if image.pixels[y * w + x] >= 250 { top += 1 }
                lit += 1
            }
        }
        guard flux > 0, peak >= minSignal * sky.noise else { return nil }
        // A hot pixel is one bright dot; light through a lens always spills onto its neighbours.
        guard lit >= 4, peak / flux < 0.7 else { return nil }
        rings.sort { $0.distance < $1.distance }
        var inside = 0.0, last = 0.0, half = rings.last?.distance ?? 0
        for ring in rings {
            if inside + ring.light >= flux / 2 {
                half = last + (ring.distance - last) * (flux / 2 - inside) / ring.light
                break
            }
            inside += ring.light
            last = ring.distance
        }
        xx /= flux; yy /= flux; xy /= flux
        let mean = (xx + yy) / 2, spread = (((xx - yy) / 2) * ((xx - yy) / 2) + xy * xy).squareRoot()
        // 1/12 is the width of a pixel itself: keeps tiny stars from looking stretched.
        let stretch = ((mean + spread + 1.0 / 12) / max(mean - spread + 1.0 / 12, 0.01)).squareRoot()
        return Star(x: cx, y: cy, hfd: 2 * half, flux: flux, signal: peak / sky.noise, stretch: stretch,
                    angle: 0.5 * atan2(2 * xy, xx - yy), saturated: top > 0)
    }

    /// Middle size of the brightest clean stars: steadier than one star, which may be blown out or a
    /// close pair.
    static func fieldSize(_ stars: [Star]) -> Double? {
        let clean = stars.filter { !$0.saturated && $0.signal > 8 }
        return median((clean.count >= 3 ? clean : stars).prefix(12).map(\.hfd))
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let s = values.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }
}

/// How long a star stays a dot on a camera that does not follow the sky.
enum StarTime {
    /// The NPF rule (F. Michaud): seconds from f-number, pixel size in µm and focal length in mm.
    static func longest(aperture: Double, focal: Double, pixel: Double) -> Double? {
        guard aperture > 0, focal > 0, pixel > 0 else { return nil }
        return (35 * aperture + 30 * pixel) / focal
    }

    /// From what a photo says about itself; `focal35` is the focal length on a full-frame camera.
    static func longest(aperture: Double, focal: Double, focal35: Double, pixelsAcross: Int) -> Double? {
        guard focal > 0, pixelsAcross > 0 else { return nil }
        let crop = focal35 > 0 ? focal35 / focal : 1
        return longest(aperture: aperture, focal: focal, pixel: 36 / crop / Double(pixelsAcross) * 1000)
    }
}

/// The pixel check of a finished photo: star shape in the middle and in the four corners.
struct StarReport: Equatable, Sendable {
    enum Place: Int, CaseIterable, Sendable { case topLeft, topRight, centre, bottomLeft, bottomRight }

    struct Zone: Equatable, Sendable {
        var place: Place
        var stars: Int
        /// Median of the zone's stars; nil = no star there.
        var hfd: Double?
        var stretch: Double?
        /// The best star to show, in photo pixels.
        var sample: Star?
    }

    enum Verdict: Equatable, Sendable {
        case noStars
        case sharp
        case soft
        /// Lines in the same direction everywhere: exposure too long, or the tripod moved.
        case trailing
        /// The middle is fine, a corner is not: the lens, not the focus.
        case corners
    }

    var zones: [Zone]
    var verdict: Verdict

    /// Star size that counts as sharp on a photo looked at pixel by pixel.
    static let sharpHFD = 4.5
    static let roundStretch = 1.35

    static func make(_ image: GreyImage) -> StarReport {
        // Each zone 1/4 of the picture wide and high; the corners a little inside the edge.
        let w = image.width / 4, h = image.height / 4
        let right = image.width - w, bottom = image.height - h
        func origin(_ p: Place) -> (Int, Int) {
            switch p {
            case .topLeft: return (0, 0)
            case .topRight: return (right, 0)
            case .centre: return ((image.width - w) / 2, (image.height - h) / 2)
            case .bottomLeft: return (0, bottom)
            case .bottomRight: return (right, bottom)
            }
        }
        var angles: [(angle: Double, stretch: Double)] = []
        let zones = Place.allCases.map { place -> Zone in
            let (x, y) = origin(place)
            let found = StarMeter.stars(in: image.crop(x: x, y: y, width: w, height: h), limit: 30)
            // Blown-out stars are wider than they are sharp: leave them out when there are others.
            let clean = found.filter { !$0.saturated && $0.signal > 12 }
            let used = clean.count >= 3 ? clean : found
            for s in used { angles.append((s.angle, s.stretch)) }
            var sample = used.first
            sample?.x += Double(x)
            sample?.y += Double(y)
            return Zone(place: place, stars: found.count, hfd: StarMeter.median(used.map(\.hfd)),
                        stretch: StarMeter.median(used.map(\.stretch)), sample: sample)
        }
        return StarReport(zones: zones, verdict: verdict(zones, angles))
    }

    private static func verdict(_ zones: [Zone], _ angles: [(angle: Double, stretch: Double)]) -> Verdict {
        guard angles.count >= 3, let middle = zones.first(where: { $0.place == .centre }) else { return .noStars }
        let hfd = middle.hfd ?? StarMeter.median(zones.compactMap(\.hfd)) ?? 0
        // Doubled angles, because a line has no front: 1 = all the same way, 0 = every which way.
        let long = angles.filter { $0.stretch > roundStretch }
        if long.count * 2 > angles.count {
            let x = long.reduce(0) { $0 + cos(2 * $1.angle) }, y = long.reduce(0) { $0 + sin(2 * $1.angle) }
            if hypot(x, y) / Double(long.count) > 0.8 { return .trailing }
        }
        if hfd > sharpHFD { return .soft }
        let bad = zones.contains { $0.place != .centre && (($0.hfd ?? 0) > max(hfd * 1.7, sharpHFD) || ($0.stretch ?? 1) > 1.7) }
        return bad ? .corners : .sharp
    }
}
