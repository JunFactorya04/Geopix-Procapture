import XCTest
@testable import GeopixProCapture

/// Auto Ramp AI: replaying shoots, learning from them, keeping them.
final class RampTunerTests: XCTestCase {
    private let isos: [Double] = [100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250, 1600, 2000, 2500, 3200]
    private let shutters: [Double] = (-24...8).map { pow(2, Double($0) / 3) }

    private func shoot(_ kind: RampShoot.Kind = .timelapse, photos: Int = 400, interval: Double = 5,
                       night: Double = 0.1, ev: (Double) -> Double = { _ in 0 }, light: (Int) -> Double) -> RampShoot {
        var shoot = RampShoot(kind: kind, interval: interval, maxISO: 3200, shutters: shutters, isos: isos, tuning: .init(night: night))
        shoot.samples = (0..<photos).map { n in
            .init(t: Double(n) * interval, level: light(n), clipped: 0, shutter: 1, iso: 100, live: nil, ev: ev(light(0) - light(n)))
        }
        return shoot
    }

    private func dusk(_ n: Int) -> Double { -3 - 6 / (1 + exp((200 - Double(n)) / 30)) }

    func testMultiAndTrailAgreeOnIdenticalLight() {
        var data = shoot(.multi, interval: 15) { -3 - 3 * Double($0) / 400 }
        let score = RampTuner.replay(data, .init())
        data.kind = .trail
        XCTAssertLessThan(score.off, 0.3)
        XCTAssertEqual(score.off, RampTuner.replay(data, .init()).off)
    }

    func testReplayFollowsTheLight() {
        let score = RampTuner.replay(shoot(light: dusk), .init())
        XCTAssertEqual(score.photos, 399)
        XCTAssertLessThan(score.off, 0.3)
        XCTAssertEqual(score.turns, 0, "the light goes one way")
        let bulb = RampTuner.replay(shoot(.trail, interval: 15) { -3 - 3 * Double($0) / 400 }, .init())
        XCTAssertLessThan(bulb.off, 0.3)
    }

    func testSuggestsOnlyWhatIsBetter() throws {
        // Clouds that come and go while it gets dark.
        let shoots = [0.5, 0.7].map { speed in shoot { self.dusk($0) + 0.4 * sin(Double($0) * speed) } }
        var bad = ExposureRamp.Tuning()
        bad.seconds = 8
        bad.tolerance = 0.2
        let found = try XCTUnwrap(RampTuner.suggest(shoots, now: bad))
        XCTAssertLessThan(found.after.cost, found.before.cost * RampTuner.better)
        XCTAssertEqual(found.after.cost, RampTuner.total(shoots.map { RampTuner.replay($0, found.tuning) }).cost)
        XCTAssertEqual(found.tuning.protect, 0, "not a thing it can judge")
        XCTAssertNil(RampTuner.suggest([shoot(photos: 30, light: dusk)], now: bad), "too few photos")
    }

    func testNightLookComesFromTheChosenEV() {
        // One stop brighter by hand once four stops were lost.
        let brighter = shoot(ev: { $0 > 4 ? 1 : 0 }, light: dusk)
        XCTAssertLessThan(RampTuner.night([brighter], now: 0.1), 0.05)
        XCTAssertEqual(RampTuner.night([shoot(light: dusk)], now: 0.1), 0.1, accuracy: 0.0001, "left alone: as it was")
        XCTAssertGreaterThan(RampTuner.night([shoot(ev: { $0 > 4 ? -0.67 : 0 }, light: dusk)], now: 0.1), 0.15)
        XCTAssertEqual(RampTuner.night([shoot(ev: { _ in 1 }, light: dusk)], now: 0.1), 0.1, accuracy: 0.0001, "brighter all day is not about night")
    }

    func testProtectHighlightsLowersTheTargetAndLetsGo() {
        var ramp = ExposureRamp()
        ramp.tuning.protect = 2.0 / 3
        let camera = ExposureRamp.Exposure(shutter: 1, iso: 200)
        let range = ExposureRamp.Range(shutters: [1], isos: isos, maxShutter: 1, maxISO: 3200)
        ramp.start(with: .init(level: -3, clipped: 0), at: camera)
        for _ in 0..<12 { _ = ramp.add(.init(level: -3, clipped: 0.1, exposure: camera), camera: camera, range: range, interval: 5) }
        XCTAssertEqual(ramp.guarded, 2.0 / 3, accuracy: 0.001)
        for _ in 0..<30 { _ = ramp.add(.init(level: -3, clipped: 0, exposure: camera), camera: camera, range: range, interval: 5) }
        XCTAssertEqual(ramp.guarded, 0, accuracy: 0.001)
    }

    func testTheLiveViewConfirmsASuddenChange() {
        func after(live: Double?) -> ExposureRamp.Decision {
            var ramp = ExposureRamp()
            let camera = ExposureRamp.Exposure(shutter: 1, iso: 200)
            ramp.start(with: .init(level: -3, clipped: 0), at: camera)
            return ramp.add(.init(level: -4, clipped: 0, exposure: camera), camera: camera,
                            range: .init(shutters: [1], isos: isos, maxShutter: 1, maxISO: 3200), interval: 30, live: live)
        }
        XCTAssertEqual(after(live: nil), .hold)
        XCTAssertEqual(after(live: 0), .hold, "only the photo saw it")
        XCTAssertNotEqual(after(live: -0.9), .hold)
    }

    @MainActor
    func testBookKeepsShootsAndTuning() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let book = RampBook(root: root), one = shoot(photos: 25, light: dusk)
        book.keep(shoot(photos: 5, light: dusk))
        XCTAssertTrue(book.shoots.isEmpty, "a test, not a shoot")
        book.keep(one)
        book.keep(one)
        XCTAssertEqual(book.shoots.count, 1)
        var tuning = ExposureRamp.Tuning()
        tuning.seconds = 30
        book.set(tuning, for: .trail)
        for _ in 0..<100 where RampBook(root: root).shoots.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        let again = RampBook(root: root)
        XCTAssertEqual(again.shoots.first?.samples.count, 25)
        XCTAssertEqual(again.tuning(.trail).seconds, 30)
        XCTAssertEqual(again.tuning(.timelapse), .init())
    }
}
