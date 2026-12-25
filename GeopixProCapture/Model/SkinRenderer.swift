import CoreImage
import Vision

/// Finds the faces of a photo and lays the changes of `SkinMap` over its full-size pixels.
enum SkinRenderer {
    /// A face in pixels of the photo it was found in.
    private struct Found: @unchecked Sendable {
        /// The part of the photo that was measured.
        let rect: CGRect
        let map: SkinMap
        let width: CGFloat
        /// How much is skin, over `rect`.
        let skin: CIImage
    }
    private final class Box { let faces: [Found]; init(_ f: [Found]) { faces = f } }

    /// The faces of the last photos: finding and measuring them takes far longer than drawing.
    private static let known: NSCache<CIImage, Box> = {
        let store = NSCache<CIImage, Box>()
        store.countLimit = 2
        return store
    }()
    private static let measured: CGFloat = 260

    static func hasFace(_ photo: CIImage) -> Bool { !faces(in: photo).isEmpty }

    static func apply(_ skin: SkinEdit, to photo: CIImage) -> CIImage {
        guard !skin.isIdle, !photo.extent.isInfinite, !photo.extent.isEmpty else { return photo }
        var image = photo
        for face in faces(in: photo).prefix(skin.allFaces ? 12 : 1) {
            if let gain = plane(face.map.gains(skin).map { $0 / 4 }, face.map.width, face.map.height, over: face.rect) {
                let changed = image.cropped(to: face.rect).applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: gain])
                image = changed.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 4, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 4, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: 4, w: 0),
                ]).cropped(to: face.rect).composited(over: image)
            }
            let lost = min(1, max(0, skin.smooth / 100)) * (1 - min(1, max(0, skin.texture / 100))) * 0.8
            if lost > 0.01 {
                let part = image.cropped(to: face.rect)
                let soft = part.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(0.6, face.width * 0.006)])
                    .cropped(to: face.rect)
                let less = part.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: soft, kCIInputTimeKey: lost])
                image = less.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: part, kCIInputMaskImageKey: face.skin])
                    .cropped(to: face.rect).composited(over: image)
            }
        }
        return image.cropped(to: photo.extent)
    }

    /// Values of a map as a picture over the face; numbers, not colours.
    private static func plane(_ values: [Float], _ w: Int, _ h: Int, over rect: CGRect) -> CIImage? {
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

    // MARK: Finding

    private static func faces(in photo: CIImage) -> [Found] {
        if let hit = known.object(forKey: photo) { return hit.faces }
        let found = detect(photo).compactMap { measure($0, in: photo) }
        known.setObject(Box(found), forKey: photo)
        return found
    }

    /// `part` of the photo at `scale`, as a picture that starts at zero.
    private static func cut(_ photo: CIImage, _ part: CGRect, _ scale: CGFloat) -> CGImage? {
        let small = photo.cropped(to: part).transformed(by: CGAffineTransform(translationX: -part.minX, y: -part.minY))
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
        let size = CGRect(x: 0, y: 0, width: (part.width * scale).rounded(.down), height: (part.height * scale).rounded(.down))
        guard size.width >= 1, size.height >= 1 else { return nil }
        return PhotoRenderer.context.createCGImage(small.clampedToExtent(), from: size, format: .RGBA8, colorSpace: PhotoRenderer.sRGB)
    }

    /// Faces from the largest to the smallest, in pixels of the photo from its bottom left.
    private static func detect(_ photo: CIImage) -> [Outline] {
        let rect = photo.extent
        guard let small = cut(photo, rect, min(1, 1600 / max(rect.width, rect.height))) else { return [] }
        let request = VNDetectFaceLandmarksRequest()
        guard (try? VNImageRequestHandler(cgImage: small, options: [:]).perform([request])) != nil else { return [] }
        return (request.results ?? []).compactMap { face in
            let b = face.boundingBox
            let box = CGRect(x: rect.minX + b.minX * rect.width, y: rect.minY + b.minY * rect.height, width: b.width * rect.width, height: b.height * rect.height)
            guard face.confidence > 0.4, box.width >= 24, let marks = face.landmarks else { return nil }
            func line(_ r: VNFaceLandmarkRegion2D?) -> [CGPoint] {
                (r?.normalizedPoints ?? []).map { CGPoint(x: box.minX + $0.x * box.width, y: box.minY + $0.y * box.height) }
            }
            return Outline(box: box, contour: line(marks.faceContour), eyes: [line(marks.leftEye), line(marks.rightEye)],
                           brows: [line(marks.leftEyebrow), line(marks.rightEyebrow)], outerLips: line(marks.outerLips),
                           innerLips: line(marks.innerLips), nose: line(marks.nose))
        }
        .sorted { $0.box.width * $0.box.height > $1.box.width * $1.box.height }
    }

    struct Outline {
        var box: CGRect
        var contour: [CGPoint] = []
        var eyes: [[CGPoint]] = [], brows: [[CGPoint]] = []
        var outerLips: [CGPoint] = [], innerLips: [CGPoint] = [], nose: [CGPoint] = []
    }

    private static func measure(_ face: Outline, in photo: CIImage) -> Found? {
        let all = face.contour + face.eyes.joined() + face.brows.joined()
        let left = all.map(\.x).min() ?? face.box.minX, right = all.map(\.x).max() ?? face.box.maxX
        let low = all.map(\.y).min() ?? face.box.minY, high = all.map(\.y).max() ?? face.box.maxY
        let width = max(1, right - left)
        // Forehead and neck belong to it.
        let rect = CGRect(x: left - width * 0.3, y: low - width * 0.45, width: width * 1.6, height: high - low + width * 1.05)
            .integral.intersection(photo.extent)
        let scale = min(1, measured / width)
        guard !rect.isEmpty, let cg = cut(photo, rect, scale) else { return nil }
        let w = cg.width, h = cg.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let ctx = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: PhotoRenderer.sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        func point(_ p: CGPoint) -> SkinMap.Point { .init(x: Double((p.x - rect.minX) * scale), y: Double((rect.maxY - p.y) * scale)) }
        var f = SkinMap.Face(left: Double((left - rect.minX) * scale), right: Double((right - rect.minX) * scale),
                             top: Double((rect.maxY - high) * scale), bottom: Double((rect.maxY - low) * scale))
        f.eyes = face.eyes.map { $0.map(point) }
        f.brows = face.brows.map { $0.map(point) }
        f.outerLips = face.outerLips.map(point)
        f.innerLips = face.innerLips.map(point)
        f.nose = face.nose.map(point)
        guard let map = SkinMap(pixels: pixels, width: w, height: h, face: f),
              let skin = plane(map.skin.flatMap { [$0, $0, $0, 1] }, w, h, over: rect) else { return nil }
        return Found(rect: rect, map: map, width: width, skin: skin)
    }

    /// For tests: the photo with a face whose outlines are given.
    static func remember(_ face: Outline, in photo: CIImage) {
        known.setObject(Box([measure(face, in: photo)].compactMap { $0 }), forKey: photo)
    }
}
