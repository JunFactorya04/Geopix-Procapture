import XCTest
@testable import GeopixProCapture

/// The turning sky of the Star Trail tests, laid on itself: round stars, less noise, no aircraft.
final class MilkyWayTests: XCTestCase {
    private static let count = 9
    private static let photos = (0..<count).map(StarTrailTests.photo)
    private static let width = StarTrailTests.width, height = 320, land = 270

    /// The scene's sky, as if painted.
    private static let sky: [UInt8] = (0..<width * height).map { $0 / width < land ? 255 : 0 }

    /// Stacked once for all tests.
    private static let made: (MilkyWay.Survey, MilkyWay.Picture)? = {
        let photos = MilkyWayTests.photos
        guard let survey = try? MilkyWay.survey(count: photos.count, load: { photos[$0] }),
              let picture = try? MilkyWay.stack(survey, sky: MilkyWayTests.sky, load: { photos[$0] }) else { return nil }
        return (survey, picture)
    }()

    private func stack() throws -> (MilkyWay.Survey, MilkyWay.Picture) { try XCTUnwrap(Self.made, "the photos line up") }

    private func light(_ image: Bitmap, _ x: Double, _ y: Double) -> Double {
        var most = 0.0
        for v in Int(y.rounded()) - 1...Int(y.rounded()) + 1 {
            for u in Int(x.rounded()) - 1...Int(x.rounded()) + 1 { most = max(most, Double(image.data[(v * image.width + u) * 4 + 1])) }
        }
        return most
    }

    /// Noise of the land, where there is nothing else.
    private func noise(_ image: Bitmap) -> Double {
        var values: [Double] = []
        for y in 285..<295 { for x in 100..<300 { values.append(Double(image.data[(y * image.width + x) * 4 + 1])) } }
        let mean = values.reduce(0, +) / Double(values.count)
        return (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)).squareRoot()
    }

    func testStarsLieOnEachOther() throws {
        let (survey, picture) = try stack(), image = picture.bitmap(), one = Self.photos[survey.reference]
        XCTAssertGreaterThanOrEqual(survey.used.count, Self.count - 1)
        XCTAssertLessThan(survey.miss, 0.7)
        var stacked = 0.0, single = 0.0, n = 0
        for star in StarTrailTests.stars where star.light > 110 {
            let p = StarTrailTests.turned(star.x, star.y, by: Double(survey.reference))
            guard p.x > 60, p.y > 60, p.x < 420, p.y < 220 else { continue }
            stacked += light(image, p.x, p.y)
            single += light(one, p.x, p.y)
            n += 1
        }
        XCTAssertGreaterThan(n, 5)
        XCTAssertGreaterThan(stacked, single * 0.85, "a star keeps its height")
        XCTAssertLessThan(noise(image), noise(one) * 0.5)
    }

    func testAircraftStaysOut() throws {
        let (survey, picture) = try stack(), image = picture.bitmap(), i = survey.reference
        var bright = 0
        for x in 20 + i * 38..<44 + i * 38 where image.data[((90 + i * 5) * Self.width + x) * 4 + 1] > 80 { bright += 1 }
        XCTAssertLessThan(bright, 6)
    }

    /// The land is the plain mean and does not move with the stars.
    func testLandStands() throws {
        let image = try stack().1.bitmap()
        var sum = 0.0
        for x in 100..<400 { sum += Double(image.data[(300 * Self.width + x) * 4 + 1]) }
        XCTAssertEqual(sum / 300, 13.5, accuracy: 1.5)
    }

    func testTooFewPhotosNoStarsAndCancel() throws {
        let photos = Self.photos
        XCTAssertThrowsError(try MilkyWay.survey(count: 3, load: { photos[$0] }))
        let empty = Bitmap(width: Self.width, height: Self.height)
        for i in 0..<Self.width * Self.height * 4 { empty.data[i] = 60 }
        XCTAssertThrowsError(try MilkyWay.survey(count: 6, load: { _ in empty }))
        XCTAssertNil(try MilkyWay.survey(count: 9, load: { photos[$0] }, cancelled: { true }))
    }

    func testFinishAtZeroChangesNothing() throws {
        let picture = try stack().1
        let same = MilkyWay.finish(picture, sky: Self.sky, .init(denoise: 0, sharpen: 0, glow: 0, pop: 0, light: 0))
        var most = 0
        for i in 0..<Self.width * Self.height * 3 { most = max(most, abs(Int(same.data[i]) - Int(picture.data[i]))) }
        XCTAssertLessThan(most, 256, "less than one step of a JPEG")
    }

    func testBrushPaintsSkyAndLand() {
        var mask = SkyMask(allSky: 60, 40)
        mask.paint(.init(sky: false, radius: 0.1, points: [CGPoint(x: 0.2, y: 0.8), CGPoint(x: 0.6, y: 0.8)]))
        XCTAssertLessThan(mask.values[32 * 60 + 24], 0.1)
        XCTAssertGreaterThan(mask.values[5 * 60 + 24], 0.9)
        mask.paint(.init(sky: true, radius: 0.1, points: [CGPoint(x: 0.4, y: 0.8)]))
        XCTAssertGreaterThan(mask.values[32 * 60 + 24], 0.9)
    }
}
