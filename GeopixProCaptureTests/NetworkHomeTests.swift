import XCTest
@testable import GeopixProCapture

final class NetworkHomeTests: XCTestCase {
    private func check(_ knownName: String, _ knownID: String?, _ times: Int, _ name: String, _ id: String?) -> CameraIdentity.Check {
        CameraIdentity.check(knownName: knownName, knownID: knownID, times: times, name: name, id: id)
    }

    func testCamerasSavedByOlderVersionsStillLinkWithoutAsking() {
        XCTAssertEqual(check("Sony ILCE-7M4", nil, 0, "Sony ILCE-7M4", "a"), .first)
        XCTAssertEqual(check("ILCE-7M4", nil, 0, "Sony ILCE-7M4", "a"), .first)
        XCTAssertEqual(check("Sony camera", nil, 0, "Sony ILCE-7M4", "a"), .first)
        XCTAssertEqual(check("", nil, 0, "Canon EOS R6", nil), .first)
    }

    func testAnotherCameraAtTheSameAddressIsStopped() {
        XCTAssertEqual(check("Sony ILCE-7M4", nil, 0, "Sony ILCE-6700", "b"), .different)
        XCTAssertEqual(check("Sony ILCE-7M4", "a", 5, "Sony ILCE-7M4", "b"), .different)
        // Renamed on the camera, same number: still the same camera.
        XCTAssertEqual(check("Sony ILCE-7M4", "a", 5, "Sony Tuan", "a"), .same)
    }

    func testANumberThatChangesEveryTimeNeverLocksTheOwnerOut() {
        XCTAssertEqual(check("Sony ILCE-7M4", "a", 1, "Sony ILCE-7M4", "b"), .same)
        XCTAssertEqual(check("Sony ILCE-7M4", "a", 9, "Sony ILCE-7M4", nil), .same)
    }

    func testCameraIDFromTheHandshake() {
        var ack = Data([1, 0, 0, 0])
        XCTAssertNil(PTPIP.cameraID(ack))
        ack.append(contentsOf: (1...16).map { UInt8($0) })
        ack.append(contentsOf: [0x41, 0, 0, 0])
        XCTAssertEqual(PTPIP.cameraID(ack), "0102030405060708090a0b0c0d0e0f10")
        XCTAssertNil(PTPIP.cameraID(Data(count: 42)))
    }

    @MainActor
    func testARefusedCameraGetsNoCommands() {
        let model = CameraModel()
        model.demoAllowed = false
        model.identify = { name, _ in name == "Sony ILCE-7M4" }
        XCTAssertFalse(model.accepts(name: "Sony ILCE-6700", id: "b"))
        XCTAssertEqual(model.stranger, CameraIdentity(name: "Sony ILCE-6700", id: "b"))
        XCTAssertTrue(model.isOffline)
        XCTAssertNil(model.transport)
        model.shoot()
        XCTAssertEqual(model.shots, 0)
        XCTAssertTrue(model.accepts(name: "Sony ILCE-7M4", id: "a"))
        XCTAssertTrue(model.identified)
    }

    @MainActor
    func testRigLearnsTheCameraThenStopsAnotherOne() {
        let rig = CameraRig()
        let entry = CameraEntry(brand: "Sony", host: "192.0.2.7", name: "Sony camera")
        defer { rig.forget(entry) }
        let slot = CameraSlot(entry: entry, model: CameraModel())
        XCTAssertTrue(rig.verify(slot, name: "Sony ILCE-7M4", id: "a"))
        XCTAssertTrue(rig.verify(slot, name: "Sony ILCE-7M4", id: "a"))
        XCTAssertEqual(slot.entry?.identityTimes, 2)
        XCTAssertFalse(rig.verify(slot, name: "Sony ILCE-7M4", id: "b"))
        // The scan only knows the address; the rest comes from memory.
        let found = rig.known(entry)
        XCTAssertEqual(found.name, "Sony ILCE-7M4")
        XCTAssertEqual(found.identity, "a")
    }

    func testEntriesFromOlderVersionsStillLoad() throws {
        let old = Data(#"[{"brand":"Sony","host":"192.168.31.250","name":"Sony ILCE-7M4"}]"#.utf8)
        let list = try JSONDecoder().decode([CameraEntry].self, from: old)
        XCTAssertEqual(list.first?.id, "Sony|192.168.31.250")
        XCTAssertNil(list.first?.identity)
    }

    func testChecks() {
        let live = CameraCheck(onNetwork: true, connecting: false, connected: true, identified: true, stranger: false, live: true)
        XCTAssertEqual([live.network, live.answers, live.identity, live.live], [.done, .done, .done, .done])
        let asking = CameraCheck(onNetwork: true, connecting: true, connected: false, identified: false, stranger: false, live: false)
        XCTAssertEqual([asking.answers, asking.identity, asking.live], [.active, .waiting, .waiting])
        let other = CameraCheck(onNetwork: true, connecting: false, connected: false, identified: false, stranger: true, live: false)
        XCTAssertEqual([other.answers, other.identity, other.live], [.done, .problem, .waiting])
        // Linked, but no picture right now.
        let frozen = CameraCheck(onNetwork: true, connecting: false, connected: true, identified: true, stranger: false, live: false)
        XCTAssertEqual(frozen.live, .active)
    }

    @MainActor
    func testNetworkBook() throws {
        let name = "NetworkHomeTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        let home = CameraScanner.NetInfo(interface: "en0", address: "192.168.31.95", isHotspot: false, isBoxWiFi: false)
        let book = NetworkBook(defaults: defaults, current: home)
        XCTAssertEqual(book.kind, .wifi)
        XCTAssertEqual(book.title, "WiFi")
        XCTAssertTrue(book.autoConnect, "cameras used before keep linking by themselves")
        book.rename("  Home ")
        book.setAutoConnect(false)
        let again = NetworkBook(defaults: defaults, current: home)
        XCTAssertEqual(again.title, "Home")
        XCTAssertFalse(again.autoConnect)
        again.forget(try XCTUnwrap(again.entry))
        XCTAssertTrue(again.autoConnect)
        let direct = CameraScanner.NetInfo(interface: "en0", address: "192.168.122.5", isHotspot: false, isBoxWiFi: false)
        XCTAssertEqual(NetworkBook(defaults: defaults, current: direct).kind, .camera)
        XCTAssertEqual(NetworkBook(defaults: defaults).kind, .none)
    }
}
