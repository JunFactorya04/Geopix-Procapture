import CoreImage
import UIKit

/// Old film and tape, and things that float through the picture. Everything comes from the second of the
/// clip alone, so the preview, the export and a clip played twice show the same.
extension LightRenderer {
    /// A number 0…1 that always is the same for the same place in the row.
    static func chance(_ i: Int, _ salt: Int = 0) -> CGFloat {
        var x = UInt64(bitPattern: Int64(i)) &* 0x9E37_79B9_7F4A_7C15 &+ UInt64(bitPattern: Int64(salt)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
        return CGFloat((x ^ (x >> 31)) >> 40) / CGFloat(1 << 24)
    }

    // MARK: Retro

    static func film(_ image: CIImage, _ picture: CIImage, _ tint: RGB, _ amount: CGFloat, _ size: CGFloat, _ time: Double, _ small: Small) -> CIImage {
        let frame = Int((time * 24).rounded(.down))
        // Light scattered back from the film base glows red around bright edges.
        let halo = blur(highlights(picture, above: 0.55), 3 + 5 * size, small.rect)
        var out = screen(small.grow(colour(halo, tint, 0.6 * amount)), image)
        out = matrix(out, gain: 1 - 0.05 * amount * chance(frame, 1), lift: 0.006 * amount)
        return grain(out, amount: 0.3 * amount, size: 0.5 + 0.9 * size, frame: frame, small)
    }

    static func tape(_ image: CIImage, _ amount: CGFloat, _ size: CGFloat, _ time: Double, _ small: Small) -> CIImage {
        let rect = image.extent, unit = max(rect.width, rect.height) / long
        let frame = Int((time * 25).rounded(.down))
        // Colour is written far less sharply than brightness, and beside it.
        let smeared = streak(image.clampedToExtent(), 2.5 * unit * amount + 0.1, 0, rect)
        let off = (1 + 3.5 * size) * amount * unit
        var out = split(smeared, off, rect)
        out = out.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1 - 0.2 * amount, kCIInputContrastKey: 1 - 0.08 * amount])
        // Lines, two units apart.
        if let lines = CIFilter(name: "CIStripesGenerator", parameters: [
            "inputCenter": CIVector(x: 0, y: 0), "inputWidth": 1.4 * unit, "inputSharpness": 0.3, "inputColor0": CIColor.white,
            "inputColor1": CIColor(red: 1 - 0.3 * amount, green: 1 - 0.3 * amount, blue: 1 - 0.3 * amount),
        ])?.outputImage {
            out = multiply(lines.transformed(by: CGAffineTransform(rotationAngle: .pi / 2)).cropped(to: rect), out)
        }
        // A band of disturbance rolls through the picture.
        let roll = CGFloat((time * 0.21).truncatingRemainder(dividingBy: 1))
        let band = CGRect(x: rect.minX, y: rect.minY + rect.height * (1.1 - 1.2 * roll), width: rect.width, height: rect.height * 0.05).intersection(rect)
        if !band.isEmpty {
            let torn = out.clampedToExtent().transformed(by: CGAffineTransform(translationX: 9 * unit * amount, y: 0)).cropped(to: band)
            out = matrix(torn, gain: 1, lift: 0.03 * amount).composited(over: out)
        }
        return grain(out, amount: 0.18 * amount, size: 0.8, frame: frame, small)
    }

    static func glitch(_ image: CIImage, _ amount: CGFloat, _ size: CGFloat, _ time: Double, _ small: Small) -> CIImage {
        let step = Int((time * 9).rounded(.down))
        // In bursts. The first moment always shows it: that is what a photo and a small picture see.
        guard step == 0 || chance(step / 2, 3) < 0.25 + 0.3 * amount else { return image }
        let rect = image.extent, unit = max(rect.width, rect.height) / long
        var out = split(image, (2 + 12 * size) * amount * unit * (0.5 + chance(step, 4)), rect)
        for i in 0..<5 {
            let high = rect.height * (0.02 + 0.09 * chance(step, 10 + i))
            let part = CGRect(x: rect.minX, y: rect.minY + (rect.height - high) * chance(step, 20 + i), width: rect.width, height: high)
            let by = (chance(step, 30 + i) - 0.5) * 110 * amount * (0.3 + size) * unit
            out = out.clampedToExtent().transformed(by: CGAffineTransform(translationX: by, y: 0)).cropped(to: part).composited(over: out)
        }
        return out.cropped(to: rect)
    }

    static func dust(_ image: CIImage, _ tint: RGB, _ amount: CGFloat, _ size: CGFloat, _ time: Double, _ small: Small) -> CIImage {
        let frame = Int((time * 12).rounded(.down))
        guard let specks = tile(.dust) else { return image }
        func layer(_ salt: Int) -> CIImage {
            let zoom = (0.5 + size) * (0.8 + 0.5 * chance(frame, salt))
            return repeated(specks, zoom, CGPoint(x: 640 * chance(frame, salt + 1), y: 640 * chance(frame, salt + 2)), small.rect)
        }
        var out = screen(small.grow(colour(layer(40), tint, 0.9 * amount)), image)
        let dark = matrix(layer(50), gain: -0.7 * amount, lift: 1)
        out = multiply(small.grow(dark), out)
        // One scratch wanders for a second or so, then another takes its place.
        let run = Int((time * 0.9).rounded(.down)), x = small.rect.width * (0.1 + 0.8 * chance(run, 60)) + 3 * chance(frame, 61)
        let line = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: CGRect(x: x, y: 0, width: 0.8, height: small.rect.height))
            .composited(over: CIImage(color: .black)).cropped(to: small.rect)
        return screen(small.grow(colour(line, tint, 0.35 * amount * chance(frame, 62))), out)
    }

    /// Red to one side, blue to the other.
    private static func split(_ image: CIImage, _ by: CGFloat, _ rect: CGRect) -> CIImage {
        func channel(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ x: CGFloat) -> CIImage {
            image.clampedToExtent().transformed(by: CGAffineTransform(translationX: x, y: 0)).cropped(to: rect).applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: r, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: b, w: 0),
            ])
        }
        return maximum(maximum(channel(1, 0, 0, by), channel(0, 1, 0, 0)), channel(0, 0, 1, -by))
    }

    private static func grain(_ image: CIImage, amount: CGFloat, size: CGFloat, frame: Int, _ small: Small) -> CIImage {
        guard amount > 0, let noise = CIFilter(name: "CIRandomGenerator")?.outputImage else { return image }
        let rect = image.extent, unit = max(rect.width, rect.height) / long * size
        // From the opacity of the noise: its colours are divided by that opacity first, which makes white sparks.
        let grey = CIVector(x: 0, y: 0, z: 0, w: amount)
        let field = noise.transformed(by: CGAffineTransform(translationX: -500 * chance(frame, 70), y: -500 * chance(frame, 71))
            .concatenating(CGAffineTransform(scaleX: unit, y: unit)))
            .cropped(to: rect)
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": grey, "inputGVector": grey, "inputBVector": grey, "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: 0.5 - amount / 2, y: 0.5 - amount / 2, z: 0.5 - amount / 2, w: 1),
            ])
        return field.applyingFilter("CIOverlayBlendMode", parameters: [kCIInputBackgroundImageKey: image]).cropped(to: rect)
    }

    // MARK: Particles

    static func particles(_ kind: LightEffect.Kind, _ image: CIImage, _ tint: RGB, _ amount: CGFloat, _ size: CGFloat, _ time: Double, _ small: Small) -> CIImage {
        guard let picture = tile(kind) else { return image }
        var out = image
        let t = CGFloat(time)
        // Three distances: what is near is larger and passes faster.
        for (i, near) in [CGFloat(0.45), 0.8, 1.4].enumerated() {
            let zoom = near * (0.45 + 1.1 * size)
            let sway = sin(t * (0.5 + 0.2 * CGFloat(i)) + CGFloat(i) * 2)
            var at = CGPoint(x: 211 * CGFloat(i), y: 97 * CGFloat(i)), glow = 1 - 0.18 * CGFloat(i)
            switch kind {
            case .snow: at.x += 16 * near * sway; at.y -= 75 * near * t
            case .rain: at.x -= 105 * near * t; at.y -= 900 * near * t
            case .embers:
                at.x += 22 * near * sway; at.y += 85 * near * t
                glow *= 0.75 + 0.25 * sin(t * 7 + CGFloat(i) * 2)
            default:
                at.x += 9 * near * t; at.y += 14 * near * sway
                glow *= 0.7 + 0.3 * sin(t * 0.9 + CGFloat(i) * 2.1)
            }
            out = screen(small.grow(colour(repeated(picture, zoom, at, small.rect), tint, glow * amount)), out)
        }
        return out
    }

    /// The tile over all of `rect`, enlarged and moved.
    private static func repeated(_ tile: CIImage, _ zoom: CGFloat, _ at: CGPoint, _ rect: CGRect) -> CIImage {
        let side = 640 * zoom
        let x = at.x.truncatingRemainder(dividingBy: side), y = at.y.truncatingRemainder(dividingBy: side)
        return tile.applyingFilter("CIAffineTile", parameters: [
            kCIInputTransformKey: NSValue(cgAffineTransform: CGAffineTransform(scaleX: zoom, y: zoom).concatenating(CGAffineTransform(translationX: x, y: y))),
        ]).cropped(to: rect)
    }

    private static let tiles: [LightEffect.Kind: CIImage] = Dictionary(uniqueKeysWithValues:
        [LightEffect.Kind.dust, .snow, .rain, .embers, .bokeh].compactMap { kind in drawTile(kind).map { (kind, $0) } })
    private static func tile(_ kind: LightEffect.Kind) -> CIImage? { tiles[kind] }

    /// 640 pixels square, white on black; what crosses an edge comes in again on the other side.
    private static func drawTile(_ kind: LightEffect.Kind) -> CIImage? {
        let side: CGFloat = 640
        guard let c = CGContext(data: nil, width: 640, height: 640, bitsPerComponent: 8, bytesPerRow: 0, space: PhotoRenderer.sRGB,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: side, height: side))
        c.setBlendMode(.screen)
        func grey(_ v: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: v, green: v, blue: v, alpha: a) }
        func around(_ x: CGFloat, _ y: CGFloat, _ draw: (CGPoint) -> Void) {
            for dx in [-side, 0, side] { for dy in [-side, 0, side] where abs(x + dx - side / 2) < side && abs(y + dy - side / 2) < side { draw(CGPoint(x: x + dx, y: y + dy)) } }
        }
        func soft(_ p: CGPoint, _ r: CGFloat, _ v: CGFloat, heart: CGFloat) {
            guard let g = CGGradient(colorsSpace: PhotoRenderer.sRGB, colors: [grey(v), grey(v * 0.9), grey(0)] as CFArray, locations: [0, heart, 1]) else { return }
            c.drawRadialGradient(g, startCenter: p, startRadius: 0, endCenter: p, endRadius: r, options: [])
        }
        let salt = 100 + (LightEffect.Kind.allCases.firstIndex(of: kind) ?? 0) * 10
        let count: Int
        switch kind {
        case .snow: count = 70
        case .rain: count = 90
        case .embers: count = 34
        case .dust: count = 26
        default: count = 16
        }
        for i in 0..<count {
            let x = side * chance(i, salt), y = side * chance(i, salt + 1), a = chance(i, salt + 2), b = chance(i, salt + 3)
            around(x, y) { p in
                switch kind {
                case .snow: soft(p, 2.5 + 4 * a * a, 0.55 + 0.45 * b, heart: 0.3)
                case .rain:
                    c.setStrokeColor(grey(0.25 + 0.35 * b)); c.setLineWidth(0.9 + 0.8 * a); c.setLineCap(.round)
                    let l = 26 + 40 * b
                    c.move(to: p); c.addLine(to: CGPoint(x: p.x + l * 0.117, y: p.y + l)); c.strokePath()
                case .embers:
                    soft(p, 3 + 4 * a, 0.6 + 0.4 * b, heart: 0.2)
                    soft(p, 11 + 9 * a, 0.22, heart: 0.1)
                case .dust:
                    c.setStrokeColor(grey(0.5 + 0.5 * b)); c.setLineWidth(0.8 + a)
                    if i % 4 == 0 {
                        // A hair.
                        c.move(to: p)
                        c.addQuadCurve(to: CGPoint(x: p.x + 30 * (a - 0.5), y: p.y + 26 * (b - 0.3)), control: CGPoint(x: p.x + 22 * b, y: p.y + 20 * a))
                        c.strokePath()
                    } else { soft(p, 1.2 + 2 * a * b, 1, heart: 0.6) }
                default:
                    // Out of focus: an even disc with a slightly brighter rim.
                    let r = 16 + 34 * a, v = 0.16 + 0.3 * b
                    c.setFillColor(grey(v)); c.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
                    c.setStrokeColor(grey(v * 0.5)); c.setLineWidth(1.6)
                    c.strokeEllipse(in: CGRect(x: p.x - r + 1, y: p.y - r + 1, width: 2 * r - 2, height: 2 * r - 2))
                }
            }
        }
        return c.makeImage().map { CIImage(cgImage: $0) }
    }
}
