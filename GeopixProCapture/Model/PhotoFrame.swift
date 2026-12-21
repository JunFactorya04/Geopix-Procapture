import UIKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// Frame and signature added on export: a paper border (with a caption strip), a "3D" card that
/// floats with a shadow over a blurred copy of the photo, or "Float": the photo itself hovering
/// over plain paper with a soft shadow (gallery look), plus the camera's EXIF, a line of text or
/// the person's PNG logo, placed in the strip or on the photo. Sizes are fractions of the photo's
/// short side, so the preview and the full-size export look the same.
struct FrameOptions: Codable, Equatable {
    enum Style: String, CaseIterable, Codable { case none = "None", border = "Border", float3D = "3D", floating = "Float" }
    enum Paper: String, CaseIterable, Codable {
        case white = "White", cream = "Cream", black = "Black"
        var color: UIColor {
            switch self {
            case .white: return UIColor(red: 0.965, green: 0.96, blue: 0.95, alpha: 1)
            case .cream: return UIColor(red: 0.95, green: 0.92, blue: 0.86, alpha: 1)
            case .black: return UIColor(red: 0.07, green: 0.07, blue: 0.075, alpha: 1)
            }
        }
        var isDark: Bool { self == .black }
    }
    enum Backdrop: String, CaseIterable, Codable { case blur = "Blur", dark = "Dark", light = "Light" }
    enum Mark: String, CaseIterable, Codable { case off = "Off", exif = "Camera", text = "Text", logo = "Logo" }
    /// The logo's own colors, or one color (its transparency kept), so one PNG works on light and dark.
    enum LogoColor: String, CaseIterable, Codable { case original = "Original", white = "White", black = "Black" }
    enum Place: String, CaseIterable, Codable {
        case stripLeft, stripCenter, stripRight, topLeft, topRight, bottomLeft, bottomRight
        /// In the frame's caption strip (below the photo); without a frame these sit on the photo's bottom.
        var inStrip: Bool { self == .stripLeft || self == .stripCenter || self == .stripRight }
        var symbol: String {
            switch self {
            case .stripLeft: return "text.alignleft"
            case .stripCenter: return "text.aligncenter"
            case .stripRight: return "text.alignright"
            case .topLeft: return "arrow.up.left"
            case .topRight: return "arrow.up.right"
            case .bottomLeft: return "arrow.down.left"
            case .bottomRight: return "arrow.down.right"
            }
        }
        var label: String {
            switch self {
            case .stripLeft: return "Frame, left"
            case .stripCenter: return "Frame, center"
            case .stripRight: return "Frame, right"
            case .topLeft: return "Photo, top left"
            case .topRight: return "Photo, top right"
            case .bottomLeft: return "Photo, bottom left"
            case .bottomRight: return "Photo, bottom right"
            }
        }
        /// -1 left, 0 center, 1 right.
        var horizontal: Int {
            switch self {
            case .stripLeft, .topLeft, .bottomLeft: return -1
            case .stripCenter: return 0
            default: return 1
            }
        }
    }

    var style = Style.none
    var paper = Paper.white
    var backdrop = Backdrop.blur
    /// Border width, of the photo's short side.
    var border = 0.045
    var shadow = 0.6
    /// -1…1: turns the card left or right.
    var tilt = 0.0
    var mark = Mark.off
    var text = "Geopix"
    var place = Place.stripRight
    /// Text height, of the photo's short side.
    var markSize = 0.032
    var markOpacity = 1.0
    var logoColor = LogoColor.original

    var isActive: Bool { style != .none || mark != .off }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = FrameOptions()
        style = (try? c.decodeIfPresent(Style.self, forKey: .style)) ?? d.style
        paper = (try? c.decodeIfPresent(Paper.self, forKey: .paper)) ?? d.paper
        backdrop = (try? c.decodeIfPresent(Backdrop.self, forKey: .backdrop)) ?? d.backdrop
        border = (try? c.decodeIfPresent(Double.self, forKey: .border)) ?? d.border
        shadow = (try? c.decodeIfPresent(Double.self, forKey: .shadow)) ?? d.shadow
        tilt = (try? c.decodeIfPresent(Double.self, forKey: .tilt)) ?? d.tilt
        mark = (try? c.decodeIfPresent(Mark.self, forKey: .mark)) ?? d.mark
        text = (try? c.decodeIfPresent(String.self, forKey: .text)) ?? d.text
        place = (try? c.decodeIfPresent(Place.self, forKey: .place)) ?? d.place
        markSize = (try? c.decodeIfPresent(Double.self, forKey: .markSize)) ?? d.markSize
        markOpacity = (try? c.decodeIfPresent(Double.self, forKey: .markOpacity)) ?? d.markOpacity
        logoColor = (try? c.decodeIfPresent(LogoColor.self, forKey: .logoColor)) ?? d.logoColor
    }

    // MARK: Remembered between photos

    private static let key = "frameOptions"

    static func load() -> FrameOptions {
        guard let data = UserDefaults.standard.data(forKey: key),
              let o = try? JSONDecoder().decode(FrameOptions.self, from: data) else { return FrameOptions() }
        return o
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    // MARK: Logo

    static var logoURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(DemoMode.launched ? "FrameDemo" : "Frame", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("logo.png")
    }

    /// Keeps a copy of the chosen logo as PNG (transparency kept). Returns false if it isn't an image.
    @discardableResult
    static func saveLogo(from url: URL) -> Bool {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let out = CGImageDestinationCreateWithURL(logoURL as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(out, cg, nil)
        return CGImageDestinationFinalize(out)
    }

    /// Same, from image data (a PNG picked in iPhone Photos keeps its transparency).
    @discardableResult
    static func saveLogo(data: Data) -> Bool {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let out = CGImageDestinationCreateWithURL(logoURL as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(out, cg, nil)
        return CGImageDestinationFinalize(out)
    }

    static func loadLogo() -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(logoURL as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }
}

/// What the "Camera" signature writes: "Sony ILCE-7M4" and "FE 35mm F1.8 · 35mm · f/1.8 · 1/250s · ISO 100".
struct SignatureInfo: Equatable, Sendable {
    var camera = ""
    var details = ""

    static func read(_ url: URL) -> SignatureInfo {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return SignatureInfo() }
        return from(p)
    }

    static func from(_ p: [CFString: Any]) -> SignatureInfo {
        let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let aux = p[kCGImagePropertyExifAuxDictionary] as? [CFString: Any] ?? [:]
        var info = SignatureInfo()
        if let model = (tiff[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespaces), !model.isEmpty {
            info.camera = FTPInbox.displayName(make: tiff[kCGImagePropertyTIFFMake] as? String, model: model)
        }
        var parts: [String] = []
        if let lens = ((exif[kCGImagePropertyExifLensModel] ?? aux[kCGImagePropertyExifAuxLensModel]) as? String)?
            .trimmingCharacters(in: .whitespaces), !lens.isEmpty {
            parts.append(lens)
        }
        if let f = exif[kCGImagePropertyExifFocalLength] as? Double { parts.append(String(format: "%gmm", (f * 10).rounded() / 10)) }
        if let n = exif[kCGImagePropertyExifFNumber] as? Double { parts.append(String(format: "f/%g", (n * 10).rounded() / 10)) }
        if let t = exif[kCGImagePropertyExifExposureTime] as? Double, t > 0 {
            parts.append(t >= 1 ? String(format: "%gs", (t * 10).rounded() / 10) : "1/\(Int((1 / t).rounded()))s")
        }
        if let iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first { parts.append("ISO \(iso)") }
        info.details = parts.joined(separator: "  ·  ")
        return info
    }
}

enum FrameRenderer {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    /// The framed picture. `shape` (pixels) gives the canvas its proportions (Story, 4:5…); the
    /// caller scales the result to its final size.
    static func compose(_ photo: CGImage, options o: FrameOptions, info: SignatureInfo, logo: CGImage?,
                        shape: CGSize? = nil) -> CGImage? {
        guard let card = card(photo, o, info, logo) else { return nil }
        switch o.style {
        case .none:
            return card
        case .border:
            guard let shape else { return card }
            return letterbox(card, to: shape, color: o.paper.color)
        case .float3D:
            return float(card, photo: photo, o, shape: shape, shadowRect: nil)
        case .floating:
            // The paper strip under the photo melts into the paper canvas: only the photo casts a shadow.
            let rect = CGRect(x: 0, y: CGFloat(card.height - photo.height), width: CGFloat(photo.width), height: CGFloat(photo.height))
            return float(card, photo: photo, o, shape: shape, shadowRect: rect)
        }
    }

    /// Photo on paper with its caption strip and signature (no paper when the style is None).
    static func card(_ photo: CGImage, _ o: FrameOptions, _ info: SignatureInfo, _ logo: CGImage?) -> CGImage? {
        let W = CGFloat(photo.width), H = CGFloat(photo.height), s = min(W, H)
        let framed = o.style != .none
        let pad = framed && o.style != .floating ? (o.border * s).rounded() : 0
        let textH = max(4, o.markSize * s)
        let hasMark = o.mark != .off && (o.mark != .logo || logo != nil) && (o.mark != .text || !o.text.isEmpty)
            && (o.mark != .exif || !info.camera.isEmpty || !info.details.isEmpty)
        let strip = framed && hasMark && o.place.inStrip ? (textH * (o.mark == .exif ? 3.0 : 2.6)).rounded() : 0
        let size = CGSize(width: W + 2 * pad, height: H + 2 * pad + strip)
        let photoRect = CGRect(x: pad, y: pad, width: W, height: H)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = framed
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            if framed {
                o.paper.color.setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
            }
            UIImage(cgImage: photo).draw(in: photoRect)
            guard hasMark else { return }
            let onPaper = framed && o.place.inStrip
            let ink: UIColor = onPaper ? (o.paper.isDark ? .white : UIColor(white: 0.08, alpha: 1)) : .white
            let block = markBlock(o, info, logo, textH: textH, ink: ink)
            // Where the block goes.
            let area: CGRect
            if o.place.inStrip {
                area = framed ? CGRect(x: pad, y: pad + H, width: W, height: strip + pad)
                              : photoRect.insetBy(dx: textH, dy: textH)
            } else {
                area = photoRect.insetBy(dx: textH, dy: textH)
            }
            let x: CGFloat
            switch o.place.horizontal {
            case -1: x = area.minX
            case 0: x = area.midX - block.size.width / 2
            default: x = area.maxX - block.size.width
            }
            let y: CGFloat
            if o.place.inStrip && framed {
                y = area.midY - block.size.height / 2
            } else if o.place == .topLeft || o.place == .topRight {
                y = area.minY
            } else {
                y = area.maxY - block.size.height
            }
            let cg = ctx.cgContext
            cg.saveGState()
            cg.setAlpha(CGFloat(min(1, max(0.05, o.markOpacity))))
            if !onPaper {
                cg.setShadow(offset: CGSize(width: 0, height: textH * 0.06), blur: textH * 0.5, color: UIColor.black.withAlphaComponent(0.45).cgColor)
            }
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
            block.draw(CGPoint(x: x.rounded(), y: y.rounded()))
            cg.endTransparencyLayer()
            cg.restoreGState()
        }
        return image.cgImage
    }

    /// The signature measured and ready to draw at a top-left point.
    private struct Block {
        var size: CGSize
        var draw: (CGPoint) -> Void
    }

    private static func markBlock(_ o: FrameOptions, _ info: SignatureInfo, _ logo: CGImage?, textH: CGFloat, ink: UIColor) -> Block {
        let align = o.place.horizontal
        switch o.mark {
        case .logo:
            guard let logo else { return Block(size: .zero) { _ in } }
            let h = textH * 1.8
            let w = h * CGFloat(logo.width) / CGFloat(max(1, logo.height))
            let tint: UIColor? = o.logoColor == .white ? .white : (o.logoColor == .black ? UIColor(white: 0.08, alpha: 1) : nil)
            return Block(size: CGSize(width: w, height: h)) { p in
                let r = CGRect(x: p.x, y: p.y, width: w, height: h)
                if let tint {
                    UIImage(cgImage: logo).withTintColor(tint, renderingMode: .alwaysTemplate).draw(in: r)
                } else {
                    UIImage(cgImage: logo).draw(in: r)
                }
            }
        case .text, .off:
            let s = NSAttributedString(string: o.text, attributes: [
                .font: UIFont.systemFont(ofSize: textH, weight: .semibold), .foregroundColor: ink, .kern: textH * 0.02,
            ])
            let size = s.size()
            return Block(size: size) { p in s.draw(at: p) }
        case .exif:
            let top = NSAttributedString(string: info.camera, attributes: [
                .font: UIFont.systemFont(ofSize: textH, weight: .bold), .foregroundColor: ink, .kern: textH * 0.03,
            ])
            let bottom = NSAttributedString(string: info.details, attributes: [
                .font: UIFont.monospacedDigitSystemFont(ofSize: textH * 0.62, weight: .regular),
                .foregroundColor: ink.withAlphaComponent(0.7),
            ])
            let a = info.camera.isEmpty ? .zero : top.size()
            let b = info.details.isEmpty ? .zero : bottom.size()
            let gap = (a == .zero || b == .zero) ? 0 : textH * 0.25
            let size = CGSize(width: max(a.width, b.width), height: a.height + gap + b.height)
            return Block(size: size) { p in
                func x(_ w: CGFloat) -> CGFloat { align < 0 ? p.x : (align == 0 ? p.x + (size.width - w) / 2 : p.x + size.width - w) }
                if a != .zero { top.draw(at: CGPoint(x: x(a.width), y: p.y)) }
                if b != .zero { bottom.draw(at: CGPoint(x: x(b.width), y: p.y + a.height + gap)) }
            }
        }
    }

    /// The card centered on a canvas of `shape`'s proportions, the rest filled with `color`.
    private static func letterbox(_ card: CGImage, to shape: CGSize, color: UIColor) -> CGImage? {
        let cw = CGFloat(card.width), ch = CGFloat(card.height)
        let a = shape.width / shape.height
        var size = CGSize(width: cw, height: ch)
        if cw / ch > a { size.height = (cw / a).rounded() } else { size.width = (ch * a).rounded() }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIImage(cgImage: card).draw(in: CGRect(x: ((size.width - cw) / 2).rounded(), y: ((size.height - ch) / 2).rounded(), width: cw, height: ch))
        }.cgImage
    }

    /// The card floating over a blurred, darkened copy of the photo, with a soft shadow and an
    /// optional turn (perspective).
    /// `shadowRect`: the part of the card that casts the shadow (card pixels, bottom-left origin); nil = all of it.
    private static func float(_ cardImage: CGImage, photo: CGImage, _ o: FrameOptions, shape: CGSize?, shadowRect: CGRect?) -> CGImage? {
        let cw = CGFloat(cardImage.width), ch = CGFloat(cardImage.height)
        let gallery = o.style == .floating
        let margin: CGFloat = gallery ? 0.12 : 0.09
        var size = CGSize(width: cw / (1 - 2 * margin), height: ch / (1 - 2 * margin))
        if let shape {
            let a = shape.width / shape.height
            if size.width / size.height > a { size.height = size.width / a } else { size.width = size.height * a }
        }
        size = CGSize(width: size.width.rounded(), height: size.height.rounded())
        let canvas = CGRect(origin: .zero, size: size)
        let longSide = max(size.width, size.height)

        // Backdrop.
        var back: CIImage
        if gallery {
            back = CIImage(color: CIColor(color: o.paper.color)).cropped(to: canvas)
        } else {
            switch o.backdrop {
            case .blur:
                let p = CIImage(cgImage: photo)
                let fill = max(size.width / p.extent.width, size.height / p.extent.height) * 1.1
                let scaled = p.transformed(by: CGAffineTransform(scaleX: fill, y: fill))
                let moved = scaled.transformed(by: CGAffineTransform(translationX: (size.width - scaled.extent.width) / 2,
                                                                     y: (size.height - scaled.extent.height) / 2))
                back = moved.clampedToExtent()
                    .applyingGaussianBlur(sigma: Double(longSide * 0.03))
                    .applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -1.1])
                    .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.75])
                    .cropped(to: canvas)
            case .dark:
                back = CIImage(color: CIColor(red: 0.11, green: 0.11, blue: 0.12)).cropped(to: canvas)
            case .light:
                back = CIImage(color: CIColor(red: 0.92, green: 0.92, blue: 0.91)).cropped(to: canvas)
            }
        }

        // Card placed in the middle, turned if asked.
        let x0 = ((size.width - cw) / 2).rounded(), y0 = ((size.height - ch) / 2).rounded()
        var card = CIImage(cgImage: cardImage).transformed(by: CGAffineTransform(translationX: x0, y: y0))
        let rect = card.extent
        func turned(_ image: CIImage) -> CIImage {
            let t = CGFloat(min(1, max(-1, o.tilt)))
            guard abs(t) > 0.01 else { return image }
            let k = abs(t) * 0.07 * rect.height, dx = abs(t) * 0.035 * rect.width
            var tl = CGPoint(x: rect.minX, y: rect.maxY), bl = CGPoint(x: rect.minX, y: rect.minY)
            var tr = CGPoint(x: rect.maxX, y: rect.maxY), br = CGPoint(x: rect.maxX, y: rect.minY)
            if t > 0 {   // right edge nearer: the left edge gets shorter
                tl = CGPoint(x: tl.x + dx, y: tl.y - k); bl = CGPoint(x: bl.x + dx, y: bl.y + k)
            } else {
                tr = CGPoint(x: tr.x - dx, y: tr.y - k); br = CGPoint(x: br.x - dx, y: br.y + k)
            }
            return image.applyingFilter("CIPerspectiveTransform", parameters: [
                "inputTopLeft": CIVector(cgPoint: tl), "inputTopRight": CIVector(cgPoint: tr),
                "inputBottomLeft": CIVector(cgPoint: bl), "inputBottomRight": CIVector(cgPoint: br),
            ])
        }
        card = turned(card)

        var out = back
        if o.shadow > 0.01 {
            let caster = shadowRect.map { $0.offsetBy(dx: rect.minX, dy: rect.minY) } ?? rect
            // On paper the shadow is lighter, longer and softer, like a print lifted off the wall.
            let strength = CGFloat(min(1, o.shadow)) * (gallery ? 0.5 : 0.75)
            let drop = longSide * (gallery ? 0.018 : 0.012)
            let soft = longSide * (gallery ? 0.022 : 0.012)
            let shade = turned(CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: strength)).cropped(to: caster))
                .transformed(by: CGAffineTransform(translationX: 0, y: -drop))
                .applyingGaussianBlur(sigma: Double(soft))
            out = shade.composited(over: out)
        }
        out = card.composited(over: out).cropped(to: canvas)
        return context.createCGImage(out, from: canvas, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }
}
