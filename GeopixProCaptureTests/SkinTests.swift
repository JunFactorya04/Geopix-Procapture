import XCTest
import CoreImage
@testable import GeopixProCapture

final class SkinTests: XCTestCase {
    /// A drawn face with a spot on the cheek, a dark ring under one eye, yellow teeth and fine grain.
    private func photo(skin: (CGFloat, CGFloat, CGFloat) = (0.88, 0.69, 0.59)) -> CIImage {
        let size = CGSize(width: 300, height: 360)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let c = ctx.cgContext
            func paint(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ rect: CGRect) {
                c.setFillColor(UIColor(red: r, green: g, blue: b, alpha: 1).cgColor); c.fillEllipse(in: rect)
            }
            c.setFillColor(UIColor(red: 0.5, green: 0.6, blue: 0.65, alpha: 1).cgColor); c.fill(CGRect(origin: .zero, size: size))
            paint(skin.0, skin.1, skin.2, CGRect(x: 60, y: 40, width: 180, height: 270))
            for x in [110.0, 190.0] {
                paint(0.95, 0.94, 0.92, CGRect(x: x - 20, y: 140, width: 40, height: 18))
                paint(0.1, 0.08, 0.07, CGRect(x: x - 8, y: 141, width: 16, height: 16))
            }
            paint(skin.0 * 0.85, skin.1 * 0.75, skin.2 * 0.75, CGRect(x: 90, y: 160, width: 40, height: 14))
            paint(skin.0 * 0.8, skin.1 * 0.6, skin.2 * 0.6, CGRect(x: 197, y: 207, width: 7, height: 7))
            paint(0.7, 0.3, 0.3, CGRect(x: 115, y: 245, width: 70, height: 26))
            c.setFillColor(UIColor(red: 0.92, green: 0.86, blue: 0.68, alpha: 1).cgColor); c.fill(CGRect(x: 130, y: 250, width: 40, height: 10))
            // Pores: every second pixel a little darker.
            c.setFillColor(UIColor(white: 0, alpha: 0.05).cgColor)
            for y in stride(from: 0, to: 360, by: 2) { for x in stride(from: 0, to: 300, by: 2) { c.fill(CGRect(x: x, y: y, width: 1, height: 1)) } }
        }
        return CIImage(cgImage: image.cgImage!)
    }

    /// Its outlines, counted from the bottom like Vision does.
    private var outline: SkinRenderer.Outline {
        func oval(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double) -> [CGPoint] {
            (0..<12).map { CGPoint(x: x + cos(Double($0) * .pi / 6) * rx, y: 360 - y + sin(Double($0) * .pi / 6) * ry) }
        }
        var o = SkinRenderer.Outline(box: CGRect(x: 60, y: 50, width: 180, height: 200))
        o.contour = [CGPoint(x: 60, y: 200), CGPoint(x: 150, y: 50), CGPoint(x: 240, y: 200)]
        o.eyes = [oval(110, 149, 20, 9), oval(190, 149, 20, 9)]
        o.brows = [oval(110, 122, 22, 4), oval(190, 122, 22, 4)]
        o.outerLips = oval(150, 258, 35, 13)
        o.innerLips = oval(150, 255, 24, 7)
        o.nose = [CGPoint(x: 150, y: 210), CGPoint(x: 135, y: 145), CGPoint(x: 165, y: 145)]
        return o
    }

    /// Mean colour around a place counted from the top left.
    private func colour(_ image: CIImage, _ x: Int, _ y: Int, _ side: Int = 4) -> [Double] {
        var px = [UInt8](repeating: 0, count: side * side * 4)
        PhotoRenderer.context.render(image, toBitmap: &px, rowBytes: side * 4, bounds: CGRect(x: x, y: 360 - y - side, width: side, height: side),
                                     format: .RGBA8, colorSpace: PhotoRenderer.sRGB)
        return (0..<3).map { c in stride(from: c, to: px.count, by: 4).map { Double(px[$0]) }.reduce(0, +) / Double(side * side) }
    }

    private func spread(_ image: CIImage) -> Double {
        var px = [UInt8](repeating: 0, count: 16 * 16 * 4)
        PhotoRenderer.context.render(image, toBitmap: &px, rowBytes: 64, bounds: CGRect(x: 142, y: 360 - 96, width: 16, height: 16),
                                     format: .RGBA8, colorSpace: PhotoRenderer.sRGB)
        let v = stride(from: 1, to: px.count, by: 4).map { Double(px[$0]) }
        return (v.max() ?? 0) - (v.min() ?? 0)
    }

    func testEachToolChangesItsPartOnly() {
        for tint in [(0.88, 0.69, 0.59), (0.42, 0.28, 0.21)] as [(CGFloat, CGFloat, CGFloat)] {
            let photo = photo(skin: tint)
            SkinRenderer.remember(outline, in: photo)
            XCTAssertTrue(SkinRenderer.hasFace(photo))
            let clear = colour(photo, 212, 208)
            var s = SkinEdit(); s.spots = 100
            let spots = SkinRenderer.apply(s, to: photo)
            let was = abs(colour(photo, 199, 209)[1] - clear[1]), now = abs(colour(spots, 199, 209)[1] - clear[1])
            XCTAssertLessThan(now, was * 0.4, "the spot goes")
            XCTAssertEqual(colour(spots, 188, 147)[0], colour(photo, 188, 147)[0], accuracy: 2, "the pupil is no spot")

            s = SkinEdit(); s.eyes = 100
            let eyes = SkinRenderer.apply(s, to: photo)
            XCTAssertGreaterThan(colour(eyes, 108, 167)[1], colour(photo, 108, 167)[1] + 3, "lighter under the eye")

            s = SkinEdit(); s.teeth = 100
            let teeth = SkinRenderer.apply(s, to: photo)
            let yellow = colour(photo, 148, 253), white = colour(teeth, 148, 253)
            XCTAssertLessThan(white[0] - white[2], (yellow[0] - yellow[2]) * 0.6, "less yellow")

            s = SkinEdit(); s.smooth = 100; s.texture = 100
            let smooth = SkinRenderer.apply(s, to: photo)
            XCTAssertGreaterThan(spread(smooth), spread(photo) * 0.8, "pores stay")
            s.texture = 0
            XCTAssertLessThan(spread(SkinRenderer.apply(s, to: photo)), spread(photo) * 0.6, "and go when asked to")

            s = SkinEdit(); s.smooth = 100
            XCTAssertLessThan(spread(SkinRenderer.apply(s, to: photo)), spread(photo) * 0.7, "Smooth alone is enough to see it")

            for image in [spots, eyes, teeth, smooth] {
                XCTAssertEqual(image.extent, photo.extent)
                for c in 0..<3 { XCTAssertEqual(colour(image, 10, 100)[c], colour(photo, 10, 100)[c], accuracy: 1, "the background stays") }
            }
        }
    }

    func testEachPresetIsStrongerThanTheOneBefore() {
        let photo = photo()
        SkinRenderer.remember(outline, in: photo)
        let clear = colour(photo, 212, 208)[1]
        var pores = spread(photo), spot = abs(colour(photo, 199, 209)[1] - clear)
        for preset in SkinEdit.Preset.allCases {
            var s = SkinEdit()
            s.allFaces = false
            s.set(preset)
            XCTAssertEqual(s.preset, preset)
            XCTAssertFalse(s.allFaces, "a preset leaves the choice of faces")
            let out = SkinRenderer.apply(s, to: photo)
            let newPores = spread(out), newSpot = abs(colour(out, 199, 209)[1] - colour(out, 212, 208)[1])
            XCTAssertLessThan(newPores, pores, preset.rawValue)
            XCTAssertLessThan(newSpot, spot, preset.rawValue)
            pores = newPores; spot = newSpot
            s.smooth -= 1
            XCTAssertNil(s.preset)
            s.set(nil)
            XCTAssertTrue(s.isIdle)
        }
    }

    func testTheFaceFillsTheStage() throws {
        let photo = photo()
        SkinRenderer.remember(outline, in: photo)
        let face = try XCTUnwrap(SkinRenderer.mainFace(in: photo))
        XCTAssertTrue(CGRect(x: 0, y: 0, width: 1, height: 1).insetBy(dx: -0.001, dy: -0.001).contains(face))
        XCTAssertEqual(face.midX, 0.5, accuracy: 0.02)

        // A small face right of the middle of a wide photo on an upright stage.
        let small = CGRect(x: 0.6, y: 0.3, width: 0.1, height: 0.2), stage = CGSize(width: 400, height: 500)
        let fit = FaceZoom(face: small, photo: CGSize(width: 1500, height: 1000), stage: stage)
        XCTAssertEqual(fit.zoom, 4)
        let x = small.midX * 400, middle = fit.anchor.x * 400 + (x - fit.anchor.x * 400) * fit.zoom
        XCTAssertEqual(middle, 200, accuracy: 0.5)
        // At the edge the picture still covers the stage.
        let edge = FaceZoom(face: CGRect(x: 0, y: 0, width: 0.2, height: 0.3), photo: CGSize(width: 400, height: 500), stage: stage)
        XCTAssertEqual(edge.anchor, .topLeading)
        XCTAssertEqual(FaceZoom(face: CGRect(x: 0, y: 0, width: 1, height: 1), photo: CGSize(width: 400, height: 500), stage: stage).zoom, 1)
    }

    /// Opening Skin and touching a preset ask for the same faces at the same time.
    func testAPhotoIsMeasuredOnceForAllWhoAsk() {
        let store = RecentPhotos<Int>(), photo = CIImage(color: .red)
        let lock = NSLock()
        nonisolated(unsafe) var runs = 0
        DispatchQueue.concurrentPerform(iterations: 4) { _ in
            let value = store.value(of: photo) {
                lock.lock(); runs += 1; lock.unlock()
                Thread.sleep(forTimeInterval: 0.1)
                return 7
            }
            XCTAssertEqual(value, 7)
        }
        XCTAssertEqual(runs, 1)
    }

    func testRecipeKeepsSkinAndAPhotoWithoutFaceStays() throws {
        var r = PhotoRecipe()
        r.skin = SkinEdit()
        r.skin?.smooth = 40
        XCTAssertFalse(r.isNeutral)
        XCTAssertEqual(try JSONDecoder().decode(PhotoRecipe.self, from: JSONEncoder().encode(r)), r)
        let plain = CIImage(color: CIColor(red: 0.4, green: 0.5, blue: 0.6)).cropped(to: CGRect(x: 0, y: 0, width: 300, height: 360))
        let out = SkinRenderer.apply(r.skin!, to: plain)
        XCTAssertEqual(colour(out, 100, 100), colour(plain, 100, 100))
    }
}
