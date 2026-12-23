import CoreImage
import Observation
import UIKit

/// The look on the live picture in Video mode: S-Log3 → Rec.709 first (when the camera records log),
/// then one of the Media looks or an imported .cube at a chosen level. Preview on the phone only:
/// nothing here reaches the camera or its recording.
@MainActor
@Observable
final class LiveLUT {
    /// The picture is S-Log3 and is shown converted to Rec.709.
    var log = false { didSet { if log != oldValue { rebuild() } } }
    private(set) var look: String?
    /// Strength of the look in percent.
    private(set) var level: Int
    /// Small pictures of the current scene through each look, for the strip ("" = no look).
    private(set) var thumbs: [String: UIImage] = [:]

    /// Log conversion and look baked together; nil = show the camera's picture as it is.
    @ObservationIgnored private(set) var cube: LUTCube?
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var thumbCubes: [String: LUTCube] = [:]
    @ObservationIgnored private var lastProfile: String?

    static let levels = Array(stride(from: 0, through: 100, by: 5))
    private static let lookKey = "live.lut.look", levelKey = "live.lut.level"

    init() {
        look = UserDefaults.standard.string(forKey: Self.lookKey)
        level = UserDefaults.standard.object(forKey: Self.levelKey) == nil ? 70 : UserDefaults.standard.integer(forKey: Self.levelKey)
        if look != nil { rebuild() }
    }

    var isActive: Bool { log || look != nil }

    /// "709 + Euro", for the badge on the picture; nil when the picture is untouched.
    var label: String? {
        let parts = [log ? "709" : nil, look.map(Self.shortName)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " + ")
    }

    static func shortName(_ look: String) -> String {
        switch look {
        case "Japan_Daylight": return "Japan"
        case "HongKong_Neon": return "Neon"
        case "Euro_Film": return "Euro"
        case "Korea_Soft": return "Korea"
        default: return LookStore.shared.name(of: look)
        }
    }

    /// Choosing a look starts at its own strength (an imported LUT at 100 %).
    func choose(_ id: String?) {
        look = id
        if let id { level = LookStore.builtIns.first { $0.id == id }.map { Int(($0.strength * 100).rounded()) } ?? 100 }
        save()
        rebuild()
    }

    func setLevel(_ value: Int) {
        level = min(max(value, 0), 100)
        save()
        rebuild()
    }

    /// The camera's Picture Profile changed: PP8 and PP9 are S-Log3 by default, so the conversion
    /// follows them. A profile that stays the same never overrides the person's own LOG choice.
    func cameraProfile(_ name: String) {
        guard name != lastProfile else { return }
        lastProfile = name
        log = name == "PP8" || name == "PP9"
    }

    private func save() {
        UserDefaults.standard.set(look, forKey: Self.lookKey)
        UserDefaults.standard.set(level, forKey: Self.levelKey)
    }

    private func rebuild() {
        job?.cancel()
        thumbCubes = [:]
        let (isLog, id, amount) = (log, look, Double(level) / 100)
        job = Task { [weak self] in
            let made = await Self.make(log: isLog, look: id, amount: amount)
            guard !Task.isCancelled else { return }
            self?.cube = made
        }
    }

    private static func make(log: Bool, look: String?, amount: Double) async -> LUTCube? {
        let source = await LookStore.shared.cube(for: look)
        return await Task.detached(priority: .userInitiated) { LiveLUTMath.bake(log: log, look: source, amount: amount) }.value
    }

    /// Redraws the strip's small pictures from the newest live frame.
    func refreshThumbs(from frame: CGImage, looks: [String]) async {
        guard let small = await Task.detached(priority: .utility, operation: { LiveLUTMath.shrink(frame, width: 120) }).value else { return }
        for id in [""] + looks {
            let isLog = log
            if thumbCubes[id] == nil, isLog || !id.isEmpty {
                let amount = LookStore.builtIns.first { $0.id == id }?.strength ?? 1
                let made = await Self.make(log: isLog, look: id.isEmpty ? nil : id, amount: amount)
                guard !Task.isCancelled, isLog == log else { return }
                thumbCubes[id] = made
            }
            let cube = thumbCubes[id]
            let image = await Task.detached(priority: .utility) { cube.map { LiveLUTMath.apply($0, to: small) } ?? small }.value
            guard !Task.isCancelled else { return }
            if let image { thumbs[id] = UIImage(cgImage: image) }
        }
    }
}

/// Colour maths behind the live look (pure, unit-tested).
enum LiveLUTMath {
    /// S-Log3 code value (0…1) to scene reflection, 0.18 = mid grey (Sony's published formula).
    static func linear(sLog3 x: Double) -> Double {
        x >= 171.2102946929 / 1023
            ? pow(10, (x * 1023 - 420) / 261.5) * (0.18 + 0.01) - 0.01
            : (x * 1023 - 95) * 0.01125 / (171.2102946929 - 95)
    }

    /// Scene reflection to a Rec.709 signal, with highlights above 80 % rolled off instead of clipped.
    static func rec709(linear x: Double) -> Double {
        let v = x < 0.018 ? 4.5 * max(x, 0) : 1.099 * pow(x, 0.45) - 0.099
        let knee = 0.8
        return v <= knee ? v : knee + (1 - knee) * (1 - exp(-(v - knee) / (1 - knee)))
    }

    /// S-Gamut3.Cine to Rec.709 primaries (both D65; each row adds up to 1, so greys stay grey).
    static let gamut: [[Double]] = [[1.6269474, -0.5401385, -0.0868089],
                                    [-0.1785155, 1.4179409, -0.2394254],
                                    [-0.0444361, -0.1959199, 1.2403560]]

    static func rec709(sLog3 c: SIMD3<Double>) -> SIMD3<Double> {
        let l = SIMD3(linear(sLog3: c.x), linear(sLog3: c.y), linear(sLog3: c.z))
        var out = SIMD3<Double>()
        for i in 0..<3 { out[i] = rec709(linear: gamut[i][0] * l.x + gamut[i][1] * l.y + gamut[i][2] * l.z) }
        return out
    }

    /// One 33-point cube: log conversion, then `amount` of the look. nil when there is nothing to do.
    static func bake(log: Bool, look: LUTCube?, amount: Double) -> LUTCube? {
        guard log || (look != nil && amount > 0) else { return nil }
        let n = 33
        var out: [Float] = []
        out.reserveCapacity(n * n * n * 4)
        let table: [Float] = look.map { l in l.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) } } ?? []
        let size = look?.size ?? 0
        let step = 1 / Double(n - 1)
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    var c = SIMD3(Double(r) * step, Double(g) * step, Double(b) * step)
                    if log { c = rec709(sLog3: c) }
                    if size > 0, amount > 0 {
                        let l = sample(table, size: size, c)
                        c += (l - c) * amount
                    }
                    out.append(Float(min(max(c.x, 0), 1)))
                    out.append(Float(min(max(c.y, 0), 1)))
                    out.append(Float(min(max(c.z, 0), 1)))
                    out.append(1)
                }
            }
        }
        return LUTCube(size: n, data: out.withUnsafeBufferPointer { Data(buffer: $0) })
    }

    /// Trilinear lookup in an RGBA float cube, red changing fastest.
    static func sample(_ t: [Float], size n: Int, _ c: SIMD3<Double>) -> SIMD3<Double> {
        var low = [0, 0, 0]
        var part = SIMD3<Double>()
        for i in 0..<3 {
            let p = min(max(c[i], 0), 1) * Double(n - 1)
            low[i] = min(Int(p), n - 2)
            part[i] = p - Double(low[i])
        }
        var out = SIMD3<Double>()
        for corner in 0..<8 {
            let (dr, dg, db) = (corner & 1, corner >> 1 & 1, corner >> 2 & 1)
            var w: Double = dr == 1 ? part.x : 1 - part.x
            w *= dg == 1 ? part.y : 1 - part.y
            w *= db == 1 ? part.z : 1 - part.z
            guard w > 0 else { continue }
            let at = ((low[2] + db) * n * n + (low[1] + dg) * n + low[0] + dr) * 4
            out += SIMD3(Double(t[at]), Double(t[at + 1]), Double(t[at + 2])) * w
        }
        return out
    }

    static func apply(_ cube: LUTCube, to image: CGImage) -> CGImage? {
        PhotoRenderer.cgImage(CIImage(cgImage: image).applyingFilter("CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": cube.size, "inputCubeData": cube.data, "inputColorSpace": PhotoRenderer.sRGB,
        ]))
    }

    static func shrink(_ image: CGImage, width: Int) -> CGImage? {
        let height = max(1, image.height * width / max(image.width, 1))
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: PhotoRenderer.sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }
}
