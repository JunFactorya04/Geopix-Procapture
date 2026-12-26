import XCTest
@testable import GeopixProCapture

/// Dark and flat photos against a made-up camera with hot pixels, a glowing corner and dark edges.
final class CalibrationTests: XCTestCase {
    private static let width = 256, height = 192
    private static let hot = [(40, 50), (200, 30), (129, 150)]

    private static func pass(_ x: Int, _ y: Int) -> Double {
        let u = (Double(x) - 128) / 160, v = (Double(y) - 96) / 160
        return 1 - 0.6 * (u * u + v * v)
    }

    private static func adds(_ x: Int, _ y: Int) -> Double {
        (hot.contains { $0 == (x, y) } ? 9000 : 0) + 1500 * exp(-Double(x + y) / 40)
    }

    /// `light`: what comes from the scene, the same everywhere.
    private static func photo(_ light: Double, _ seed: Int) -> Calibration.Linear {
        let out = Calibration.Linear(width: width, height: height)
        var state = UInt64(seed + 1) &* 7919
        for y in 0..<height {
            for x in 0..<width {
                for c in 0..<3 {
                    state = state &* 6364136223846793005 &+ 1442695040888963407
                    let noise = (Double(state >> 33) / Double(1 << 31) - 0.5) * 120
                    out.data[(y * width + x) * 4 + c] = UInt16(min(max(light * pass(x, y) + adds(x, y) + noise, 0), 65535))
                }
            }
        }
        return out
    }

    private func level(_ image: Bitmap, _ x: Int, _ y: Int) -> Double {
        var sum = 0.0
        for v in y - 3...y + 3 { for u in x - 3...x + 3 { sum += Double(image.data[(v * image.width + u) * 4 + 1]) } }
        return sum / 49
    }

    func testDarkAndFlatMakeThePhotoEven() throws {
        let made = try XCTUnwrap(Calibration(darks: 8, dark: { Self.photo(0, $0) }, flats: 6, flat: { Self.photo(30000, 100 + $0) }))
        let image = try XCTUnwrap(made.apply(Self.photo(4000, 500)))
        // 4000 of 65535 in linear light is 70 on the screen.
        for (x, y) in [(128, 96), (8, 8), (247, 8), (8, 183), (247, 183), (128, 8)] {
            XCTAssertEqual(level(image, x, y), 70, accuracy: 3, "at \(x), \(y)")
        }
        for (x, y) in Self.hot { XCTAssertEqual(Double(image.data[(y * Self.width + x) * 4]), 70, accuracy: 6, "hot pixel") }
    }

    func testDarkAloneAndNoneAtAll() throws {
        let made = try XCTUnwrap(Calibration(darks: 8, dark: { Self.photo(0, $0) }, flats: 0, flat: { _ in nil }))
        let image = try XCTUnwrap(made.apply(Self.photo(4000, 500)))
        XCTAssertEqual(level(image, 128, 96), 70, accuracy: 2)
        XCTAssertLessThan(level(image, 247, 183), 62, "the corner stays dark")
        XCTAssertNil(Calibration(darks: 0, dark: { _ in nil }, flats: 0, flat: { _ in nil }))
        XCTAssertNil(Calibration(darks: 3, dark: { _ in nil }, flats: 0, flat: { _ in nil }), "none can be read")
        XCTAssertNil(made.apply(Calibration.Linear(width: 100, height: 100)), "another size")
    }

    /// A black photo taken for a flat one must not blow up the picture.
    func testABlackFlatIsLeftOut() throws {
        let made = try XCTUnwrap(Calibration(darks: 4, dark: { Self.photo(0, $0) }, flats: 2, flat: { _ in Calibration.Linear(width: 256, height: 192) }))
        let image = try XCTUnwrap(made.apply(Self.photo(4000, 500)))
        XCTAssertEqual(level(image, 128, 96), 70, accuracy: 2)
    }
}
