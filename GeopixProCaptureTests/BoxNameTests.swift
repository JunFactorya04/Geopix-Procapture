import XCTest
@testable import GeopixProCapture

final class BoxNameTests: XCTestCase {
    func testCodes() {
        XCTAssertEqual(BoxName(code: "TNA-01")?.full, "GEOPIX-TNA-01")
        XCTAssertEqual(BoxName(code: "A-99")?.full, "GEOPIX-A-99")
        for bad in ["", "TNA", "TNA-", "TNA-00", "TNA-1", "TNA-100", "TNAX-01", "-01", "tna-01", "T A-01", "TN\u{00C1}-01", "TNA-+1", "TNA-01-02"] {
            XCTAssertNil(BoxName(code: bad), bad)
        }
    }

    func testTyping() {
        XCTAssertEqual(BoxName.typed("tna4x"), "TNA")
        XCTAssertEqual(BoxName.typed("\u{0111}1 b"), "B")
        XCTAssertEqual(BoxName(letters: "tn", number: 7)?.code, "TN-07")
        XCTAssertNil(BoxName(letters: "", number: 7))
        XCTAssertNil(BoxName(letters: "TNA", number: 0))
        XCTAssertNil(BoxName(letters: "TNA", number: 100))
    }

    func testShownNameFallsBackToTheLetter() {
        var box = BoxState()
        box.st["me"] = "B"
        XCTAssertNil(box.nameCode)
        XCTAssertEqual(box.shownName, "GEOPIX-B")
        box.dev["nm"] = ""
        XCTAssertEqual(box.shownName, "GEOPIX-B")
        box.dev["nm"] = "TNA-01"
        XCTAssertEqual(box.shownName, "GEOPIX-TNA-01")
    }

    func testBluetoothNames() {
        XCTAssertEqual(BoxName.advertised("GEOPIX-TNA-01"), "GEOPIX-TNA-01")
        XCTAssertEqual(BoxName.advertised("GEOPIX-TNA-01 REMOTE"), "GEOPIX-TNA-01")
        XCTAssertEqual(BoxName.advertised("GEOPIX-B"), "GEOPIX-B")
        for other in [nil, "", "GEOPIX-", "GEOPIX- REMOTE", "ILCE-7M4"] { XCTAssertNil(BoxName.advertised(other)) }
        XCTAssertTrue(BoxName.isFull("GEOPIX-TNA-01"))
        XCTAssertFalse(BoxName.isFull("GEOPIX-B"))
        XCTAssertFalse(BoxName.isFull("TNA-01"))
    }

    func testNoPhonesWhileTheBoxWiFiHasNeverStarted() {
        var box = BoxState()
        box.st["wifi"] = 2
        box.dev["name"] = ""
        XCTAssertEqual(box.wifiClients, 0)
        box.dev["name"] = "GEOPIX-B"
        XCTAssertEqual(box.wifiClients, 2)
    }
}
