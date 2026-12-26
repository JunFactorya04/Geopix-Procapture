import Foundation

/// Where the sky is in photos from a tripod. The depth of the picture says roughly where the land ends, the
/// brightness of the picture itself puts the edge where it belongs.
struct SkyMask: Sendable {
    /// One stroke of the finger: a place is 0…1 across and down, the radius a part of the width.
    struct Stroke: Codable, Hashable, Sendable {
        var sky: Bool
        var radius: Double
        var points: [CGPoint]
    }

    let width: Int, height: Int
    /// 1 = sky.
    private(set) var values: [Float]

    /// `near`: 0 far away … 1 close, row by row. Land is what has any nearness at all.
    init?(near: [Float], width: Int, height: Int) {
        guard width > 1, height > 1, near.count == width * height, let most = near.max(), most > 0 else { return nil }
        (self.width, self.height) = (width, height)
        values = near.map { 1 - min(max(($0 / most - 0.02) / 0.04, 0), 1) }
        // Nothing near anywhere at the top is needed: a picture without sky is no use here.
        guard share > 0.03 else { return nil }
    }

    init(allSky width: Int, _ height: Int) {
        (self.width, self.height) = (width, height)
        values = [Float](repeating: 1, count: width * height)
    }

    /// Part of the picture that is sky.
    var share: Double { Double(values.reduce(0, +)) / Double(max(values.count, 1)) }

    mutating func paint(_ stroke: Stroke) {
        let r = max(stroke.radius * Double(width), 1), points = stroke.points.map { (x: Double($0.x) * Double(width), y: Double($0.y) * Double(height)) }
        guard let first = points.first else { return }
        for (a, b) in zip(points.count == 1 ? [first] : Array(points.dropLast()), points.count == 1 ? [first] : Array(points.dropFirst())) {
            let x0 = max(Int(min(a.x, b.x) - r), 0), x1 = min(Int(max(a.x, b.x) + r) + 1, width - 1)
            let y0 = max(Int(min(a.y, b.y) - r), 0), y1 = min(Int(max(a.y, b.y) + r) + 1, height - 1)
            guard x0 <= x1, y0 <= y1 else { continue }
            let u = b.x - a.x, v = b.y - a.y, long = max(u * u + v * v, 1e-9)
            for y in y0...y1 {
                for x in x0...x1 {
                    let px = Double(x) + 0.5 - a.x, py = Double(y) + 0.5 - a.y, t = min(max((px * u + py * v) / long, 0), 1)
                    if hypot(px - t * u, py - t * v) <= r { values[y * width + x] = stroke.sky ? 1 : 0 }
                }
            }
        }
    }

    /// One byte a pixel of the picture, 255 = sky, with its edge on the edge in the picture (a guided filter: near
    /// the edge the mask follows the brightness). In doubt it is land: that only leaves a thin seam of sky unturned.
    func fitted(to picture: MilkyWay.Picture) -> [UInt8] {
        let w = picture.width, h = picture.height, long = max(w, h)
        // Worked out at a quarter size or so, laid over the full size.
        let step = max((long + 1199) / 1200, 1), sw = w / step, sh = h / step
        nonisolated(unsafe) let data = picture.data
        var light = [Float](repeating: 0, count: sw * sh), rough = light
        let mask = self
        light.withUnsafeMutableBufferPointer { l in
            rough.withUnsafeMutableBufferPointer { r in
                nonisolated(unsafe) let l = l.baseAddress!, r = r.baseAddress!
                inBands(sh) { rows in
                    for y in rows {
                        for x in 0..<sw {
                            var sum: Float = 0
                            for v in 0..<step { for u in 0..<step { sum += Self.light(data + ((y * step + v) * w + x * step + u) * 3) } }
                            l[y * sw + x] = sum / Float(step * step)
                            r[y * sw + x] = mask.value((Float(x) + 0.5) / Float(sw), (Float(y) + 0.5) / Float(sh))
                        }
                    }
                }
            }
        }
        let radius = max(sw, sh) / 150 + 2
        func mean(_ a: [Float]) -> [Float] { Self.boxed(a, sw, sh, radius) }
        let mi = mean(light), mp = mean(rough), ii = mean(zip(light, light).map(*)), ip = mean(zip(light, rough).map(*))
        var a = [Float](repeating: 0, count: sw * sh), b = a
        for i in a.indices {
            a[i] = (ip[i] - mi[i] * mp[i]) / (ii[i] - mi[i] * mi[i] + 2e-4)
            b[i] = mp[i] - a[i] * mi[i]
        }
        let slope = mean(a), base = mean(b)
        var out = [UInt8](repeating: 0, count: w * h)
        out.withUnsafeMutableBufferPointer { o in
            nonisolated(unsafe) let o = o.baseAddress!
            inBands(h) { rows in
                for y in rows {
                    let v = min(max((Float(y) + 0.5) / Float(step) - 0.5, 0), Float(sh - 1)), y0 = Int(v), y1 = min(y0 + 1, sh - 1), fy = v - Float(y0)
                    for x in 0..<w {
                        let u = min(max((Float(x) + 0.5) / Float(step) - 0.5, 0), Float(sw - 1)), x0 = Int(u), x1 = min(x0 + 1, sw - 1), fx = u - Float(x0)
                        func at(_ m: [Float]) -> Float {
                            (m[y0 * sw + x0] * (1 - fx) + m[y0 * sw + x1] * fx) * (1 - fy) + (m[y1 * sw + x0] * (1 - fx) + m[y1 * sw + x1] * fx) * fy
                        }
                        let part = at(slope) * Self.light(data + (y * w + x) * 3) + at(base)
                        o[y * w + x] = UInt8(min(max((part - 0.6) / 0.3, 0), 1) * 255)
                    }
                }
            }
        }
        return out
    }

    /// Stars and noise count little, differences in the dark much.
    @inline(__always) private static func light(_ p: UnsafeMutablePointer<UInt16>) -> Float {
        let v = (Float(p[0]) + 2 * Float(p[1]) + Float(p[2])) / 262140
        return v / (v + 0.15)
    }

    private func value(_ x: Float, _ y: Float) -> Float {
        let u = min(max(x * Float(width) - 0.5, 0), Float(width - 1)), v = min(max(y * Float(height) - 0.5, 0), Float(height - 1))
        let x0 = Int(u), y0 = Int(v), x1 = min(x0 + 1, width - 1), y1 = min(y0 + 1, height - 1), fx = u - Float(x0), fy = v - Float(y0)
        return (values[y0 * width + x0] * (1 - fx) + values[y0 * width + x1] * fx) * (1 - fy)
            + (values[y1 * width + x0] * (1 - fx) + values[y1 * width + x1] * fx) * fy
    }

    /// Mean of the square around each value.
    static func boxed(_ a: [Float], _ w: Int, _ h: Int, _ r: Int) -> [Float] {
        var rows = [Float](repeating: 0, count: w * h), out = rows
        for y in 0..<h {
            var sum: Float = 0, n: Float = 0
            for x in 0..<min(r, w) { sum += a[y * w + x]; n += 1 }
            for x in 0..<w {
                if x + r < w { sum += a[y * w + x + r]; n += 1 }
                if x - r - 1 >= 0 { sum -= a[y * w + x - r - 1]; n -= 1 }
                rows[y * w + x] = sum / n
            }
        }
        var sums = [Float](repeating: 0, count: w), n: Float = 0
        for y in 0..<min(r, h) { for x in 0..<w { sums[x] += rows[y * w + x] }; n += 1 }
        for y in 0..<h {
            if y + r < h { for x in 0..<w { sums[x] += rows[(y + r) * w + x] }; n += 1 }
            if y - r - 1 >= 0 { for x in 0..<w { sums[x] -= rows[(y - r - 1) * w + x] }; n -= 1 }
            for x in 0..<w { out[y * w + x] = sums[x] / n }
        }
        return out
    }
}
