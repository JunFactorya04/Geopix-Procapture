import XCTest
import UIKit
@testable import GeopixProCapture

final class JSONTests: XCTestCase {
    func testNumbersAreWrittenLikeTheBox() {
        XCTAssertEqual(JSONText.number(3), "3")
        XCTAssertEqual(JSONText.number(0.1 * 3), "0.3")
        XCTAssertEqual(JSONText.number(-2.5), "-2.5")
        XCTAssertEqual(JSONText.number(.nan), "0")
    }

    func testStringsAreEscaped() {
        XCTAssertEqual(JSONText.string("a\"b"), "\"a\\\"b\"")
        XCTAssertEqual(JSONText.string("x\ny"), "\"x\\ny\"")
    }

    func testAccessorsReadNumbersAndFlags() throws {
        let obj = try XCTUnwrap(JSONText.parse(#"{"n":4.5,"f":1,"s":"AUTO SHOOT","o":{"a":2}}"#))
        XCTAssertEqual(obj.num("n"), 4.5)
        XCTAssertEqual(obj.int("n"), 4)
        XCTAssertTrue(obj.flag("f"))
        XCTAssertEqual(obj.str("s"), "AUTO SHOOT")
        XCTAssertEqual(obj.obj("o")?.int("a"), 2)
    }
}

final class SchemaTests: XCTestCase {
    func testDemoSectionsParse() throws {
        let raw = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(DemoData.sectionsJSON.utf8)) as? [Any])
        let sections = raw.compactMap { ($0 as? JSONObject).map(BoxSection.init(json:)) }
        XCTAssertFalse(sections.isEmpty)
        XCTAssertTrue(sections.allSatisfy { !$0.title.isEmpty })
        XCTAssertTrue(sections.contains { $0.mode == "AUTO SHOOT" })
    }
}

@MainActor
final class BoxStoreDemoTests: XCTestCase {
    private func waitUntil(_ timeout: TimeInterval = 5, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !condition() && Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
    }

    func testDemoBoxSendsSnapshot() async {
        let store = BoxStore()
        store.startDemo()
        await waitUntil { store.hub.hasSnapshot }
        XCTAssertTrue(store.hub.hasSnapshot)
        XCTAssertTrue(store.isLive)
        XCTAssertFalse(store.hub.sections.isEmpty)
        store.stopDemo()
        XCTAssertFalse(store.isDemo)
    }

    func testSetIsPessimisticUntilAck() async throws {
        let store = BoxStore()
        store.startDemo()
        await waitUntil { store.hub.hasSnapshot }
        let key = try XCTUnwrap(store.hub.cfg.keys.sorted().first)
        let old = store.hub.cfg[key] ?? 0
        store.set(key, old)
        XCTAssertTrue(store.isPending(key))
        await waitUntil { !store.isPending(key) }
        XCTAssertFalse(store.isPending(key), "demo box should ack within the 2 s window")
        store.stopDemo()
    }
}

final class LiveActivityTests: XCTestCase {
    @MainActor
    func testJobActiveOnlyWhileRunningInAJobMode() {
        var box = BoxState()
        box.st = ["mode": "AUTO SHOOT", "run": 1, "shots": 7]
        XCTAssertTrue(LiveActivityController.isJobActive(box))
        box.st["run"] = 0
        XCTAssertFalse(LiveActivityController.isJobActive(box))
        box.st = ["mode": "MENU", "run": 1]
        XCTAssertFalse(LiveActivityController.isJobActive(box))
        box.st = ["mode": "TIMELAPSE", "run": 0, "tp": ["run": 0, "pau": 1, "n": 3]]
        XCTAssertTrue(LiveActivityController.isJobActive(box), "a paused timelapse keeps its activity")
    }

    @MainActor
    func testStateCarriesShotsAndBattery() {
        var box = BoxState()
        box.st = ["mode": "AUTO SHOOT", "run": 1, "shots": 12, "d": 3.4]
        box.dev = ["bat": 81]
        let s = LiveActivityController.state(for: box, linkLive: true)
        XCTAssertEqual(s.shots, 12)
        XCTAssertEqual(s.battery, 81)
        XCTAssertTrue(s.running)
        XCTAssertEqual(s.detail, "Watching · 3.4 m")
    }
}

final class RouterStateTests: XCTestCase {
    func testRouterStateText() {
        var box = BoxState()
        XCTAssertFalse(box.hasRouter)
        XCTAssertEqual(box.routerStateText, "Coming later")
        box.dev = ["sta": 0]
        XCTAssertTrue(box.hasRouter)
        XCTAssertEqual(box.routerStateText, "Not set up")
        box.dev = ["sta": 2, "ip": "192.168.1.42"]
        XCTAssertEqual(box.routerStateText, "Connected · 192.168.1.42")
        box.dev = ["sta": 3, "ip": ""]
        XCTAssertEqual(box.routerStateText, "Wrong password")
        XCTAssertNil(box.routerIP)
    }

    func testBluetoothPeersLegacyAndMultiLink() {
        var box = BoxState()
        box.st = ["ble": "SONY", "bleUp": 1]
        XCTAssertFalse(box.multiLink)
        XCTAssertEqual(box.sonyLink, .linked)
        XCTAssertEqual(box.remoteLink, .off)
        XCTAssertEqual(box.bleSummary, "Sony")

        box.st = ["ble": "PHONE", "bleUp": 0]
        XCTAssertEqual(box.remoteLink, .waiting)
        XCTAssertEqual(box.bleSummary, "Phone…")

        box.st = ["ble": "SONY", "bleUp": 1, "bs": 2, "bh": 2]
        XCTAssertTrue(box.multiLink)
        XCTAssertEqual(box.bleSummary, "Sony + Phone")
        XCTAssertTrue(box.bleLinked)

        box.st = ["bs": 0, "bh": 0]
        XCTAssertFalse(box.bleActive)
        XCTAssertEqual(box.bleSummary, "Off")
    }
}

final class CameraPhotoTests: XCTestCase {
    func testCardFileNames() {
        let jpg = CardFile(path: "/ccapi/ver100/contents/sd/100CANON/IMG_0001.JPG")
        XCTAssertEqual(jpg.name, "IMG_0001.JPG")
        XCTAssertFalse(jpg.isRaw)
        XCTAssertTrue(CardFile(path: "/ccapi/ver100/contents/sd/100CANON/IMG_0002.CR3").isRaw)
    }

    func testPhotoNeedsImageData() {
        XCTAssertNil(CameraPhoto(data: Data([1, 2, 3]), name: "x"))
        let png = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { ctx in
            UIColor.red.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        XCTAssertNotNil(CameraPhoto(data: png, name: "red.png"))
    }
}

final class CameraLogTests: XCTestCase {
    @MainActor func testStepLogsOnlyChanges() {
        CameraLog.clear()
        CameraLog.step("PTP LiveView", "OK")
        CameraLog.step("PTP LiveView", "OK")
        CameraLog.step("PTP LiveView", "0x2019, 0 bytes")
        let lines = CameraLog.text().split(separator: "\n")
        XCTAssertEqual(lines.count, 3, "header + 2 changes")
        XCTAssertTrue(lines.last?.hasSuffix("PTP LiveView: 0x2019, 0 bytes") ?? false)
    }
}
