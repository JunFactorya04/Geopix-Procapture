import Foundation

/// Takes the faults of the camera and the lens out of RAW photos before they are laid on each other: dark photos
/// (lens cap on, same shutter and ISO) show hot pixels and glow of the sensor, flat photos (an even white area) show
/// dark corners and dust. All of it in linear light.
struct Calibration: Sendable {
    /// A photo in linear light, 0...65535, red green blue and one unused.
    final class Linear: @unchecked Sendable {
        let width: Int, height: Int
        let data: UnsafeMutablePointer<UInt16>
        var count: Int { width * height * 4 }

        init(width: Int, height: Int) {
            (self.width, self.height) = (width, height)
            data = .allocate(capacity: width * height * 4)
            data.initialize(repeating: 0, count: width * height * 4)
        }

        deinit { data.deallocate() }
    }

    private static let cell = 32

    let width: Int, height: Int
    /// What the sensor adds, three colours a pixel. Empty = no dark photos.
    private var added: [UInt16] = []
    /// What the lens leaves of the light, on a coarse grid, brightest = 1. Empty = no flat photos.
    private var passed: [Float] = []
    private var columns = 0, rows = 0

    /// nil = nothing to correct with, or cancelled. `dark` and `flat` read photo number i.
    init?(darks: Int, dark: (Int) -> Linear?, flats: Int, flat: (Int) -> Linear?, cancelled: () -> Bool = { false }) {
        let dark = Self.mean(darks, dark, cancelled), flat = Self.mean(flats, flat, cancelled)
        guard !cancelled(), let some = dark ?? flat else { return nil }
        (width, height) = (some.width, some.height)
        if let dark { added = Self.signal(dark.values, some.width, some.height) }
        if let flat, flat.width == width, flat.height == height { setFlat(flat.values) }
    }

    private static func mean(_ n: Int, _ load: (Int) -> Linear?, _ cancelled: () -> Bool) -> (values: [Float], width: Int, height: Int)? {
        var sum: [Float] = [], w = 0, h = 0, used: Float = 0
        for i in 0..<n {
            if cancelled() { return nil }
            guard let photo = load(i) else { continue }
            if used == 0 {
                (w, h) = (photo.width, photo.height)
                sum = [Float](repeating: 0, count: w * h * 3)
            }
            guard photo.width == w, photo.height == h else { continue }
            sum.withUnsafeMutableBufferPointer { s in
                nonisolated(unsafe) let s = s.baseAddress!
                let width = w
                inBands(h) { rows in
                    for p in rows.lowerBound * width..<rows.upperBound * width { for c in 0..<3 { s[p * 3 + c] += Float(photo.data[p * 4 + c]) } }
                }
            }
            used += 1
        }
        guard used > 0 else { return nil }
        let share = 1 / used
        return (sum.map { $0 * share }, w, h)
    }

    /// The middle value of each part, three colours.
    private static func middles(_ values: [Float], _ w: Int, _ h: Int) -> (values: [Float], spread: [Float], columns: Int, rows: Int) {
        let gw = (w + cell - 1) / cell, gh = (h + cell - 1) / cell
        var out = [Float](repeating: 0, count: gw * gh * 3), spread = out
        for gy in 0..<gh {
            for gx in 0..<gw {
                for c in 0..<3 {
                    var some: [Float] = []
                    for y in stride(from: gy * cell, to: min((gy + 1) * cell, h), by: 2) {
                        for x in stride(from: gx * cell, to: min((gx + 1) * cell, w), by: 2) { some.append(values[(y * w + x) * 3 + c]) }
                    }
                    some.sort()
                    let i = (gy * gw + gx) * 3 + c, middle = some[some.count / 2]
                    out[i] = middle
                    spread[i] = (some[min(some.count * 84 / 100, some.count - 1)] - some[some.count * 16 / 100]) / 2
                }
            }
        }
        return (out, spread, gw, gh)
    }

    /// Between the middles of the parts.
    @inline(__always) private static func between(_ grid: UnsafePointer<Float>, _ columns: Int, _ rows: Int, _ x: Int, _ y: Int, _ c: Int) -> Float {
        // At the edge the last two parts go on in a straight line.
        let u = (Float(x) + 0.5) / Float(cell) - 0.5, v = (Float(y) + 0.5) / Float(cell) - 0.5
        let x0 = min(max(Int(u), 0), max(columns - 2, 0)), y0 = min(max(Int(v), 0), max(rows - 2, 0))
        let x1 = min(x0 + 1, columns - 1), y1 = min(y0 + 1, rows - 1), fx = u - Float(x0), fy = v - Float(y0)
        let above = grid[(y0 * columns + x0) * 3 + c] * (1 - fx) + grid[(y0 * columns + x1) * 3 + c] * fx
        let below = grid[(y1 * columns + x0) * 3 + c] * (1 - fx) + grid[(y1 * columns + x1) * 3 + c] * fx
        return above * (1 - fy) + below * fy
    }

    /// The smooth glow, and the pixels that stand out of it. The rest is noise of the dark photos, which would only add to that of the sky.
    private static func signal(_ dark: [Float], _ w: Int, _ h: Int) -> [UInt16] {
        let glow = middles(dark, w, h)
        var out = [UInt16](repeating: 0, count: w * h * 3)
        out.withUnsafeMutableBufferPointer { o in
            nonisolated(unsafe) let o = o.baseAddress!
            inBands(h) { band in
                glow.values.withUnsafeBufferPointer { grid in
                    let grid = grid.baseAddress!
                    for y in band {
                        for x in 0..<w {
                            let g = (y / cell * glow.columns + x / cell) * 3
                            for c in 0..<3 {
                                let i = (y * w + x) * 3 + c, smooth = between(grid, glow.columns, glow.rows, x, y, c)
                                let value = dark[i] - smooth > 5 * max(glow.spread[g + c], 1) ? dark[i] : smooth
                                o[i] = UInt16(min(max(value.rounded(), 0), 65535))
                            }
                        }
                    }
                }
            }
        }
        return out
    }

    private mutating func setFlat(_ flat: [Float]) {
        let parts = Self.middles(flat, width, height)
        (columns, rows) = (parts.columns, parts.rows)
        var most: [Float] = [0, 0, 0]
        for i in parts.values.indices { most[i % 3] = max(most[i % 3], parts.values[i]) }
        // A black photo is no flat one.
        guard most.allSatisfy({ $0 > 300 }) else { return }
        // Corners are lifted four times at most: more would only show noise.
        passed = parts.values.enumerated().map { max($1 / most[$0 % 3], 0.25) }
    }

    /// The photo without the faults, as a picture for the screen: the curve of sRGB, rounded up and down in turns.
    func apply(_ photo: Linear) -> Bitmap? {
        guard photo.width == width, photo.height == height else { return nil }
        let out = Bitmap(width: width, height: height), w = width, columns = columns, rows = rows
        inBands(height) { band in
            Self.curve.withUnsafeBufferPointer { curve in
                added.withUnsafeBufferPointer { added in
                    passed.withUnsafeBufferPointer { passed in
                        for y in band {
                            var random = UInt32(truncatingIfNeeded: y &* 7919 &+ 12345)
                            for x in 0..<w {
                                let p = y * w + x
                                random = random &* 1664525 &+ 1013904223
                                let dither = random >> 24
                                for c in 0..<3 {
                                    var value = Float(photo.data[p * 4 + c])
                                    if !added.isEmpty { value -= Float(added[p * 3 + c]) }
                                    if let grid = passed.baseAddress, !passed.isEmpty { value /= max(Self.between(grid, columns, rows, x, y, c), 0.2) }
                                    let level = UInt32(curve[Int(min(max(value, 0), 65535))])
                                    out.data[p * 4 + c] = UInt8(min((level + dither) >> 8, 255))
                                }
                                out.data[p * 4 + 3] = 255
                            }
                        }
                    }
                }
            }
        }
        return out
    }

    /// sRGB, 255 * 256 = white.
    private static let curve: [UInt16] = (0..<65536).map { (i: Int) -> UInt16 in
        let v = Double(i) / 65535
        let s: Double = v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
        return UInt16((s * 65280).rounded())
    }
}
