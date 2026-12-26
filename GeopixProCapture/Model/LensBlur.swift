import Accelerate
import CoreImage
import CoreML
import Vision

/// A blurred background like that of a fast lens, by the distance of everything in the picture.
struct LensBlur: Codable, Hashable, Sendable {
    /// 0…100: from f/16 to f/1.4.
    var amount = 70.0
    /// 0…100: how much in front of and behind the focus stays sharp.
    var depth = 25.0
    /// Tall ovals instead of discs, like an anamorphic lens.
    var oval = false
    /// What is sharp.
    var focus = LightEffect.Spot(x: 0.5, y: 0.5)
    var track: [LightEffect.Key]?

    var stop: Double { 1.4 * pow(2, (100 - amount) / 100 * 3.5) }

    func focus(at time: Double) -> LightEffect.Spot {
        LightEffect.place(track, focus, at: time)?.spot ?? focus
    }
}

/// How near each place is, 0 (far) … 1 (near), top row first.
struct DepthMap: Sendable {
    let width: Int, height: Int
    var values: [Float]

    /// Of a small area, so that one odd value does not count.
    func near(_ x: Double, _ y: Double) -> Double {
        let cx = min(width - 1, max(0, Int(x * Double(width)))), cy = min(height - 1, max(0, Int(y * Double(height))))
        var around = [Float]()
        for row in max(0, cy - 3)...min(height - 1, cy + 3) {
            for column in max(0, cx - 3)...min(width - 1, cx + 3) { around.append(values[row * width + column]) }
        }
        around.sort()
        return Double(around[around.count / 2])
    }

    /// Raw nearness of any range to 0…1; the outermost two of a hundred are cut off.
    init?(raw: [Float], width: Int, height: Int) {
        guard width > 0, height > 0, raw.count == width * height else { return nil }
        let some = stride(from: 0, to: raw.count, by: max(1, raw.count / 4000)).map { raw[$0] }.filter(\.isFinite).sorted()
        guard let low = some.dropFirst(some.count / 50).first, let high = some.dropLast(some.count / 50).last else { return nil }
        let span = max(high - low, 1e-4)
        self.width = width; self.height = height
        values = raw.map { $0.isFinite ? min(1, max(0, ($0 - low) / span)) : 0 }
    }

    /// Steadied by the picture before, unless the scene has changed.
    func calmed(by old: DepthMap) -> DepthMap {
        guard old.width == width, old.height == height, !values.isEmpty else { return self }
        var away: Float = 0
        for i in stride(from: 0, to: values.count, by: 37) { away += abs(values[i] - old.values[i]) }
        guard away / Float((values.count + 36) / 37) < 0.12 else { return self }
        var new = self
        for i in values.indices {
            // What moves takes the new value at once, what stands still hardly flickers.
            let d = values[i] - old.values[i], k = min(1, 0.35 + abs(d) * 6)
            new.values[i] = old.values[i] + d * k
        }
        return new
    }
}

/// What was measured in the last photos. An NSCache may drop any of them, also the newest one, and then
/// everything is measured again at the next touch of a slider.
final class RecentPhotos<Value>: @unchecked Sendable {
    private let lock = NSLock()
    /// Held while measuring: who asks for the same photo meanwhile waits for it instead of measuring too.
    private let measuring = NSLock()
    private let limit: Int
    private var kept: [(photo: CIImage, value: Value)] = []

    init(limit: Int = 2) { self.limit = limit }

    func value(of photo: CIImage, measure: () -> Value) -> Value {
        if let hit = hit(photo) { return hit.value }
        measuring.lock()
        defer { measuring.unlock() }
        if let hit = hit(photo) { return hit.value }
        let new = measure()
        keep(new, of: photo)
        return new
    }

    private func hit(_ photo: CIImage) -> (photo: CIImage, value: Value)? {
        lock.lock()
        defer { lock.unlock() }
        return kept.first { $0.photo === photo }
    }

    func keep(_ value: Value, of photo: CIImage) {
        lock.lock()
        defer { lock.unlock() }
        kept.removeAll { $0.photo === photo }
        kept.append((photo, value))
        if kept.count > limit { kept.removeFirst() }
    }
}

/// Depth Anything V2 Small (Apache License 2.0) on the iPhone's Neural Engine.
enum DepthFinder {
    static let name = "DepthAnythingV2SmallF16"
    private static let model: VNCoreMLModel? = {
        guard let url = Bundle.main.url(forResource: name, withExtension: "mlmodelc") else { return nil }
        let setup = MLModelConfiguration()
        setup.computeUnits = .all
        return (try? MLModel(contentsOf: url, configuration: setup)).flatMap { try? VNCoreMLModel(for: $0) }
    }()
    /// The app carries the model.
    static var isAvailable: Bool { Bundle.main.url(forResource: name, withExtension: "mlmodelc") != nil }

    static func find(in image: CIImage) -> DepthMap? {
        guard let model, !image.extent.isInfinite, !image.extent.isEmpty else { return nil }
        let rect = image.extent, scale = min(1, 700 / max(rect.width, rect.height))
        let small = image.transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale)), highQualityDownsample: true)
        let size = CGRect(x: 0, y: 0, width: max(1, (rect.width * scale).rounded(.down)), height: max(1, (rect.height * scale).rounded(.down)))
        guard let cg = PhotoRenderer.context.createCGImage(small, from: size, format: .RGBA8, colorSpace: PhotoRenderer.sRGB) else { return nil }
        let request = VNCoreMLRequest(model: model)
        request.imageCropAndScaleOption = .scaleFill
        guard (try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])) != nil else { return nil }
        if let picture = request.results?.first as? VNPixelBufferObservation { return read(picture.pixelBuffer) }
        return nil
    }

    private static func read(_ buffer: CVPixelBuffer) -> DepthMap? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer), row = CVPixelBufferGetBytesPerRow(buffer)
        var raw = [Float](repeating: 0, count: w * h)
        let kind = CVPixelBufferGetPixelFormatType(buffer)
        let done = raw.withUnsafeMutableBytes { bytes -> Bool in
            var from = vImage_Buffer(data: base, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: row)
            var to = vImage_Buffer(data: bytes.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
            switch kind {
            case kCVPixelFormatType_OneComponent16Half, kCVPixelFormatType_DepthFloat16, kCVPixelFormatType_DisparityFloat16:
                return vImageConvert_Planar16FtoPlanarF(&from, &to, 0) == kvImageNoError
            case kCVPixelFormatType_OneComponent8:
                return vImageConvert_Planar8toPlanarF(&from, &to, 1, 0, 0) == kvImageNoError
            case kCVPixelFormatType_OneComponent32Float, kCVPixelFormatType_DepthFloat32, kCVPixelFormatType_DisparityFloat32:
                return vImageCopyBuffer(&from, &to, 4, 0) == kvImageNoError
            default: return false
            }
        }
        return done ? DepthMap(raw: raw, width: w, height: h) : nil
    }

    // MARK: Photos

    private static let known = RecentPhotos<DepthMap?>()

    /// The same photo is measured once.
    static func map(of photo: CIImage) -> DepthMap? { known.value(of: photo) { find(in: photo) } }
    /// For tests: a photo with a depth that is given.
    static func remember(_ map: DepthMap, of photo: CIImage) { known.keep(map, of: photo) }
}

/// The depth of a playing clip: measured often enough for the eye, and steadied from picture to picture.
final class DepthStream: @unchecked Sendable {
    private let lock = NSLock()
    private let every: Double
    private var last: (time: Double, size: CGRect, map: DepthMap)?

    init(every: Double = 0.06) { self.every = every }

    func map(of image: CIImage, at time: Double) -> DepthMap? {
        lock.lock()
        defer { lock.unlock() }
        let old = last.flatMap { $0.size == image.extent ? $0 : nil }
        if let old, abs(time - old.time) < every { return old.map }
        guard var map = DepthFinder.find(in: image) else { return old?.map }
        if let old, abs(time - old.time) < 0.4 { map = map.calmed(by: old.map) }
        last = (time, image.extent, map)
        return map
    }
}

enum LensBlurRenderer {
    /// The depth over `rect`, along the edges of `picture` itself: the map is far coarser.
    static func depth(_ map: DepthMap, along picture: CIImage, _ rect: CGRect) -> CIImage? {
        guard let coarse = PhotoRenderer.numbers(map.values.flatMap { [$0, $0, $0, 1] }, map.width, map.height, over: CGRect(x: 0, y: 0, width: map.width, height: map.height)) else { return nil }
        let fine = CIFilter(name: "CIEdgePreserveUpsampleFilter", parameters: [
            kCIInputImageKey: picture, "inputSmallImage": coarse, "inputSpatialSigma": 3, "inputLumaSigma": 0.12,
        ])?.outputImage?.cropped(to: rect)
        return fine ?? coarse.transformed(by: CGAffineTransform(scaleX: rect.width / CGFloat(map.width), y: rect.height / CGFloat(map.height)))
    }

    /// `focus` in pixels of `image`. `long`: pixels of the copy the blur is made on.
    static func apply(_ blur: LensBlur, _ map: DepthMap, focus: CGPoint, to image: CIImage, long: CGFloat) -> CIImage {
        let rect = image.extent
        guard !rect.isEmpty, !rect.isInfinite else { return image }
        let radius = 0.034 * long * CGFloat(1.4 / blur.stop)
        guard radius * max(rect.width, rect.height) / long > 0.5 else { return image }
        let small = LightRenderer.Small(rect: rect, scale: min(1, long / max(rect.width, rect.height)))
        let picture = small.shrink(image)
        let wide = small.rect
        guard let depth = Self.depth(map, along: picture, wide) else { return image }
        let sharp = map.near((focus.x - rect.minX) / rect.width, (rect.maxY - focus.y) / rect.height)
        let level = CIImage(color: CIColor(red: sharp, green: sharp, blue: sharp, alpha: 1, colorSpace: linear) ?? CIColor(red: sharp, green: sharp, blue: sharp)).cropped(to: wide)
        let away = depth.applyingFilter("CIColorAbsoluteDifference", parameters: ["inputImage2": level])
        let keep = 0.03 + 0.4 * CGFloat(blur.depth / 100)
        /// 0 at `a`, 1 at `b`, of the way from the sharp zone to full blur.
        func ramp(_ a: CGFloat, _ b: CGFloat, floor: CGFloat = 0) -> CIImage {
            let from = keep + 0.3 * a, gain = 1 / (0.3 * (b - a))
            let line = LightRenderer.clamp(LightRenderer.matrix(away, gain: gain, lift: -from * gain))
            return floor > 0 ? LightRenderer.matrix(line, gain: 1 - floor, lift: floor) : line
        }
        // Lamps are far brighter than a file can say: only so do they become discs of light.
        let lit = LightRenderer.highlights(picture, above: 0.7).applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 2.5, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 2.5, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: 2.5, w: 0),
        ]).applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: picture]).settingAlphaOne(in: wide)
        var out = image
        for (step, from, to) in [(CGFloat(0.33), CGFloat(0), CGFloat(0.33)), (0.66, 0.33, 0.66), (1, 0.66, 1)] {
            // What is sharp hardly counts, or its colour would lie around it like a halo.
            let weight = ramp(from * 0.5, to, floor: 0.01)
            let counted = lit.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: wide), kCIInputMaskImageKey: weight,
            ])
            let soft = disc(counted, radius * step, oval: blur.oval, wide).unpremultiplyingAlpha().settingAlphaOne(in: wide)
            out = small.grow(LightRenderer.clamp(soft)).applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: out, kCIInputMaskImageKey: small.grow(ramp(from, to)),
            ])
        }
        return out.cropped(to: rect)
    }

    private static let linear = CGColorSpace(name: CGColorSpace.linearSRGB)!

    private static func disc(_ image: CIImage, _ radius: CGFloat, oval: Bool, _ rect: CGRect) -> CIImage {
        guard radius > 0.3 else { return image }
        let flat = CGAffineTransform(scaleX: 1, y: 0.6)
        let source = oval ? image.clampedToExtent().transformed(by: flat) : image.clampedToExtent()
        let soft = source.applyingFilter("CIDiscBlur", parameters: [kCIInputRadiusKey: oval ? radius * 0.75 : radius])
        return (oval ? soft.transformed(by: flat.inverted()) : soft).cropped(to: rect)
    }
}
