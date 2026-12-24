import CryptoKit
import Foundation

/// Lightroom files (.xmp) from an edit.
///
/// Preset: everything as Lightroom's own settings, to be changed further on a phone or a computer. A look
/// is a 3D table, which a preset cannot hold, so it is translated into curves and the colour mixer: close,
/// not the same. Profile: the table itself, exact, for Lightroom on a computer.
enum LightroomExport {
    typealias RGB = SIMD3<Double>

    enum Kind: String, CaseIterable { case preset = "Preset", profile = "Profile" }

    static func fileName(_ name: String, _ kind: Kind) -> String {
        let clean = name.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters)).joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        return "\(clean.isEmpty ? "Geopix" : String(clean.prefix(80)))\(kind == .profile ? " Profile" : "").xmp"
    }

    // MARK: Preset

    static func preset(name: String, recipe r: PhotoRecipe, cube: LUTCube?) -> Data {
        let look = r.strength > 0 ? cube.flatMap { Table($0, strength: r.strength) } : nil
        let fit = look.map(translate)
        let color = r.imported ?? ImportedColor()
        var s: [(String, String)] = []
        func put(_ key: String, _ value: Double, _ limit: Double = 100, signed: Bool = true) {
            let v = Int(min(limit, max(-limit, value)).rounded())
            s.append((key, signed && v > 0 ? "+\(v)" : "\(v)"))
        }
        // What describes a look is always written, also when it is 0: the result must not depend on what
        // the photo had before. Exposure, white balance, sharpening and noise only when they were changed.
        if r.useRaw && r.develop.kelvin > 0 {
            s.append(("WhiteBalance", "Custom"))
            put("Temperature", r.develop.kelvin, 50000, signed: false)
            put("Tint", r.develop.tint, 150)
        } else if r.temperature != 0 || r.tint != 0 {
            s.append(("WhiteBalance", "Custom"))
            put("IncrementalTemperature", r.temperature)
            put("IncrementalTint", r.tint)
        }
        let ev = r.exposure + (r.useRaw ? r.develop.ev : 0)
        if ev != 0 { s.append(("Exposure2012", String(format: "%+.2f", ev))) }
        put("Contrast2012", r.contrast)
        put("Highlights2012", r.highlights)
        put("Shadows2012", r.shadows)
        put("Whites2012", r.whites)
        put("Blacks2012", r.blacks)
        put("Texture", r.texture)
        put("Clarity2012", r.clarity)
        put("Dehaze", r.dehaze)
        put("Vibrance", r.vibrance)
        put("Saturation", r.saturation)
        if r.sharpen > 0 {
            put("Sharpness", r.sharpen * 1.5, 150, signed: false)
            s.append(("SharpenRadius", String(format: "%+.1f", r.sharpenRadius)))
            // Lightroom sharpens by deconvolution, as Geopix does, at the high end of Detail.
            put("SharpenDetail", 75, signed: false)
            put("SharpenEdgeMasking", r.sharpenMasking, signed: false)
        }
        if r.noise > 0 { put("LuminanceSmoothing", r.noise, signed: false) }
        if r.vignette != 0 {
            put("PostCropVignetteAmount", r.vignette)
            put("PostCropVignetteMidpoint", 50, signed: false)
            put("PostCropVignetteFeather", 50, signed: false)
            put("PostCropVignetteRoundness", 0)
            put("PostCropVignetteStyle", 1, signed: false)
        }
        if color["GrainAmount"] > 0 {
            put("GrainAmount", color["GrainAmount"], signed: false)
            put("GrainSize", color.values["GrainSize"] ?? 25, signed: false)
            put("GrainFrequency", color.values["GrainFrequency"] ?? 50, signed: false)
        }
        // Colour: the person's mixer plus the look's.
        let mine = r.mix ?? ColorMix()
        let gray: [Double]?
        if let own = mine.gray { gray = own } else { gray = fit?.gray.map { zip($0, mine.luminance).map(+) } }
        s.append(("ConvertToGrayscale", gray == nil ? "False" : "True"))
        for band in ColorMix.Band.allCases {
            let i = band.rawValue
            if let gray { put("GrayMixer" + band.name, gray[i]); continue }
            put("HueAdjustment" + band.name, mine.hue[i] + (fit?.mix.hue[i] ?? 0))
            put("SaturationAdjustment" + band.name, mine.saturation[i] + (fit?.mix.saturation[i] ?? 0))
            put("LuminanceAdjustment" + band.name, mine.luminance[i] + (fit?.mix.luminance[i] ?? 0))
        }
        // Grading: Lightroom keeps hue and saturation of shadows and highlights under their older names.
        for zone in ["Shadow", "Highlight"] {
            put("SplitToning\(zone)Hue", color.values["ColorGrade\(zone)Hue"] ?? color["SplitToning\(zone)Hue"], 360, signed: false)
            put("SplitToning\(zone)Saturation", color.values["ColorGrade\(zone)Sat"] ?? color["SplitToning\(zone)Saturation"], signed: false)
            put("ColorGrade\(zone)Lum", color["ColorGrade\(zone)Lum"])
        }
        for zone in ["Midtone", "Global"] {
            put("ColorGrade\(zone)Hue", color["ColorGrade\(zone)Hue"], 360, signed: false)
            put("ColorGrade\(zone)Sat", color["ColorGrade\(zone)Sat"], signed: false)
            put("ColorGrade\(zone)Lum", color["ColorGrade\(zone)Lum"])
        }
        put("SplitToningBalance", color["SplitToningBalance"])
        put("ColorGradeBlending", color.values["ColorGradeBlending"] ?? 50, signed: false)
        put("ShadowTint", color["ShadowTint"])
        for c in ImportedColor.channels {
            put(c + "Hue", color[c + "Hue"])
            put(c + "Saturation", color[c + "Saturation"])
        }
        s.append(("ToneCurveName2012", "Custom"))
        let ends = PhotoRenderer.fadeEnds(r.fade)
        let curves = split { x in
            let own = map(x, color.curves[ImportedColor.curveKeys[0]])
            var v = RGB(repeating: 0)
            for c in 0..<3 {
                v[c] = map(own, color.curves[ImportedColor.curveKeys[c + 1]])
                if let fit { v[c] = fit.curve(v[c], c) }
                v[c] = ends.low + v[c] * (ends.high - ends.low)
            }
            return v
        }
        return document(name: name, type: "Normal", settings: s, curves: curves)
    }

    // MARK: Profile

    /// The look alone, at the strength of the edit, as an exact table. Nil without a look.
    static func profile(name: String, recipe r: PhotoRecipe, cube: LUTCube?) -> Data? {
        guard let cube, r.strength > 0, let look = Table(cube, strength: r.strength) else { return nil }
        let bytes = tableBytes(look, size: min(32, cube.size))
        let id = Insecure.MD5.hash(data: bytes).map { String(format: "%02X", $0) }.joined()
        guard let packed = pack(bytes) else { return nil }
        return document(name: name, type: "Look", settings: [
            ("ConvertToGrayscale", "False"), ("RGBTable", id), ("Table_" + id, packed),
        ], curves: [])
    }

    /// Adobe's table: header, differences from "no change" (red slowest, blue fastest, 16 bit), then the
    /// colour space (sRGB primaries, sRGB curve) and the range of the Amount slider.
    static func tableBytes(_ look: Table, size n: Int) -> Data {
        var out = Data()
        func int(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        func real(_ v: Double) { withUnsafeBytes(of: v.bitPattern.littleEndian) { out.append(contentsOf: $0) } }
        [1, 1, 3, UInt32(n)].forEach(int)
        let plain = (0..<n).map { ($0 * 65535 + n / 2) / (n - 1) }
        for red in 0..<n {
            for green in 0..<n {
                for blue in 0..<n {
                    let at = [red, green, blue]
                    let v = look.color(RGB(Double(red), Double(green), Double(blue)) / Double(n - 1))
                    for c in 0..<3 {
                        let value = Int((min(1, max(0, v[c])) * 65535).rounded())
                        let step = UInt16(truncatingIfNeeded: value - plain[at[c]])
                        out.append(UInt8(step & 255))
                        out.append(UInt8(step >> 8))
                    }
                }
            }
        }
        [0, 1, 0].forEach(int)
        real(0)
        real(2)
        return out
    }

    /// Length, zlib stream, then text in Adobe's order of 85 characters.
    static func pack(_ data: Data) -> String? {
        guard let deflated = try? (data as NSData).compressed(using: .zlib) as Data else { return nil }
        var bytes = [UInt8]()
        withUnsafeBytes(of: UInt32(data.count).littleEndian) { bytes.append(contentsOf: $0) }
        bytes += [0x78, 0x9C]
        bytes += [UInt8](deflated)
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in data { a = (a + UInt32(byte)) % 65521; b = (b + a) % 65521 }
        withUnsafeBytes(of: (b << 16 | a).bigEndian) { bytes.append(contentsOf: $0) }
        let letters = Array("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ.-:+=^!/*?`'|()[]{}@%$#".utf8)
        var text = [UInt8]()
        text.reserveCapacity(bytes.count * 5 / 4 + 5)
        for start in stride(from: 0, to: bytes.count, by: 4) {
            let part = bytes[start..<min(start + 4, bytes.count)]
            var word: UInt32 = 0
            for (i, byte) in part.enumerated() { word |= UInt32(byte) << (8 * UInt32(i)) }
            for _ in 0...part.count {
                text.append(letters[Int(word % 85)])
                word /= 85
            }
        }
        return String(decoding: text, as: UTF8.self)
    }

    // MARK: A look as curves and mixer

    /// A 3D table with its strength, read between its points.
    struct Table {
        private let size: Int
        private let values: [Float]
        private let strength: Double

        init?(_ cube: LUTCube, strength: Double) {
            guard cube.size > 1, cube.data.count >= cube.size * cube.size * cube.size * 16 else { return nil }
            size = cube.size
            values = cube.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            self.strength = min(1, max(0, strength))
        }

        func color(_ x: RGB) -> RGB {
            let p = x.clamped(lowerBound: RGB(repeating: 0), upperBound: RGB(repeating: 1)) * Double(size - 1)
            let last = size - 2
            let r = min(last, Int(p.x)), g = min(last, Int(p.y)), b = min(last, Int(p.z))
            let f = p - RGB(Double(r), Double(g), Double(b))
            var sum = RGB(repeating: 0)
            for corner in 0..<8 {
                let dr = corner & 1, dg = corner >> 1 & 1, db = corner >> 2
                var weight = dr == 1 ? f.x : 1 - f.x
                weight *= dg == 1 ? f.y : 1 - f.y
                weight *= db == 1 ? f.z : 1 - f.z
                let i = (((b + db) * size + g + dg) * size + r + dr) * 4
                sum += weight * RGB(Double(values[i]), Double(values[i + 1]), Double(values[i + 2]))
            }
            guard strength < 1 else { return sum }
            // The app blends in linear light.
            var out = x
            for c in 0..<3 { out[c] = Self.encode(Self.linear(x[c]) * (1 - strength) + Self.linear(sum[c]) * strength) }
            return out
        }

        private static func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        private static func encode(_ v: Double) -> Double { v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }
    }

    struct Fit {
        /// What the look does to greys, per channel, at even steps from black to white.
        var greys: [RGB]
        var mix = ColorMix()
        var gray: [Double]?

        func curve(_ x: Double, _ channel: Int) -> Double {
            let p = min(1, max(0, x)) * Double(greys.count - 1)
            let i = min(greys.count - 2, Int(p))
            return greys[i][channel] + (greys[i + 1][channel] - greys[i][channel]) * (p - Double(i))
        }
    }

    /// Greys give the curves exactly; what is left on 432 colours goes to the eight bands of the mixer by
    /// weighted least squares. A look without colour becomes a black and white mix.
    static func translate(_ look: Table) -> Fit {
        var fit = Fit(greys: (0...17).map { look.color(RGB(repeating: Double($0) / 17)).clamped(lowerBound: RGB(repeating: 0), upperBound: RGB(repeating: 1)) })
        var samples: [(input: RGB, output: RGB)] = []
        for hue in stride(from: 0.0, to: 360, by: 10) {
            for s in [0.2, 0.4, 0.6] {
                for v in [0.3, 0.5, 0.7, 0.9] {
                    let x = rgb(hue, s, v)
                    samples.append((x, look.color(x)))
                }
            }
        }
        var bright = fit.greys.map(luma)
        for i in 1..<bright.count { bright[i] = max(bright[i], bright[i - 1]) }
        /// Input grey that the look turns into this brightness.
        func undo(_ y: Double) -> Double {
            guard let i = bright.firstIndex(where: { $0 >= y }) else { return 1 }
            guard i > 0 else { return 0 }
            return (Double(i - 1) + (y - bright[i - 1]) / max(1e-9, bright[i] - bright[i - 1])) / 17
        }
        let colourless = samples.allSatisfy { sample in
            let level = undo(luma(sample.output))
            let tone = RGB(fit.curve(level, 0), fit.curve(level, 1), fit.curve(level, 2))
            let d = sample.output - tone
            return abs((d.x - d.y)) < 0.03 && abs((d.z - d.y)) < 0.03
        }
        if colourless {
            var rows = [Row]()
            for sample in samples {
                let (h, s, _) = hsv(sample.input)
                let wanted = undo(luma(sample.output)) / max(0.001, luma(sample.input)) - 1
                rows.append(Row(at: ColorMix.weights(h), value: wanted / (0.6 * s) * 100, weight: s * s))
            }
            fit.gray = solve(rows, calm: 0.01)
            return fit
        }
        var hue = [Row](), saturation = [Row](), light = [Row]()
        var colors: [(h: Double, s: Double, v: Double, to: (h: Double, s: Double, v: Double), w: [Double])] = []
        for sample in samples {
            let x = sample.input
            let c = hsv(RGB(fit.curve(x.x, 0), fit.curve(x.y, 1), fit.curve(x.z, 2)))
            guard c.s > 0.04 else { continue }
            let t = hsv(sample.output.clamped(lowerBound: RGB(repeating: 0), upperBound: RGB(repeating: 1)))
            let w = ColorMix.weights(c.h)
            var turn = (t.h - c.h).truncatingRemainder(dividingBy: 360)
            if turn > 180 { turn -= 360 }
            if turn < -180 { turn += 360 }
            hue.append(Row(at: w, value: min(40, max(-40, turn)) / 0.3, weight: c.s * min(1, t.s / 0.05)))
            saturation.append(Row(at: w, value: (min(2.5, t.s / c.s) - 1) * 100, weight: c.s))
            colors.append((c.h, c.s, c.v, t, w))
        }
        fit.mix.hue = solve(hue, calm: 0.02)
        fit.mix.saturation = solve(saturation, calm: 0.02)
        for c in colors {
            var change = 0.0
            for i in 0..<8 { change += c.w[i] * fit.mix.saturation[i] }
            let s = min(1, max(0, c.s * (1 + change / 100)))
            light.append(Row(at: c.w.map { $0 * 0.6 * s }, value: (min(2, c.to.v / max(0.001, c.v)) - 1) * 100, weight: 1))
        }
        fit.mix.luminance = solve(light, calm: 0.01)
        return fit
    }

    private struct Row {
        let at: [Double]
        let value: Double
        let weight: Double
    }

    /// Weighted least squares for the eight bands, −100…+100, whole numbers. `calm` keeps bands that few
    /// colours reach near 0.
    private static func solve(_ rows: [Row], calm: Double) -> [Double] {
        var m = [[Double]](repeating: [Double](repeating: 0, count: 9), count: 8)
        let total = rows.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return [Double](repeating: 0, count: 8) }
        for row in rows {
            for i in 0..<8 where row.at[i] != 0 {
                let share = row.weight * row.at[i]
                for j in 0..<8 { m[i][j] += share * row.at[j] }
                m[i][8] += share * row.value
            }
        }
        for i in 0..<8 { m[i][i] += calm * total / 8 }
        for i in 0..<8 {
            // Symmetric and positive: no pivoting needed.
            for k in 0..<8 where k != i {
                let factor = m[k][i] / m[i][i]
                if factor != 0 { for j in i..<9 { m[k][j] -= factor * m[i][j] } }
            }
        }
        return (0..<8).map { min(100, max(-100, m[$0][8] / m[$0][$0])).rounded() }
    }

    static func luma(_ c: RGB) -> Double { 0.299 * c.x + 0.587 * c.y + 0.114 * c.z }

    static func hsv(_ c: RGB) -> (h: Double, s: Double, v: Double) {
        let top = c.max(), delta = top - c.min()
        guard delta > 1e-6 else { return (0, 0, top) }
        var h: Double
        if top == c.x { h = (c.y - c.z) / delta } else if top == c.y { h = (c.z - c.x) / delta + 2 } else { h = (c.x - c.y) / delta + 4 }
        h *= 60
        return (h < 0 ? h + 360 : h, delta / top, top)
    }

    static func rgb(_ h: Double, _ s: Double, _ v: Double) -> RGB {
        func channel(_ n: Double) -> Double {
            let k = (n + h / 60).truncatingRemainder(dividingBy: 6)
            return v - v * s * min(1, max(0, min(k, 4 - k)))
        }
        return RGB(channel(5), channel(3), channel(1))
    }

    // MARK: Curves

    private static func map(_ x: Double, _ points: [ImportedColor.Point]?) -> Double {
        guard let p = points, let first = p.first, let last = p.last else { return x }
        let t = x * 255
        if t <= Double(first.x) { return Double(first.y) / 255 }
        guard let i = p.firstIndex(where: { Double($0.x) >= t }), i > 0 else { return Double(last.y) / 255 }
        let a = p[i - 1], b = p[i]
        return (Double(a.y) + (t - Double(a.x)) / Double(b.x - a.x) * Double(b.y - a.y)) / 255
    }

    /// One curve for all channels (the brightness) and one per channel for what differs from it.
    static func split(_ total: (Double) -> RGB) -> [(String, [ImportedColor.Point])] {
        let steps = (0...17).map { $0 * 15 }
        let colors = steps.map { total(Double($0) / 255) }
        func whole(_ v: Double) -> Int { Int((min(1, max(0, v)) * 255).rounded()) }
        var level = 0
        let main = zip(steps, colors).map { x, c -> ImportedColor.Point in
            level = max(level, whole(luma(c)))
            return .init(x: x, y: level)
        }
        var result = [(ImportedColor.curveKeys[0], main)]
        for c in 0..<3 {
            var points = [ImportedColor.Point]()
            for (m, color) in zip(main, colors) where m.y > (points.last?.x ?? -1) { points.append(.init(x: m.y, y: whole(color[c]))) }
            if let first = points.first, first.x > 0 { points.insert(.init(x: 0, y: max(0, first.y - first.x)), at: 0) }
            if let last = points.last, last.x < 255 { points.append(.init(x: 255, y: min(255, last.y + 255 - last.x))) }
            if points.allSatisfy({ abs($0.x - $0.y) <= 1 }) { points = [.init(x: 0, y: 0), .init(x: 255, y: 255)] }
            result.append((ImportedColor.curveKeys[c + 1], points))
        }
        return result
    }

    // MARK: File

    private static func escape(_ text: String) -> String {
        text.filter { $0.unicodeScalars.allSatisfy { $0.value >= 32 } }
            .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func document(name: String, type: String, settings: [(String, String)],
                                 curves: [(String, [ImportedColor.Point])]) -> Data {
        let look = type == "Look"
        let head: [(String, String)] = [
            ("PresetType", type), ("Cluster", ""),
            ("UUID", UUID().uuidString.replacingOccurrences(of: "-", with: "")),
            ("SupportsAmount", look ? "True" : "False"), ("SupportsColor", "True"), ("SupportsMonochrome", look ? "False" : "True"),
            ("SupportsHighDynamicRange", "True"), ("SupportsNormalDynamicRange", "True"),
            ("SupportsSceneReferred", "True"), ("SupportsOutputReferred", "True"),
            ("CameraModelRestriction", ""), ("Copyright", ""), ("ContactInfo", ""),
            ("Version", "13.0"), ("ProcessVersion", "11.0"),
        ]
        let attributes = (head + settings + [("HasSettings", "True")])
            .map { "   crs:\($0.0)=\"\(escape($0.1))\"" }.joined(separator: "\n")
        func words(_ tag: String, _ text: String) -> String {
            "   <crs:\(tag)>\n    <rdf:Alt>\n     <rdf:li xml:lang=\"x-default\">\(escape(text))</rdf:li>\n    </rdf:Alt>\n   </crs:\(tag)>\n"
        }
        let lists = curves.map { key, points in
            "   <crs:\(key)>\n    <rdf:Seq>\n" + points.map { "     <rdf:li>\($0.x), \($0.y)</rdf:li>\n" }.joined()
                + "    </rdf:Seq>\n   </crs:\(key)>\n"
        }.joined()
        let xml = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Geopix Procapture">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
            xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
        \(attributes)>
        \(words("Name", name) + words("ShortName", "") + words("SortName", "") + words("Group", "Geopix") + words("Description", ""))\(lists)  </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>

        """
        return Data(xml.utf8)
    }
}
