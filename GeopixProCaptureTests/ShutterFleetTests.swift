import XCTest
@testable import GeopixProCapture

/// The camera list of docs/BLE_HANDOFF.md §9 and the demo box that follows the same rules.
@MainActor
final class ShutterFleetTests: XCTestCase {
    /// Example from the protocol: Sony + Canon + phone fire, Nikon paused.
    private let example = #"{"me":"A","mcV":1,"mcFree":0,"bh":2,"cams":[[3,1,100,5,"01:02:11"],[3,2,100,5,"01:02:22"],[4,3,0,5,"01:02:33"]]}"#

    private func parse(_ text: String) -> ShutterFleet? { JSONText.parse(text).flatMap(ShutterFleet.init) }

    func testReadsTheProtocolExample() throws {
        let fleet = try XCTUnwrap(parse(example))
        XCTAssertEqual(fleet.cameras.map(\.title), ["Sony", "Canon", "Nikon"])
        XCTAssertEqual(fleet.free, 0)
        XCTAssertEqual(fleet.ready, 11)
        XCTAssertTrue(fleet.permits(11))
        for mask in [0, 4, 7, 15, 16, -1] { XCTAssertFalse(fleet.permits(mask), "\(mask)") }
        XCTAssertFalse(fleet.cameras[2].hasHalfPress)
    }

    func testBoxesWithoutAValidListKeepTheOldScreen() {
        XCTAssertNil(parse(#"{"me":"A","bs":2,"bh":0}"#))
        let bad = [
            example.replacingOccurrences(of: #""mcV":1"#, with: #""mcV":2"#),
            example.replacingOccurrences(of: #","bh":2"#, with: ""),
            example.replacingOccurrences(of: #",[4,3,0,5,"01:02:33"]"#, with: ""),
            example.replacingOccurrences(of: "[3,1,", with: "[11,1,"),
            example.replacingOccurrences(of: "[3,1,", with: "[3,0,"),
            example.replacingOccurrences(of: "[3,1,100", with: "[3,1,301"),
            example.replacingOccurrences(of: "[4,3,", with: "[3,3,"), // four targets firing
        ]
        for text in bad {
            XCTAssertNotEqual(text, example)
            XCTAssertNil(parse(text), text)
        }
    }

    func testSummaryNamesTheMaker() {
        var box = BoxState()
        box.st = ["bs": 2, "bh": 2, "bsB": "C"]
        XCTAssertEqual(box.bleSummary, "Canon + Phone")
        box.st = ["bs": 2, "bh": 0, "mcV": 1]
        XCTAssertEqual(box.bleSummary, "Camera")
    }

    func testNamesAreOptional() throws {
        let named = example.replacingOccurrences(of: #""mcFree""#, with: #""camN":["ILCE-7M4","",""],"mcFree""#)
        let fleet = try XCTUnwrap(parse(named))
        XCTAssertEqual(fleet.cameras.map(\.bodyName), ["Sony α7 IV", "Canon", "Nikon"])
        let short = example.replacingOccurrences(of: #""mcFree""#, with: #""camN":["ILCE-7M4"],"mcFree""#)
        XCTAssertEqual(try XCTUnwrap(parse(short)).cameras[0].bodyName, "Sony")
    }

    func testDemoBoxNeverGoesOverThreeTargets() async throws {
        var fleet: ShutterFleet?
        var answer = ""
        let demo = DemoBox(multi: true) { msg, _ in
            if let st = msg.obj("st") { fleet = ShutterFleet(st) }
            if let t = msg.str("t"), t == "ack" || t == "err" { answer = t }
        }
        func act(_ key: String, _ value: Double = 0, accepted: Bool = true, line: UInt = #line) async throws {
            answer = ""
            demo.receive(t: "act", k: key, v: value, box: 0)
            for _ in 0..<40 where answer.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
            try await Task.sleep(for: .milliseconds(300)) // the status that follows
            XCTAssertEqual(answer, accepted ? "ack" : "err", key, line: line)
        }
        demo.receive(t: "hi", k: nil, v: nil, box: 0)
        for _ in 0..<40 where fleet == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(fleet?.ready, 7)
        XCTAssertEqual(fleet?.free, 0)

        try await act("bt.phone", accepted: false)
        try await act("mc.d2")
        try await act("bt.phone")
        XCTAssertEqual(fleet?.ready, 13)
        try await act("mc.c2", accepted: false)
        try await act("mc.t1", 13)
        try await act("mc.t1", 7, accepted: false)
        try await act("mc.h3", 100, accepted: false)
        try await act("mc.h1", 250)
        XCTAssertEqual(fleet?.cameras[0].focus, 250)
        XCTAssertEqual(fleet?.cameras[0].ownFocus, true)
        try await act("mc.h1", -1)
        XCTAssertEqual(fleet?.cameras[0].ownFocus, false, "back to the shared Focus Delay")
        try await act("bt.po")
        try await act("mc.f3")
        XCTAssertEqual(fleet?.cameras[2].assigned, false)
        try await act("mc.p3")
        XCTAssertEqual(fleet?.ready, 5)
    }
}
