import XCTest
import CoreGraphics
@testable import GeopixProCapture

/// Photo review focus checks: the Sony AF point from the MakerNote and the sharp-area overlay.
final class FocusCheckTests: XCTestCase {

    // MARK: AF point (Sony MakerNote)

    /// Little-endian builder for a minimal JPEG: SOI, Exif APP1 (IFD0 → Exif IFD → Sony MakerNote), EOI.
    private func sonyJPEG(orientation: UInt16, location: [UInt16], frame: [UInt16]?, header: Bool = true) -> Data {
        var t = [UInt8]()
        func u16(_ v: UInt16) { t += [UInt8(v & 0xFF), UInt8(v >> 8)] }
        func u32(_ v: UInt32) { u16(UInt16(v & 0xFFFF)); u16(UInt16(v >> 16)) }
        func entry(_ tag: UInt16, _ type: UInt16, _ count: UInt32, _ value: UInt32) { u16(tag); u16(type); u32(count); u32(value) }

        // Layout (offsets from the TIFF header): IFD0 at 8 (2 entries = 30 bytes), Exif IFD at 38
        // (1 entry = 18 bytes), MakerNote at 56.
        let exifAt: UInt32 = 38, noteAt: UInt32 = 56
        let headerLen: UInt32 = header ? 12 : 0
        let noteEntries: UInt32 = frame == nil ? 1 : 2
        let noteIFDLen = 2 + 12 * noteEntries + 4
        let locAt = noteAt + headerLen + noteIFDLen
        let frameAt = locAt + 8
        let noteLen = headerLen + noteIFDLen + 8 + (frame == nil ? 0 : 6)

        t += [0x49, 0x49]; u16(42); u32(8)
        u16(2); entry(0x0112, 3, 1, UInt32(orientation)); entry(0x8769, 4, 1, exifAt); u32(0)
        XCTAssertEqual(UInt32(t.count), exifAt)
        u16(1); entry(0x927C, 7, noteLen, noteAt); u32(0)
        XCTAssertEqual(UInt32(t.count), noteAt)
        if header { t += Array("SONY DSC ".utf8) + [0, 0, 0] }
        u16(UInt16(noteEntries))
        entry(0x2027, 3, 4, locAt)
        if frame != nil { entry(0x2037, 3, 3, frameAt) }
        u32(0)
        XCTAssertEqual(UInt32(t.count), locAt)
        location.forEach { u16($0) }
        frame?.forEach { u16($0) }

        var jpeg: [UInt8] = [0xFF, 0xD8]
        let app1 = Array("Exif".utf8) + [0, 0] + t
        let length = app1.count + 2
        jpeg += [0xFF, 0xE1, UInt8(length >> 8), UInt8(length & 0xFF)] + app1
        jpeg += [0xFF, 0xD9]
        return Data(jpeg)
    }

    func testReadsSonyFocusFrame() throws {
        let data = sonyJPEG(orientation: 1, location: [6000, 4000, 4500, 1000], frame: [600, 800, 257])
        let p = try XCTUnwrap(FocusMetadata.focusPoint(in: data))
        XCTAssertTrue(p.hasFrameSize)
        XCTAssertEqual(p.rect.minX, 0.70, accuracy: 1e-6)
        XCTAssertEqual(p.rect.minY, 0.15, accuracy: 1e-6)
        XCTAssertEqual(p.rect.width, 0.10, accuracy: 1e-6)
        XCTAssertEqual(p.rect.height, 0.20, accuracy: 1e-6)
    }

    func testAppliesOrientationRotate90() throws {
        // Orientation 6 = shown turned 90° clockwise: stored (x, y) → shown (1 − y, x).
        let data = sonyJPEG(orientation: 6, location: [6000, 4000, 4500, 1000], frame: [600, 800, 257])
        let p = try XCTUnwrap(FocusMetadata.focusPoint(in: data))
        XCTAssertEqual(p.center.x, 0.75, accuracy: 1e-6)
        XCTAssertEqual(p.center.y, 0.75, accuracy: 1e-6)
        XCTAssertEqual(p.rect.width, 0.20, accuracy: 1e-6)
        XCTAssertEqual(p.rect.height, 0.10, accuracy: 1e-6)
    }

    func testCentreOnlyGetsDefaultSquareAndNoHeaderWorks() throws {
        let data = sonyJPEG(orientation: 1, location: [1616, 1080, 808, 540], frame: nil, header: false)
        let p = try XCTUnwrap(FocusMetadata.focusPoint(in: data))
        XCTAssertFalse(p.hasFrameSize)
        XCTAssertEqual(p.center.x, 0.5, accuracy: 1e-6)
        XCTAssertEqual(p.center.y, 0.5, accuracy: 1e-6)
        // Square on the photo: same size in pixels both ways.
        XCTAssertEqual(p.rect.width * 1616, p.rect.height * 1080, accuracy: 1e-3)
    }

    func testInvalidFrameFlagFallsBackToSquare() throws {
        let data = sonyJPEG(orientation: 1, location: [6000, 4000, 3000, 2000], frame: [0, 0, 0])
        XCTAssertEqual(try XCTUnwrap(FocusMetadata.focusPoint(in: data)).hasFrameSize, false)
    }

    func testNoMetadataGivesNil() {
        XCTAssertNil(FocusMetadata.focusPoint(in: Data([0xFF, 0xD8, 0xFF, 0xD9])))
        XCTAssertNil(FocusMetadata.focusPoint(in: Data()))
        XCTAssertNil(FocusMetadata.focusPoint(in: sonyJPEG(orientation: 1, location: [0, 0, 0, 0], frame: nil)))
        // Truncated file: must not crash.
        let full = sonyJPEG(orientation: 1, location: [6000, 4000, 4500, 1000], frame: nil)
        for cut in stride(from: 0, to: full.count, by: 7) { _ = FocusMetadata.focusPoint(in: full.prefix(cut)) }
    }

    // MARK: Sharp area

    private func checkerboard(size: Int = 480, cell: Int = 24, blurred: Bool = false) -> CGImage {
        var px = [UInt8](repeating: 0, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let v: UInt8 = ((x / cell + y / cell) % 2 == 0) ? 230 : 25
                let i = (y * size + x) * 4
                px[i] = v; px[i + 1] = v; px[i + 2] = v; px[i + 3] = 255
            }
        }
        let sharp = FocusAnalyzer.makeImage(px, width: size, height: size)!
        guard blurred else { return sharp }
        let small = size / 8
        let down = CGContext(data: nil, width: small, height: small, bitsPerComponent: 8, bytesPerRow: small * 4,
                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        down.interpolationQuality = .high
        down.draw(sharp, in: CGRect(x: 0, y: 0, width: small, height: small))
        let up = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                           space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        up.interpolationQuality = .high
        up.draw(down.makeImage()!, in: CGRect(x: 0, y: 0, width: size, height: size))
        return up.makeImage()!
    }

    func testSharpAreaFindsSharpNotBlurred() throws {
        let sharp = try XCTUnwrap(FocusAnalyzer.focusArea(checkerboard()))
        let soft = try XCTUnwrap(FocusAnalyzer.focusArea(checkerboard(blurred: true)))
        XCTAssertGreaterThan(sharp.fraction, 0.8)
        XCTAssertNotNil(sharp.overlay)
        XCTAssertLessThan(soft.fraction, 0.1)
    }

    func testFlatImageHasNoSharpArea() throws {
        let px = [UInt8](repeating: 128, count: 200 * 200 * 4)
        let flat = try XCTUnwrap(FocusAnalyzer.makeImage(px, width: 200, height: 200))
        let area = try XCTUnwrap(FocusAnalyzer.focusArea(flat))
        XCTAssertEqual(area.fraction, 0)
        XCTAssertNil(area.overlay)
    }
}
