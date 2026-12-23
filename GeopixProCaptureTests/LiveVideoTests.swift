import XCTest
@testable import GeopixProCapture

final class LiveVideoTests: XCTestCase {
    private func prop(_ code: UInt16, _ current: Int64, _ list: [Int64], writable: Bool = true) -> SonyProp {
        SonyProp(code: code, dataType: 0x0002, current: current, enumeration: list, writable: writable)
    }

    /// Sony's published reference points: black 95, 18 % grey 420, 90 % white 598 (10-bit code values).
    func testSLog3ReferencePoints() {
        XCTAssertEqual(LiveLUTMath.linear(sLog3: 95.0 / 1023), 0, accuracy: 0.0005)
        XCTAssertEqual(LiveLUTMath.linear(sLog3: 420.0 / 1023), 0.18, accuracy: 0.0005)
        XCTAssertEqual(LiveLUTMath.linear(sLog3: 598.0 / 1023), 0.90, accuracy: 0.01)
    }

    func testLogConversionKeepsGreyAndRollsOffHighlights() {
        var last = -1.0
        for i in 0...20 {
            let c = LiveLUTMath.rec709(sLog3: SIMD3(repeating: Double(i) / 20))
            XCTAssertEqual(c.x, c.y, accuracy: 0.001)
            XCTAssertEqual(c.y, c.z, accuracy: 0.001)
            XCTAssertGreaterThanOrEqual(c.x, last)
            XCTAssertLessThanOrEqual(c.x, 1)
            last = c.x
        }
        XCTAssertEqual(LiveLUTMath.rec709(sLog3: SIMD3(repeating: 420.0 / 1023)).x, 0.409, accuracy: 0.005)
    }

    func testBakeMixesTheLook() throws {
        XCTAssertNil(LiveLUTMath.bake(log: false, look: nil, amount: 1))
        // A 2-point cube that inverts: at 50 % everything becomes mid grey.
        var text = "LUT_3D_SIZE 2\n"
        for b in 0...1 { for g in 0...1 { for r in 0...1 { text += "\(1 - r) \(1 - g) \(1 - b)\n" } } }
        let invert = try LUTCube(text: text)
        XCTAssertNil(LiveLUTMath.bake(log: false, look: invert, amount: 0))
        let half = try XCTUnwrap(LiveLUTMath.bake(log: false, look: invert, amount: 0.5))
        XCTAssertEqual(half.size, 33)
        XCTAssertEqual(half.data.count, 33 * 33 * 33 * 16)
        half.data.withUnsafeBytes { raw in
            let v = raw.bindMemory(to: Float.self)
            XCTAssertEqual(v[0], 0.5, accuracy: 0.001)
            XCTAssertEqual(v[4 * 16], 0.5, accuracy: 0.001)
        }
        let c = LiveLUTMath.sample([0, 0, 0, 1, 1, 0, 0, 1, 0, 1, 0, 1, 1, 1, 0, 1, 0, 0, 1, 1, 1, 0, 1, 1, 0, 1, 1, 1, 1, 1, 1, 1],
                                   size: 2, SIMD3(0.25, 0.5, 1))
        XCTAssertEqual(c.x, 0.25, accuracy: 0.0001)
        XCTAssertEqual(c.y, 0.5, accuracy: 0.0001)
        XCTAssertEqual(c.z, 1, accuracy: 0.0001)
    }

    @MainActor
    func testLogFollowsTheProfileOnlyWhenItChanges() {
        let lut = LiveLUT()
        lut.log = false
        lut.cameraProfile("PP8")
        XCTAssertTrue(lut.log)
        lut.log = false
        lut.cameraProfile("PP8")
        XCTAssertFalse(lut.log, "the person's own choice stays")
        lut.cameraProfile("PP9")
        XCTAssertTrue(lut.log)
        lut.cameraProfile("PP7")
        XCTAssertFalse(lut.log, "S-Log2 is not S-Log3")
    }

    func testSonyMovieOffersOnlyWhatTheCameraAccepts() {
        let props: [UInt16: SonyProp] = [
            0xD241: prop(0xD241, 0x08, [0x08, 0x0B, 0x7F]),
            0xD242: prop(0xD242, 0x34, [0x34, 0x38, 0x3C], writable: false),
            0xD23F: prop(0xD23F, 8, [0, 8]),
        ]
        let read = SonyMovie.read(props)
        XCTAssertEqual(read.values, [.file: "XAVC S 4K", .quality: "140M 4:2:2 10bit", .profile: "PP8"])
        XCTAssertEqual(read.options, [.file: ["XAVC S 4K", "XAVC HS 4K"], .profile: ["Off", "PP8"]])
        XCTAssertEqual(SonyMovie.raw(.file, "XAVC HS 4K", in: props[0xD241]), 0x0B)
        XCTAssertNil(SonyMovie.raw(.file, "XAVC S HD", in: props[0xD241]), "never send a value the camera did not list")
    }

    @MainActor
    func testRecordingFollowsTheCamera() {
        let model = CameraModel()
        model.setCaptureMode(.video)
        model.toggleRecording()
        XCTAssertTrue(model.recording)
        model.applyRecording(false)
        XCTAssertTrue(model.recording, "the camera gets a moment")
        model.applyRecording(false, now: Date().addingTimeInterval(4))
        XCTAssertFalse(model.recording)
        XCTAssertNotNil(model.touchAFHint)
        // Started or stopped on the camera itself: followed without a warning.
        model.touchAFHint = nil
        model.applyRecording(true)
        XCTAssertTrue(model.recording)
        model.applyRecording(false)
        XCTAssertFalse(model.recording)
        XCTAssertNil(model.touchAFHint)
    }

    func testFocusRingIsFineWhenSlow() {
        // One tooth (27 pt) turned slowly = one fine step; it used to be eleven.
        XCTAssertEqual(FocusRingFeel.normal.steps(points: 27, speed: 100, tooth: 27), 1, accuracy: 0.0001)
        XCTAssertEqual(FocusRingFeel.fine.steps(points: 27, speed: 100, tooth: 27), 0.5, accuracy: 0.0001)
        XCTAssertEqual(FocusRingFeel.normal.steps(points: -27, speed: -2000, tooth: 27), -6, accuracy: 0.0001)
        var last = 0.0
        for speed in stride(from: 0.0, through: 1500, by: 50) {
            let gain = FocusRingFeel.gain(speed: speed)
            XCTAssertGreaterThanOrEqual(gain, last, "faster never moves less")
            last = gain
        }
    }

    func testFocusRingNeverRunsOn() {
        var queue = FocusRingQueue()
        for _ in 0..<50 { queue.add(3) }
        XCTAssertEqual(queue.pending, 7, "at most one command waits")
        queue.add(-1)
        XCTAssertEqual(queue.pending, -1, "turning back counts at once")
        queue.add(-5)
        queue.release()
        XCTAssertEqual(queue.take(), -1)
        XCTAssertEqual(queue.pending, 0)
    }

    func testTapOnAWholeFramePicture() {
        // 16:9 picture inside a 160 × 120 view: 90 pt tall, 15 pt black above and below.
        let size = CGSize(width: 160, height: 120), image = CGSize(width: 1600, height: 900)
        let p = TouchAF.imagePoint(tap: CGPoint(x: 80, y: 15), viewSize: size, imageSize: image, fill: true, fit: true)
        XCTAssertEqual(p.x, 0.5, accuracy: 0.001)
        XCTAssertEqual(p.y, 0, accuracy: 0.001)
    }
}
