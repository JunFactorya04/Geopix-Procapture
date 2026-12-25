import XCTest
@testable import GeopixProCapture

final class CameraClockTests: XCTestCase {
    private let taipei = TimeZone(identifier: "Asia/Taipei")!
    private let berlin = TimeZone(identifier: "Europe/Berlin")!
    /// 2026-12-25 12:41:05 UTC
    private let noon = Date(timeIntervalSince1970: 1_798_202_465)

    /// A camera with its own clock, and a phone whose time only moves when somebody waits.
    @MainActor
    private final class FakeCamera {
        var now: Date
        /// Digits the camera shows minus UTC.
        var ahead: Double
        var offset: Int?
        var trip = 0.2
        var accepts = true
        var tells = true
        /// Shows whole seconds only.
        var whole = false
        var written: [ClockTime] = []

        init(_ now: Date, ahead: Double, offset: Int?) { (self.now, self.ahead, self.offset) = (now, ahead, offset) }

        var port: ClockPort {
            ClockPort(read: { @MainActor [self] in
                now += trip / 2
                let wall = now.timeIntervalSince1970 + ahead
                now += trip / 2
                return tells ? ClockReading(wall: Date(timeIntervalSince1970: whole ? wall.rounded(.down) : wall), offset: offset) : nil
            }, write: { @MainActor [self] time in
                now += trip / 2
                if accepts {
                    ahead = time.wall.timeIntervalSince(now)
                    offset = time.offset
                    written.append(time)
                }
                now += trip / 2
                return accepts
            })
        }

        func sync(_ zone: TimeZone) async throws -> CameraClock.State {
            try await CameraClock.sync(port, zone: zone, now: { now }, sleep: { now += max($0, 0) })
        }
    }

    @MainActor
    func testARightClockIsLeftAlone() async throws {
        for whole in [false, true] {
            let camera = FakeCamera(noon, ahead: 8 * 3600 + 0.4, offset: 8 * 3600)
            camera.whole = whole
            let state = try await camera.sync(taipei)
            XCTAssertEqual(state, .right)
            XCTAssertTrue(camera.written.isEmpty)
        }
    }

    @MainActor
    func testAWrongClockIsSetOnceAndToTheSecond() async throws {
        for error in [-3725.0, -1.2, 1.2, 86_400] {
            let camera = FakeCamera(noon, ahead: 8 * 3600 + error, offset: 8 * 3600)
            let state = try await camera.sync(taipei)
            XCTAssertEqual(state, .right)
            XCTAssertEqual(camera.written.count, 1)
            XCTAssertEqual(camera.ahead, 8 * 3600, accuracy: 0.01)
        }
    }

    /// Landed in Berlin with the camera still on Taipei time, and right digits with the wrong zone.
    @MainActor
    func testTheTimeZoneOfThePlaceCounts() async throws {
        for ahead in [8.0, 1.0] {
            let camera = FakeCamera(noon, ahead: ahead * 3600, offset: 8 * 3600)
            let state = try await camera.sync(berlin)
            XCTAssertEqual(state, .right)
            XCTAssertEqual(camera.offset, 3600)
            XCTAssertEqual(camera.ahead, 3600, accuracy: 0.01)
        }
    }

    @MainActor
    func testRefusedAndUnreadableCamerasAreNotCalledSynced() async throws {
        let stubborn = FakeCamera(noon, ahead: 0, offset: 0)
        stubborn.accepts = false
        let refused = try await stubborn.sync(taipei)
        XCTAssertEqual(refused, .refused)

        let silent = FakeCamera(noon, ahead: 0, offset: 0)
        silent.tells = false
        let unchecked = try await silent.sync(taipei)
        XCTAssertEqual(unchecked, .unchecked)

        // Says yes and does nothing.
        let liar = FakeCamera(noon, ahead: 0, offset: 0)
        let port = ClockPort(read: liar.port.read, write: { _ in true })
        let state = try await CameraClock.sync(port, zone: taipei, now: { liar.now }, sleep: { liar.now += max($0, 0) })
        XCTAssertEqual(state, .refused)
    }

    @MainActor
    func testNothingIsSetDuringAShootAndOneCheckIsEnough() async {
        CameraClock.forget()
        defer { CameraClock.forget() }
        var reads = 0
        let port = ClockPort(read: {
            reads += 1
            let clock = await WorldClock.shared
            let time = await ClockTime(clock.now, zone: clock.zone)
            return ClockReading(wall: time.wall, offset: time.offset)
        }, write: { _ in XCTFail("a right clock was set"); return true })
        let model = CameraModel()
        while WorldClock.shared.isSettling { try? await Task.sleep(for: .milliseconds(100)) }
        model.shootRuns = { true }
        await CameraClock.tick(model, key: "test", port: port)
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(model.clock, .unknown)
        model.shootRuns = { false }
        await CameraClock.tick(model, key: "test", port: port)
        await CameraClock.tick(model, key: "test", port: port)
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(model.clock, .right)
        // The link dropped and came back: the answer still holds.
        let again = CameraModel()
        await CameraClock.tick(again, key: "test", port: port)
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(again.clock, .right)
    }

    /// A camera that drops the link over its clock is asked twice, then never again, and the page says so.
    @MainActor
    func testACameraThatBreaksTheLinkIsLeftAlone() async {
        CameraClock.forget()
        defer { CameraClock.forget() }
        var asked = 0
        let port = ClockPort(read: { asked += 1; throw PTPError.timeout("Clock") }, write: { _ in true })
        while WorldClock.shared.isSettling { try? await Task.sleep(for: .milliseconds(100)) }
        for _ in 0..<4 {
            let model = CameraModel()
            await CameraClock.tick(model, key: "test", port: port)
        }
        XCTAssertEqual(asked, 2)
        let model = CameraModel()
        await CameraClock.tick(model, key: "test", port: port)
        XCTAssertEqual(model.clock, .refused)
    }

    func testSonyClockBytes() {
        let summer = Date(timeIntervalSince1970: 1_782_900_672) // 2026-07-01 10:11:12 UTC
        let time = ClockTime(summer, zone: berlin)
        XCTAssertEqual(time.standard, 3600)
        XCTAssertTrue(time.summer)
        let bytes = SonyClock.payload(time)
        XCTAssertEqual(bytes, Data([100, 0, 0, 0, 1]) + Data("20260701T121112.0".utf8) + Data([0, 1]) + Data("+0100".utf8) + Data([0, 1, 1]))
        // The camera answers without the "here it comes" bytes.
        let reply = Data([100, 0, 0, 0]) + Data("20260701T121112.0".utf8) + Data([0]) + Data("+0100".utf8) + Data([0, 1])
        XCTAssertEqual(SonyClock.parse(reply), ClockReading(wall: time.wall, offset: 7200))
        XCTAssertNil(SonyClock.parse(reply.prefix(12)))
        XCTAssertNil(SonyClock.parse(Data()))
        XCTAssertEqual(SonyClock.area(-(3 * 3600 + 1800)), "-0330")
        let digits = SonyClock.digitsPayload(time)
        XCTAssertEqual(digits.first, 18)
        XCTAssertEqual(digits.count, 37)
        XCTAssertEqual(digits.utf16Z(at: 1), "20260701T121112.0")
    }

    func testCanonClockText() {
        XCTAssertEqual(CanonClock.text(ClockTime(noon, zone: taipei)), "Fri, 25 Dec 2026 20:41:05 +0800")
        XCTAssertEqual(CanonClock.parse("Fri, 25 Dec 2026 20:41:05 +0800"), ClockReading(wall: noon.addingTimeInterval(8 * 3600), offset: 8 * 3600))
        XCTAssertNil(CanonClock.parse("yesterday"))
    }

    func testTimeServerAnswer() {
        XCTAssertEqual(NTP.request(cookie: 5).count, 48)
        func stamp(_ date: Date) -> [UInt8] {
            let seconds = UInt64(date.timeIntervalSince1970 + NTP.era)
            return withUnsafeBytes(of: (seconds << 32 | 0x8000_0000).bigEndian) { Array($0) }
        }
        var answer = [UInt8](repeating: 0, count: 48)
        answer[0] = 0x24
        answer[1] = 1
        answer.replaceSubrange(24..<32, with: withUnsafeBytes(of: UInt64(77).bigEndian) { Array($0) })
        answer.replaceSubrange(32..<40, with: stamp(noon))
        answer.replaceSubrange(40..<48, with: stamp(noon))
        XCTAssertEqual(NTP.parse(Data(answer), cookie: 77)!.timeIntervalSince(noon), 0.5, accuracy: 0.001)
        XCTAssertNil(NTP.parse(Data(answer), cookie: 78))
        answer[1] = 0 // the server says it does not know the time
        XCTAssertNil(NTP.parse(Data(answer), cookie: 77))
        XCTAssertEqual(NTP.date(0).timeIntervalSince1970, 2_085_978_496) // 2036-02-07
    }

    func testStatusLine() {
        XCTAssertEqual(ClockCard.status(.right, held: false, now: noon, zone: taipei).1, "Clock synced · 20:41:05 · UTC+8")
        XCTAssertEqual(ClockCard.status(.refused, held: false, now: noon, zone: taipei).1, "Clock not set")
        XCTAssertEqual(ClockCard.status(.unknown, held: false, now: noon, zone: taipei).1, "Syncing")
        XCTAssertEqual(WorldClock.utcText(19_800), "UTC+5:30")
        XCTAssertEqual(WorldClock.utcText(-12_600), "UTC-3:30")
        XCTAssertEqual(ClockCard.date(noon, taipei), "Fri, 25 Dec 2026")
    }
}
