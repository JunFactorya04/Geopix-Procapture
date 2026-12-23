import XCTest
@testable import GeopixProCapture

final class SonyConnectTests: XCTestCase {
    @MainActor
    func testRefusalOnARouterAsksToPair() {
        let refused = PTPError.initFailed(1)
        XCTAssertTrue(SonyPTPTransport.message(for: refused, host: "192.168.1.20").contains("Pairing"))
        // Wi-Fi Direct needs no pairing, and other errors keep their own text.
        XCTAssertEqual(SonyPTPTransport.message(for: refused, host: SonyPTPTransport.defaultHost), refused.localizedDescription)
        XCTAssertEqual(SonyPTPTransport.message(for: PTPError.closed, host: "192.168.1.20"), PTPError.closed.localizedDescription)
    }

    func testEmptyIPGoesWhereTheCameraIs() {
        XCTAssertTrue(CameraScanner.onWiFiDirect(0xC0A8_7A05))
        XCTAssertFalse(CameraScanner.onWiFiDirect(0xC0A8_1F5F))
        XCTAssertEqual(CameraScanner.choose(["192.168.1.20"]), .host("192.168.1.20"))
        for found in [[], ["192.168.1.20", "192.168.1.21"]] {
            guard case .failed = CameraScanner.choose(found) else { return XCTFail("never guess between \(found.count) cameras") }
        }
        XCTAssertTrue(CameraEntry(brand: "Sony", host: "", name: "").needsSearch)
        XCTAssertFalse(CameraEntry(brand: "Canon", host: "", name: "").needsSearch)
    }

    @MainActor
    func testTimeToChooseOKOnTheCamera() {
        XCTAssertGreaterThan(CameraModel.openLimit(brand: .sony, host: "192.168.1.20"), PTPIPClient.pairingSeconds)
        XCTAssertEqual(CameraModel.openLimit(brand: .sony, host: CameraEntry.usbHost), CameraModel.openSeconds)
    }

    @MainActor
    func testAnOfflineCameraShowsNoDemoValues() {
        let model = CameraModel()
        XCTAssertEqual(model.statusText, "demo")
        XCTAssertNotEqual(model.value(.iso), "--")
        model.demoAllowed = false
        XCTAssertEqual(model.statusText, "offline")
        XCTAssertEqual(model.value(.iso), "--")
        XCTAssertEqual(model.focusDistanceText, "--")
        model.shoot()
        XCTAssertEqual(model.shots, 0)
        XCTAssertTrue(model.photos.isEmpty)
    }
}
