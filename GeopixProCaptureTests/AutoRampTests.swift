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

    func testDarkerCountsRightAfterALongerExposure() {
        var ramp = ExposureRamp(), camera = Exposure(shutter: 1.0 / 100, iso: 100), light = 5.0
        ramp.start(with: .init(level: light + camera.stops, clipped: 0), at: camera)
        func shoot() {
            for _ in 0..<6 {
                let photo = ExposureRamp.Reading(level: light + camera.stops, clipped: 0, exposure: camera)
                if case .change(let next) = ramp.add(photo, camera: camera, range: range(interval: 16), interval: 16) { camera = next }
            }
        }
        light = 4.6
        shoot()
        let evening = camera
        XCTAssertGreaterThan(evening.stops, log2(1.0 / 100))
        ramp.offset -= ExposureRamp.step
        shoot()
        XCTAssertLessThan(camera.stops, evening.stops, "one tap on Darker is one step")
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

    /// On a slow link photos come in several shots late, taken with settings from before the last changes.
    func testLatePhotosDoNotOvershoot() {
        for late in [1, 4, 8] {
            var ramp = ExposureRamp(), camera = Exposure(shutter: 1.0 / 200, iso: 100), queue: [ExposureRamp.Reading] = []
            var turns = 0, last = 0.0, worst = 0.0
            for n in 0..<1440 {
                let light = sunset(Double(n) * 5 / 60)
                worst = max(worst, abs(light + camera.stops - (7 + log2(1.0 / 200))))
                queue.append(.init(level: light + camera.stops, clipped: 0, exposure: camera))
                guard queue.count > late else { continue }
                let photo = queue.removeFirst()
                guard ramp.reference != nil else { ramp.start(with: photo, at: photo.exposure ?? camera); continue }
                guard case .change(let next) = ramp.add(photo, camera: camera, range: range(), interval: 5) else { continue }
                let move = next.stops - camera.stops
                if move * last < 0 { turns += 1 }
                last = move
                camera = next
            }
            XCTAssertEqual(turns, 0, "\(late) photos late")
            // Up to 1.4 stops darker on purpose: night.
            XCTAssertLessThan(worst, 2.4, "\(late) photos late")
        }
    }

    func testBlackOrWhiteIsNoStart() {
        XCTAssertFalse(ExposureRamp.canStart(with: .init(level: -10.9, clipped: 0)))
        XCTAssertFalse(ExposureRamp.canStart(with: .init(level: -0.2, clipped: 0.8)))
        XCTAssertTrue(ExposureRamp.canStart(with: .init(level: -6, clipped: 0.05)))
    }

    func testAShorterIntervalMovesTimeToISO() {
        var ramp = ExposureRamp()
        let slow = Exposure(shutter: 10, iso: 100)
        ramp.start(with: .init(level: -3, clipped: 0), at: slow)
        XCTAssertEqual(ramp.add(.init(level: -3, clipped: 0, exposure: slow), camera: slow, range: range(interval: 5), interval: 5),
                       .change(.init(shutter: 3.2, iso: 320)))
    }

    // MARK: Bulb

    /// Runners of any speed: the usual exposure keeps its brightness, and steady light changes nothing.
    private func bulb(from iso: Double, photos: Int, ev: (Int) -> Double = { _ in 0 }, time: (Int) -> Double,
                      light: (Int) -> Double) -> (iso: Double, changes: Int, ramp: ExposureRamp) {
        var ramp = ExposureRamp(), iso = iso, changes = 0
        for n in 0..<photos {
            let taken = Exposure(shutter: time(n), iso: iso)
            let photo = ExposureRamp.Reading(level: light(n) + taken.stops, clipped: 0, exposure: taken)
            guard ramp.reference != nil else { ramp.start(with: photo, at: taken); continue }
            if ramp.offset != ev(n) { ramp.offset = ev(n) }
            if case .change(let next) = ramp.add(bulb: photo, iso: iso, isos: isos, maxISO: 3200, interval: 15) {
                iso = next.iso
                changes += 1
            }
        }
        return (iso, changes, ramp)
    }

    private let runners: [Double] = [6, 4, 9, 5, 13, 6, 3, 7]

    func testRunnersOfDifferentSpeedDoNotTurnTheISO() {
        let r = bulb(from: 400, photos: 80, time: { n in n == 0 ? 6 : runners[n % 8] }, light: { _ in -6 })
        XCTAssertEqual(r.changes, 0, "1 to 2 stops of difference between photos is the runner, not the light")
        XCTAssertEqual(r.iso, 400)
    }

    func testBulbISOFollowsTheLightAndStopsAtTheMaximum() {
        // Three stops darker; the night drop lets 0.3 of them stay dark.
        let dusk = bulb(from: 100, photos: 120, time: { n in runners[n % 8] }, light: { -6 - 3 * min(Double($0) / 90, 1) })
        XCTAssertEqual(log2(dusk.iso / 100), 2.7, accuracy: 0.6)
        let night = bulb(from: 800, photos: 120, time: { _ in 6 }, light: { -6 - 6 * min(Double($0) / 90, 1) })
        XCTAssertEqual(night.iso, 3200)
    }

    func testLongerMaxBulbLowersTheISO() {
        let r = bulb(from: 800, photos: 40, time: { $0 < 10 ? 5 : 10 }, light: { _ in -6 })
        XCTAssertEqual(log2(r.iso / 800), -1, accuracy: 0.5)
    }

    func testEVMovesTheTargetDuringTheShoot() {
        for thirds in [-6, -4, -2, 2, 4, 6] {
            let ev = Double(thirds) / 3
            let r = bulb(from: 500, photos: 60, ev: { $0 < 10 ? 0 : ev }, time: { n in runners[n % 8] }, light: { _ in -6 })
            XCTAssertEqual(log2(r.iso / 500), ev, accuracy: 0.65, "\(ev) EV")
        }
    }

    func testMissingBoxNeverReleasesAnISOChange() {
        XCTAssertEqual(ExposureRamp.isoAction(active: false, open: false), .discard)
        XCTAssertEqual(ExposureRamp.isoAction(active: false, open: true), .discard)
        XCTAssertEqual(ExposureRamp.isoAction(active: true, open: true), .wait)
        XCTAssertEqual(ExposureRamp.isoAction(active: true, open: false), .send)
    }

    func testTrailAndMainReportDifferentOpenStates() {
        XCTAssertNil(ExposureRamp.bulbOpen(trail: true, state: nil))
        XCTAssertNil(ExposureRamp.bulbOpen(trail: true, state: 3))
        XCTAssertNil(ExposureRamp.bulbOpen(trail: false, state: 0))
        XCTAssertNil(ExposureRamp.bulbOpen(trail: false, state: 5))
        XCTAssertEqual((0...2).map { ExposureRamp.bulbOpen(trail: true, state: $0) }, [false,true,false])
        XCTAssertEqual((1...4).map { ExposureRamp.bulbOpen(trail: false, state: $0) }, [false,false,true,false])
    }

    /// A crowd in a quarter of the frame for three photos, while the light stays.
    func testPeopleInOnePartOfTheFrameDoNotTurnIt() {
        let camera = ExposureRamp.Exposure(shutter: 0.5, iso: 400)
        let range = ExposureRamp.Range(shutters: [0.4, 0.5, 0.6], isos: [320, 400, 500], maxShutter: 1, maxISO: 3200)
        func photo(_ part: Double) -> ExposureRamp.Reading {
            let zones: [Double] = (0..<96).map { $0 < 24 ? part : -3 }
            return .init(level: zones.reduce(0, +) / 96, clipped: 0, exposure: camera, zones: zones)
        }
        var ramp = ExposureRamp()
        ramp.start(with: photo(-3), at: camera)
        for n in 0..<30 {
            let part: Double = (10..<13).contains(n) ? -8 : -3
            XCTAssertEqual(ramp.add(photo(part), camera: camera, range: range, interval: 10), .hold, "photo \(n)")
            XCTAssertEqual(ramp.lastOff, 0, accuracy: 0.01, "photo \(n)")
        }
        // They stay: now they belong to the picture.
        for _ in 0..<10 { _ = ramp.add(photo(-8), camera: camera, range: range, interval: 10) }
        XCTAssertLessThan(ramp.lastOff, -1)
    }

    /// The a7 IV's JPEG gets 1.5 stops brighter for one stop in the dark.
    func testLearnsHowMuchAStopIsWorth() {
        let shutters: [Double] = (-24...3).map { pow(2, Double($0) / 3) }, isos: [Double] = (0...15).map { 100 * pow(2, Double($0) / 3) }
        let range = ExposureRamp.Range(shutters: shutters, isos: isos, maxShutter: 2, maxISO: 3200)
        var camera = ExposureRamp.Exposure(shutter: 1.0 / 64, iso: 100), ramp = ExposureRamp()
        let first = camera.stops
        ramp.start(with: .init(level: -4, clipped: 0), at: camera)
        for n in 0..<300 {
            let seen: Double = -4 + 1.5 * (camera.stops - first - Double(n) / 40)
            let photo = ExposureRamp.Reading(level: seen, clipped: 0, exposure: camera)
            if case .change(let next) = ramp.add(photo, camera: camera, range: range, interval: 5) { camera = next }
        }
        XCTAssertEqual(ramp.response, 1.5, accuracy: 0.15)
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
        XCTAssertEqual(bright.zones?.count, 96)
        // 20 and 30 of 255 are not the same black.
        let night = try XCTUnwrap(PhotoMeter.read(photo(20.0 / 255))), dusk = try XCTUnwrap(PhotoMeter.read(photo(30.0 / 255)))
        XCTAssertGreaterThan(dusk.level - night.level, 0.5)
    }

    @MainActor
    func testSaysWhenTheFirstPhotoIsDark() {
        let day = ExposureRamp.Exposure(shutter: 2, iso: 160), night = ExposureRamp.Exposure(shutter: 13, iso: 3200)
        XCTAssertTrue(AutoRamp.isDarkStart(.init(level: -5.5, clipped: 0), at: day))
        XCTAssertFalse(AutoRamp.isDarkStart(.init(level: -3, clipped: 0), at: day))
        XCTAssertFalse(AutoRamp.isDarkStart(.init(level: -5.5, clipped: 0), at: night), "the night is dark")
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
        var onSet: ((CameraModel.Setting, String) -> Void)?
        func set(_ setting: CameraModel.Setting, value: String) {
            sent.append(value)
            onSet?(setting, value)
        }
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

    /// The person's test on the a7 IV: a lamp on, then off again. The shutter stays, the ISO goes down and back.
    func testKeptShutterLeavesTheLightToTheISO() {
        let isos = (0...21).map { 100 * pow(2, Double($0) / 3) }
        let shutters = (0...30).map { pow(2, Double($0) / 3 - 9) }
        let start = ExposureRamp.Exposure(shutter: shutters[11], iso: isos[14])
        for held in [true, false] {
            var ramp = ExposureRamp(), camera = start, lowest = start.iso
            ramp.start(with: .init(level: -3, clipped: 0, exposure: camera), at: camera)
            for photo in 1...80 {
                var range = ExposureRamp.Range(shutters: shutters, isos: isos, maxShutter: 3, maxISO: 6400)
                if held { range.hold(camera.shutter) }
                let lamp = (15..<45).contains(photo) ? 1.3 : 0
                let level = -3 + lamp + (camera.stops - start.stops) * 1.2
                if case .change(let next) = ramp.add(.init(level: level, clipped: 0, exposure: camera), camera: camera,
                                                     range: range, interval: 4.5) { camera = next }
                lowest = min(lowest, camera.iso)
            }
            XCTAssertLessThan(lowest, start.iso * 0.7, "lamp on")
            if held {
                XCTAssertEqual(camera.shutter, start.shutter)
                XCTAssertEqual(log2(camera.iso / start.iso), 0, accuracy: 0.4, "lamp off")
            } else {
                XCTAssertGreaterThan(camera.shutter, start.shutter * 1.2)
            }
        }
    }

    func testKeptShutterGivesWayToAShortInterval() {
        var range = ExposureRamp.Range(shutters: [0.5, 1, 2, 4], isos: [100, 200], maxShutter: 1, maxISO: 200)
        range.hold(4)
        XCTAssertEqual(range.shutters, [0.5, 1])
        range.hold(0.5)
        XCTAssertEqual(range.shutters, [0.5])
    }

    /// Where the ISO ends, the aperture goes on; back in the usual light it is the person's own again.
    func testKeptShutterTurnsTheApertureLast() {
        let isos = (0...12).map { 100 * pow(2, Double($0) / 3) }
        let start = ExposureRamp.Exposure(shutter: 0.02, iso: isos[6], opening: 0)
        var ramp = ExposureRamp(), camera = start, seen: [ExposureRamp.Exposure] = []
        ramp.start(with: .init(level: -3, clipped: 0, exposure: camera), at: camera)
        for photo in 1...600 {
            var range = ExposureRamp.Range(shutters: [0.01, 0.02, 0.04], isos: isos, maxShutter: 3, maxISO: 1600)
            range.hold(camera.shutter)
            range.openings = (-6...4).map { Double($0) / 3 }
            // Three stops darker, then three brighter than at first, then as at first.
            let light = photo < 200 ? -Double(min(photo, 90)) / 30 : photo < 400 ? 3 : 0
            let level = -3 + light + (camera.stops - start.stops) * 1.2
            if case .change(let next) = ramp.add(.init(level: level, clipped: 0, exposure: camera), camera: camera,
                                                 range: range, interval: 5) { camera = next }
            XCTAssertEqual(camera.shutter, start.shutter)
            let open = camera.opening ?? 0
            if open > 0.05 { XCTAssertEqual(camera.iso, isos[12], accuracy: 0.1, "ISO first") }
            if open < -0.05 { XCTAssertEqual(camera.iso, isos[0], accuracy: 0.1, "ISO first") }
            if photo == 199 || photo == 399 { seen.append(camera) }
        }
        XCTAssertGreaterThan(seen[0].opening ?? 0, 0.2)
        XCTAssertLessThan(seen[1].opening ?? 0, -0.2)
        XCTAssertEqual(camera.opening ?? 0, 0, accuracy: 0.01)
    }

    /// With the aperture kept, a wide one from before stays too.
    func testKeptApertureStays() {
        let range = ExposureRamp.Range(shutters: [0.01, 0.02], isos: [100, 200], maxShutter: 1, maxISO: 200)
        let now = ExposureRamp.Exposure(shutter: 0.02, iso: 200, opening: 1)
        XCTAssertNil(ExposureRamp.turn(now, by: 1, in: range))
        XCTAssertEqual(ExposureRamp.turn(now, by: -1, in: range)?.opening, 1)
    }

    /// Set by the ramp it goes back to the person's own; turned by hand it is the new own one.
    @MainActor
    func testApertureOfTheCamera() {
        let stub = Stub(), model = camera(stub, mode: "M"), ramp = AutoRamp(), usual = ramp.holdsShutter
        defer { ramp.holdsShutter = usual }
        model.applyRemote(.aperture, value: "f/4", ability: ["f/2.8", "f/4", "f/5.6"])
        model.applyRemote(.iso, value: "160", ability: ["100", "125", "160"])
        ramp.holdsShutter = true
        ramp.start(model, interval: { 15 }, reconnect: {})
        defer { ramp.stop() }
        func photo(_ level: Double) { ramp.take(.init(level: level, clipped: 0, exposure: .init(shutter: 1.0 / 100, iso: 160))) }
        photo(-3)
        for _ in 0..<4 where stub.sent.isEmpty { photo(-4.2) }
        XCTAssertEqual(stub.sent, ["f/2.8"], "ISO is at its end")
        XCTAssertEqual(ramp.exposure(of: model)?.opening ?? 0, 2 * log2(4 / 2.8), accuracy: 0.001)
        model.applyRemote(.aperture, value: "f/5.6", ability: nil)
        photo(-3)
        XCTAssertEqual(ramp.exposure(of: model)?.opening ?? 1, 0, accuracy: 0.001)
    }

    @MainActor
    func testKeptShutterSendsOnlyISO() {
        let stub = Stub(), model = camera(stub, mode: "M"), ramp = AutoRamp(), usual = ramp.holdsShutter
        defer { ramp.holdsShutter = usual }
        ramp.holdsShutter = true
        ramp.start(model, interval: { 15 }, reconnect: {})
        defer { ramp.stop() }
        for level in [-3, -3.4, -3.4, -3.4] {
            ramp.take(.init(level: level, clipped: 0, exposure: .init(shutter: 1.0 / 100, iso: 100)))
        }
        XCTAssertEqual(model.value(.shutter), "1/100")
        XCTAssertFalse(stub.sent.isEmpty)
        XCTAssertTrue(stub.sent.allSatisfy { !$0.contains("/") }, "\(stub.sent)")
    }

    /// The a7 IV kept the old ISO twice while it was busy.
    @MainActor
    func testSendsAgainWhatTheCameraDidNotTake() async throws {
        let stub = Stub(), model = camera(stub, mode: "M"), ramp = AutoRamp()
        ramp.confirmBeat = .milliseconds(10)
        var busy = 2
        stub.onSet = { [weak model] setting, value in
            busy -= 1
            let answer = busy < 0 ? value : "1/100"
            Task { @MainActor in model?.applyRemote(setting, value: answer, ability: nil) }
        }
        ramp.start(model, interval: { 15 }, reconnect: {})
        defer { ramp.stop() }
        ramp.take(.init(level: -3, clipped: 0, exposure: .init(shutter: 1.0 / 100, iso: 100)))
        ramp.take(.init(level: -3.4, clipped: 0, exposure: .init(shutter: 1.0 / 100, iso: 100)))
        for _ in 0..<100 where busy >= 0 { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(stub.sent, ["1/80", "1/80", "1/80"], "until it is taken, and not once more")
        XCTAssertEqual(model.value(.shutter), "1/80")
        // Turned by hand while the camera does not answer: the person's value stays.
        stub.onSet = nil
        ramp.take(.init(level: -3.9, clipped: 0, exposure: .init(shutter: 1.0 / 80, iso: 100)))
        ramp.take(.init(level: -3.9, clipped: 0, exposure: .init(shutter: 1.0 / 80, iso: 100)))
        let sent = stub.sent.count
        XCTAssertGreaterThan(sent, 3)
        model.setSoon(.shutter, index: 4)
        model.applyRemote(.shutter, value: "1/80", ability: nil)
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertEqual(stub.sent.count, sent + 1)
        XCTAssertEqual(stub.sent.last, "1/125")
    }

    /// Day to Milky Way: dark enough pauses the box, focuses once, puts the exposure back and goes on.
    @MainActor
    func testPausesOnceToFocusOnTheStars() async throws {
        let stub = Stub(), model = camera(stub, mode: "M")
        func night(_ iso: String) {
            model.applyRemote(.shutter, value: "13\"", ability: ["1/100", "10\"", "13\""])
            model.applyRemote(.iso, value: iso, ability: ["100", "400", "800", "1000"])
        }
        final class Box {
            var state = AutoRamp.Sequence.State.running
            var calls: [String] = []
        }
        let box = Box(), ramp = AutoRamp()
        ramp.beat = .milliseconds(1)
        var focused = 0
        ramp.focusOnStars = { model in
            focused += 1
            XCTAssertEqual(box.state, .paused, "no photo of the timelapse meanwhile")
            model.applyRemote(.iso, value: "1000", ability: ["100", "400", "800", "1000"])
            return true
        }
        ramp.start(model, interval: { 16 }, stars: .init(state: { box.state }, pause: { box.calls.append("pause"); box.state = .paused },
                                                         resume: { box.calls.append("resume"); box.state = .running }), reconnect: {})
        defer { ramp.stop() }
        func photo(_ iso: Double) { ramp.take(.init(level: -3, clipped: 0, exposure: .init(shutter: 13, iso: iso))) }
        night("400")
        photo(400)
        photo(400)
        XCTAssertEqual(ramp.starBreak, .planned, "not dark enough yet")
        night("800")
        photo(800)
        XCTAssertEqual(ramp.phase, .focusing)
        for _ in 0..<200 where box.calls.count < 2 || ramp.phase == .focusing { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(box.calls, ["pause", "resume"])
        XCTAssertEqual(ramp.starBreak, .focused)
        XCTAssertEqual(model.value(.iso), "800", "back to the timelapse's exposure")
        photo(800)
        XCTAssertEqual(ramp.phase, .running)
        XCTAssertEqual(focused, 1)
    }

    /// Turning Auto Ramp off during the break must not leave the box paused.
    @MainActor
    func testTurnedOffDuringTheBreakTheTimelapseGoesOn() async throws {
        let model = camera(Stub(), mode: "M")
        model.applyRemote(.shutter, value: "13\"", ability: ["10\"", "13\""])
        model.applyRemote(.iso, value: "800", ability: ["100", "800"])
        final class Box { var state = AutoRamp.Sequence.State.running }
        let box = Box(), ramp = AutoRamp()
        ramp.beat = .milliseconds(1)
        ramp.focusOnStars = { _ in
            while !Task.isCancelled { await Task.yield() }
            return false
        }
        ramp.start(model, interval: { 16 }, stars: .init(state: { box.state }, pause: { box.state = .paused },
                                                         resume: { box.state = .running }), reconnect: {})
        for _ in 0..<2 { ramp.take(.init(level: -3, clipped: 0, exposure: .init(shutter: 13, iso: 800))) }
        XCTAssertEqual(ramp.phase, .focusing)
        for _ in 0..<200 where box.state != .paused { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(100))
        ramp.stop()
        for _ in 0..<200 where box.state != .running { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(box.state, .running)
        XCTAssertEqual(ramp.phase, .off)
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

    /// The app was closed during a shoot: the same target as before, also with another first photo.
    @MainActor
    func testGoesOnWithTheSameBrightnessAfterTheAppWasClosed() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let place = AutoRamp.Place(mode: "TIMELAPSE", box: 0, label: "A", camera: "cam", identity: nil)
        let before = AutoRamp()
        before.book = RampBook(root: root)
        let model = camera(Stub(), mode: "M")
        before.start(model, interval: { 15 }, place: place, shots: { 12 }, reconnect: {})
        before.take(.init(level: -3, clipped: 0, exposure: .init(shutter: 1.0 / 100, iso: 100)))
        before.ev = 2
        before.take(.init(level: -3, clipped: 0, exposure: .init(shutter: 1.0 / 100, iso: 100)))

        // Read again from the disk, as after a new start.
        let book = RampBook(root: root), saved = try XCTUnwrap(book.running["cam"]), after = AutoRamp()
        XCTAssertEqual(saved.shots, 12)
        XCTAssertEqual(saved.place, place)
        after.book = book
        after.start(camera(Stub(), mode: "M"), interval: { 15 }, place: place, resume: saved, reconnect: {})
        XCTAssertEqual(after.phase, .running)
        XCTAssertEqual(after.ramp.reference?.level, -3)
        XCTAssertEqual(after.ev, 2)
        XCTAssertEqual(after.photos, 2)
        after.stop()
        XCTAssertNil(RampBook(root: root).running["cam"], "turned off by hand: over")
        before.stop()
    }

    @MainActor
    func testRawOnlySaysWhatToSet() {
        let model = camera(Stub(), mode: "M"), ramp = AutoRamp()
        ramp.start(model, interval: { 15 }, reconnect: {})
        defer { ramp.stop() }
        model.receivedRawOnly()
        XCTAssertEqual(ramp.status.0, "Set RAW+JPEG")
    }

    @MainActor
    func testEVChoices() {
        XCTAssertEqual(AutoRamp.evChoices.filter { $0 >= 0 }.map(AutoRamp.evText), ["0", "+0.3", "+0.7", "+1.0", "+1.3", "+1.7", "+2.0"])
        let ramp = AutoRamp()
        for ev in AutoRamp.evChoices {
            ramp.ev = ev
            XCTAssertEqual(ramp.ev, ev)
        }
    }

    /// Trail: mode and shutter are the box's, and the ISO waits until the shutter is closed.
    @MainActor
    func testBulbTurnsOnlyTheISOBetweenExposures() async throws {
        let stub = Stub(), model = camera(stub, mode: "M")
        model.applyRemote(.shutter, value: "Bulb", ability: ["Bulb", "1/100"])
        final class Box { var open = false }
        let box = Box(), ramp = AutoRamp()
        ramp.start(model, interval: { 15 }, bulb: .init(mode: "TRAIL MODE", isRunning: { true }, isOpen: { box.open }), reconnect: {})
        defer { ramp.stop() }
        func photo(_ level: Double, _ time: Double) {
            ramp.take(.init(level: level + log2(time / 6), clipped: 0, exposure: .init(shutter: time, iso: 100)))
        }
        photo(-3, 6)
        XCTAssertEqual(ramp.phase, .running)
        box.open = true
        photo(-3.5, 6)
        photo(-3.5, 6)
        XCTAssertEqual(stub.sent, [], "the shutter is open")
        box.open = false
        for _ in 0..<100 where stub.sent.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(stub.sent.count, 1)
        XCTAssertTrue(["125", "160"].contains(stub.sent.first ?? ""), "one step of ISO, nothing else")
    }

    @MainActor
    func testMultiBoxLostWhileWaitingDropsISO() async throws {
        let stub = Stub(), model = camera(stub, mode: "M"), ramp = AutoRamp()
        model.applyRemote(.shutter, value: "Bulb", ability: ["Bulb", "1/100"])
        final class MainBox { var online = true }
        let main = MainBox()
        ramp.start(model, interval: { 15 }, bulb: .init(mode: "MULTI BOX",
                   isRunning: { main.online }, isOpen: { main.online }), reconnect: {})
        defer { ramp.stop() }
        for level in [-3.0, -3.5, -3.5] {
            ramp.take(.init(level: level, clipped: 0, exposure: .init(shutter: 6, iso: 100)))
        }
        try await Task.sleep(for: .milliseconds(50))
        main.online = false
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertTrue(stub.sent.isEmpty)
    }

    @MainActor
    func testBulbAsksForTheCameraOnBulb() {
        let stub = Stub(), model = camera(stub, mode: "M"), ramp = AutoRamp()
        ramp.start(model, interval: { 15 }, bulb: .init(mode: "MULTI BOX", isRunning: { true }, isOpen: { false }), reconnect: {})
        defer { ramp.stop() }
        ramp.take(.init(level: -3, clipped: 0, exposure: .init(shutter: 0.01, iso: 100)))
        XCTAssertEqual(ramp.phase, .needsManual)
        XCTAssertEqual(stub.sent, [])
    }
}
