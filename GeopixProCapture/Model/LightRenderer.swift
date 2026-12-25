import CoreImage

/// The second of the clip that is drawn, and where a place of the untouched picture lies in `input`.
struct LightMoment {
    var time = 0.0
    var place: ((LightEffect.Spot) -> CGPoint)?
    /// Clips: measures how near things are, for the background blur.
    var depth: DepthStream?

    init() {}

    /// For a clip framed by `ClipFraming` into `size`.
    init(time: Double, from: CGRect, clip: ClipEdit?, into size: CGSize) {
        self.time = time
        let t = ClipFraming.transform(from: from, clip: clip, into: size)
        place = { CGPoint(x: from.minX + $0.x * from.width, y: from.minY + (1 - $0.y) * from.height).applying(t) }
    }
}

/// Draws `LightEffect`s with Core Image. All glows are made on a copy 640 pixels long, so a preview
/// and a full-size export look the same, and a clip plays without waiting.
enum LightRenderer {
    static let long: CGFloat = 640

    static func apply(_ lights: [LightEffect], to input: CIImage, moment: LightMoment = LightMoment()) -> CIImage {
        let rect = input.extent
        guard !lights.isEmpty, rect.width > 0, rect.height > 0, !rect.isInfinite else { return input }
        // Also for a thumbnail, which is smaller: every reach below counts in pixels of the 640.
        let scale = long / max(rect.width, rect.height)
        let small = Small(rect: rect, scale: scale)
        let base = clamp(input)
        let picture = small.shrink(base)
        var image = base
        for light in lights where light.amount > 0 {
            let amount = CGFloat(light.amount / 100), size = CGFloat(light.size / 100)
            let tint = (light.tint ?? light.ownTint).rgb
            var own: (at: CGPoint, strength: CGFloat)?
            if let l = light.light(at: moment.time), l.strength > 0 {
                let p = moment.place?(l.spot) ?? CGPoint(x: rect.minX + l.spot.x * rect.width, y: rect.minY + (1 - l.spot.y) * rect.height)
                own = (small.point(p), CGFloat(l.strength))
            }
            switch light.kind {
            case .blackMist:
                // Lights bloom, fine contrast softens, the blacks nearly stay.
                let bright = highlights(picture, above: 0.45)
                let near = blur(bright, 4 + 8 * size, small.rect), far = blur(bright, 24 + 40 * size, small.rect)
                image = soften(image, radius: 0.0016, share: 0.35 * amount)
                image = matrix(image, gain: 1 - 0.09 * amount, lift: 0.004 * amount)
                image = screen(small.grow(colour(near, tint, 0.6 * amount)), image)
                image = screen(small.grow(colour(far, tint, 0.55 * amount)), image)
            case .lightMist:
                // The whole picture glows and its shadows open.
                let veil = blur(picture, 14 + 26 * size, small.rect)
                let bloom = blur(highlights(picture, above: 0.3), 8 + 20 * size, small.rect)
                image = soften(image, radius: 0.0025, share: 0.5 * amount)
                image = matrix(image, gain: 1 - 0.05 * amount, lift: 0.014 * amount)
                image = screen(small.grow(colour(veil, tint, 0.34 * amount)), image)
                image = screen(small.grow(colour(bloom, tint, 0.5 * amount)), image)
            case .anamorphic:
                let sources = lamps(picture, own, small.rect, radius: 3)
                let reach = 40 + 220 * size
                let tail = streak(sources, reach, 0, small.rect), core = streak(sources, reach * 0.3, 0, small.rect)
                image = screen(small.grow(colour(tail, tint, amount * reach / 7)), image)
                image = screen(small.grow(colour(core, half(tint), amount * reach / 16)), image)
                image = glow(own, tint, 30 + 30 * size, 0.55 * amount, small, image)
            case .star:
                let sources = lamps(picture, own, small.rect, radius: 3)
                let reach = 14 + 70 * size
                for angle in [30.0, 90, 150] {
                    let arm = streak(sources, reach, CGFloat(angle * .pi / 180), small.rect)
                    image = screen(small.grow(colour(arm, tint, amount * reach / 7)), image)
                }
                image = glow(own, tint, 14 + 20 * size, 0.6 * amount, small, image)
            case .rays:
                guard let own else { continue }
                // What is bright around the light shines outwards; dark things in front of it leave shafts.
                let around = disc(own.at, 10, long * 0.42, own.strength).cropped(to: small.rect)
                let lit = multiply(matrix(picture, gain: 1.5, lift: 0.05), around)
                let source = maximum(lit, disc(own.at, 5, 16, own.strength).cropped(to: small.rect))
                let reach = 14 + 50 * size
                let far = zoom(source, own.at, reach, small.rect)
                let even = zoom(far, own.at, reach / 4, small.rect)
                image = screen(small.grow(colour(even, tint, 1.7 * amount)), image)
                image = glow(own, tint, 40 + 60 * size, 0.6 * amount, small, image)
            case .leak:
                // From the left edge and the top right corner, wandering slowly while a clip plays.
                let t = CGFloat(moment.time), w = small.rect.width, h = small.rect.height
                let first = CGPoint(x: -0.06 * w + 0.05 * w * sin(t * 0.7), y: h * (0.45 + 0.22 * sin(t * 0.43 + 1)))
                let second = CGPoint(x: w * (0.96 + 0.05 * sin(t * 0.5)), y: h * (1.05 + 0.05 * sin(t * 0.9 + 2)))
                let reach = long * (0.22 + 0.5 * size)
                let red = (r: tint.r, g: tint.g * 0.35, b: tint.b * 0.45)
                image = screen(small.grow(colour(disc(first, 0, reach, 1).cropped(to: small.rect), red, 0.85 * amount)), image)
                image = screen(small.grow(colour(disc(first, 0, reach * 0.55, 1).cropped(to: small.rect), tint, 0.7 * amount)), image)
                image = screen(small.grow(colour(disc(second, 0, reach * 0.7, 1).cropped(to: small.rect), red, 0.5 * amount)), image)
            case .film: image = film(image, picture, tint, amount, size, moment.time, small)
            case .tape: image = tape(image, amount, size, moment.time, small)
            case .glitch: image = glitch(image, amount, size, moment.time, small)
            case .dust: image = dust(image, tint, amount, size, moment.time, small)
            case .snow, .rain, .embers, .bokeh: image = particles(light.kind, image, tint, amount, size, moment.time, small)
            }
        }
        return image.cropped(to: rect)
    }

    /// Between the picture and its small copy at the origin.
    struct Small {
        let rect: CGRect
        private let down: CGAffineTransform
        private let up: CGAffineTransform
        private let full: CGRect

        init(rect full: CGRect, scale: CGFloat) {
            self.full = full
            let w = max(1, (full.width * scale).rounded()), h = max(1, (full.height * scale).rounded())
            rect = CGRect(x: 0, y: 0, width: w, height: h)
            down = CGAffineTransform(translationX: -full.minX, y: -full.minY)
                .concatenating(CGAffineTransform(scaleX: w / full.width, y: h / full.height))
            up = down.inverted()
        }

        func point(_ p: CGPoint) -> CGPoint { p.applying(down) }
        func shrink(_ image: CIImage) -> CIImage {
            image.clampedToExtent().transformed(by: down, highQualityDownsample: true).cropped(to: rect)
        }
        func grow(_ image: CIImage) -> CIImage { image.clampedToExtent().transformed(by: up).cropped(to: full) }
    }

    typealias RGB = (r: Double, g: Double, b: Double)

    /// Halfway to white: the middle of a streak is hotter than its ends.
    static func half(_ c: RGB) -> RGB { ((c.r + 1) / 2, (c.g + 1) / 2, (c.b + 1) / 2) }

    static func clamp(_ image: CIImage) -> CIImage {
        image.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0), "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1),
        ])
    }

    static func matrix(_ image: CIImage, gain: CGFloat, lift: CGFloat) -> CIImage {
        image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: gain, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: gain, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: gain, w: 0), "inputBiasVector": CIVector(x: lift, y: lift, z: lift, w: 0),
        ])
    }

    /// Brightness of `image` in one colour, mixed with the colour it has.
    static func colour(_ image: CIImage, _ tint: RGB, _ gain: CGFloat) -> CIImage {
        // A tinted light keeps some brightness from every channel, so red lamps also draw a blue streak.
        func row(_ own: Int, _ share: Double) -> CIVector {
            var v: [CGFloat] = [0.2126, 0.7152, 0.0722].map { $0 * 0.6 }
            v[own] += 0.4
            return CIVector(x: v[0] * share * gain, y: v[1] * share * gain, z: v[2] * share * gain, w: 0)
        }
        return clamp(image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": row(0, tint.r), "inputGVector": row(1, tint.g), "inputBVector": row(2, tint.b),
        ]))
    }

    static func highlights(_ image: CIImage, above: CGFloat) -> CIImage {
        clamp(matrix(image, gain: 1 / (1 - above), lift: -above / (1 - above)))
    }

    /// Small bright spots only: a white sky must not turn into one wide streak. Plus the light put in by hand.
    static func lamps(_ picture: CIImage, _ own: (at: CGPoint, strength: CGFloat)?, _ rect: CGRect, radius: CGFloat) -> CIImage {
        let bright = highlights(picture, above: 0.6)
        let wide = matrix(blur(bright, 9, rect), gain: 1.4, lift: 0)
        let spots = clamp(wide.applyingFilter("CISubtractBlendMode", parameters: [kCIInputBackgroundImageKey: bright]).cropped(to: rect))
        guard let own else { return spots }
        return maximum(spots, disc(own.at, radius * 0.5, radius * 1.6, own.strength).cropped(to: rect))
    }

    /// White in the middle, black from `outer` on.
    static func disc(_ at: CGPoint, _ inner: CGFloat, _ outer: CGFloat, _ level: CGFloat) -> CIImage {
        CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": CIVector(x: at.x, y: at.y), "inputRadius0": inner, "inputRadius1": outer,
            "inputColor0": CIColor(red: level, green: level, blue: level), "inputColor1": CIColor(red: 0, green: 0, blue: 0),
        ])?.outputImage ?? CIImage(color: .black)
    }

    /// The halo of a light put in by hand.
    static func glow(_ own: (at: CGPoint, strength: CGFloat)?, _ tint: RGB, _ reach: CGFloat, _ amount: CGFloat,
                             _ small: Small, _ image: CIImage) -> CIImage {
        guard let own else { return image }
        let halo = disc(own.at, 0, reach, own.strength).cropped(to: small.rect)
        let heart = disc(own.at, 1, reach * 0.3, own.strength).cropped(to: small.rect)
        let first = screen(small.grow(colour(multiply(halo, halo), tint, amount)), image)
        return screen(small.grow(colour(heart, half(half(tint)), amount * 1.3)), first)
    }

    static func blur(_ image: CIImage, _ radius: CGFloat, _ rect: CGRect) -> CIImage {
        image.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius]).cropped(to: rect)
    }

    static func streak(_ image: CIImage, _ radius: CGFloat, _ angle: CGFloat, _ rect: CGRect) -> CIImage {
        // Black outside the picture: a lamp at the edge must not be smeared on from there.
        image.composited(over: CIImage(color: .black))
            .applyingFilter("CIMotionBlur", parameters: [kCIInputRadiusKey: radius, kCIInputAngleKey: angle]).cropped(to: rect)
    }

    static func zoom(_ image: CIImage, _ center: CGPoint, _ amount: CGFloat, _ rect: CGRect) -> CIImage {
        image.composited(over: CIImage(color: .black))
            .applyingFilter("CIZoomBlur", parameters: [kCIInputCenterKey: CIVector(x: center.x, y: center.y), "inputAmount": amount]).cropped(to: rect)
    }

    static func soften(_ image: CIImage, radius: CGFloat, share: CGFloat) -> CIImage {
        let rect = image.extent
        return image.applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: blur(image, max(rect.width, rect.height) * radius, rect), kCIInputTimeKey: share,
        ])
    }

    static func screen(_ light: CIImage, _ image: CIImage) -> CIImage {
        light.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: image])
    }

    static func multiply(_ a: CIImage, _ b: CIImage) -> CIImage {
        a.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: b])
    }

    static func maximum(_ a: CIImage, _ b: CIImage) -> CIImage {
        a.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: b])
    }
}
