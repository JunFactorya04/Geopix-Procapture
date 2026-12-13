import XCTest
@testable import GeopixProCapture

final class PTPIPPacketTests: XCTestCase {
    func testOperationRequestLayout() {
        let d = PTPIP.operationRequest(0x1002, transaction: 0, params: [1], dataOut: false)
        XCTAssertEqual(d.le32(at: 0), 22)            // 8 header + 4 phase + 2 code + 4 tid + 4 param
        XCTAssertEqual(d.le32(at: 4), 6)             // Operation Request
        XCTAssertEqual(d.le32(at: 8), 1)             // no data out
        XCTAssertEqual(d.le16(at: 12), 0x1002)
        XCTAssertEqual(d.le32(at: 14), 0)
        XCTAssertEqual(d.le32(at: 18), 1)
    }

    func testInitCommandRequestAndAck() {
        let guid = Array(0..<16).map(UInt8.init)
        let d = PTPIP.initCommandRequest(guid: guid, name: "Geo")
        XCTAssertEqual(d.le32(at: 4), 1)
        XCTAssertEqual(Array(d[8..<24]), guid)
        XCTAssertEqual(d.utf16Z(at: 24), "Geo")
        XCTAssertEqual(Int(d.le32(at: 0)!), d.count)

        var ack = Data()
        ack.appendLE(UInt32(7))
        ack.append(contentsOf: [UInt8](repeating: 0, count: 16))
        ack.appendUTF16Z("ILCE-7M4")
        let info = PTPIP.parseInitAck(ack)
        XCTAssertEqual(info?.connection, 7)
        XCTAssertEqual(info?.name, "ILCE-7M4")
    }

    func testDataOutPhases() {
        let d = PTPIP.dataOut(Data([2, 0]), transaction: 5)
        XCTAssertEqual(d.le32(at: 4), 9)             // Start Data
        XCTAssertEqual(d.le32(at: 8), 5)
        XCTAssertEqual(d.le(UInt64.self, at: 12), 2)
        XCTAssertEqual(d.le32(at: 24), 12)           // End Data
        XCTAssertEqual(Array(d.suffix(2)), [2, 0])
    }
}

final class SonyPTPParserTests: XCTestCase {
    /// Builds one descriptor: code, type, get/set, enabled, default, current, form.
    private func desc(_ code: UInt16, type: UInt16, current: Int64, enumeration: [Int64]? = nil, secondList: [Int64]? = nil) -> Data {
        var d = Data()
        d.appendLE(code)
        d.appendLE(type)
        d.append(contentsOf: [1, 1])
        d.append(SonyPTP.encode(current, type: type))
        d.append(SonyPTP.encode(current, type: type))
        if let enumeration {
            d.append(2)
            d.appendLE(UInt16(enumeration.count))
            for v in enumeration { d.append(SonyPTP.encode(v, type: type)) }
            if let secondList {
                d.appendLE(UInt16(secondList.count))
                for v in secondList { d.append(SonyPTP.encode(v, type: type)) }
            }
        } else {
            d.append(0)
        }
        return d
    }

    func testParsesPropsWithAndWithoutSecondEnumList() {
        for second in [false, true] {
            var d = Data()
            d.appendLE(UInt64(3))
            let fl: [Int64] = [280, 400, 560]
            d.append(desc(0x5007, type: 0x0004, current: 400, enumeration: fl, secondList: second ? fl : nil))
            d.append(desc(0xD20D, type: 0x0006, current: 1 << 16 | 250))
            d.append(desc(0x5010, type: 0x0003, current: -300))
            let props = SonyPTP.parseAllProps(d)
            XCTAssertEqual(props[0x5007]?.current, 400, "second list: \(second)")
            XCTAssertEqual(props[0x5007]?.enumeration, fl)
            XCTAssertEqual(props[0xD20D]?.current, 1 << 16 | 250)
            XCTAssertEqual(props[0x5010]?.current, -300)
        }
    }

    func testLiveViewJPEG() {
        var d = Data()
        d.appendLE(UInt32(16))
        d.appendLE(UInt32(6))
        d.append(Data(count: 8))
        d.append(Data([0xFF, 0xD8, 1, 2, 0xFF, 0xD9]))
        XCTAssertEqual(SonyPTP.liveViewJPEG(d), Data([0xFF, 0xD8, 1, 2, 0xFF, 0xD9]))
        XCTAssertEqual(SonyPTP.liveViewJPEG(Data([9, 9, 0xFF, 0xD8, 7, 0xFF, 0xD9, 0])), Data([0xFF, 0xD8, 7, 0xFF, 0xD9]))
    }

    @MainActor
    func testValueFormattingRoundTrips() {
        let cases: [(CameraModel.Setting, String)] = [(.shutter, "1/250"), (.shutter, "2\""), (.aperture, "f/2.8"), (.aperture, "f/8"),
                                                      (.iso, "Auto"), (.iso, "800"), (.ev, "+0.7"), (.ev, "±0"), (.wb, "Shade")]
        for (s, text) in cases {
            let raw = SonyPTP.parse(s, text)
            XCTAssertNotNil(raw, text)
            XCTAssertEqual(SonyPTP.format(s, raw ?? 0), text)
        }
    }
}
