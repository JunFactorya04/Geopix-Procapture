import XCTest
@testable import GeopixProCapture

/// Auto Ramp: the exposure of a timelapse through sunset and sunrise.
final class AutoRampTests: XCTestCase {
    private typealias Exposure = ExposureRamp.Exposure
    private let shutters: [Double] = {
        let long: [Double] = [30, 25, 20, 15, 13, 10, 8, 6, 5, 4, 3.2, 2.5, 2, 1.6, 1.3, 1, 0.8, 0.6, 0.5, 0.4]
        let parts: [Double] = [3, 4, 5, 6, 8, 10, 13, 15, 20, 25, 30, 40, 50, 60, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000]
        return long + parts.map { (part: Double) -> Double in 1 / part }
    }()
    private let isos: [Double] = [50, 64, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250, 1600, 2000, 2500, 3200, 4000, 5000, 6400]

    private func range(interval: Double = 5, maxISO: Double = 3200) -> ExposureRamp.Range {
        .init(shutters: shutters, isos: isos, maxShutter: ExposureRamp.maxShutter(interval: interval), maxISO: maxISO)
    }

    /// Runs a scene (brightness in stops at each minute) and returns the last exposure and the worst error.
    private func run(from start: Exposure, minutes: Int, interval: Double = 5, lost: ClosedRange<Double>? = nil,
                     scene: (Double) -> Double) -> (end: Exposure, worst: Double, biggestStep: Double) {
        var ramp = ExposureRamp(), camera = start, worst = 0.0, biggest = 0.0
        for n in 0..<Int(Double(minutes) * 60 / interval) {
            let minute = Double(n) * interval / 60
            if lost?.contains(minute) == true { continue }
            let photo = ExposureRamp.Reading(level: scene(minute) + camera.stops, clipped: 0, exposure: camera)
            guard ramp.reference != nil else {
                ramp.start(with: photo, at: camera)
                continue
            }
            if case .change(let next) = ramp.add(photo, camera: camera, range: range(interval: interval), interval: interval) {
                biggest = max(biggest, abs(next.stops - camera.stops))
                camera = next
            }
            worst = max(worst, abs(ramp.error))
        }
        return (camera, worst, biggest)
    }

    private func sunset(_ minute: Double) -> Double { 7 - 14 / (1 + exp(-(minute - 60) / 11)) }

    func testSunsetLengthensTheShutterThenRaisesISO() {
        let r = run(from: .init(shutter: 1.0 / 200, iso: 100), minutes: 120, scene: sunset)
        XCTAssertLessThan(r.worst, 0.6, "14 stops darker, never far from the target")
        XCTAssertLessThan(r.biggestStep, 0.8)
        XCTAssertEqual(r.end.shutter, 3.2, "a 5 s interval leaves time to store the photo")
        XCTAssertGreaterThan(r.end.iso, 400)
    }

    func testSunriseLowersISOFirst() {
        let r = run(from: .init(shutter: 3.2, iso: 1600), minutes: 120) { sunset(120 - $0) }
        XCTAssertLessThan(r.worst, 0.6)
        XCTAssertEqual(r.end.iso, 100)
        XCTAssertLessThan(r.end.shutter, 0.05)
    }

    func testSteadyLightChangesNothing() {
        let start = Exposure(shutter: 1.0 / 200, iso: 100)
        XCTAssertEqual(run(from: start, minutes: 60) { _ in 5 }.end, start)
    }

    func testCatchesUpInSmallStepsAfterALostLink() {
        let start = Exposure(shutter: 1.0 / 200, iso: 100)
        let whole = run(from: start, minutes: 120, scene: sunset), gap = run(from: start, minutes: 120, lost: 55...65, scene: sunset)
        XCTAssertGreaterThan(gap.worst, 1, "the camera stood still for 10 minutes")
        XCTAssertLessThan(gap.biggestStep, 0.8, "no jump in the video")
        XCTAssertEqual(gap.end.stops, whole.end.stops, accuracy: 0.7)
    }

    /// Headlights in one photo, then clouds that come and go: neither turns the exposure back and forth.
    func testPassingLightsAndCloudsAreLeftAlone() {
        let start = Exposure(shutter: 1.0 / 200, iso: 100)
        XCTAssertEqual(run(from: start, minutes: 30, interval: 16) { (($0 * 60 / 16).rounded()).truncatingRemainder(dividingBy: 20) == 7 ? 6.5 : 5 }.end, start)
        var ramp = ExposureRamp(), camera = start, last = 0.0, turns = 0
        for n in 0..<1440 {
            let minute = Double(n) * 5 / 60, light = sunset(minute) + 0.25 * sin(minute * 1.7)
            let photo = ExposureRamp.Reading(level: light + camera.stops, clipped: 0, exposure: camera)
            guard ramp.reference != nil else { ramp.start(with: photo, at: camera); continue }
            if case .change(let next) = ramp.add(photo, camera: camera, range: range(), interval: 5) {
                let move = next.stops - camera.stops
                if move * last < 0 { turns += 1 }
                last = move
                camera = next
            }
        }
        XCTAssertLessThanOrEqual(turns, 8, "one tolerance for both directions turned back 24 times here")
    }

    func testStopsAtTheLimitAndAtBlownOutLight() {
        var ramp = ExposureRamp()
        let last = Exposure(shutter: 3.2, iso: 3200)
        ramp.start(with: .init(level: -3, clipped: 0.01), at: last)
        let dark = ExposureRamp.Reading(level: -5, clipped: 0.01, exposure: last)
        XCTAssertEqual(ramp.add(dark, camera: last, range: range(), interval: 15), .hold, "one photo may be an accident")
        XCTAssertEqual(ramp.add(dark, camera: last, range: range(), interval: 15), .limit)
        let lamps = ExposureRamp.Reading(level: -5, clipped: 0.2, exposure: last)
        XCTAssertEqual(ramp.add(lamps, camera: last, range: range(maxISO: 6400), interval: 15), .hold)
    }

    func testSkipsPhotosTakenBeforeTheLastChange() {
        var ramp = ExposureRamp()
        let old = Exposure(shutter: 1.0 / 60, iso: 100), new = Exposure(shutter: 1.0 / 40, iso: 100)
        ramp.start(with: .init(level: -3, clipped: 0), at: old)
        XCTAssertEqual(ramp.add(.init(level: -5, clipped: 0, exposure: old), camera: new, range: range(), interval: 15), .skipped)
    }

    func testAShorterIntervalMovesTimeToISO() {
        var ramp = ExposureRamp()
        let slow = Exposure(shutter: 10, iso: 100)
        ramp.start(with: .init(level: -3, clipped: 0), at: slow)
        XCTAssertEqual(ramp.add(.init(level: -3, clipped: 0, exposure: slow), camera: slow, range: range(interval: 5), interval: 5),
                       .change(.init(shutter: 3.2, iso: 320)))
    }

    func testMeterReadsStopsFromAPhoto() throws {
        func photo(_ grey: CGFloat) throws -> Data {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let image = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200), format: format).image { ctx in
                UIColor(white: grey, alpha: 1).setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
            }
            return try XCTUnwrap(image.jpegData(compressionQuality: 0.9))
        }
        // sRGB 0.5 is 21.4 % light, 0.36 is 10.7 %: one stop apart.
        let bright = try XCTUnwrap(PhotoMeter.read(photo(0.5))), dark = try XCTUnwrap(PhotoMeter.read(photo(0.361)))
        XCTAssertEqual(bright.level - dark.level, 1, accuracy: 0.15)
        XCTAssertEqual(bright.clipped, 0)
        XCTAssertEqual(try XCTUnwrap(PhotoMeter.read(photo(1))).clipped, 1)
        XCTAssertNil(PhotoMeter.read(Data([1, 2, 3])))
    }

    // MARK: With a camera

    @MainActor
    private final class Stub: CameraTransport {
        var sent: [String] = []
        func start() {}
        func stop() {}
        func focusStep(_ step: CameraModel.FocusStep) {}
        func focusNudge(_ delta: Double) {}
        func setFocusMode(_ mode: CameraModel.FocusMode) {}
        func set(_ setting: CameraModel.Setting, value: String) { sent.append(value) }
        func halfPress() {}
        func shoot(autofocus: Bool) {}
    }

    @MainActor
    private func camera(_ stub: Stub, mode: String) -> CameraModel {
        let model = CameraModel()
        model.attachForTesting(stub, brand: .sony, host: "192.168.122.1")
        model.connection = .connected
        report(model, mode: mode)
        return model
    }

    @MainActor
    private func report(_ model: CameraModel, mode: String, shutter: String = "1/100") {
        model.applyRemote(.mode, value: mode, ability: ["M", "A", "S", "P"])
        model.applyRemote(.shutter, value: shutter, ability: ["1/50", "1/60", "1/80", "1/100", "1/125"])
        model.applyRemote(.iso, value: "100", ability: ["Auto", "100", "125", "160"])
    }

    @MainActor
    func testTakesOverFromModeAAndGoesOnAfterALostLink() async throws {
        let stub = Stub(), model = camera(stub, mode: "A")
        let ramp = AutoRamp()
        ramp.modePatience = .milliseconds(20)
        ramp.start(model, interval: { 15 }, reconnect: {})
        defer { ramp.stop() }
        ramp.take(.init(level: -3, clipped: 0, exposure: .init(shutter: 1.0 / 100, iso: 100)))
        for _ in 0..<100 where ramp.phase != .running { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(ramp.phase, .running)
        XCTAssertEqual(stub.sent, ["M"], "the photo's exposure was set already")

        model.connection = .connecting
        XCTAssertTrue(ramp.isOn)
        model.connection = .connected
        report(model, mode: "M")
        ramp.take(.init(level: -3.4, clipped: 0, exposure: .init(shutter: 1.0 / 100, iso: 100)))
        XCTAssertEqual(stub.sent, ["M", "1/80"], "same target as before the drop, one step at a time")
    }

    @MainActor
    func testAsksForTheDialWhenTheCameraStaysInItsMode() async throws {
        let model = camera(Stub(), mode: "A")
        let ramp = AutoRamp()
        ramp.modePatience = .milliseconds(200)
        ramp.start(model, interval: { 15 }, reconnect: {})
        defer { ramp.stop() }
        ramp.take(.init(level: -3, clipped: 0, exposure: .init(shutter: 1.0 / 100, iso: 100)))
        XCTAssertEqual(ramp.phase, .switching)
        try await Task.sleep(for: .milliseconds(50))
        report(model, mode: "A")
        for _ in 0..<100 where ramp.phase == .switching { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(ramp.phase, .needsManual)
    }
}
