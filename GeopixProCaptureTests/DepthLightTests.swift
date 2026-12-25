import XCTest
import CoreImage
@testable import GeopixProCapture

final class DepthLightTests: XCTestCase {
    private let rect = CGRect(x: 0, y: 0, width: 640, height: 360)

    /// Red, green and blue 0…255 at a place that counts from the top left.
    private func colour(_ image: CIImage, _ x: CGFloat, _ y: CGFloat) -> [Int] {
        var bytes = [UInt8](repeating: 0, count: 4)
        PhotoRenderer.context.render(image, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: x, y: rect.height - 1 - y, width: 1, height: 1),
                                     format: .RGBA8, colorSpace: PhotoRenderer.sRGB)
        return bytes.prefix(3).map(Int.init)
    }

    /// An even grey, near on the left and far on the right.
    private func scene(_ grey: CGFloat = 0.4) throws -> CIImage {
        let photo = CIImage(color: CIColor(red: grey, green: grey, blue: grey)).cropped(to: rect)
        let raw = (0..<(64 * 36)).map { Float($0 % 64 < 32 ? 9 : 2) }
        DepthFinder.remember(try XCTUnwrap(DepthMap(raw: raw, width: 64, height: 36)), of: photo)
        SkinFinder.remember(nil, of: photo)
        return photo
    }

    private func draw(_ photo: CIImage, _ change: (inout DepthLight) -> Void) -> (near: [Int], far: [Int]) {
        var r = PhotoRecipe(), d = DepthLight()
        change(&d)
        r.depth = d
        let out = PhotoRenderer.apply(r, to: photo, cube: nil)
        XCTAssertEqual(out.extent, photo.extent)
        return (colour(out, 100, 180), colour(out, 540, 180))
    }

    func testLightGoesByDistance() throws {
        let photo = try scene(), plain = colour(photo, 100, 180)[1]
        let light = draw(photo) { $0.near = 60; $0.far = -60 }
        XCTAssertGreaterThan(light.near[1], plain + 20)
        XCTAssertLessThan(light.far[1], plain - 20)
        let nearOnly = draw(photo) { $0.near = 60 }
        XCTAssertEqual(nearOnly.far[1], plain, accuracy: 3, "what is far stays")
        let warm = draw(photo) { $0.warmth = 80 }
        XCTAssertGreaterThan(warm.near[0], warm.near[2] + 20)
        XCTAssertGreaterThan(warm.far[2], warm.far[0] + 20)
    }

    func testFogGrowsWithDistance() throws {
        let photo = try scene(0.1), plain = colour(photo, 100, 180)[1]
        let fog = draw(photo) { $0.fog = 100 }
        XCTAssertEqual(fog.near[1], plain, accuracy: 4, "none in front")
        XCTAssertGreaterThan(fog.far[1], plain + 15)
    }

    func testReachMovesTheTurn() throws {
        let ramp = try XCTUnwrap(DepthMap(raw: (0..<1000).map(Float.init), width: 100, height: 10))
        let short = DepthLightRenderer.turn(ramp, reach: 20), long = DepthLightRenderer.turn(ramp, reach: 80)
        XCTAssertGreaterThan(short.from + short.to, long.from + long.to + 0.5)
        let flat = try XCTUnwrap(DepthMap(raw: [Float](repeating: 5, count: 100), width: 10, height: 10))
        let turn = DepthLightRenderer.turn(flat, reach: 50)
        XCTAssertGreaterThan(turn.to, turn.from, "an even wall does not divide by zero")
    }

    /// A red sign gets brighter and stays red; white stays white.
    func testBrightSignsKeepTheirColour() {
        let sign = DepthLightRenderer.relight((0.8, 0.1, 0.1), ev: 1.5, warmth: 0)
        XCTAssertGreaterThan(sign[0], 0.8)
        XCTAssertLessThanOrEqual(sign[0], 1)
        XCTAssertEqual(sign[1] / sign[0], 0.125, accuracy: 0.001)
        XCTAssertEqual(DepthLightRenderer.relight((1, 1, 1), ev: 1.5, warmth: 0), [1, 1, 1])
        XCTAssertEqual(DepthLightRenderer.relight((0, 0, 0), ev: 1.5, warmth: 1), [0, 0, 0])
        XCTAssertLessThanOrEqual(DepthLightRenderer.relight((1, 0.9, 0.2), ev: 0, warmth: 1).max() ?? 2, 1)
    }

    func testLookDepthDarkensTheBackgroundAndKeepsSkin() async throws {
        let photo = try scene()
        let cube = await LookStore.shared.cube(for: "Neon_Night")
        var r = PhotoRecipe()
        r.look = "Neon_Night"
        let flat = PhotoRenderer.apply(r, to: photo, cube: cube)
        r.lookDepth = true
        let deep = PhotoRenderer.apply(r, to: photo, cube: cube)
        XCTAssertLessThan(colour(deep, 540, 180)[1], colour(flat, 540, 180)[1] - 10)
        XCTAssertGreaterThan(colour(deep, 100, 180)[1], colour(flat, 100, 180)[1])
        // A person on the right: their skin is closer to the photo than the rest.
        SkinFinder.remember(CIImage(color: .white).cropped(to: rect), of: photo)
        let kept = PhotoRenderer.apply(r, to: photo, cube: cube), plain = colour(photo, 540, 180)[1]
        XCTAssertLessThan(abs(colour(kept, 540, 180)[1] - plain), abs(colour(deep, 540, 180)[1] - plain))
        r.strength = 0
        XCTAssertEqual(colour(PhotoRenderer.apply(r, to: photo, cube: cube), 540, 180)[1], plain, accuracy: 1)
    }

    /// Signs of any colour get purer, greys go teal, black and white stay.
    func testNeonNightSuitsEverySign() async {
        let cube = await LookStore.shared.cube(for: "Neon_Night")
        var r = PhotoRecipe()
        r.look = "Neon_Night"
        func look(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> [Int] {
            colour(PhotoRenderer.apply(r, to: CIImage(color: CIColor(red: red, green: green, blue: blue)).cropped(to: rect), cube: cube), 10, 10)
        }
        func spread(_ c: [Int]) -> Int { (c.max() ?? 0) - (c.min() ?? 0) }
        for (red, green, blue) in [(0.8, 0.3, 0.3), (0.8, 0.3, 0.65), (0.3, 0.75, 0.45), (0.3, 0.45, 0.8)] as [(CGFloat, CGFloat, CGFloat)] {
            let out = look(red, green, blue), before = [red, green, blue].map { Int($0 * 255) }
            XCTAssertGreaterThan(spread(out), spread(before) + 8, "\(before) \(out)")
            XCTAssertEqual(out.firstIndex(of: out.max() ?? 0), before.firstIndex(of: before.max() ?? 0), "\(before) \(out)")
        }
        let grey = look(0.35, 0.35, 0.35)
        XCTAssertGreaterThan(grey[2], grey[0] + 8)
        XCTAssertLessThan(spread(look(1, 1, 1)), 4)
        XCTAssertLessThan(look(0, 0, 0).max() ?? 255, 4)
    }

    /// The photo on the screen is never measured twice, however many were open before it.
    func testTheNewestPhotoIsRemembered() {
        let recent = RecentPhotos<Int?>()
        for i in 0..<50 {
            let photo = CIImage(color: .white).cropped(to: rect)
            var runs = 0
            for _ in 0..<3 { XCTAssertEqual(recent.value(of: photo) { runs += 1; return i }, i) }
            XCTAssertEqual(runs, 1)
        }
        let blank = CIImage(color: .black).cropped(to: rect)
        var runs = 0
        for _ in 0..<3 { XCTAssertNil(recent.value(of: blank) { runs += 1; return nil }) }
        XCTAssertEqual(runs, 1, "nothing found is an answer too")
    }

    func testDepthIsSavedWithTheEdit() throws {
        var r = PhotoRecipe()
        r.depth = DepthLight()
        r.depth?.fog = 30
        r.lookDepth = true
        XCTAssertFalse(r.isNeutral)
        XCTAssertEqual(try JSONDecoder().decode(PhotoRecipe.self, from: JSONEncoder().encode(r)), r)
        let old = try JSONDecoder().decode(PhotoRecipe.self, from: Data("{}".utf8))
        XCTAssertNil(old.depth)
        XCTAssertFalse(old.lookDepth)
        XCTAssertFalse(EffectPage.available(video: true).contains(.depth), "photos only")
    }
}
