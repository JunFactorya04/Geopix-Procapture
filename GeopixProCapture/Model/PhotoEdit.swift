import Vision
import SwiftUI
import CoreImage
import ImageIO
import UniformTypeIdentifiers

// Photo editing for the Media tab. An edit is a recipe (look + adjustments) stored next to the shot;
// the camera's file is never written. A new file is made only on Export, as a separate shot.

enum EditError: LocalizedError {
    case badLook, unreadable, export, badMusic, missingCameraLook, missingSubject
    var errorDescription: String? {
        switch self {
        case .missingSubject: return "No foreground detected. Reset Subject and Background or use a gradient."
        case .missingCameraLook: return "Camera look unavailable. Restore the look pack or choose Original before exporting."
        case .badLook: return "This file is not a 3D LUT (.cube, 2…65 points, values 0…1) or a Lightroom preset (.xmp)."
        case .badMusic: return "Geopix can't read this song. Pick an audio file without copy protection."
        case .unreadable: return "Geopix can't read this photo."
        case .export: return "The photo could not be written. Check free space and try again."
        }
    }
}

/// A 3D colour lookup table from a .cube file: RGBA float32, red changing fastest.
struct LUTCube: Equatable, @unchecked Sendable {
    let size: Int
    let data: Data

    init(size: Int, data: Data) {
        self.size = size
        self.data = data
    }

    init(text: String) throws {
        var n = 0
        var values: [Float] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.prefix { $0 != "#" }.split(whereSeparator: \.isWhitespace)
            guard let key = parts.first else { continue }
            switch key {
            case "TITLE":
                continue
            case "LUT_3D_INPUT_RANGE":
                guard parts.count == 3, Float(parts[1]) == 0, Float(parts[2]) == 1 else { throw EditError.badLook }
            case "LUT_1D_INPUT_RANGE":
                throw EditError.badLook
            case "LUT_3D_SIZE":
                guard n == 0, parts.count == 2, let k = Int(parts[1]), (2...65).contains(k) else { throw EditError.badLook }
                n = k
                values.reserveCapacity(k * k * k * 4)
            case "DOMAIN_MIN", "DOMAIN_MAX":
                let expected: Float = key == "DOMAIN_MIN" ? 0 : 1
                guard parts.count == 4, parts.dropFirst().allSatisfy({ Float($0) == expected }) else { throw EditError.badLook }
            case "LUT_1D_SIZE":
                throw EditError.badLook
            default:
                guard n > 0, parts.count == 3, values.count < n * n * n * 4 else { throw EditError.badLook }
                for p in parts {
                    guard let f = Float(p), f.isFinite, (-0.001...1.001).contains(f) else { throw EditError.badLook }
                    values.append(min(1, max(0, f)))
                }
                values.append(1)
            }
        }
        guard n > 0, values.count == n * n * n * 4 else { throw EditError.badLook }
        size = n
        data = values.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// As a .cube file.
    func text(title: String) -> String {
        var lines = ["TITLE \"\(title)\"", "LUT_3D_SIZE \(size)", ""]
        lines.reserveCapacity(size * size * size + 3)
        data.withUnsafeBytes { raw in
            let v = raw.bindMemory(to: Float.self)
            for i in stride(from: 0, to: v.count, by: 4) { lines.append("\(Self.short(v[i])) \(Self.short(v[i + 1])) \(Self.short(v[i + 2]))") }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Five decimals, never "1e-05".
    private static func short(_ value: Float) -> String {
        let n = Int((min(max(value, 0), 1) * 100_000).rounded()), digits = String(n % 100_000)
        return "\(n / 100_000)." + String(repeating: "0", count: 5 - digits.count) + digits
    }
}

/// What the person did to one photo. Neutral values = no change.
struct RawDevelopment: Codable, Hashable, Sendable {
    var kelvin = 0.0
    var tint = 0.0
    var ev = 0.0
    var boost = -1.0
}

enum PhotoRegion: String, Codable, CaseIterable, Sendable {
    case subject = "Subject", background = "Background", sky = "Blue sky", skin = "Skin tones"
    func weight(_ red: Double, _ green: Double, _ blue: Double, height: Double) -> Double {
        func ramp(_ x: Double) -> Double { min(1,max(0,x)) }
        switch self {
        case .subject, .background: return 0
        case .sky:
            return ramp((blue-red-0.025)*6) * ramp((blue-green+0.015)*12)
                * ramp((blue-0.24)*4) * ramp((height-0.2)*3)
        case .skin:
            let cb = 0.5 - 0.169*red - 0.331*green + 0.5*blue
            let cr = 0.5 + 0.5*red - 0.419*green - 0.081*blue
            return ramp((0.105-abs(cb-0.405))*32) * ramp((0.1-abs(cr-0.603))*32)
                * ramp((red-green)*18) * ramp((red-0.1)*8)
        }
    }
}
struct LocalEdit: Codable, Hashable, Sendable {
    var ev = 0.0
    var saturation = 0.0
}
struct ChannelStats: Sendable {
    var bins = Array(repeating: Array(repeating: 0, count: 256), count: 3)
    var bright = 0
    var dark = 0
    var total = 0
    init(_ pixels: [UInt8]) {
        for i in stride(from: 0, to: pixels.count - pixels.count % 4, by: 4) where pixels[i+3] != 0 {
            for c in 0..<3 { bins[c][Int(pixels[i+c])] += 1 }
            if max(pixels[i],pixels[i+1],pixels[i+2]) >= 254 { bright += 1 }
            if max(pixels[i],pixels[i+1],pixels[i+2]) <= 1 { dark += 1 }
            total += 1
        }
    }
}

extension PhotoRecipe {
    mutating func updateColor(_ edit: (inout ImportedColor) -> Void) {
        var c = imported ?? ImportedColor()
        edit(&c)
        imported = c.active || c.values["SplitToningBalance"] != nil || c.values["ColorGradeBlending"] != nil || c.values.keys.contains(where: { $0.hasSuffix("Hue") }) ? c : nil
    }
    func forPaste(raw: Bool) -> Self {
        var r = self
        r.useRaw = raw
        if !raw { r.develop = RawDevelopment() }
        r.trimStart = nil
        r.trimEnd = nil
        r.clip = nil
        r.dropTracks()
        r.regions = [:]
        r.gradients = []
        return r
    }
}

struct PhotoRecipe: Codable, Hashable {
    /// Built-in look name ("Japan_Daylight") or "user:<uuid>" for an imported .cube. nil = no look.
    var look: String?
    /// How much of the look: 0…1.
    var strength = 1.0
    /// EV, −3…+3.
    var exposure = 0.0
    /// −100…+100 each.
    var contrast = 0.0
    var highlights = 0.0
    var shadows = 0.0
    var saturation = 0.0
    var vibrance = 0.0
    var temperature = 0.0
    var tint = 0.0
    /// Per-colour hue / saturation / luminance (Color tab). nil = untouched.
    var imported: ImportedColor?
    var mix: ColorMix?
    /// Develop from the RAW file instead of the camera JPEG.
    var develop = RawDevelopment()
    var regions: [String:LocalEdit] = [:]
    var gradients: [GPGradient] = []
    var useRaw = false
    var whites = 0.0
    var blacks = 0.0
    var clarity = 0.0
    var texture = 0.0
    var sharpen = 0.0
    var noise = 0.0
    var vignette = 0.0
    /// Lifted blacks and softer whites after the look, 0…100 (the Fade of Sony's Creative Look).
    var fade = 0.0
    var dehaze = 0.0
    /// Blur that Sharpen takes back, in pixels of the full-size photo.
    var sharpenRadius = 1.0
    /// 0 = everything is sharpened, 100 = strong edges only.
    var sharpenMasking = 0.0

    var grain: Double {
        get { imported?["GrainAmount"] ?? 0 }
        set {
            var settings = imported ?? ImportedColor()
            if newValue > 0 { settings.values["GrainAmount"] = min(100,newValue) }
            else { settings.values.removeValue(forKey: "GrainAmount") }
            imported = settings.active ? settings : nil
        }
    }

    var hasDetail: Bool {
        [whites, blacks, clarity, texture, sharpen, noise, vignette, fade, dehaze].contains { $0 != 0 }
    }

    /// Video only: the part of the clip to keep, in seconds (nil = from the start / to the end).
    var trimStart: Double?
    var trimEnd: Double?
    /// Mist, streaks, rays and leaks (Effect tab), for photos and clips.
    var lights: [LightEffect] = []
    /// Background blur (Effect tab), for photos and clips.
    var blur: LensBlur?
    /// Photos only: light and fog by distance (Effect tab).
    var depth: DepthLight?
    /// Photos only: the look also darkens what is far and goes easy on skin.
    var lookDepth = false
    /// Photos only: retouched faces.
    var skin: SkinEdit?
    /// Video only: speed, framing and sound.
    var clip: ClipEdit?

    var isNeutral: Bool {
        gradients.isEmpty && regions.isEmpty && (!useRaw || develop == RawDevelopment()) && !hasDetail && imported == nil && look == nil && trimStart == nil && trimEnd == nil && clip == nil && lights.isEmpty && blur == nil && depth == nil && skin == nil && exposure == 0 && contrast == 0 && highlights == 0 && shadows == 0
            && saturation == 0 && vibrance == 0 && temperature == 0 && tint == 0 && (mix?.isNeutral ?? true)
    }

    init() {}

    // Every key is optional when reading, so recipes saved by older versions still open.
    enum CodingKeys: String, CodingKey {
        case develop, regions, gradients
        case whites, blacks, clarity, texture, sharpen, noise, vignette, fade, dehaze, sharpenRadius, sharpenMasking
        case look, strength, exposure, contrast, highlights, shadows, saturation, vibrance, temperature, tint, mix, imported, useRaw, trimStart, trimEnd, clip, lights, blur, depth, lookDepth, skin
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        develop = try c.decodeIfPresent(RawDevelopment.self, forKey: .develop) ?? RawDevelopment()
        gradients = try c.decodeIfPresent([GPGradient].self, forKey: .gradients) ?? []
        regions = try c.decodeIfPresent([String:LocalEdit].self, forKey: .regions) ?? [:]
        whites = try c.decodeIfPresent(Double.self, forKey: .whites) ?? 0
        blacks = try c.decodeIfPresent(Double.self, forKey: .blacks) ?? 0
        clarity = try c.decodeIfPresent(Double.self, forKey: .clarity) ?? 0
        texture = try c.decodeIfPresent(Double.self, forKey: .texture) ?? 0
        sharpen = try c.decodeIfPresent(Double.self, forKey: .sharpen) ?? 0
        noise = try c.decodeIfPresent(Double.self, forKey: .noise) ?? 0
        vignette = try c.decodeIfPresent(Double.self, forKey: .vignette) ?? 0
        fade = try c.decodeIfPresent(Double.self, forKey: .fade) ?? 0
        dehaze = try c.decodeIfPresent(Double.self, forKey: .dehaze) ?? 0
        sharpenRadius = try c.decodeIfPresent(Double.self, forKey: .sharpenRadius) ?? 1
        sharpenMasking = try c.decodeIfPresent(Double.self, forKey: .sharpenMasking) ?? 0
        look = try c.decodeIfPresent(String.self, forKey: .look)
        strength = try c.decodeIfPresent(Double.self, forKey: .strength) ?? 1
        exposure = try c.decodeIfPresent(Double.self, forKey: .exposure) ?? 0
        contrast = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? 0
        highlights = try c.decodeIfPresent(Double.self, forKey: .highlights) ?? 0
        shadows = try c.decodeIfPresent(Double.self, forKey: .shadows) ?? 0
        saturation = try c.decodeIfPresent(Double.self, forKey: .saturation) ?? 0
        vibrance = try c.decodeIfPresent(Double.self, forKey: .vibrance) ?? 0
        temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? 0
        tint = try c.decodeIfPresent(Double.self, forKey: .tint) ?? 0
        imported = try c.decodeIfPresent(ImportedColor.self, forKey: .imported)
        mix = try c.decodeIfPresent(ColorMix.self, forKey: .mix)
        useRaw = try c.decodeIfPresent(Bool.self, forKey: .useRaw) ?? false
        trimStart = try c.decodeIfPresent(Double.self, forKey: .trimStart)
        trimEnd = try c.decodeIfPresent(Double.self, forKey: .trimEnd)
        clip = try c.decodeIfPresent(ClipEdit.self, forKey: .clip)
        lights = try c.decodeIfPresent([LightEffect].self, forKey: .lights) ?? []
        blur = try c.decodeIfPresent(LensBlur.self, forKey: .blur)
        depth = try c.decodeIfPresent(DepthLight.self, forKey: .depth)
        lookDepth = try c.decodeIfPresent(Bool.self, forKey: .lookDepth) ?? false
        skin = try c.decodeIfPresent(SkinEdit.self, forKey: .skin)
    }

    /// What a light follows belongs to its own clip; elsewhere the light stands still.
    mutating func dropTracks() {
        for i in lights.indices { lights[i].track = nil }
        blur?.track = nil
    }

    /// Same adjustments, ignoring which file it is developed from and how a clip is cut.
    func sameLook(as other: PhotoRecipe) -> Bool {
        var a = self, b = other
        a.useRaw = false; b.useRaw = false
        a.trimStart = nil; a.trimEnd = nil; a.clip = nil
        b.trimStart = nil; b.trimEnd = nil; b.clip = nil
        return a == b
    }
}

/// One adjustable value of the recipe: what the setting cells and the ring work on.
enum EditControl: String, CaseIterable, Identifiable {
    case whites, blacks, clarity, texture, sharpen, noise, vignette, grain, fade, dehaze, radius, masking
    case strength, exposure, contrast, highlights, shadows, saturation, vibrance, temperature, tint
    var id: String { rawValue }

    static let basic: [EditControl] = [.exposure, .contrast, .highlights, .shadows, .saturation, .vibrance, .temperature, .tint]
    static let detail: [EditControl] = [.whites, .blacks, .fade, .dehaze, .clarity, .texture, .vignette, .grain]
    static let sharpening: [EditControl] = [.sharpen, .radius, .masking, .noise]

    var symbol: String {
        switch self {
        case .whites: return "circle"
        case .blacks: return "circle.fill"
        case .fade: return "cloud.fog"
        case .dehaze: return "sun.haze"
        case .clarity: return "diamond.lefthalf.filled"
        case .texture: return "circle.grid.3x3.fill"
        case .vignette: return "smallcircle.filled.circle"
        case .grain: return "aqi.medium"
        case .sharpen: return "triangle"
        case .radius: return "circle.dashed"
        case .masking: return "theatermasks"
        case .noise: return "waveform.path"
        case .strength: return "camera.filters"
        case .exposure: return "plusminus.circle"
        case .contrast: return "circle.lefthalf.filled"
        case .highlights: return "sun.max"
        case .shadows: return "moon"
        case .saturation: return "drop.fill"
        case .vibrance: return "drop.halffull"
        case .temperature: return "thermometer.medium"
        case .tint: return "eyedropper.halffull"
        }
    }

    var title: String {
        switch self {
        case .fade: return "Fade"
        case .dehaze: return "Dehaze"
        case .radius: return "Radius"
        case .masking: return "Masking"
        case .whites: return "Whites"
        case .blacks: return "Blacks"
        case .clarity: return "Clarity"
        case .texture: return "Texture"
        case .sharpen: return "Sharpen"
        case .noise: return "Denoise"
        case .vignette: return "Vignette"
        case .grain: return "Grain"
        case .strength: return "Look"
        case .exposure: return "Exp"
        case .contrast: return "Contrast"
        case .highlights: return "Highlights"
        case .shadows: return "Shadows"
        case .saturation: return "Saturation"
        case .vibrance: return "Vibrance"
        case .temperature: return "Temp"
        case .tint: return "Tint"
        }
    }

    var range: ClosedRange<Double> {
        switch self {
        case .grain, .noise, .sharpen, .fade, .masking: return 0...100
        case .radius: return 0.5...3
        case .strength: return 0...1
        case .exposure: return -3...3
        default: return -100...100
        }
    }

    /// One tooth of the ring.
    var step: Double {
        switch self {
        case .strength: return 0.01
        case .exposure, .radius: return 0.1
        default: return 1
        }
    }

    var neutral: Double { self == .strength || self == .radius ? 1 : 0 }

    var keyPath: WritableKeyPath<PhotoRecipe, Double> {
        switch self {
        case .fade: return \.fade
        case .dehaze: return \.dehaze
        case .radius: return \.sharpenRadius
        case .masking: return \.sharpenMasking
        case .whites: return \.whites
        case .blacks: return \.blacks
        case .clarity: return \.clarity
        case .texture: return \.texture
        case .sharpen: return \.sharpen
        case .noise: return \.noise
        case .vignette: return \.vignette
        case .grain: return \.grain
        case .strength: return \.strength
        case .exposure: return \.exposure
        case .contrast: return \.contrast
        case .highlights: return \.highlights
        case .shadows: return \.shadows
        case .saturation: return \.saturation
        case .vibrance: return \.vibrance
        case .temperature: return \.temperature
        case .tint: return \.tint
        }
    }

    func text(_ v: Double) -> String {
        switch self {
        case .strength: return "\(Int((v * 100).rounded()))"
        case .radius: return String(format: "%.1f", v)
        case .exposure: return v == 0 ? "0.0" : String(format: "%+.1f", v)
        default: return v == 0 ? "0" : String(format: "%+.0f", v)
        }
    }
}

// MARK: - Color mixer

/// Hue / saturation / luminance per colour band, −100…+100 each (Lightroom's Color Mixer idea).
/// Applied as a 3D LUT computed once per setting; greys are never touched.
struct ColorMix: Codable, Hashable, Sendable {
    enum Band: Int, CaseIterable, Identifiable {
        case red, orange, yellow, green, aqua, blue, purple, magenta
        var id: Int { rawValue }
        var name: String { ["Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta"][rawValue] }
        /// Centre hue in degrees.
        var hue: Double { [0, 30, 60, 120, 180, 230, 270, 315][rawValue] }
        var color: Color { Color(hue: hue / 360, saturation: 0.85, brightness: 0.95) }
    }
    enum Part: String, CaseIterable, Identifiable {
        case hue = "Hue", saturation = "Saturation", luminance = "Luminance"
        var id: String { rawValue }
    }

    var hue = [Double](repeating: 0, count: 8)
    var saturation = [Double](repeating: 0, count: 8)
    var luminance = [Double](repeating: 0, count: 8)
    /// Not nil = black and white: how bright each colour becomes, −100…+100 (Lightroom's B&W mix).
    var gray: [Double]?

    var isNeutral: Bool { gray == nil && (hue + saturation + luminance).allSatisfy { $0 == 0 } }

    subscript(band: Band, part: Part) -> Double {
        get {
            switch part {
            case .hue: return hue[band.rawValue]
            case .saturation: return saturation[band.rawValue]
            case .luminance: return luminance[band.rawValue]
            }
        }
        set {
            switch part {
            case .hue: hue[band.rawValue] = newValue
            case .saturation: saturation[band.rawValue] = newValue
            case .luminance: luminance[band.rawValue] = newValue
            }
        }
    }

    func changed(_ band: Band) -> Bool {
        if let gray { return gray[band.rawValue] != 0 }
        return hue[band.rawValue] != 0 || saturation[band.rawValue] != 0 || luminance[band.rawValue] != 0
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [ColorMix: LUTCube] = [:]

    static func cube(for mix: ColorMix) -> LUTCube {
        lock.lock()
        if let hit = cache[mix] { lock.unlock(); return hit }
        lock.unlock()
        let c = mix.makeCube(size: 33)
        lock.lock()
        if cache.count > 8 { cache.removeAll() }
        cache[mix] = c
        lock.unlock()
        return c
    }

    /// Weight of each band for a hue: 1 at its centre, fading to 0 at the neighbouring centres.
    static func weights(_ h: Double) -> [Double] {
        let centres = Band.allCases.map(\.hue)
        var w = [Double](repeating: 0, count: 8)
        for i in 0..<8 {
            let prev = centres[(i + 7) % 8], next = centres[(i + 1) % 8], c = centres[i]
            var d = h - c
            if d > 180 { d -= 360 }
            if d < -180 { d += 360 }
            var span = d >= 0 ? next - c : c - prev
            if span <= 0 { span += 360 }
            let x = abs(d) / span
            if x < 1 { w[i] = 0.5 + 0.5 * cos(.pi * x) }
        }
        return w
    }

    func makeCube(size n: Int) -> LUTCube {
        var values = [Float]()
        values.reserveCapacity(n * n * n * 4)
        for bi in 0..<n {
            for gi in 0..<n {
                for ri in 0..<n {
                    let r = Double(ri) / Double(n - 1), g = Double(gi) / Double(n - 1), b = Double(bi) / Double(n - 1)
                    let (o0, o1, o2) = adjust(r, g, b)
                    values += [Float(o0), Float(o1), Float(o2), 1]
                }
            }
        }
        return LUTCube(size: n, data: values.withUnsafeBufferPointer { Data(buffer: $0) })
    }

    /// One colour through the mixer (HSV, effect scaled by how saturated the colour already is).
    func adjust(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let mx = max(r, g, b), mn = min(r, g, b), delta = mx - mn
        guard delta > 0.0001 else { return (r, g, b) }
        var h: Double
        if mx == r { h = 60 * ((g - b) / delta).truncatingRemainder(dividingBy: 6) }
        else if mx == g { h = 60 * ((b - r) / delta + 2) }
        else { h = 60 * ((r - g) / delta + 4) }
        if h < 0 { h += 360 }
        var s = delta / mx
        var v = mx
        let w = Self.weights(h)
        if let gray, gray.count == 8 {
            var amount = 0.0
            for i in 0..<8 { amount += w[i] * gray[i] }
            let y = min(1, max(0, (0.299 * r + 0.587 * g + 0.114 * b) * (1 + amount / 100 * 0.6 * s)))
            return (y, y, y)
        }
        var dh = 0.0, ds = 0.0, dl = 0.0
        for i in 0..<8 where w[i] > 0 {
            dh += w[i] * hue[i]
            ds += w[i] * saturation[i]
            dl += w[i] * luminance[i]
        }
        h += dh * 0.3                       // ±100 = ±30°
        if h < 0 { h += 360 }
        if h >= 360 { h -= 360 }
        s = min(1, max(0, s * (1 + ds / 100)))
        v = min(1, max(0, v * (1 + dl / 100 * 0.6 * s)))
        let c = v * s, x = c * (1 - abs((h / 60).truncatingRemainder(dividingBy: 2) - 1)), m = v - c
        let (r1, g1, b1): (Double, Double, Double)
        switch h {
        case ..<60: (r1, g1, b1) = (c, x, 0)
        case ..<120: (r1, g1, b1) = (x, c, 0)
        case ..<180: (r1, g1, b1) = (0, c, x)
        case ..<240: (r1, g1, b1) = (0, x, c)
        case ..<300: (r1, g1, b1) = (x, 0, c)
        default: (r1, g1, b1) = (c, 0, x)
        }
        return (r1 + m, g1 + m, b1 + m)
    }
}

// MARK: - Looks

/// The built-in looks (bundled .cube files) and the person's own: imported .cube / .xmp files and
/// saved presets, kept in Application Support/Looks.
@MainActor
@Observable
final class LookStore {
    static let shared = LookStore()

    struct BuiltIn: Identifiable, Hashable {
        let id: String
        let strength: Double
        var name: String { id.replacingOccurrences(of: "_", with: " ") }
    }

    struct UserLook: Codable, Identifiable, Hashable {
        var id = UUID()
        var name: String
        var recipe: PhotoRecipe
        /// File name of an imported .cube inside the Looks folder.
        var cubeFile: String?
    }

    static let builtIns: [BuiltIn] = [
        BuiltIn(id: "Neon_Night", strength: 1),
        BuiltIn(id: "Japan_Daylight", strength: 0.75), BuiltIn(id: "HongKong_Neon", strength: 0.65),
        BuiltIn(id: "Euro_Film", strength: 0.70), BuiltIn(id: "Korea_Soft", strength: 0.60),
    ]

    private(set) var user: [UserLook] = []
    let folder: URL
    @ObservationIgnored private var cubes: [String: LUTCube] = [:]
    @ObservationIgnored private var decoding: [String: Task<LUTCube?, Never>] = [:]
    /// Camera looks opened last, newest at the end (166 decoded at once would be 40 MB).
    @ObservationIgnored private var recent: [(id: String, cube: LUTCube)] = []
    /// Camera looks the person marked, in the order they were marked.
    private(set) var favorites: [String]
    private let defaults: UserDefaults
    private static let favoritesKey = "media.looks.favorites"

    init(folder: URL? = nil, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        favorites = (defaults.stringArray(forKey: Self.favoritesKey) ?? []).filter { CameraLooks.look($0) != nil }
        if let folder {
            self.folder = folder
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.folder = support.appendingPathComponent(DemoMode.launched ? "LooksDemo" : "Looks", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: listURL), let list = try? JSONDecoder().decode([UserLook].self, from: data) {
            user = list
        }
    }

    private var listURL: URL { folder.appendingPathComponent("looks.json") }

    func name(of look: String?) -> String {
        guard let look else { return "Original" }
        if let b = Self.builtIns.first(where: { $0.id == look }) { return b.name }
        if let c = CameraLooks.look(look) { return c.name }
        if let u = user.first(where: { "user:\($0.id)" == look }) { return u.name }
        return "Look"
    }

    /// The LUT behind a look id, parsed once (off the main thread) and cached.
    func cube(for look: String?) async -> LUTCube? {
        guard let look else { return nil }
        if let hit = cubes[look] { return hit }
        if let camera = CameraLooks.look(look) { return await cube(of: camera) }
        guard let url = cubeURL(for: look) else { return nil }
        let cube = await Task.detached(priority: .userInitiated) {
            (try? String(contentsOf: url, encoding: .utf8)).flatMap { try? LUTCube(text: $0) }
        }.value
        if let cube { cubes[look] = cube }
        return cube
    }

    private func cube(of look: CameraLook) async -> LUTCube? {
        if let i = recent.firstIndex(where: { $0.id == look.id }) {
            let hit = recent.remove(at: i)
            recent.append(hit)
            return hit.cube
        }
        // Thumbnails and the full preview can request the same block concurrently.
        if let task = decoding[look.id] { return await task.value }
        let task = Task.detached(priority: .userInitiated) { CameraLooks.cube(look) }
        decoding[look.id] = task
        defer { decoding[look.id] = nil }
        guard let cube = await task.value else { return nil }
        recent.removeAll { $0.id == look.id }
        recent.append((look.id, cube))
        if recent.count > 30 { recent.removeFirst() }
        return cube
    }

    func exportCube(_ recipe: PhotoRecipe?) async throws -> LUTCube? {
        guard let r = recipe, r.strength > 0 else { return nil }
        let cube = await cube(for: r.look)
        if r.look?.hasPrefix("cam:") == true && cube == nil { throw EditError.missingCameraLook }
        return cube
    }

    func toggleFavorite(_ id: String) {
        if favorites.contains(id) { favorites.removeAll { $0 == id } } else { favorites.append(id) }
        defaults.set(favorites, forKey: Self.favoritesKey)
    }

    private func cubeURL(for look: String) -> URL? {
        if Self.builtIns.contains(where: { $0.id == look }) {
            return Bundle.main.url(forResource: look, withExtension: "cube")
                ?? Bundle.main.url(forResource: look, withExtension: "cube", subdirectory: "Looks")
        }
        guard let u = user.first(where: { "user:\($0.id)" == look }), let file = u.cubeFile else { return nil }
        return folder.appendingPathComponent(file)
    }

    /// Imports a .cube (a new look) or .xmp (a preset of adjustments). Returns the new entry and, for
    /// XMP, how many settings Geopix could not use.
    func importFile(_ url: URL) async throws -> (UserLook, ignored: Int) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.lowercased()
        let name = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ")
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 0, size <= 16_000_000 else { throw EditError.badLook }
        let data = try Data(contentsOf: url)
        var entry: UserLook
        var ignored = 0
        if ext == "cube" {
            let text = String(decoding: data, as: UTF8.self)
            let cube = try await Task.detached(priority: .userInitiated) { try LUTCube(text: text) }.value
            entry = UserLook(name: name, recipe: PhotoRecipe())
            let file = "\(entry.id).cube"
            try data.write(to: folder.appendingPathComponent(file), options: .atomic)
            entry.cubeFile = file
            entry.recipe.look = "user:\(entry.id)"
            cubes[entry.recipe.look!] = cube
        } else if ext == "xmp" {
            let (recipe, skipped, title) = try XMPPreset.read(data)
            entry = UserLook(name: title ?? name, recipe: recipe)
            ignored = skipped
        } else {
            throw EditError.badLook
        }
        user.append(entry)
        save()
        return (entry, ignored)
    }

    func savePreset(name: String, recipe: PhotoRecipe) -> UserLook {
        var r = recipe
        r.useRaw = false
        r.regions = [:]
        r.gradients = []
        r.trimStart = nil
        r.trimEnd = nil
        r.clip = nil
        r.dropTracks()
        let entry = UserLook(name: name, recipe: r)
        user.append(entry)
        save()
        return entry
    }

    func remove(_ id: UserLook.ID) {
        guard let entry = user.first(where: { $0.id == id }) else { return }
        if let file = entry.cubeFile { try? FileManager.default.removeItem(at: folder.appendingPathComponent(file)) }
        cubes["user:\(id)"] = nil
        user.removeAll { $0.id == id }
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(user) else { return }
        try? data.write(to: listURL, options: .atomic)
    }
}

/// Approximate Adobe's global adjustments in display RGB. Store parameters, never baked pixels.
struct ImportedColor: Codable, Hashable, Sendable {
    struct Point: Codable, Hashable, Sendable {
        let x: Int
        let y: Int
    }
    var curves: [String: [Point]] = [:]
    var values: [String: Double] = [:]
    subscript(_ key: String) -> Double { values[key] ?? 0 }
    var active: Bool {
        !curves.isEmpty || values.contains { k,d in
            if k == "GrainSize" || k == "GrainFrequency" { return false }
            if k.hasPrefix("ColorGrade") || k.hasPrefix("SplitToning") {
                return (k.hasSuffix("Sat") || k.hasSuffix("Saturation") || k.hasSuffix("Lum")) && d != 0
            }
            return d != 0
        }
    }
    static let channels = ["Red", "Green", "Blue"]
    static let zones = ["Shadow", "Midtone", "Highlight", "Global"]
    static let curveKeys = ([""] + channels).map { "ToneCurvePV2012" + $0 }
    static var fields: [String] {
        var result = ["ShadowTint", "GrainAmount", "GrainSize", "GrainFrequency",
                      "SplitToningBalance", "ColorGradeBlending"]
        for c in channels { result += [c + "Hue", c + "Saturation"] }
        for z in zones {
            result += ["ColorGrade" + z + "Lum", "ColorGrade" + z + "Hue", "ColorGrade" + z + "Sat"]
            if z == "Shadow" || z == "Highlight" {
                result += ["SplitToning" + z + "Hue", "SplitToning" + z + "Saturation"]
            }
        }
        return result
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [ImportedColor: LUTCube] = [:]
    func cube() -> LUTCube? {
        guard !curves.isEmpty || values.keys.contains(where: { !$0.hasPrefix("Grain") }) else { return nil }
        Self.lock.lock()
        if let hit = Self.cache[self] { Self.lock.unlock(); return hit }
        Self.lock.unlock()
        let c = bake()
        Self.lock.lock()
        if Self.cache.count >= 6 { Self.cache.removeAll() }
        Self.cache[self] = c
        Self.lock.unlock()
        return c
    }

    private func map(_ x: Double, _ points: [Point]?) -> Double {
        guard let p = points, let first = p.first, let last = p.last else { return x }
        let t = x * 255
        if t <= Double(first.x) { return Double(first.y) / 255 }
        guard let i = p.firstIndex(where: { Double($0.x) >= t }), i > 0 else { return Double(last.y) / 255 }
        let a = p[i-1], b = p[i]
        let f = (t - Double(a.x)) / Double(max(1, b.x - a.x))
        return (Double(a.y) + f * Double(b.y - a.y)) / 255
    }

    typealias RGB = SIMD3<Double>
    func bake() -> LUTCube {
        let n = 33
        let table: [RGB] = (0..<n).map { i in
            let v = map(Double(i) / Double(n-1), curves["ToneCurvePV2012"])
            return RGB(map(v, curves["ToneCurvePV2012Red"]), map(v, curves["ToneCurvePV2012Green"]),
                       map(v, curves["ToneCurvePV2012Blue"]))
        }
        var primaries = [RGB]()
        for (i, c) in Self.channels.enumerated() {
            var p = RGB(repeating: 0)
            let h = self[c+"Hue"] / 200
            p[(i+1)%3] = max(0,h)
            p[(i+2)%3] = max(0,-h)
            p[i] = 1
            let gray = (p.x + p.y + p.z) / 3
            primaries.append((p - gray) * (1 + self[c+"Saturation"]/100))
        }
        let grades: [RGB] = Self.zones.map { z in
            let h = (values["ColorGrade"+z+"Hue"] ?? self["SplitToning"+z+"Hue"]) * .pi / 180
            let s = (values["ColorGrade"+z+"Sat"] ?? self["SplitToning"+z+"Saturation"]) / 400
            let tint = RGB(cos(h),cos(h - 2 * .pi / 3),cos(h + 2 * .pi / 3))
            return tint * s + self["ColorGrade"+z+"Lum"] / 400
        }
        let width = 0.25 + (values["ColorGradeBlending"] ?? 50) / 200
        let center = 0.5 - self["SplitToningBalance"] / 400
        let shadowTint = RGB(0.4,-0.6,0.4) * (self["ShadowTint"]/500)
        var data = [Float]()
        data.reserveCapacity(n*n*n*4)
        for b in table {
            for g in table {
                for r in table {
                    let v = RGB(r.x,g.y,b.z)
                    let mean = (v.x + v.y + v.z) / 3
                    var out = RGB(repeating: mean)
                    for i in 0..<3 { out += primaries[i] * (v[i] - mean) }
                    let y = v.x*0.2126 + v.y*0.7152 + v.z*0.0722
                    let t = min(1,max(0,(y-center)/width * 0.5 + 0.5))
                    let low = (1-t)*(1-t), high = t*t
                    out += grades[0]*low + grades[1]*(1-low-high)
                    out += grades[2]*high + grades[3] + shadowTint*low
                    for i in 0..<3 { data.append(Float(min(1,max(0,out[i])))) }
                    data.append(1)
                }
            }
        }
        return LUTCube(size: n, data: data.withUnsafeBufferPointer { Data(buffer: $0) })
    }
}

enum XMPPreset {
    /// Bookkeeping attributes that are not looks.
    private static let meta: Set<String> = [
        "crs:PresetType", "crs:UUID", "crs:Version", "crs:ProcessVersion", "crs:HasSettings",
        "crs:SupportsAmount", "crs:SupportsColor", "crs:SupportsMonochrome", "crs:SupportsHighDynamicRange",
        "crs:SupportsNormalDynamicRange", "crs:SupportsSceneReferred", "crs:SupportsOutputReferred",
        "crs:CameraModelRestriction", "crs:Copyright", "crs:ContactInfo", "crs:Cluster", "crs:WhiteBalance",
        "crs:ToneCurveName2012", "crs:SharpenDetail", "crs:ShortName", "crs:SortName", "crs:Group", "crs:Description",
    ]

    static func read(_ data: Data) throws -> (PhotoRecipe, ignored: Int, name: String?) {
        guard data.count <= 1_048_576, let xml = String(data: data, encoding: .utf8),
              !data.contains(0), !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY") else { throw EditError.badLook }
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse(), parser.parserError == nil else { throw EditError.badLook }
        let a = reader.attributes
        var used = Set<String>()
        func v(_ k: String, _ limit: Double = 100, _ floor: Double? = nil) -> Double {
            guard let s = a[k], let d = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)), d.isFinite else { return 0 }
            used.insert(k)
            return min(limit, max(floor ?? -limit, d))
        }
        var r = PhotoRecipe()
        if let temp = a["crs:Temperature"], let k = Double(temp), (2000...12000).contains(k) {
            r.develop.kelvin = v("crs:Temperature",12000,2000)
            r.develop.tint = v("crs:Tint",150)
        }
        r.whites = v("crs:Whites2012")
        r.blacks = v("crs:Blacks2012")
        r.clarity = v("crs:Clarity2012")
        r.texture = v("crs:Texture")
        r.sharpen = v("crs:Sharpness", 150, 0) / 1.5
        if a["crs:SharpenRadius"] != nil { r.sharpenRadius = v("crs:SharpenRadius", 3, 0.5) }
        r.sharpenMasking = v("crs:SharpenEdgeMasking", 100, 0)
        r.dehaze = v("crs:Dehaze")
        r.noise = v("crs:LuminanceSmoothing", 100, 0)
        r.vignette = v("crs:PostCropVignetteAmount")
        r.exposure = v("crs:Exposure2012", 3)
        r.contrast = v("crs:Contrast2012")
        r.highlights = v("crs:Highlights2012")
        r.shadows = v("crs:Shadows2012")
        r.saturation = v("crs:Saturation")
        r.vibrance = v("crs:Vibrance")
        r.temperature = v("crs:IncrementalTemperature")
        r.tint = v("crs:IncrementalTint")
        var mix = ColorMix()
        for band in ColorMix.Band.allCases {
            for part in ColorMix.Part.allCases {
                mix[band,part] = v("crs:" + part.rawValue + "Adjustment" + band.name)
            }
        }
        if a["crs:ConvertToGrayscale"]?.lowercased() == "true" {
            used.insert("crs:ConvertToGrayscale")
            mix.gray = ColorMix.Band.allCases.map { v("crs:GrayMixer" + $0.name) }
        }
        if !mix.isNeutral { r.mix = mix }
        var color = ImportedColor()
        for k in ImportedColor.fields where a["crs:"+k] != nil {
            let wheel = k.hasPrefix("ColorGrade") || k.hasPrefix("SplitToning")
            let angle = wheel && k.hasSuffix("Hue")
            let positive = k.hasPrefix("Grain") || (wheel && !k.hasSuffix("Lum") && !k.hasSuffix("Balance"))
            let value = v("crs:"+k, angle ? 360 : 100, positive ? 0 : nil)
            if used.contains("crs:"+k) { color.values[k] = value }
        }
        for k in ImportedColor.curveKeys {
            guard let rows = reader.rows["crs:"+k] else { continue }
            guard (2...256).contains(rows.count) else { throw EditError.badLook }
            var points = [ImportedColor.Point]()
            for row in rows {
                let pair = row.components(separatedBy: ",").compactMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                guard row.filter({ $0 == "," }).count == 1, pair.count == 2,
                      (0...255).contains(pair[0]), (0...255).contains(pair[1]),
                      pair[0] > (points.last?.x ?? -1) else { throw EditError.badLook }
                points.append(.init(x: pair[0], y: pair[1]))
            }
            used.insert("crs:"+k)
            if points.first?.x != 0 || points.last?.x != 255 || points.contains(where: { $0.x != $0.y }) {
                color.curves[k] = points
            }
        }
        if color["GrainAmount"] == 0 { color.values = color.values.filter { !$0.key.hasPrefix("Grain") } }
        if color.active { r.imported = color }
        guard !used.isEmpty else { throw EditError.badLook }
        let ignored = a.filter { k, value in
            k.hasPrefix("crs:") && !used.contains(k) && !meta.contains(k) && value != "0" && value != "False"
        }.count
        return (r, ignored, reader.name)
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var attributes: [String:String] = [:]
        var rows: [String:[String]] = [:]
        var name: String?
        private var depth = 0
        private var seen = false
        private var field = ""
        private var text = ""
        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                    qualifiedName: String?, attributes attrs: [String:String] = [:]) {
            if depth == 0 {
                guard !seen, element == "rdf:Description" else { return }
                seen = true
                attributes = attrs
                depth = 1
                return
            }
            depth += 1
            if depth == 2 {
                field = element
                text = ""
                if ImportedColor.curveKeys.contains(where: { "crs:"+$0 == field }) { rows[field] = [] }
            }
            if depth == 4 && element == "rdf:li" { text = "" }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if depth == 2 || depth == 4 { text += string }
        }
        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            guard depth > 0 else { return }
            defer { depth -= 1 }
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if depth == 4 && element == "rdf:li" {
                if rows.keys.contains(field) { rows[field, default: []].append(t) }
                if field == "crs:Name", name == nil, !t.isEmpty { name = t }
            }
            if depth == 2 {
                if field == "crs:Name" { if name == nil && !t.isEmpty { name = t } }
                else if field.hasPrefix("crs:"), rows[field] == nil { attributes[field] = t }
            }
        }
    }
}

// MARK: - Rendering

/// Core Image pipeline: adjustments first, then the look blended in by its strength.
enum PhotoRenderer {
    static let context = CIContext(options: [.cacheIntermediates: false])
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    /// BT.709 as video players read it. The space CGColorSpace calls itur_709 has another curve:
    /// written with that one, a video comes out brighter than its preview.
    static let video: CGColorSpace = {
        let tags = [kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2,
                    kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2,
                    kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2] as CFDictionary
        return CVImageBufferCreateColorSpaceFromAttachments(tags)?.takeRetainedValue() ?? sRGB
    }()

    /// The picture to edit. `maxPixels` nil = full size (Export). RAW goes through Apple's RAW engine;
    /// Refuse unsupported RAW files instead of silently exporting an embedded thumbnail.
    static func source(_ url: URL, raw: Bool, maxPixels: Int?, develop: RawDevelopment = RawDevelopment()) -> CIImage? {
        if raw {
            guard let filter = CIRAWFilter(imageURL: url) else { return nil }
            if develop.kelvin > 0 {
                filter.neutralTemperature = Float(min(12000,max(2000,develop.kelvin)))
                filter.neutralTint = Float(min(150,max(-150,develop.tint)))
            }
            if develop.ev != 0 { filter.exposure += Float(min(3,max(-3,develop.ev))) }
            if develop.boost >= 0 { filter.boostAmount = Float(min(1,develop.boost)) }
            if let maxPixels {
                let native = filter.nativeSize
                let long = max(native.width, native.height)
                if long > 0 { filter.scaleFactor = Float(min(1, CGFloat(maxPixels) / long)) }
            }
            if let image = filter.outputImage, !image.extent.isEmpty, !image.extent.isInfinite { return image }
            return nil
        }
        if let maxPixels {
            // A photo that is not made smaller is read exactly like in Export: on the owner's iPhone a 2000 pixel
            // PNG came out black with an effect through the thumbnail, and right through Export.
            let long = longSide(url, raw: false)
            if long > 0, long <= CGFloat(maxPixels),
               let whole = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) {
                // The editor draws the same photo again and again: decode it only once there.
                if maxPixels > 1600 { return whole }
                let space = whole.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? sRGB
                if let pixels = context.createCGImage(whole, from: whole.extent, format: .RGBA8, colorSpace: space) {
                    return CIImage(cgImage: pixels)
                }
            }
            return MediaLibrary.downsample(url, maxPixels: maxPixels)?.cgImage.map { CIImage(cgImage: $0) }
        }
        return CIImage(contentsOf: url, options: [.applyOrientationProperty: true])
    }

    /// Haze is light added on top of the scene, most where even the darkest channel is bright. Plus takes
    /// that light away there and stretches what is left; minus lays a thin veil over the picture.
    private static func dehazed(_ input: CIImage, _ amount: Double) -> CIImage {
        let rect = input.extent
        if amount < 0 {
            let keep = 1 + amount * 0.3
            let veil = -amount * 0.3 * 0.6
            return scaled(input, keep, veil)
        }
        let haze = 0.25 * amount
        let clear = scaled(input, 1 / (1 - haze), -haze / (1 - haze))
            .applyingFilter("CIColorClamp", parameters: ["inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
                                                         "inputMaxComponents": CIVector(x: 8, y: 8, z: 8, w: 1)])
        let dark = input.applyingFilter("CIMinimumComponent").clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": max(rect.width, rect.height) / 40]).cropped(to: rect)
        return clear.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: input, "inputMaskImage": dark])
    }

    /// Every channel times `gain` plus `bias`, in linear light.
    private static func scaled(_ input: CIImage, _ gain: Double, _ bias: Double) -> CIImage {
        input.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: gain, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: gain, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: gain, w: 0), "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0),
        ])
    }

    /// Where black and white end up with Fade, in display values.
    static func fadeEnds(_ fade: Double) -> (low: Double, high: Double) {
        let f = min(100, max(0, fade)) / 100
        return (0.16 * f, 1 - 0.04 * f)
    }

    /// Size of a preview against its full-size photo, 0…1.
    static func shrink(_ preview: CIImage, of url: URL, raw: Bool) -> CGFloat {
        let full = longSide(url, raw: raw)
        return full > 0 ? min(1, max(preview.extent.width, preview.extent.height) / full) : 1
    }

    /// Longest side of the full-size photo in pixels, 0 when the file does not say.
    static func longSide(_ url: URL, raw: Bool) -> CGFloat {
        if raw, let size = CIRAWFilter(imageURL: url)?.nativeSize { return max(size.width, size.height) }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return 0 }
        return CGFloat(max(p[kCGImagePropertyPixelWidth] as? Int ?? 0, p[kCGImagePropertyPixelHeight] as? Int ?? 0))
    }

    private static func detail(_ r: PhotoRecipe, _ input: CIImage, shrink: CGFloat) -> CIImage {
        let rect = input.extent
        let scale = max(rect.width,rect.height) / 1600
        var result = input
        if r.dehaze != 0 { result = dehazed(result, r.dehaze / 100) }
        if r.noise > 0 {
            result = result.clampedToExtent().applyingFilter("CINoiseReduction", parameters: [
                "inputNoiseLevel": r.noise * 0.0006, "inputSharpness": 0.0
            ]).cropped(to: rect)
        }
        if r.whites != 0 || r.blacks != 0 {
            result = result.applyingFilter("CIToneCurve", parameters: [
                "inputPoint0": CIVector(x: 0, y: max(0,r.blacks) * 0.0006),
                "inputPoint1": CIVector(x: 0.25, y: 0.25 + r.blacks * 0.0013),
                "inputPoint2": CIVector(x: 0.5, y: 0.5),
                "inputPoint3": CIVector(x: 0.75, y: 0.75 + r.whites * 0.0013),
                "inputPoint4": CIVector(x: 1, y: 1 + min(0,r.whites) * 0.0006)
            ])
        }
        for (amount, radius) in [(r.texture, 1.6), (r.clarity, 14.0)] where amount != 0 {
            let pixels = max(0.5, CGFloat(radius) * scale)
            let padded = result.clampedToExtent()
            if amount > 0 {
                result = padded.applyingFilter("CIUnsharpMask", parameters: [
                    "inputRadius": pixels, "inputIntensity": amount / 100
                ]).cropped(to: rect)
            } else {
                let soft = padded.applyingFilter("CIGaussianBlur", parameters: ["inputRadius": pixels]).cropped(to: rect)
                result = result.applyingFilter("CIDissolveTransition", parameters: [
                    kCIInputTargetImageKey: soft, kCIInputTimeKey: -amount / 200
                ])
            }
        }
        if r.sharpen > 0 {
            result = Deconvolution.apply(to: result, amount: r.sharpen / 100,
                                         radius: r.sharpenRadius * Double(shrink), masking: r.sharpenMasking / 100)
        }
        return result
    }

    /// `shrink`: size of `input` against the full-size photo, so that a preview sharpens like the export.
    static func apply(_ r: PhotoRecipe, to input: CIImage, cube: LUTCube?, photo: Bool = true, overlay: PhotoRegion? = nil, gradientOverlay: UUID? = nil,
                      shrink: CGFloat = 1, moment: LightMoment = LightMoment()) -> CIImage {
        var image = input
        // On the untouched picture, so the faces are measured once and every other setting stays quick.
        if photo, let skin = r.skin { image = SkinRenderer.apply(skin, to: image) }
        if r.exposure != 0 {
            image = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: r.exposure])
        }
        if r.highlights != 0 || r.shadows != 0 {
            // Core Image can only pull highlights down (1 = unchanged); a + value lifts the midtones a bit instead.
            image = image.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputHighlightAmount": min(1, 1 + r.highlights / 100),
                "inputShadowAmount": r.shadows / 100,
            ])
            if r.highlights > 0 {
                image = image.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1 - r.highlights / 400])
            }
        }
        if r.contrast != 0 || r.saturation != 0 {
            image = image.applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: 1 + r.contrast / 250,
                kCIInputSaturationKey: max(0, 1 + r.saturation / 100),
            ])
        }
        if r.vibrance != 0 {
            image = image.applyingFilter("CIVibrance", parameters: ["inputAmount": r.vibrance / 100])
        }
        if r.temperature != 0 || r.tint != 0 {
            // A higher source neutral makes the picture warmer; tint + = magenta.
            image = image.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500 + r.temperature * 35, y: r.tint),
                "inputTargetNeutral": CIVector(x: 6500, y: 0),
            ])
        }
        if photo && r.hasDetail { image = detail(r, image, shrink: shrink) }
        if let blur = r.blur, let map = photo ? DepthFinder.map(of: input) : moment.depth?.map(of: input, at: moment.time) {
            let spot = blur.focus(at: moment.time), rect = input.extent
            let focus = moment.place?(spot) ?? CGPoint(x: rect.minX + spot.x * rect.width, y: rect.minY + (1 - spot.y) * rect.height)
            image = LensBlurRenderer.apply(blur, map, focus: focus, to: image, long: photo ? 1600 : 960)
        }
        if photo, let depth = r.depth, !depth.isIdle, let map = DepthFinder.map(of: input) {
            image = DepthLightRenderer.apply(depth, map, to: image)
        }
        // Light of the scene and the lens, so before the colours of the look.
        if !r.lights.isEmpty { image = LightRenderer.apply(r.lights, to: image, moment: moment) }
        if let mix = r.mix, !mix.isNeutral {
            let c = ColorMix.cube(for: mix)
            image = image.applyingFilter("CIColorCubeWithColorSpace", parameters: [
                "inputCubeDimension": c.size, "inputCubeData": c.data, "inputColorSpace": sRGB,
            ])
        }
        if let c = r.imported?.cube() {
            image = image.applyingFilter("CIColorCubeWithColorSpace", parameters: [
                "inputCubeDimension": c.size, "inputCubeData": c.data, "inputColorSpace": sRGB,
            ])
        }
        if let cube, r.strength > 0 {
            let map = photo && r.lookDepth ? DepthFinder.map(of: input) : nil
            var looked = (map.map { DepthLightRenderer.apply(.look, $0, to: image) } ?? image).applyingFilter("CIColorCubeWithColorSpace", parameters: [
                "inputCubeDimension": cube.size, "inputCubeData": cube.data, "inputColorSpace": sRGB,
            ])
            if map != nil, let skin = SkinFinder.mask(of: input) {
                // Skin takes half of the look.
                let half = looked.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: image, kCIInputTimeKey: 0.5])
                looked = half.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: looked, kCIInputMaskImageKey: skin])
            }
            image = r.strength >= 1 ? looked : image.applyingFilter("CIDissolveTransition", parameters: [
                kCIInputTargetImageKey: looked, kCIInputTimeKey: r.strength,
            ])
        }
        if photo && r.fade > 0 {
            // Two points per side are enough for a straight line from the new black to the new white.
            let ends = fadeEnds(r.fade)
            let line = [Float(ends.low), Float(ends.high)]
            var values = [Float]()
            for b in line { for g in line { for red in line { values += [red, g, b, 1] } } }
            image = image.applyingFilter("CIColorCubeWithColorSpace", parameters: [
                "inputCubeDimension": 2, "inputCubeData": values.withUnsafeBufferPointer { Data(buffer: $0) }, "inputColorSpace": sRGB,
            ])
        }
        if photo {
            if !r.regions.isEmpty { image = localized(r, source: input, image: image) }
            for layer in r.gradients { image = layer.apply(image.cropped(to:input.extent),shrink:shrink) }
        }
        if photo && r.vignette != 0 {
            let rect = input.extent
            let radius = hypot(rect.width,rect.height) / 2
            if let mask = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: rect.midX, y: rect.midY),
                "inputRadius0": radius * 0.32, "inputRadius1": radius,
                "inputColor0": CIColor(red: 0, green: 0, blue: 0),
                "inputColor1": CIColor(red: 1, green: 1, blue: 1)
            ])?.outputImage {
                let edge = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: r.vignette / 60])
                image = edge.applyingFilter("CIBlendWithMask", parameters: [
                    kCIInputBackgroundImageKey: image, "inputMaskImage": mask.cropped(to: rect)
                ])
            }
        }
        if photo, let settings = r.imported, settings["GrainAmount"] > 0,
           let noise = CIFilter(name: "CIRandomGenerator")?.outputImage {
            let size = CGFloat(settings.values["GrainSize"] ?? 25)
            let scale = max(1, max(input.extent.width,input.extent.height) / 3000 * (1 + size / 25))
            let amount = CGFloat(settings["GrainAmount"]) / 100
            let roughness = CGFloat(settings.values["GrainFrequency"] ?? 50) / 100
            let weight = amount * (0.07 + 0.13 * roughness)
            let gray = CIVector(x: weight, y: 0, z: 0, w: 0)
            let grain = noise.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                .cropped(to: input.extent)
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": gray, "inputGVector": gray, "inputBVector": gray,
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                    "inputBiasVector": CIVector(x: 0.5-weight/2, y: 0.5-weight/2, z: 0.5-weight/2, w: 1)
                ])
            image = grain.applyingFilter("CIOverlayBlendMode", parameters: [kCIInputBackgroundImageKey: image])
        }
        if photo, overlay != nil || gradientOverlay != nil {
            let previewMask = overlay.flatMap { regionMask($0,in:input) } ??
                r.gradients.first { $0.id == gradientOverlay && $0.enabled }?.mask(input.extent)
            if let previewMask {
                let red = CIImage(color:CIColor(red:1,green:0,blue:0,alpha:0.48))
                    .cropped(to:input.extent).composited(over:image)
                image = red.applyingFilter("CIBlendWithMask",parameters:[
                    kCIInputBackgroundImageKey:image,"inputMaskImage":previewMask])
            }
        }
        return image.cropped(to: input.extent)
    }

    static func cgImage(_ image: CIImage) -> CGImage? {
        context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: sRGB)
    }
}

extension PhotoRenderer {
    /// Values (RGBA, top row first) as a picture over `rect`: numbers, not colours.
    static func numbers(_ values: [Float], _ w: Int, _ h: Int, over rect: CGRect) -> CIImage? {
        guard let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB),
              let data = CGDataProvider(data: values.withUnsafeBufferPointer { Data(buffer: $0) } as CFData),
              let cg = CGImage(width: w, height: h, bitsPerComponent: 32, bitsPerPixel: 128, bytesPerRow: w * 16, space: space,
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                                                        | CGBitmapInfo.floatComponents.rawValue),
                               provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        return CIImage(cgImage: cg, options: [.colorSpace: NSNull()]).clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: rect.width / CGFloat(w), y: rect.height / CGFloat(h))
                .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY)))
            .cropped(to: rect)
    }

    // Core Image bitmap rows start at the bottom. Keep the mask in that coordinate system.
    static func sample(_ input: CIImage, limit: Int) -> (CIImage, Int, Int, [UInt8]) {
        let rect = input.extent
        let scale = min(1,CGFloat(limit)/max(1,rect.width,rect.height))
        let w = max(1,Int(rect.width*scale)), h = max(1,Int(rect.height*scale))
        let resized = input.transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
            .transformed(by: CGAffineTransform(scaleX: CGFloat(w)/rect.width,y: CGFloat(h)/rect.height))
        var bytes = [UInt8](repeating: 0,count: w*h*4)
        bytes.withUnsafeMutableBytes { buffer in
            context.render(resized, toBitmap: buffer.baseAddress!, rowBytes: w*4,
                           bounds: CGRect(x: 0,y: 0,width: w,height: h), format: .RGBA8, colorSpace: sRGB)
        }
        return (resized,w,h,bytes)
    }

    private static let masks: NSCache<CIImage,CIImage> = {
        let store = NSCache<CIImage,CIImage>()
        store.countLimit = 2
        return store
    }()
    static func regionMask(_ region: PhotoRegion, in input: CIImage) -> CIImage? {
        let rect = input.extent
        let mask: CIImage
        if region == .background {
            return regionMask(.subject,in:input)?.applyingFilter("CIColorInvert").cropped(to:rect)
        }
        if region == .subject {
            if let hit = masks.object(forKey: input) { return hit }
            let (small,w,h,_) = sample(input,limit: 1024)
            guard let photo = cgImage(small.cropped(to: CGRect(x: 0,y: 0,width: w,height: h))) else { return nil }
            let request = VNGenerateForegroundInstanceMaskRequest()
            let handler = VNImageRequestHandler(cgImage: photo, options: [:])
            do {
                try handler.perform([request])
                guard let result = request.results?.first, !result.allInstances.isEmpty else { return nil }
                let pixels = try result.generateScaledMaskForImage(forInstances: result.allInstances, from: handler)
                mask = CIImage(cvPixelBuffer: pixels, options: [.colorSpace: NSNull()])
            } catch { return nil }
        } else {
            let (_,w,h,bytes) = sample(input,limit: 640)
            var plane = [UInt8](repeating: 0,count: w*h)
            for i in plane.indices {
                let value = region.weight(Double(bytes[i*4])/255, Double(bytes[i*4+1])/255,
                                          Double(bytes[i*4+2])/255, height: Double(i/w)/Double(h))
                plane[i] = UInt8(value * 255)
            }
            mask = CIImage(bitmapData: Data(plane), bytesPerRow: w, size: CGSize(width: w,height: h),
                           format: .L8, colorSpace: nil)
        }
        let fitted = mask.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: ["inputRadius": 1.4])
            .cropped(to: mask.extent)
            .transformed(by: CGAffineTransform(scaleX: rect.width/mask.extent.width, y: rect.height/mask.extent.height))
            .transformed(by: CGAffineTransform(translationX: rect.minX,y: rect.minY)).cropped(to: rect)
        if region == .subject { masks.setObject(fitted,forKey: input) }
        return fitted
    }

    static func localized(_ recipe: PhotoRecipe, source: CIImage, image: CIImage) -> CIImage {
        var output = image
        for region in PhotoRegion.allCases {
            guard let adjustment = recipe.regions[region.rawValue],
                  let mask = regionMask(region,in: source) else { continue }
            let adjusted = output.applyingFilter("CIExposureAdjust",parameters: [kCIInputEVKey: adjustment.ev])
                .applyingFilter("CIColorControls",parameters: [kCIInputSaturationKey: 1+adjustment.saturation/100])
            output = adjusted.applyingFilter("CIBlendWithMask",parameters: [
                kCIInputBackgroundImageKey: output, "inputMaskImage": mask])
        }
        return output
    }
}

// MARK: - Export

struct ExportOptions: Equatable, Sendable {
    enum Size: String, CaseIterable, Identifiable {
        case full = "Full", auto = "Auto 4:5 / 16:9", facebook = "Facebook 2048", instagram = "Instagram 4:5",
             square = "Square", story = "Story 9:16", wide = "16:9", instagramWide = "Instagram 1.91:1"
        var id: String { rawValue }
        /// Target box in pixels for a photo of `photo` size (nil = keep size). Auto: portrait and
        /// square photos get 4:5, landscape ones 16:9.
        func box(for photo: CGSize) -> CGSize? {
            switch self {
            case .full: return nil
            case .auto: return photo.width > photo.height * 1.05 ? CGSize(width: 1920, height: 1080) : CGSize(width: 1080, height: 1350)
            case .facebook: return CGSize(width: 2048, height: 2048)
            case .instagram: return CGSize(width: 1080, height: 1350)
            case .square: return CGSize(width: 1080, height: 1080)
            case .story: return CGSize(width: 1080, height: 1920)
            case .wide: return CGSize(width: 1920, height: 1080)
            case .instagramWide: return CGSize(width: 1080, height: 566)
            }
        }
        /// Fixed shape that Fill crops to.
        var hasShape: Bool { self != .full && self != .facebook }
    }
    enum Format: String, CaseIterable { case jpeg = "JPEG", heif = "HEIF" }

    var size = Size.full
    var fill = false
    var format = Format.jpeg
    var removeLocation = true
    /// Border / 3D card and signature (none by default).
    var frame = FrameOptions()

    private static let key = "media.export"

    /// The last used size, shape and format; the frame has its own store.
    static func saved() -> ExportOptions {
        var o = ExportOptions()
        guard let d = UserDefaults.standard.dictionary(forKey: key) else { return o }
        o.size = (d["size"] as? String).flatMap(Size.init(rawValue:)) ?? o.size
        o.format = (d["format"] as? String).flatMap(Format.init(rawValue:)) ?? o.format
        o.fill = d["fill"] as? Bool ?? o.fill
        o.removeLocation = d["removeLocation"] as? Bool ?? o.removeLocation
        return o
    }

    func save() {
        UserDefaults.standard.set(["size": size.rawValue, "format": format.rawValue, "fill": fill,
                                   "removeLocation": removeLocation] as [String: Any], forKey: Self.key)
    }
}

enum PhotoExporter {
    /// Fits (or, for a fixed shape, crops to fill) the target box. Never enlarges.
    static func resize(_ image: CIImage, _ options: ExportOptions) -> CIImage {
        guard let box = options.size.box(for: image.extent.size) else { return image }
        var img = image
        let e = img.extent
        if options.fill, options.size.hasShape {
            let target = box.width / box.height
            var crop = e
            if e.width / e.height > target {
                crop.size.width = e.height * target
                crop.origin.x = e.midX - crop.width / 2
            } else {
                crop.size.height = e.width / target
                crop.origin.y = e.midY - crop.height / 2
            }
            img = img.cropped(to: crop.integral).transformed(by: CGAffineTransform(translationX: -crop.integral.minX, y: -crop.integral.minY))
        }
        let ex = img.extent
        let scale = min(1, box.width / ex.width, box.height / ex.height)
        guard scale < 1 else { return img }
        return img.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1.0])
            .cropped(to: CGRect(x: 0, y: 0, width: (ex.width * scale).rounded(.down), height: (ex.height * scale).rounded(.down)))
    }

    /// Renders the edit at full quality into `dest`, copying the camera's EXIF (orientation reset,
    /// location removed unless asked to keep it).
    static func write(source: URL, raw: Bool, metadataFrom: URL, recipe: PhotoRecipe, cube: LUTCube?,
                                  options: ExportOptions, to dest: URL) throws {
        guard let input = PhotoRenderer.source(source, raw: raw, maxPixels: nil, develop: recipe.develop) else { throw EditError.unreadable }
        if recipe.regions[PhotoRegion.subject.rawValue] != nil || recipe.regions[PhotoRegion.background.rawValue] != nil,
           PhotoRenderer.regionMask(.subject, in: input) == nil { throw EditError.missingSubject }
        // With a frame the photo is only fitted (the frame gives the shape), then the framed
        // picture is fitted to the chosen size.
        var photoOptions = options
        if options.frame.style != .none { photoOptions.fill = false }
        let edited = resize(PhotoRenderer.apply(recipe, to: input, cube: cube), photoOptions)
        let normalized = edited.transformed(by: CGAffineTransform(translationX: -edited.extent.minX, y: -edited.extent.minY))
        guard var cg = PhotoRenderer.cgImage(normalized) else { throw EditError.export }
        if options.frame.isActive {
            let info = SignatureInfo.read(metadataFrom)
            let logo = options.frame.mark == .logo ? FrameOptions.loadLogo() : nil
            let shape = options.size.hasShape ? options.size.box(for: CGSize(width: cg.width, height: cg.height)) : nil
            guard let framed = FrameRenderer.compose(cg, options: options.frame, info: info, logo: logo, shape: shape) else { throw EditError.export }
            cg = framed
            if options.size != .full {
                var fit = options
                fit.fill = false
                let scaled = resize(CIImage(cgImage: framed), fit)
                if scaled.extent.size != CGSize(width: framed.width, height: framed.height),
                   let small = PhotoRenderer.cgImage(scaled.transformed(by: CGAffineTransform(translationX: -scaled.extent.minX, y: -scaled.extent.minY))) {
                    cg = small
                }
            }
        }
        // UIKit frame composition may choose a different output profile.
        if options.frame.isActive, !(cg.colorSpace.map { CFEqual($0, PhotoRenderer.sRGB) } ?? false) {
            guard let converted = PhotoRenderer.cgImage(CIImage(cgImage: cg)) else { throw EditError.export }
            cg = converted
        }
        let type = options.format == .heif ? UTType.heic : UTType.jpeg
        guard let out = CGImageDestinationCreateWithURL(dest as CFURL, type.identifier as CFString, 1, nil) else { throw EditError.export }
        var props: [CFString: Any] = [:]
        if let src = CGImageSourceCreateWithURL(metadataFrom as CFURL, nil),
           let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            for key in [kCGImagePropertyExifDictionary, kCGImagePropertyTIFFDictionary, kCGImagePropertyExifAuxDictionary,
                        kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] {
                if let v = p[key] { props[key] = v }
            }
        }
        if options.removeLocation { props[kCGImagePropertyGPSDictionary] = nil }
        if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            tiff[kCGImagePropertyTIFFSoftware] = "Geopix"
            props[kCGImagePropertyTIFFDictionary] = tiff
        }
        do {
            var exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
            exif[kCGImagePropertyExifColorSpace] = 1 // sRGB, independent of the camera's original EXIF
            exif[kCGImagePropertyExifPixelXDimension] = cg.width
            exif[kCGImagePropertyExifPixelYDimension] = cg.height
            props[kCGImagePropertyExifDictionary] = exif
        }
        props[kCGImagePropertyOrientation] = 1
        props[kCGImageDestinationLossyCompressionQuality] = 0.92
        CGImageDestinationAddImage(out, cg, props as CFDictionary)
        guard CGImageDestinationFinalize(out) else { throw EditError.export }
    }
}

// MARK: - Library

extension MediaLibrary {
    /// Stores (or clears) the edit of a shot. The camera's files are not touched.
    func setEdit(_ recipe: PhotoRecipe?, for id: MediaShot.ID) {
        updateShot(id) { $0.edit = (recipe?.isNeutral ?? true) && recipe?.useRaw != true ? nil : recipe }
    }

    /// Renders the edit into a file for Photos; the library keeps only the original and its recipe.
    func exportEdit(of shot: MediaShot, recipe: PhotoRecipe, options: ExportOptions) async throws -> URL {
        let raw = recipe.useRaw ? shot.files.first(where: \.isRaw) : nil
        guard let file = raw ?? shot.previewFile else { throw EditError.unreadable }
        let source = url(of: file)
        let metadata = url(of: shot.files.first { !$0.isRaw } ?? file)
        let cube = try await LookStore.shared.exportCube(recipe)
        let ext = options.format == .heif ? "HEIC" : "JPG"
        let out = try Self.exportFile("\(shot.title)_GPX.\(ext)")
        try await Task.detached(priority: .userInitiated) {
            try autoreleasepool {
                try PhotoExporter.write(source: source, raw: raw != nil, metadataFrom: metadata, recipe: recipe, cube: cube,
                                        options: options, to: out)
            }
        }.value
        return out
    }

    /// Give each job its own temporary directory so a new export cannot unlink a pending save.
    nonisolated static func exportFile(_ name: String) throws -> URL {
        let all = FileManager.default.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true)
        // Films are large: what was made hours ago is saved or given up.
        for old in (try? FileManager.default.contentsOfDirectory(at: all, includingPropertiesForKeys: [.creationDateKey])) ?? [] {
            let made = (try? old.resourceValues(forKeys: [.creationDateKey]))?.creationDate
            if let made, made < Date(timeIntervalSinceNow: -6 * 3600) { try? FileManager.default.removeItem(at: old) }
        }
        let exports = all.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        return exports.appendingPathComponent(name)
    }
}
