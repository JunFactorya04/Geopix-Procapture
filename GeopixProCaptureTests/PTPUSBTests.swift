import XCTest
@testable import GeopixProCapture

final class PTPUSBTests: XCTestCase {
    func testCommandContainer() {
        let d = PTPUSBClient.commandContainer(0x9201, transaction: 7, params: [1, 0, 0])
        XCTAssertEqual(d.count, 24)
        XCTAssertEqual(d.le32(at: 0), 24)
        XCTAssertEqual(d.le16(at: 4), 1)
        XCTAssertEqual(d.le16(at: 6), 0x9201)
        XCTAssertEqual(d.le32(at: 8), 7)
        XCTAssertEqual(d.le32(at: 12), 1)
    }

    func testResponseEitherOrderAndHeader() {
        var resp = Data()
        resp.appendLE(UInt32(16)); resp.appendLE(UInt16(3)); resp.appendLE(UInt16(0x2001)); resp.appendLE(UInt32(7)); resp.appendLE(UInt32(42))
        let payload = Data([0xFF, 0xD8, 0x01])
        var withHeader = Data()
        withHeader.appendLE(UInt32(15)); withHeader.appendLE(UInt16(2)); withHeader.appendLE(UInt16(0x1009)); withHeader.appendLE(UInt32(7))
        withHeader.append(payload)

        let a = PTPUSBClient.response(payload, resp)
        XCTAssertTrue(a.ok)
        XCTAssertEqual(a.params, [42])
        XCTAssertEqual(a.data, payload)

        let b = PTPUSBClient.response(resp, withHeader)
        XCTAssertTrue(b.ok)
        XCTAssertEqual(b.data, payload)
    }
}
