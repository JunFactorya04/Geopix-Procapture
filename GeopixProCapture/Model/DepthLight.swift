import CoreImage
import Vision

/// Photos only: light, warmth and fog by the distance of everything in the picture (Effect › Depth).
struct DepthLight: Codable, Hashable, Sendable {
    /// −100…100: brightness of what is near and of what is far.
    var near = 0.0
    var far = 0.0
    /// −100…100: plus = near warm and far cool, minus the other way round.
    var warmth = 0.0
    /// 0…100: how far back the near light reaches.
    var reach = 50.0
    /// 0…100.
    var fog = 0.0

    var isIdle: Bool { near == 0 && far == 0 && warmth == 0 && fog <= 0 }

    /// What Depth in Looks puts under the colours of a look: the background steps back.
    static let look: DepthLight = {
        var d = DepthLight()
        d.near = 25; d.far = -45; d.warmth = 20
        return d
    }()
}

enum DepthLightRenderer {
    /// Where near turns into far. It goes by shares of the picture, so one setting suits every scene.
    static func turn(_ map: DepthMap, reach: Double) -> (from: Double, to: Double) {
        let some = stride(from: 0, to: map.values.count, by: max(1, map.values.count / 4000)).map { map.values[$0] }.sorted()
        guard !some.isEmpty else { return (0, 1) }
        func at(_ share: Double) -> Double { Double(some[Int(min(1, max(0, share)) * Double(some.count - 1))]) }
        let far = 1 - reach / 100, a = at(far - 0.3), b = at(far + 0.3)
        let middle = (a + b) / 2, half = max((b - a) / 2, 0.06)
        return (middle - half, middle + half)
    }

    static func apply(_ light: DepthLight, _ map: DepthMap, to image: CIImage) -> CIImage {
        let rect = image.extent
        guard !light.isIdle, !rect.isEmpty, !rect.isInfinite else { return image }
        let small = LightRenderer.Small(rect: rect, scale: min(1, 1600 / max(rect.width, rect.height)))
        guard let depth = LensBlurRenderer.depth(map, along: small.shrink(LightRenderer.clamp(image)), small.rect) else { return image }
        let turn = Self.turn(map, reach: light.reach)
        var out = image
        if light.near != 0 || light.far != 0 || light.warmth != 0 {
            let gain = 1 / (turn.to - turn.from)
            let near = LightRenderer.clamp(LightRenderer.matrix(depth, gain: gain, lift: -turn.from * gain))
            out = lit(image, ev: light.near / 100 * 1.5, warmth: light.warmth / 100).applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: lit(image, ev: light.far / 100 * 2.5, warmth: -light.warmth / 100),
                kCIInputMaskImageKey: small.grow(near),
            ])
        }
        if light.fog > 0 {
            // Nothing in front of the turn, then thicker and thicker.
            let end = max(turn.to, 0.06)
            let away = LightRenderer.clamp(LightRenderer.matrix(depth, gain: -1 / end, lift: 1))
                .applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1.4])
            let veil = LightRenderer.matrix(away, gain: light.fog / 100 * 0.9, lift: 0)
            out = small.grow(air(out)).applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: out, kCIInputMaskImageKey: small.grow(veil),
            ])
        }
        return out.cropped(to: rect)
    }

    /// Fog has the light of what stands in it: red around a red sign, bright under a bright sky.
    private static func air(_ image: CIImage) -> CIImage {
        let wide = image.extent
        let copy = LightRenderer.Small(rect: wide, scale: LightRenderer.long / max(wide.width, wide.height))
        let soft = LightRenderer.blur(copy.shrink(LightRenderer.clamp(image)), 51, copy.rect)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.6])
        let glow = LightRenderer.clamp(LightRenderer.matrix(soft, gain: 1.3, lift: 0.03))
        // Back to the size of the picture; the caller takes it as its foreground.
        return copy.grow(glow)
    }

    // MARK: Light without clipping

    private final class Cube { let data: Data; init(_ d: Data) { data = d } }
    private static let cubes: NSCache<NSString, Cube> = {
        let store = NSCache<NSString, Cube>()
        store.countLimit = 8
        return store
    }()
    private static let points = 25

    private static func lit(_ image: CIImage, ev: Double, warmth: Double) -> CIImage {
        guard ev != 0 || warmth != 0 else { return image }
        let key = "\(ev) \(warmth)" as NSString
        let cube = cubes.object(forKey: key) ?? {
            let new = Cube(table(ev: ev, warmth: warmth))
            cubes.setObject(new, forKey: key)
            return new
        }()
        return image.applyingFilter("CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": points, "inputCubeData": cube.data, "inputColorSpace": PhotoRenderer.sRGB,
        ])
    }

    private static func table(ev: Double, warmth: Double) -> Data {
        let line = (0..<points).map { i -> Double in
            let s = Double(i) / Double(points - 1)
            return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        var values = [Float]()
        values.reserveCapacity(points * points * points * 4)
        for b in line { for g in line { for r in line {
            for v in relight((r, g, b), ev: ev, warmth: warmth) {
                values.append(Float(v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055))
            }
            values.append(1)
        } } }
        return values.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// Linear light in and out. All channels share one gain, which runs out towards white: a lit sign
    /// gets brighter without losing its colour.
    static func relight(_ c: (r: Double, g: Double, b: Double), ev: Double, warmth: Double) -> [Double] {
        let tint = (r: 1 + 0.28 * warmth, g: 1 + 0.02 * warmth, b: 1 - 0.3 * warmth)
        let level = 0.2126 * tint.r + 0.7152 * tint.g + 0.0722 * tint.b
        let v = [c.r * tint.r / level, c.g * tint.g / level, c.b * tint.b / level]
        let top = max(v[0], v[1], v[2]), gain = pow(2, ev)
        var k = gain > 1 ? gain / (1 + (gain - 1) * min(1, top)) : gain
        if top * k > 1 { k = 1 / top }
        return v.map { min(1, max(0, $0 * k)) }
    }
}

/// The skin of people in a photo. By colour alone a lit wall would count as skin too.
enum SkinFinder {
    private final class Box { let mask: CIImage?; init(_ m: CIImage?) { mask = m } }
    private static let known: NSCache<CIImage, Box> = {
        let store = NSCache<CIImage, Box>()
        store.countLimit = 2
        return store
    }()

    static func mask(of photo: CIImage) -> CIImage? {
        if let hit = known.object(forKey: photo) { return hit.mask }
        let mask = find(in: photo)
        known.setObject(Box(mask), forKey: photo)
        return mask
    }
    /// For tests: where the people are is given.
    static func remember(_ mask: CIImage?, of photo: CIImage) { known.setObject(Box(mask), forKey: photo) }

    private static func find(in photo: CIImage) -> CIImage? {
        let rect = photo.extent
        guard !rect.isEmpty, !rect.isInfinite else { return nil }
        let (small, w, h, _) = PhotoRenderer.sample(photo, limit: 1024)
        guard let cg = PhotoRenderer.cgImage(small.cropped(to: CGRect(x: 0, y: 0, width: w, height: h))) else { return nil }
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        guard (try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])) != nil,
              let pixels = request.results?.first?.pixelBuffer,
              let skin = PhotoRenderer.regionMask(.skin, in: photo) else { return nil }
        let people = CIImage(cvPixelBuffer: pixels, options: [.colorSpace: NSNull()])
        // One channel in the buffer, all three in the mask.
        let red = CIVector(x: 1, y: 0, z: 0, w: 0)
        let grey = people.applyingFilter("CIColorMatrix", parameters: ["inputRVector": red, "inputGVector": red, "inputBVector": red])
            .transformed(by: CGAffineTransform(scaleX: rect.width / people.extent.width, y: rect.height / people.extent.height)
                .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY))).cropped(to: rect)
        return LightRenderer.multiply(grey, skin).cropped(to: rect)
    }
}
