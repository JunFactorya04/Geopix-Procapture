import XCTest
@testable import GeopixProCapture

/// Star Focus: star size, the search for the sharpest point, and the pixel check.
final class StarFocusTests: XCTestCase {
    /// Stars as blurred dots (sigma in pixels), stretched along x and y by `trail` pixels.
    private func sky(_ width: Int, _ height: Int, stars: [CGPoint], sigma: Double, flux: Double = 3000, trail: CGPoint = .zero) -> GreyImage {
        var light = [Double](repeating: 18, count: width * height)
        var noise = SeededRandom(seed: 3)
        for i in light.indices { light[i] += noise.next(4) }
        let parts = trail == .zero ? 1 : 15
        for star in stars {
            for part in 0..<parts {
                let t = parts == 1 ? 0 : Double(part) / Double(parts - 1) - 0.5
                let cx = star.x + trail.x * t, cy = star.y + trail.y * t, reach = Int(sigma * 4) + 2
                for y in max(0, Int(cy) - reach)...min(height - 1, Int(cy) + reach) {
                    for x in max(0, Int(cx) - reach)...min(width - 1, Int(cx) + reach) {
                        let d = pow(Double(x) - cx, 2) + pow(Double(y) - cy, 2)
                        light[y * width + x] += flux / Double(parts) / (2 * .pi * sigma * sigma) * exp(-d / (2 * sigma * sigma))
                    }
                }
            }
        }
        return GreyImage(width: width, height: height, pixels: light.map { UInt8(min($0, 255)) })
    }

    private func field(_ width: Int, _ height: Int) -> [CGPoint] {
        var random = SeededRandom(seed: 11)
        return (0..<120).map { _ in CGPoint(x: 15 + random.next(Double(width - 30)), y: 15 + random.next(Double(height - 30))) }
    }

    func testStarSizeGrowsWithBlur() throws {
        let spot = [CGPoint(x: 60.3, y: 59.6)]
        let sharp = try XCTUnwrap(StarMeter.stars(in: sky(120, 120, stars: spot, sigma: 1.2)).first)
        let soft = try XCTUnwrap(StarMeter.stars(in: sky(120, 120, stars: spot, sigma: 3)).first)
        XCTAssertEqual(sharp.x, 60.3, accuracy: 0.3)
        XCTAssertEqual(sharp.y, 59.6, accuracy: 0.3)
        XCTAssertLessThan(sharp.stretch, 1.15)
        XCTAssertGreaterThan(soft.hfd, sharp.hfd * 1.8)
    }

    func testHotPixelIsNoStar() {
        var image = sky(120, 120, stars: [], sigma: 1)
        image.pixels[60 * 120 + 60] = 240
        XCTAssertTrue(StarMeter.stars(in: image).isEmpty)
    }

    func testReportTellsSharpSoftAndTrailing() {
        let stars = field(900, 600)
        XCTAssertEqual(StarReport.make(sky(900, 600, stars: stars, sigma: 1.2)).verdict, .sharp)
        XCTAssertEqual(StarReport.make(sky(900, 600, stars: stars, sigma: 3.2, flux: 9000)).verdict, .soft)
        XCTAssertEqual(StarReport.make(sky(900, 600, stars: stars, sigma: 1.2, flux: 6000, trail: CGPoint(x: 8, y: 5))).verdict, .trailing)
        XCTAssertEqual(StarReport.make(sky(900, 600, stars: [], sigma: 1.2)).verdict, .noStars)
    }

    /// A lens with play and an end stop just past infinity.
    private struct Lens {
        var position: Double
        var play = 2
        var stop = Double.infinity
        private var direction = 0
        private var slack = 0

        init(position: Double, play: Int = 2, stop: Double = .infinity) {
            (self.position, self.play, self.stop) = (position, play, stop)
        }

        mutating func turn(_ commands: Int) {
            let way = commands < 0 ? -1 : 1
            if way != direction { slack = play; direction = way }
            for _ in 0..<abs(commands) {
                if slack > 0 { slack -= 1 } else { position = min(position + Double(way), stop) }
            }
        }
    }

    /// Returns how many commands from the best place (0) the search ended, nil when it gave up.
    private func search(_ start: Lens, blurPerCommand: Double) -> Double? {
        var lens = start, search = StarFocusSearch(), noise = SeededRandom(seed: 5)
        func size() -> Double? {
            let blur = abs(lens.position) * blurPerCommand
            return blur > 16 ? nil : (2.6 * 2.6 + pow(1.4 * blur, 2)).squareRoot() * (0.96 + noise.next(0.08))
        }
        var action = search.next(size())
        for _ in 0..<200 {
            switch action {
            case .move(let count):
                lens.turn(count)
                if let more = search.takeSecond() { lens.turn(more) }
                action = search.next(size())
            case .done: return abs(lens.position)
            case .failed: return nil
            }
        }
        return nil
    }

    func testFindsTheSharpestPointFromBothSides() throws {
        for start in [-9.0, -3, 0, 4, 11] {
            let off = try XCTUnwrap(search(Lens(position: start), blurPerCommand: 0.8), "from \(start)")
            XCTAssertLessThanOrEqual(off * 0.8, 1.7, "from \(start)")
        }
    }

    func testEndStopRightBehindInfinity() throws {
        let off = try XCTUnwrap(search(Lens(position: 1, stop: 2), blurPerCommand: 0.8))
        XCTAssertLessThanOrEqual(off, 2)
    }

    func testGivesUpWithoutAStar() {
        XCTAssertNil(search(Lens(position: 500), blurPerCommand: 1))
    }

    /// Started so far out that no star shows, on either side.
    func testFindsTheStarFromFarOut() throws {
        for start in [-40.0, 45] {
            let off = try XCTUnwrap(search(Lens(position: start), blurPerCommand: 0.8), "from \(start)")
            XCTAssertLessThanOrEqual(off * 0.8, 1.7, "from \(start)")
        }
    }

    /// The lens did not come back to the right place: the search looks again instead of giving up.
    func testLooksAgainWhenTheReturnMissed() {
        var search = StarFocusSearch(), place = 0, best = 0, bumped = false, done = false
        var action = search.next(3)
        for _ in 0..<120 {
            guard case .move(let count) = action else { break }
            place -= count
            if let more = search.takeSecond() {
                place -= more
                if !bumped { best = place + 5; bumped = true }
            }
            action = search.next((2.5 * 2.5 + pow(Double(place - best), 2)).squareRoot())
        }
        if case .done(let hfd) = action { done = hfd < 3.4 }
        XCTAssertTrue(bumped && done, "\(action)")
    }

    func testLongestTimeForRoundStars() throws {
        // a7 IV, 24 mm f/2.8: 36 mm over 7008 pixels.
        let seconds = try XCTUnwrap(StarTime.longest(aperture: 2.8, focal: 24, focal35: 24, pixelsAcross: 7008))
        XCTAssertEqual(seconds, 10.5, accuracy: 0.1)
        XCTAssertNil(StarTime.longest(aperture: 2.8, focal: 0, focal35: 0, pixelsAcross: 7008))
    }

    func testSonyMagnifierValue() {
        let offered: [Int64] = [0, 10 << 32, 55 << 32, 110 << 32]
        XCTAssertEqual(SonyMagnifier.value(at: CGPoint(x: 0.5, y: 0.5), offered: offered), 110 << 32 | 320 << 16 | 240)
        XCTAssertEqual(SonyMagnifier.value(at: nil, offered: offered), 0)
        XCTAssertNil(SonyMagnifier.value(at: CGPoint(x: 0.5, y: 0.5), offered: []))
    }

    @MainActor
    func testFocusesAndChecksOnTheDemoSky() async throws {
        let model = CameraModel()
        model.startSimulatedCamera(name: "Sony ILCE-7M4")
        defer { model.disconnect() }
        let focus = StarFocus(camera: model)
        focus.focus()
        for _ in 0..<1800 where focus.phase.isBusy { try await Task.sleep(for: .milliseconds(50)) }
        guard case .focused(let size) = focus.note else { return XCTFail("\(focus.note)") }
        XCTAssertFalse(focus.usesPhotos)
        XCTAssertLessThan(size, 4)
        focus.check()
        for _ in 0..<600 where focus.phase.isBusy { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(focus.report?.verdict, .sharp)
        XCTAssertEqual(focus.samples.count, 5)
    }
}
