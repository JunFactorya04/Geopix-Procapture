import XCTest
@testable import GeopixProCapture

final class CanonUSBTests: XCTestCase {
    func testKnownCanonCodes() {
        XCTAssertEqual(EOS.parse(.aperture, "f/4"), 0x28)
        XCTAssertEqual(EOS.parse(.aperture, "f/2.8"), 0x20)
        XCTAssertEqual(EOS.parse(.aperture, "f/22"), 0x50)
        XCTAssertEqual(EOS.parse(.shutter, "1\""), 0x38)
        XCTAssertEqual(EOS.parse(.shutter, "1/125"), 0x70)
        XCTAssertEqual(EOS.parse(.shutter, "1/8000"), 0xA0)
        XCTAssertEqual(EOS.parse(.iso, "100"), 0x48)
        XCTAssertEqual(EOS.parse(.iso, "6400"), 0x78)
        XCTAssertEqual(EOS.parse(.iso, "Auto"), 0)
        XCTAssertEqual(EOS.parse(.ev, "+0.3"), 0x03)
        XCTAssertEqual(EOS.parse(.ev, "+0.7"), 0x05)
        XCTAssertEqual(EOS.parse(.ev, "-1.0"), 0xF8)
        XCTAssertEqual(EOS.parse(.ev, "±0"), 0)
    }

    func testFormatRoundTrips() {
        for s in [CameraModel.Setting.aperture, .shutter, .iso, .ev, .wb] {
            for value in s.options {
                guard let code = EOS.parse(s, value) else { continue }
                XCTAssertEqual(EOS.format(s, code), value, "\(s) \(value)")
            }
        }
        XCTAssertEqual(EOS.format(.shutter, 0x0C), "Bulb")
        XCTAssertNil(EOS.format(.aperture, 0x2C))   // half stop: not in the third-stop list
    }

    func testEventsParse() {
        var d = Data()
        func record(_ type: UInt32, _ words: [UInt32]) {
            d.appendLE(UInt32(8 + 4 * words.count)); d.appendLE(type); words.forEach { d.appendLE($0) }
        }
        record(0xC189, [0xD103, 0x48])
        record(0xC18A, [0xD101, 3, 2, 0x20, 0x28])
        record(0xC181, [0x9001, 0x0001_0001])
        record(0, [])
        XCTAssertEqual(EOS.parseEvents(d), [.propValue(0xD103, 0x48), .propList(0xD101, [0x20, 0x28]), .objectAdded(0x9001)])
    }

    func testLiveViewRecord() {
        var d = Data()
        let jpeg = Data([0xFF, 0xD8, 0x01, 0x02, 0xFF, 0xD9])
        d.appendLE(UInt32(8 + jpeg.count)); d.appendLE(UInt32(1)); d.append(jpeg)
        d.appendLE(UInt32(12)); d.appendLE(UInt32(4)); d.appendLE(UInt32(0))
        XCTAssertEqual(EOS.liveViewJPEG(d), jpeg)
    }

    func testObjectInfoName() {
        var d = Data(count: 52)
        d[4] = 0x01; d[5] = 0x38
        d[8] = 0x10
        let name = "IMG_0001.JPG"
        d.append(UInt8(name.count + 1))
        for u in name.utf16 { d.appendLE(u) }
        d.appendLE(UInt16(0))
        let info = EOS.objectInfo(d)
        XCTAssertEqual(info?.name, name)
        XCTAssertEqual(info?.isJPEG, true)
        XCTAssertEqual(EOS.handle(of: CardFile(path: "ptp/36865/IMG_0001.JPG")), 36865)
        XCTAssertEqual(CardFile(path: "ptp/36865/IMG_0001.JPG").name, name)
    }

    /// Movie: REC writes EVFRecordStatus 4 (card) / 0 (stop) with SetDevicePropValueEx, as libgphoto2 does.
    func testMovieRecordPayload() {
        let start = EOS.propPayload(EOSProp.recordStatus, 4)
        XCTAssertEqual(start.count, 12)
        XCTAssertEqual(Array(start), [12, 0, 0, 0, 0xB8, 0xD1, 0, 0, 4, 0, 0, 0])
        XCTAssertEqual(EOSOp.movieSelectOn, 0x9133)
        XCTAssertEqual(EOSOp.movieSelectOff, 0x9134)
    }
}
