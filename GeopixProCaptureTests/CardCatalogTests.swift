import XCTest
@testable import GeopixProCapture

final class CardCatalogTests: XCTestCase {
    func testStorageIdentityAndFormat() {
        let one = CardFile(path: "/1/DSC.JPG", storage: "1", folder: "100")
        let pair = CardFile(path: "/1/DSC.ARW", storage: "1", folder: "100")
        let two = CardFile(path: "/2/DSC.JPG", storage: "2", folder: "100")
        XCTAssertEqual(one.group, pair.group)
        XCTAssertNotEqual(one.group, two.group)
        XCTAssertNotEqual(one.identity, pair.identity)
        XCTAssertFalse(CardFile(path: "clip.MOV").isJPEG)
        XCTAssertFalse(CardFile(path: "other.HIF").isJPEG)
        XCTAssertTrue(CardFile(path: "PHOTO.jpeg").isJPEG)
    }

    func testStorageNames() {
        XCTAssertEqual(CardFile.storageName("Slot 2"), "Memory card 2")
        XCTAssertEqual(CardFile.storageName("card1"), "Memory card 1")
        XCTAssertEqual(CardFile.storageName("sd"), "sd")
        XCTAssertEqual(CardFile.storageName("PTP 00010001"), "PTP 00010001")
    }

    func testMissingUSBResponse() {
        XCTAssertFalse(PTPUSBClient.response(Data(), Data()).ok)
        XCTAssertFalse(PTPUSBClient.response(Data([1,2,3]), Data(count: 8)).ok)
    }

    @MainActor
    func testUSBSelectionID() {
        let first = USBCameraBrowser.Found(id: "A", name: "EOS", vendorID: 0x04A9)
        let second = USBCameraBrowser.Found(id: "B", name: "EOS", vendorID: 0x04A9)
        XCTAssertEqual(first.entry?.deviceID, "A")
        XCTAssertNotEqual(first.entry?.id, second.entry?.id)
        XCTAssertTrue(CameraEntry.cable("usb"))
        XCTAssertFalse(CameraEntry.cable("192.168.1.1"))
    }

    @MainActor
    func testReplugAndAddressChangeKeepIdentity() {
        let old = CameraEntry(brand: "Sony", host: "usb:A", name: "ILCE-7M4")
        XCTAssertTrue(CameraRig.sameCable(old, CameraEntry(brand: "Sony", host: "usb:B", name: "ILCE-7M4")))
        XCTAssertFalse(CameraRig.sameCable(old, CameraEntry(brand: "Sony", host: "usb:B", name: "ILCE-6700")))
        XCTAssertFalse(CameraRig.sameCable(old, CameraEntry(brand: "Sony", host: "192.168.122.1", name: "ILCE-7M4")))

        func source(_ id: String) -> CardSource {
            CardSource(id: id, camera: "ILCE-7M4", detail: "", list: { _ in [] }, thumbnail: { _ in Data() },
                       original: { _ in throw URLError(.badURL) })
        }
        let file = CardFile(path: "remote/x/1/2/3/DSC.ARW", storage: "Slot 1", folder: "100", bytes: 9, stamp: "t")
        XCTAssertEqual(source("Sony|192.168.1.4").key(file), source("Sony|192.168.1.9").key(file))
    }

    @MainActor
    func testCatalogInterleavesCardsAndCanPagePast500() async throws {
        let first = (0..<510).map { CardFile(path: "slot1/" + String($0) + ".JPG", storage: "1") }
        let second = CardFile(path: "slot2/A.CR3", storage: "2")
        let pages = CardPages.catalog { first + [second] }
        var batch = try await pages.next()
        XCTAssertTrue(batch.files.contains(second))
        var ids = Set(batch.files.map(\.path))
        while batch.more {
            batch = try await pages.next()
            ids.formUnion(batch.files.map(\.path))
        }
        XCTAssertEqual(ids.count, 511)
    }
}
