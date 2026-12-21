import CoreGraphics
import Foundation

/// Where the camera focused, read from the photo's own metadata, in unit coordinates of the photo
/// as it is shown (EXIF orientation already applied; origin top-left).
struct FocusPoint: Equatable, Sendable {
    /// Focus frame; when the file only gives the centre, a small square around it.
    var rect: CGRect
    /// True when the camera recorded the frame size; false when the square is our default.
    var hasFrameSize: Bool

    var center: CGPoint { CGPoint(x: rect.midX, y: rect.midY) }
}

/// Reads the focus point out of a JPEG (or a TIFF-based RAW) without decoding the picture.
///
/// Sony writes it in its MakerNote (ExifTool's names): 0x2027 FocusLocation = width, height, x, y in
/// sensor pixels (x, y = centre of the focus frame; the centre of the image when the camera has none),
/// 0x204a FocusLocation2 = the same, and 0x2037 FocusFrameSize = width, height, valid flag. Because the
/// width and height travel with the point, it still lines up on the 2M copies the camera sends over
/// Wi-Fi, as long as the camera kept the MakerNote in them.
enum FocusMetadata {
    /// Side of the default square, as a fraction of the shorter side of the photo.
    static let defaultSquare: CGFloat = 0.08

    static func focusPoint(in data: Data) -> FocusPoint? {
        guard let tiff = tiffBlock(in: data), let reader = TIFFReader(tiff) else { return nil }
        guard let ifd0 = reader.u32(4) else { return nil }
        let main = reader.entries(at: Int(ifd0))
        let orientation = main.first { $0.tag == 0x0112 }.flatMap { reader.shortValue($0) } ?? 1
        guard let exifOffset = main.first(where: { $0.tag == 0x8769 }).flatMap({ reader.longValue($0) }) else { return nil }
        let exif = reader.entries(at: Int(exifOffset))
        guard let note = exif.first(where: { $0.tag == 0x927C }) else { return nil }
        var start = Int(note.valueOffset)
        // "SONY DSC \0\0\0" / "SONY CAM \0\0\0" header on most bodies; newer ones start straight with the IFD.
        if reader.ascii(start, 4) == "SONY" { start += 12 }
        let sony = reader.entries(at: start)
        guard let location = (sony.first { $0.tag == 0x2027 }).flatMap({ reader.shorts($0, 4) })
                ?? (sony.first { $0.tag == 0x204A }).flatMap({ reader.shorts($0, 4) }) else { return nil }
        let (w, h, x, y) = (CGFloat(location[0]), CGFloat(location[1]), CGFloat(location[2]), CGFloat(location[3]))
        guard w > 0, h > 0, x > 0 || y > 0, x <= w, y <= h else { return nil }
        var size = CGSize(width: defaultSquare * min(w, h) / w, height: defaultSquare * min(w, h) / h)
        var hasFrame = false
        if let frame = (sony.first { $0.tag == 0x2037 }).flatMap({ reader.shorts($0, 3) }),
           frame[2] != 0, frame[0] > 0, frame[1] > 0 {
            size = CGSize(width: CGFloat(frame[0]) / w, height: CGFloat(frame[1]) / h)
            hasFrame = true
        }
        let rect = CGRect(x: x / w - size.width / 2, y: y / h - size.height / 2, width: size.width, height: size.height)
        return FocusPoint(rect: oriented(rect, orientation: Int(orientation)), hasFrameSize: hasFrame)
    }

    /// Maps a unit rect in stored pixel order to the photo as displayed, for EXIF orientation 1…8.
    static func oriented(_ r: CGRect, orientation: Int) -> CGRect {
        switch orientation {
        case 2: return CGRect(x: 1 - r.maxX, y: r.minY, width: r.width, height: r.height)
        case 3: return CGRect(x: 1 - r.maxX, y: 1 - r.maxY, width: r.width, height: r.height)
        case 4: return CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height)
        case 5: return CGRect(x: r.minY, y: r.minX, width: r.height, height: r.width)
        case 6: return CGRect(x: 1 - r.maxY, y: r.minX, width: r.height, height: r.width)
        case 7: return CGRect(x: 1 - r.maxY, y: 1 - r.maxX, width: r.height, height: r.width)
        case 8: return CGRect(x: r.minY, y: 1 - r.maxX, width: r.height, height: r.width)
        default: return r
        }
    }

    /// The TIFF structure: the Exif APP1 segment of a JPEG, or the whole file for TIFF/ARW.
    static func tiffBlock(in data: Data) -> Data? {
        let b = [UInt8](data.prefix(4))
        if b.count == 4, (b[0] == 0x49 && b[1] == 0x49) || (b[0] == 0x4D && b[1] == 0x4D) { return data }
        guard b.count >= 2, b[0] == 0xFF, b[1] == 0xD8 else { return nil }
        var i = data.startIndex + 2
        while i + 4 <= data.endIndex {
            guard data[i] == 0xFF else { return nil }
            let marker = data[i + 1]
            if marker == 0xFF { i += 1; continue }
            if marker == 0xD9 || marker == 0xDA { return nil } // end of image / start of scan: no Exif
            let length = Int(data[i + 2]) << 8 | Int(data[i + 3])
            guard length >= 2, i + 2 + length <= data.endIndex else { return nil }
            if marker == 0xE1, length >= 8 {
                let body = data[(i + 4)..<(i + 2 + length)]
                if body.starts(with: [0x45, 0x78, 0x69, 0x66, 0, 0]) { // "Exif\0\0"
                    return Data(body.dropFirst(6))
                }
            }
            i += 2 + length
        }
        return nil
    }
}

/// Minimal bounds-checked TIFF/IFD reader (offsets relative to the TIFF header).
struct TIFFReader {
    struct Entry { let tag: UInt16; let type: UInt16; let count: UInt32; let valueOffset: UInt32; let at: Int }

    private let bytes: [UInt8]
    private let little: Bool

    init?(_ data: Data) {
        bytes = [UInt8](data)
        guard bytes.count >= 8 else { return nil }
        if bytes[0] == 0x49, bytes[1] == 0x49 { little = true } else if bytes[0] == 0x4D, bytes[1] == 0x4D { little = false } else { return nil }
    }

    func u16(_ o: Int) -> UInt16? {
        guard o >= 0, o + 2 <= bytes.count else { return nil }
        let a = UInt16(bytes[o]), b = UInt16(bytes[o + 1])
        return little ? a | b << 8 : a << 8 | b
    }

    func u32(_ o: Int) -> UInt32? {
        guard let a = u16(o), let b = u16(o + 2) else { return nil }
        return little ? UInt32(a) | UInt32(b) << 16 : UInt32(a) << 16 | UInt32(b)
    }

    func ascii(_ o: Int, _ n: Int) -> String? {
        guard o >= 0, o + n <= bytes.count else { return nil }
        return String(bytes: bytes[o..<(o + n)], encoding: .ascii)
    }

    func entries(at offset: Int) -> [Entry] {
        guard let count = u16(offset), count < 1000 else { return [] }
        var out: [Entry] = []
        for k in 0..<Int(count) {
            let at = offset + 2 + k * 12
            guard let tag = u16(at), let type = u16(at + 2), let n = u32(at + 4), let v = u32(at + 8) else { break }
            out.append(Entry(tag: tag, type: type, count: n, valueOffset: v, at: at))
        }
        return out
    }

    /// A SHORT stored in the entry itself.
    func shortValue(_ e: Entry) -> UInt16? { e.type == 3 ? u16(e.at + 8) : nil }

    /// A LONG (or the IFD pointer type 13) stored in the entry.
    func longValue(_ e: Entry) -> UInt32? {
        if e.type == 4 || e.type == 13 { return e.valueOffset }
        if e.type == 3 { return u16(e.at + 8).map(UInt32.init) }
        return nil
    }

    /// `n` unsigned shorts: inline when they fit in 4 bytes, otherwise at the entry's offset.
    func shorts(_ e: Entry, _ n: Int) -> [UInt16]? {
        guard e.type == 3 || e.type == 8, e.count >= n else { return nil }
        let base = n * 2 <= 4 ? e.at + 8 : Int(e.valueOffset)
        var out: [UInt16] = []
        for k in 0..<n {
            guard let v = u16(base + k * 2) else { return nil }
            out.append(v)
        }
        return out
    }
}
