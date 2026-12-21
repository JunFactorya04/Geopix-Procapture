import XCTest
import ImageIO
import UniformTypeIdentifiers
@testable import GeopixProCapture

final class PhotoFrameTests: XCTestCase {
    private func photo(_ w: Int, _ h: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()!
    }

    /// Highest red value in the image.
    private func brightest(_ image: CGImage) -> Int {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return stride(from: 0, to: px.count, by: 4).map { Int(px[$0]) }.max() ?? 0
    }

    private let info = SignatureInfo(camera: "Sony ILCE-7M4", details: "35mm  ·  f/1.8  ·  1/250s  ·  ISO 100")

    func testNoFrameKeepsSizeAndDrawsSignature() throws {
        var o = FrameOptions()
        o.mark = .text
        o.text = "GEOPIX"
        o.place = .bottomRight
        let src = photo(800, 600)
        let out = try XCTUnwrap(FrameRenderer.compose(src, options: o, info: info, logo: nil))
        XCTAssertEqual(out.width, 800)
        XCTAssertEqual(out.height, 600)
    }

    func testBorderAddsPaddingAndCaptionStrip() throws {
        var o = FrameOptions()
        o.style = .border
        o.border = 0.05
        let plain = try XCTUnwrap(FrameRenderer.compose(photo(1000, 800), options: o, info: info, logo: nil))
        XCTAssertEqual(plain.width, 1080, "40 px each side (5% of 800)")
        XCTAssertEqual(plain.height, 880)
        o.mark = .exif
        o.place = .stripRight
        let captioned = try XCTUnwrap(FrameRenderer.compose(photo(1000, 800), options: o, info: info, logo: nil))
        XCTAssertEqual(captioned.width, 1080)
        XCTAssertGreaterThan(captioned.height, 880, "a strip below the photo holds the signature")
        // On the photo: no strip.
        o.place = .topLeft
        let onPhoto = try XCTUnwrap(FrameRenderer.compose(photo(1000, 800), options: o, info: info, logo: nil))
        XCTAssertEqual(onPhoto.height, 880)
    }

    func testFloatingCardTakesTheExportShape() throws {
        var o = FrameOptions()
        o.style = .float3D
        o.mark = .exif
        o.tilt = 0.4
        let out = try XCTUnwrap(FrameRenderer.compose(photo(600, 900), options: o, info: info, logo: nil,
                                                      shape: CGSize(width: 1080, height: 1920)))
        XCTAssertEqual(Double(out.width) / Double(out.height), 1080.0 / 1920.0, accuracy: 0.01, "Story 9:16")
        let free = try XCTUnwrap(FrameRenderer.compose(photo(600, 900), options: o, info: info, logo: nil))
        XCTAssertGreaterThan(free.width, 600, "margin around the card")
    }

    func testFloatOnPaperHasNoBorderAndTakesTheShape() throws {
        var o = FrameOptions()
        o.style = .floating
        o.mark = .exif
        let out = try XCTUnwrap(FrameRenderer.compose(photo(1000, 800), options: o, info: info, logo: nil,
                                                      shape: CGSize(width: 1080, height: 1350)))
        XCTAssertEqual(Double(out.width) / Double(out.height), 0.8, accuracy: 0.01)
        let card = try XCTUnwrap(FrameRenderer.card(photo(1000, 800), o, info, nil))
        XCTAssertEqual(card.width, 1000, "no paper border around the photo")
    }

    func testBorderLetterboxesToShape() throws {
        var o = FrameOptions()
        o.style = .border
        let out = try XCTUnwrap(FrameRenderer.compose(photo(1200, 800), options: o, info: info, logo: nil,
                                                      shape: CGSize(width: 1080, height: 1350)))
        XCTAssertEqual(Double(out.width) / Double(out.height), 0.8, accuracy: 0.01, "4:5")
    }

    func testLogoAndSignatureFromExif() throws {
        let p: [CFString: Any] = [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "SONY", kCGImagePropertyTIFFModel: "ILCE-7M4"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifLensModel: "FE 35mm F1.8", kCGImagePropertyExifFocalLength: 35.0,
                                             kCGImagePropertyExifFNumber: 1.8, kCGImagePropertyExifExposureTime: 0.004,
                                             kCGImagePropertyExifISOSpeedRatings: [100]],
        ]
        let s = SignatureInfo.from(p)
        XCTAssertEqual(s.camera, "Sony ILCE-7M4")
        XCTAssertEqual(s.details, "FE 35mm F1.8  ·  35mm  ·  f/1.8  ·  1/250s  ·  ISO 100")

        var o = FrameOptions()
        o.style = .border
        o.border = 0.05
        o.mark = .logo
        o.place = .stripCenter
        let logo = photo(200, 80)
        let out = try XCTUnwrap(FrameRenderer.compose(photo(1000, 800), options: o, info: s, logo: logo))
        XCTAssertGreaterThan(out.height, 880, "logo sits in a strip")
        o.mark = .logo
        let noLogo = try XCTUnwrap(FrameRenderer.compose(photo(1000, 800), options: o, info: s, logo: nil))
        XCTAssertEqual(noLogo.height, 880, "no logo chosen: no strip")
        // A white logo on the photo: the logo's pixels turn white, its transparency stays.
        o.style = .none
        o.place = .bottomRight
        o.logoColor = .white
        o.markSize = 0.08
        let dark = { () -> CGImage in
            let ctx = CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
            return ctx.makeImage()!
        }()
        let white = try XCTUnwrap(FrameRenderer.compose(dark, options: o, info: s, logo: logo))
        XCTAssertGreaterThan(brightest(white), 200, "logo drawn in white")
    }

    func testAutoSizeFollowsThePhoto() {
        XCTAssertEqual(ExportOptions.Size.auto.box(for: CGSize(width: 4000, height: 6000)), CGSize(width: 1080, height: 1350), "portrait: 4:5")
        XCTAssertEqual(ExportOptions.Size.auto.box(for: CGSize(width: 6000, height: 4000)), CGSize(width: 1920, height: 1080), "landscape: 16:9")
        XCTAssertEqual(ExportOptions.Size.auto.box(for: CGSize(width: 1000, height: 1000)), CGSize(width: 1080, height: 1350), "square: 4:5")
        XCTAssertNil(ExportOptions.Size.full.box(for: CGSize(width: 10, height: 10)))
        var o = FrameOptions()
        o.style = .floating
        let wide = FrameRenderer.compose(photo(1200, 800), options: o, info: info, logo: nil,
                                         shape: ExportOptions.Size.auto.box(for: CGSize(width: 1200, height: 800)))
        XCTAssertEqual(Double(wide!.width) / Double(wide!.height), 16.0 / 9.0, accuracy: 0.01)
    }

    func testOptionsDecodeFromOlderOrPartialData() throws {
        let o = try JSONDecoder().decode(FrameOptions.self, from: Data(#"{"style":"3D","markSize":0.05}"#.utf8))
        XCTAssertEqual(o.style, .float3D)
        XCTAssertEqual(o.markSize, 0.05)
        XCTAssertEqual(o.paper, .white)
        XCTAssertEqual(o.mark, .off)
    }
}
