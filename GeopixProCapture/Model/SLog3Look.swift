import Foundation

/// Geopix's own base looks for Sony log clips: S-Log3 / S-Gamut3.Cine in, a finished Rec.709 picture out.
/// Computed here, from no other LUT: a film-like curve (a soft foot, a long shoulder), then a little colour.
struct SLog3Look: Identifiable, Hashable, Sendable {
    let name: String
    /// Steepness of the curve, and the display light of 18 % grey.
    var contrast = 1.26
    var grey = 0.11
    var saturation = 1.0
    /// Light of red, green and blue, as a lamp or a filter would change it.
    var light = SIMD3<Double>(1, 1, 1)
    /// Tint of the darks and of the brights, in the finished picture.
    var darks = SIMD3<Double>(0, 0, 0)
    var brights = SIMD3<Double>(0, 0, 0)
    var black = 0.0

    var id: String { "slog3:\(name)" }
    /// As people read it.
    var title: String { name.replacingOccurrences(of: "_", with: " ") }
    var fileName: String { "Geopix_Cine_Slog3_\(name)" }

    /// Five colours, each with the full curve and a soft one with open darks.
    static let all: [SLog3Look] = colours + colours.map(\.soft)

    private static let colours: [SLog3Look] = [
        SLog3Look(name: "Neutral"),
        // Under warm lamps: takes the orange out, keeps skin.
        SLog3Look(name: "Tungsten", contrast: 1.3, light: SIMD3(0.86, 1, 1.22), darks: SIMD3(-0.008, 0, 0.01), brights: SIMD3(0.012, 0.004, -0.008)),
        SLog3Look(name: "Ice", contrast: 1.34, saturation: 0.92, light: SIMD3(0.95, 1, 1.07), darks: SIMD3(-0.03, 0.004, 0.04), brights: SIMD3(-0.015, 0.006, 0.016)),
        SLog3Look(name: "Tropic", saturation: 1.12, light: SIMD3(1.06, 1, 0.88), darks: SIMD3(-0.014, 0.022, -0.004), brights: SIMD3(0.024, 0.01, -0.03)),
        SLog3Look(name: "Dream", contrast: 1.2, saturation: 1.02, darks: SIMD3(-0.025, 0.012, 0.03), brights: SIMD3(0.028, 0, -0.012), black: 0.015),
    ]

    private var soft: SLog3Look {
        SLog3Look(name: name + "_Soft", contrast: contrast * 0.86, grey: grey * 1.12, saturation: saturation * 0.92, light: light,
                  darks: darks * 0.7, brights: brights * 0.7, black: black + 0.02)
    }

    static func look(_ id: String?) -> SLog3Look? { all.first { $0.id == id } }

    func color(sLog3 c: SIMD3<Double>) -> SIMD3<Double> {
        let l = SIMD3(LiveLUTMath.linear(sLog3: c.x), LiveLUTMath.linear(sLog3: c.y), LiveLUTMath.linear(sLog3: c.z))
        var rgb = SIMD3<Double>()
        for i in 0..<3 {
            let row = LiveLUTMath.gamut[i]
            rgb[i] = (row[0] * l.x + row[1] * l.y + row[2] * l.z) * light[i]
        }
        let luma: Double = max(0.2126 * rgb.x + 0.7152 * rgb.y + 0.0722 * rgb.z, 0)
        let even = SIMD3<Double>(repeating: luma)
        rgb = even + (rgb - even) * saturation
        // A colour Rec.709 cannot show goes towards grey instead of breaking off.
        let low: Double = min(rgb.x, rgb.y, rgb.z)
        if low < 0 { rgb = even + (rgb - even) * (luma / max(luma - low, 1e-9)) }
        var out = SIMD3<Double>()
        // 18 % grey stays where `grey` puts it.
        let half: Double = pow(0.18, contrast) * (1 - grey) / grey
        for i in 0..<3 {
            let x: Double = pow(max(rgb[i], 0), contrast)
            out[i] = pow(x / (x + half), 1 / 2.4)
        }
        let y: Double = 0.2126 * out.x + 0.7152 * out.y + 0.0722 * out.z
        // Pure black and white keep their colour.
        let dark: Double = pow(1 - y, 2) * min(y / 0.1, 1), bright: Double = y * y * min((1 - y) / 0.1, 1)
        out += darks * dark + brights * bright
        for i in 0..<3 { out[i] = min(max(black + (1 - black) * out[i], 0), 1) }
        return out
    }

    func cube(size n: Int = 33) -> [Float] {
        var out: [Float] = []
        out.reserveCapacity(n * n * n * 4)
        let step: Double = 1 / Double(n - 1)
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    let c = color(sLog3: SIMD3(Double(r) * step, Double(g) * step, Double(b) * step))
                    out += [Float(c.x), Float(c.y), Float(c.z), 1]
                }
            }
        }
        return out
    }
}
