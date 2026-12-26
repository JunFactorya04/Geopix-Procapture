import CoreBluetooth
import XCTest
import UIKit
@testable import GeopixProCapture

@MainActor
final class LinkRecoveryTests: XCTestCase {
    final class StubTransport: CameraTransport {
        var stopped = false
        var fired = 0
        func start() {}
        func stop() { stopped = true }
        func focusStep(_ step: CameraModel.FocusStep) {}
        func focusNudge(_ delta: Double) {}
        func setFocusMode(_ mode: CameraModel.FocusMode) {}
        func set(_ setting: CameraModel.Setting, value: String) {}
        func halfPress() {}
        func shoot(autofocus: Bool) { fired += 1 }
        var canBrowseCard: Bool { false }
        func listCard(limit: Int) async throws -> [CardFile] { [] }
        func cardImage(_ file: CardFile, thumbnail: Bool) async throws -> Data { Data() }
        func setMovieMode(_ on: Bool) {}
        func record(_ start: Bool) {}
    }

    private func pixel() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { ctx in
            UIColor.gray.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
    }

    func testFailureBeforeAnyPictureShowsTheError() {
        let model = CameraModel()
        model.attachForTesting(StubTransport(), brand: .sony, host: "192.168.122.1")
        model.connectionFailed("refused")
        XCTAssertEqual(model.lastError, "refused")
        XCTAssertEqual(model.connection, .demo)
        XCTAssertEqual(model.linkHealth, .good)
    }

    func testLostLinkKeepsThePictureAndRetries() {
        let model = CameraModel()
        let stub = StubTransport()
        model.attachForTesting(stub, brand: .sony, host: "192.168.122.1")
        model.connection = .connected
        model.showFrame(pixel())
        model.connectionFailed("timeout")
        XCTAssertEqual(model.linkHealth, .reconnecting)
        XCTAssertEqual(model.reconnectAttempt, 1)
        XCTAssertEqual(model.connection, .connecting)
        XCTAssertNotNil(model.frame, "the last picture stays while reconnecting")
        XCTAssertNil(model.lastError)
        XCTAssertTrue(stub.stopped)
        model.disconnect()
    }

    func testGivesUpAfterMaxRetries() {
        let model = CameraModel()
        model.attachForTesting(StubTransport(), brand: .canon, host: "192.168.1.20")
        model.connection = .connected
        model.showFrame(pixel())
        model.reconnectAttempt = CameraModel.maxReconnects
        model.connectionFailed("unreachable")
        XCTAssertEqual(model.lastError, "unreachable")
        XCTAssertEqual(model.connection, .demo)
    }

    func testPictureBackClearsReconnecting() {
        let model = CameraModel()
        model.attachForTesting(StubTransport(), brand: .sony, host: "192.168.122.1")
        model.connection = .connected
        model.showFrame(pixel())
        model.connectionFailed("timeout")
        model.attachForTesting(StubTransport(), brand: .sony, host: "192.168.122.1")
        // attachForTesting is a fresh connect; mimic the reopen keeping the recovery state instead.
        model.connection = .connected
        model.linkHealth = .reconnecting
        model.showFrame(pixel())
        XCTAssertEqual(model.linkHealth, .good)
        XCTAssertEqual(model.reconnectAttempt, 0)
        model.disconnect()
    }

    func testNoShotIsCountedWhileTheLinkIsOpening() {
        let model = CameraModel()
        let stub = StubTransport()
        model.attachForTesting(stub, brand: .sony, host: "192.168.122.1")
        model.shoot()
        model.toggleRecording()
        XCTAssertEqual(model.shots, 0)
        XCTAssertEqual(stub.fired, 0)
        XCTAssertFalse(model.recording)
        model.connection = .connected
        model.shoot()
        XCTAssertEqual(model.shots, 1)
        XCTAssertEqual(stub.fired, 1)
        model.disconnect()
    }

    func testStatusColour() {
        let model = CameraModel()
        XCTAssertEqual(model.statusColor(offline: true), .red)
        model.attachForTesting(StubTransport(), brand: .sony, host: "x")
        XCTAssertEqual(model.statusColor(offline: false), .orange)
        model.connection = .connected
        XCTAssertEqual(model.statusColor(offline: false), .green)
        model.linkHealth = .weak
        XCTAssertEqual(model.statusColor(offline: false), .orange)
        model.disconnect()
    }
}

@MainActor
final class ShotHintTests: XCTestCase {
    func testHintsNameTheCameraSetting() {
        XCTAssertTrue(CameraModel.missingShotHint(.sony).contains("PC+Camera"))
        XCTAssertTrue(CameraModel.missingShotHint(.canon).contains("card"))
    }

    func testRawOnlyThenPictureClearsHint() {
        let model = CameraModel()
        model.receivedRawOnly()
        XCTAssertNotNil(model.shotHint)
        let jpeg = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { _ in }.jpegData(compressionQuality: 0.8)!
        model.received(photo: jpeg, name: "Shot 1")
        XCTAssertNil(model.shotHint)
        XCTAssertEqual(model.photos.count, 1)
    }
}

final class SonyShotInfoTests: XCTestCase {
    func testObjectInfoReadsFormatAndSize() {
        var d = Data(count: 52)
        d[4] = 0x01; d[5] = 0x38                       // 0x3801 JPEG
        d[8] = 0x00; d[9] = 0x00; d[10] = 0x40; d[11] = 0x01 // 0x01400000 = 20 971 520 bytes
        let info = SonyPTP.objectInfo(d)
        XCTAssertEqual(info?.format, 0x3801)
        XCTAssertEqual(info?.size, 20_971_520)
        XCTAssertEqual(info?.isJPEG, true)
        XCTAssertNil(SonyPTP.objectInfo(Data(count: 6)))
    }

    func testBigRawGetsMoreTime() {
        XCTAssertEqual(SonyPTPTransport.shotTimeout(bytes: 2_000_000), 20)
        XCTAssertGreaterThan(SonyPTPTransport.shotTimeout(bytes: 45_000_000), 80)
    }
}

final class BLEPairingTests: XCTestCase {
    /// Only an authentication error makes the app forget a paired box; a dropped link must not.
    func testOnlyAuthErrorsForgetTheBox() {
        XCTAssertTrue(BLELink.isAuthError(CBATTError(.insufficientAuthentication)))
        XCTAssertTrue(BLELink.isAuthError(CBATTError(.insufficientEncryption)))
        XCTAssertFalse(BLELink.isAuthError(CBATTError(.unlikelyError)))
        XCTAssertFalse(BLELink.isAuthError(CBError(.connectionTimeout)))
        XCTAssertFalse(BLELink.isAuthError(nil))
    }

    func testCodeWindowOutlastsBoxCode() {
        XCTAssertGreaterThanOrEqual(BLELink.codeTimeout, 30)
        XCTAssertEqual(BLELink.pairingRetries, 30)
    }

    /// Turning ISO on a camera that goes on reporting the old value for a moment.
    @MainActor func testTheRingIsNotPulledBackByAnOldReport() async throws {
        let model = CameraModel()
        model.demoAllowed = false
        let list = ["100", "200", "400", "800"]
        model.attachForTesting(LinkRecoveryTests.StubTransport(), brand: .sony, host: "10.0.0.9")
        model.applyRemote(.iso, value: "100", ability: list)
        XCTAssertEqual(model.value(.iso), "100")
        model.setSoon(.iso, index: 2)
        model.applyRemote(.iso, value: "100", ability: list)
        XCTAssertEqual(model.value(.iso), "400", "the finger wins while it turns")
        try await Task.sleep(for: .milliseconds(450))
        model.applyRemote(.iso, value: "100", ability: list)
        XCTAssertEqual(model.value(.iso), "400", "sent, not taken over yet")
        model.applyRemote(.iso, value: "400", ability: list)
        model.applyRemote(.iso, value: "800", ability: list)
        XCTAssertEqual(model.value(.iso), "800", "confirmed: from here on the camera counts")
        // Refused: the camera's own value comes back by itself.
        model.setSoon(.iso, index: 0)
        try await Task.sleep(for: .milliseconds(450))
        model.applyRemote(.iso, value: "800", ability: list)
        XCTAssertEqual(model.value(.iso), "100")
        try await Task.sleep(for: .seconds(CameraModel.settleTime + 0.3))
        XCTAssertEqual(model.value(.iso), "800")
        // A new list keeps the value, not its place.
        model.applyRemote(.iso, value: nil, ability: ["Auto"] + list)
        XCTAssertEqual(model.value(.iso), "800")
    }

    func testACameraWithANewAddressIsTheSameCamera() {
        let old = CameraEntry(brand: "Sony", host: "192.168.31.250", name: "Sony ILCE-7M4", identity: "abc")
        var now = old
        now.host = "192.168.31.77"
        XCTAssertTrue(now.hasMoved(from: old))
        XCTAssertFalse(old.hasMoved(from: old), "the same row")
        now.identity = "xyz"
        XCTAssertFalse(now.hasMoved(from: old), "a second body of the same model")
        now.identity = nil
        XCTAssertFalse(now.hasMoved(from: old))
    }

    func testOnlyCamerasWithAnAddressAreAsked() {
        let list = [CameraEntry(brand: "Sony", host: "192.168.31.250", name: "ILCE-7M4"), CameraEntry(brand: "Sony", host: "", name: ""),
                    CameraEntry(brand: "Canon", host: CameraEntry.usbHost, name: "Canon EOS R5")]
        XCTAssertEqual(CameraScanner.askable(list).map(\.host), ["192.168.31.250"])
    }
}
