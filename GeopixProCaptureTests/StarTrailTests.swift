import XCTest
@testable import GeopixProCapture

/// Twelve small photos of a turning sky over dark land: the stars become trails, all else stays out.
final class StarTrailTests: XCTestCase {
    static let width = 480, height = 320, land = 270, count = 12
    /// The pole, and the turn from photo to photo.
    private static let pole = (x: 200.0, y: -60.0), turn = 0.016
    private static let hot = [(x: 60, y: 300), (x: 333, y: 41)]

    private struct Random {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 33) / Double(1 << 31)
        }
    }

    static let stars: [(x: Double, y: Double, light: Double)] = {
        var random = Random(state: 7)
        return (0..<170).map { _ in (random.next() * 560 - 40, random.next() * 340 - 40, 60 + random.next() * 110) }
    }()

    static func turned(_ x: Double, _ y: Double, by photos: Double) -> (x: Double, y: Double) {
        let a = turn * photos, u = x - pole.x, v = y - pole.y
        return (pole.x + u * cos(a) - v * sin(a), pole.y + u * sin(a) + v * cos(a))
    }

    /// Where the aircraft is in photo i: a short line, seen once in each place.
    private static func plane(_ i: Int) -> (x: Range<Int>, y: Int) { (20 + i * 38..<44 + i * 38, 90 + i * 5) }

    static func photo(_ i: Int) -> Bitmap {
        var random = Random(state: UInt64(1000 + i)), grey = [Double](repeating: 0, count: width * height)
        for y in 0..<height { for x in 0..<width { grey[y * width + x] = (y < land ? 34 : 14) + (random.next() - 0.5) * 6 } }
        for star in stars {
            let (sx, sy) = turned(star.x, star.y, by: Double(i))
            for y in max(Int(sy) - 4, 0)..<max(min(Int(sy) + 6, land), max(Int(sy) - 4, 0)) {
                for x in max(Int(sx) - 4, 0)..<max(min(Int(sx) + 6, width), max(Int(sx) - 4, 0)) {
                    let u = Double(x) - sx, v = Double(y) - sy
                    grey[y * width + x] += star.light * exp(-(u * u + v * v) / 2.4)
                }
            }
        }
        let dash = plane(i)
        for x in dash.x where x < width { for y in dash.y...dash.y + 1 { grey[y * width + x] = 220 } }
        for p in hot { grey[p.y * width + p.x] = 200 }
        let image = Bitmap(width: width, height: height)
        for p in grey.indices {
            for c in 0..<3 { image.data[p * 4 + c] = UInt8(min(max(grey[p], 0), 255)) }
            image.data[p * 4 + 3] = 255
        }
        return image
    }

    static let photos = (0..<count).map(photo)

    /// Each style is made once for all tests.
    private static let made: [StarTrail.Style: (image: Bitmap, drift: SkyDrift?)] = {
        let photos = StarTrailTests.photos
        return Dictionary(uniqueKeysWithValues: StarTrail.Style.allCases.compactMap { style in
            (try? StarTrail.make(count: photos.count, style: style, gap: 0.2, load: { photos[$0] })).flatMap { $0 }.map { (style, $0) }
        })
    }()

    private func make(_ style: StarTrail.Style) throws -> (image: Bitmap, drift: SkyDrift?) { try XCTUnwrap(Self.made[style]) }

    /// Brightest of the nine pixels at a place.
    private func light(_ image: Bitmap, _ x: Double, _ y: Double) -> Double {
        var most = 0.0
        for v in Int(y.rounded()) - 1...Int(y.rounded()) + 1 {
            for u in Int(x.rounded()) - 1...Int(x.rounded()) + 1 { most = max(most, Double(image.data[(v * image.width + u) * 4 + 1])) }
        }
        return most
    }

    /// Bright stars that stay well inside the sky in all photos.
    private var whole: [(x: Double, y: Double, light: Double)] {
        Self.stars.filter { star in
            star.light > 110 && (0..<Self.count).allSatisfy {
                let p = Self.turned(star.x, star.y, by: Double($0))
                return p.x > 12 && p.y > 12 && p.x < Double(Self.width) - 12 && p.y < Double(Self.land) - 12
            }
        }
    }

    func testFindsTheWayOfTheStars() throws {
        let drift = try XCTUnwrap(try make(.line).drift)
        for (x, y) in [(40.0, 40.0), (240, 130), (440, 40), (60, 240), (430, 240)] {
            let to = Self.turned(x, y, by: 1), d = drift.at(x, y)
            XCTAssertEqual(d.dx, to.x - x, accuracy: 0.6, "at \(x), \(y)")
            XCTAssertEqual(d.dy, to.y - y, accuracy: 0.6, "at \(x), \(y)")
        }
    }

    func testTrailsAreJoined() throws {
        let image = try make(.line).image
        XCTAssertGreaterThan(whole.count, 5)
        for star in whole {
            for i in 0..<Self.count {
                let p = Self.turned(star.x, star.y, by: Double(i))
                XCTAssertGreaterThan(light(image, p.x, p.y), 34 + star.light * 0.5, "photo \(i)")
            }
        }
    }

    func testAircraftAndHotPixelsStayOut() throws {
        let image = try make(.line).image
        // The mean keeps a twelfth of the aircraft: 15 levels over the sky of 34.
        var bright = 0, all = 0
        for i in 0..<Self.count {
            let dash = Self.plane(i)
            for x in dash.x where x < Self.width {
                all += 1
                if image.data[(dash.y * Self.width + x) * 4 + 1] > 70 { bright += 1 }
            }
        }
        // A star's trail crosses the way here and there.
        XCTAssertLessThan(Double(bright) / Double(all), 0.3)
        XCTAssertLessThan(image.data[(Self.hot[0].y * Self.width + Self.hot[0].x) * 4 + 1], 30, "on the land")
        XCTAssertLessThan(image.data[(Self.hot[1].y * Self.width + Self.hot[1].x) * 4 + 1], 150, "in the sky")
    }

    /// Slanted lines have bright spots all along, as the lanes of the demo's running track do.
    func testAPatternIsNoSky() throws {
        let photos = (0..<6).map { i -> Bitmap in
            let image = Bitmap(width: Self.width, height: Self.height)
            for y in 0..<Self.height {
                for x in 0..<Self.width {
                    let line = y > 150 && (x * 3 + y * 2 * (x / 80 - 3)) % 190 < 7
                    for c in 0..<3 { image.data[(y * Self.width + x) * 4 + c] = UInt8((line ? 230 : 120) - i * 6) }
                    image.data[(y * Self.width + x) * 4 + 3] = 255
                }
            }
            return image
        }
        XCTAssertGreaterThan(SkyStars.find(photos[0]).count, 100, "the pattern looks like stars")
        let made = try XCTUnwrap(try StarTrail.make(count: 6, style: .line, gap: 0.2, load: { photos[$0] }))
        XCTAssertNil(made.drift)
    }

    func testLandIsTheMean() throws {
        let image = try make(.line).image
        var sum = 0.0
        for x in 100..<400 { sum += Double(image.data[(300 * Self.width + x) * 4 + 1]) }
        XCTAssertEqual(sum / 300, 13.5, accuracy: 1.5)
    }

    func testCometFadesInFromTheStart() throws {
        let line = try make(.line).image, comet = try make(.comet).image
        var first = 0.0, last = 0.0
        for star in whole {
            let a = Self.turned(star.x, star.y, by: 0), b = Self.turned(star.x, star.y, by: Double(Self.count - 1))
            first += light(comet, a.x, a.y) / light(line, a.x, a.y)
            last += light(comet, b.x, b.y) / light(line, b.x, b.y)
        }
        XCTAssertLessThan(first / Double(whole.count), 0.6)
        XCTAssertGreaterThan(last / Double(whole.count), 0.95)
    }

    /// A picture after every photo: the line grows, the comet's head moves on and its tail fades.
    func testGrowsPhotoByPhoto() throws {
        let photos = Self.photos
        func frames(_ style: StarTrail.Style) throws -> [Bitmap] {
            var all: [Bitmap] = []
            _ = try StarTrail.make(count: Self.count, style: style, gap: 0.2, load: { photos[$0] }, each: { all.append($0) })
            return all
        }
        let line = try frames(.line), comet = try frames(.comet), back = try frames(.reversed)
        XCTAssertEqual(line.count, Self.count)
        XCTAssertEqual(comet.count, Self.count)
        let whole = try make(.line).image
        XCTAssertEqual(memcmp(line[Self.count - 1].data, whole.data, whole.count), 0, "the last picture is the photo")
        let end = Self.count - 1
        var early = 0.0, late = 0.0, tail = 0.0, head = 0.0, first = 0.0
        for star in self.whole {
            let a = Self.turned(star.x, star.y, by: 0), b = Self.turned(star.x, star.y, by: Double(end))
            early += light(line[2], b.x, b.y)
            late += light(line[end], b.x, b.y)
            tail += light(comet[end], a.x, a.y)
            head += light(comet[end], b.x, b.y)
            first += light(back[end], a.x, a.y)
        }
        XCTAssertLessThan(early, late * 0.6)
        XCTAssertLessThan(tail, head * 0.6)
        XCTAssertGreaterThan(first, head * 0.9, "reversed, the head is where the stars began")
    }

    func testTooFewPhotosAndCancel() throws {
        let photos = Self.photos
        XCTAssertThrowsError(try StarTrail.make(count: 4, style: .line, gap: 0, load: { photos[$0] }))
        XCTAssertThrowsError(try StarTrail.make(count: 12, style: .line, gap: 0, load: { $0 < 3 ? photos[$0] : nil }), "nine cannot be read")
        XCTAssertNil(try StarTrail.make(count: 12, style: .line, gap: 0, load: { photos[$0] }, cancelled: { true }))
    }
}
