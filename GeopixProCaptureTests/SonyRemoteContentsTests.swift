import XCTest
@testable import GeopixProCapture

final class SonyRemoteContentsTests: XCTestCase {
    func testDeviceInfoAndBounds() throws {
        var info = Data([100,0,17,0,0,0,1,0,2,65,0,0,0,0,0,3,0,0,0,59,146,60,146,61,146])
        XCTAssertEqual(try SonyRemoteContents.operations(info), Set<UInt16>([0x923B,0x923C,0x923D]))
        info.removeLast()
        XCTAssertThrowsError(try SonyRemoteContents.operations(info))
        XCTAssertThrowsError(try SonyRemoteContents.dateCount(Data([1,0,0,0])))
        XCTAssertThrowsError(try SonyRemoteContents.decode(Data(count: 145), slot: 1, session: "a", seen: []))
    }

    func testSessionSlotAndLastChunk() throws {
        let file = CardFile(path: "remote/a/2/88/17/img.ARW")
        XCTAssertThrowsError(try SonyRemoteContents.Address(file, session: "b"))
        let a = try SonyRemoteContents.Address(file, session: "a")
        XCTAssertEqual(try a.chunk(offset: 0x100000002, length: 4, size: 0x100000006),
                       [88,0x02000011,2,1,0x80000004])
        XCTAssertThrowsError(try a.chunk(offset: 4, length: 2, size: 5))
    }
}
