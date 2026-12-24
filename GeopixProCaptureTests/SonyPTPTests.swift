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

    func testWritableNeedsBothFlags() {
        for (getSet, enabled, writable) in [(1, 1, true), (0, 1, false), (1, 0, false), (1, 2, false)] as [(UInt8, UInt8, Bool)] {
            var one = desc(0xD26A, type: 0x0002, current: 2, enumeration: [1, 2])
            one[4] = getSet
            one[5] = enabled
            var d = Data()
            d.appendLE(UInt64(1))
            d.append(one)
            XCTAssertEqual(SonyPTP.parseAllProps(d)[0xD26A]?.writable, writable, "\(getSet) \(enabled)")
        }
    }

    func testTextPropertyAndChangedOnlyList() {
        let url = "http://localhost:60152/liveviewstream?x"
        var text = Data()
        text.appendLE(UInt16(0xD278))
        text.appendLE(UInt16(0xFFFF))
        text.append(contentsOf: [0, 2, 0]) // read only, display only, empty default
        text.append(UInt8(url.utf16.count)) // Sony leaves out the closing NUL here
        for unit in url.utf16 { text.appendLE(unit) }
        text.append(0)
        var d = Data()
        d.appendLE(UInt64(2))
        d.append(text)
        d.append(desc(0xD213, type: 0x0002, current: 6))
        let part = SonyPTP.changedProps(d)
        XCTAssertEqual(part?[0xD278]?.text, url)
        XCTAssertEqual(part?[0xD213]?.current, 6)
        XCTAssertEqual(SonyPTP.changedProps(Data(count: 8)), [:], "nothing changed is an answer too")
        XCTAssertNil(SonyPTP.changedProps(Data([1, 2])))
        XCTAssertNil(SonyPTP.changedProps(d.dropLast(4)), "cut short")
    }

    func testAShortListDoesNotForgetTheOtherSettings() {
        func list(_ codes: Range<UInt16>, _ value: Int64) -> [UInt16: SonyProp] {
            Dictionary(uniqueKeysWithValues: codes.map { ($0, SonyProp(code: $0, dataType: 2, current: value, enumeration: [])) })
        }
        // Seen on an a7 IV: 362 properties, then 11 for the same question.
        let known = list(0xD200..<0xD36A, 1)
        let after = SonyPTP.updated(known, with: list(0xD200..<0xD20B, 2))
        XCTAssertEqual(after.count, 362)
        XCTAssertEqual(after[0xD20A]?.current, 2)
        XCTAssertEqual(after[0xD213]?.current, 1)
        XCTAssertEqual(SonyPTP.updated(known, with: list(0xD200..<0xD350, 3)).count, 336, "a full list replaces the old one")
    }

    func testWhenToReadTheSettings() {
        XCTAssertTrue(SonyPTPTransport.shouldRead(changed: true, announces: true, sinceRead: 0.2))
        XCTAssertFalse(SonyPTPTransport.shouldRead(changed: false, announces: true, sinceRead: 5))
        XCTAssertTrue(SonyPTPTransport.shouldRead(changed: false, announces: false, sinceRead: 2.1), "a silent camera is still asked")
        XCTAssertEqual([1, 2, 3, 5, 6].filter(SonyPTPTransport.focusSettled), [2, 3, 6])
    }

    func testLiveViewPaceDoesNotWaitOnASlowReply() {
        XCTAssertEqual(LiveViewPace.pause(reply: 0.06, fresh: true), 0)
        XCTAssertEqual(LiveViewPace.pause(reply: 0.01, fresh: true), LiveViewPace.frame - 0.01, accuracy: 0.0001)
        // Nothing new yet: a short wait even after a slow answer, never a flood of requests.
        XCTAssertEqual(LiveViewPace.pause(reply: 0.06, fresh: false), LiveViewPace.retry)
    }

    func testLiveViewPaceReport() {
        var pace = LiveViewPace()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        XCTAssertNil(pace.add(reply: 0.05, bytes: 0, fresh: true, at: start))
        var lines: [String] = []
        for n in 1...100 {
            if let line = pace.add(reply: 0.05, bytes: 80 * 1024, fresh: n % 2 == 0, at: start.addingTimeInterval(Double(n) * 0.05)) {
                lines.append(line)
            }
        }
        XCTAssertEqual(lines, ["Live view: 10.0 new pictures/s, 20.0 requests/s, reply 50 ms, 80 KB each"])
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

final class SonyCardReadTests: XCTestCase {
    /// The A7 IV's 32-bit drive and mode values: every choice shows, and its own value goes back.
    func testGroupedDriveAndModeValues() {
        let drive = SonyProp(code: 0x5013, dataType: 6, current: 0x1_8015,
                             enumeration: [1, 0x1_8010, 0x1_0002, 0x1_8015, 0x1_8012, 0x3_8005, 0x3_8003, 0x3_8004])
        XCTAssertEqual(drive.enumeration.compactMap { SonyPTP.format(.drive, $0) },
                       ["Single", "Cont. Hi+", "Cont. Hi", "Cont. Mid", "Cont. Lo", "Timer 2s", "Timer 5s", "Timer 10s"])
        for raw in drive.enumeration {
            XCTAssertEqual(SonyPTP.raw(.drive, SonyPTP.format(.drive, raw) ?? "", in: drive), raw)
        }
        let mode = SonyProp(code: 0x500E, dataType: 6, current: 1, enumeration: [1, 0x1_0002, 0x2_0003, 0x3_0004])
        XCTAssertEqual(SonyPTP.raw(.mode, "A", in: mode), 0x2_0003)
        XCTAssertEqual(SonyPTP.format(.mode, 0x3_0004), "S")
        // The dial decides, so the camera lists only its own mode.
        let locked = SonyProp(code: 0x500E, dataType: 6, current: 1, enumeration: [1])
        XCTAssertEqual(["M", "P", "A", "S"].map { SonyPTP.raw(.mode, $0, in: locked) }, [1, 0x1_0002, 0x2_0003, 0x3_0004])
        let older = SonyProp(code: 0x500E, dataType: 4, current: 1, enumeration: [1])
        XCTAssertEqual(SonyPTP.raw(.mode, "A", in: older), 3)
        XCTAssertEqual(SonyPTP.raw(.drive, "Cont. Lo", in: nil), 0x8012, "older bodies: 16-bit values")
        XCTAssertNil(SonyPTP.format(.mode, 0x7_8053))
    }

    func testPTPList() throws {
        var data = Data()
        for n: UInt32 in [2, 0x10001, 0x20001] { data.appendLE(n) }
        XCTAssertEqual(try SonyCard.ids(data), [0x10001, 0x20001])
        XCTAssertThrowsError(try SonyCard.ids(Data(data.dropLast())))
        XCTAssertThrowsError(try SonyCard.ids(Data(repeating: 255, count: 4)))
        XCTAssertEqual(try SonyCard.ids(Data(count: 4)), [])
    }

    func testRemoteObjectsExcluded() {
        for h: UInt32 in [0, 0xFFFFC001, 0xFFFFC002, .max] {
            XCTAssertFalse(SonyCard.usable(h))
        }
        XCTAssertTrue(SonyCard.usable(0x01000003))
    }

    func testCardEntry() {
        func entry(_ name: String, storage: UInt32 = 0x10001, format: UInt16 = 0x3801) -> CardFile? {
            var d = Data()
            d.appendLE(UInt32(0x10001))
            d.appendLE(format)
            d.appendLE(UInt16(1))
            d.appendLE(UInt32(1024))
            d.append(Data(count: 40))
            d.append(UInt8(name.utf16.count + 1))
            d.appendUTF16Z(name)
            return SonyCard.file(d, storage: storage, handle: 7, session: "test")
        }
        XCTAssertEqual(entry("DSC001.JPG")?.path, "ptpcard/test/65537/7/DSC001.JPG")
        XCTAssertEqual(entry("DSC001.ARW", format: 0xB101)?.isRaw, true)
        XCTAssertEqual(entry("DSC001.JPG")?.protected, true)
        XCTAssertEqual(entry("MOV.MP4")?.isJPEG, false)
        XCTAssertNil(entry("../photo.JPG"))
        XCTAssertNil(entry("wrong.JPG", storage: 0x20001))
        XCTAssertNil(entry("folder.JPG", format: 0x3001))
    }

    func testErrorsShowCode() {
        XCTAssertTrue(SonyCard.failure("GetStorageIDs", 0x2005).message.contains("0x2005"))
        XCTAssertTrue(SonyCard.failure("GetObjectHandles", 0x200F).message.contains("denied"))
    }
}
