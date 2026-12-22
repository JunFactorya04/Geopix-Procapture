// GeoPix Swift adaptation of alpha2go v0.3.0 ptpip/sonyremote.go.
// Copyright 2026 The alpha2go Authors, Apache-2.0. See ThirdParty/alpha2go.
// Changes: bounded decoding, session-scoped references, separate page state per selected slot.
import Foundation

enum SonyRemoteContents {
    static let dates: UInt16 = 0x923B, list: UInt16 = 0x923C
    static let original: UInt16 = 0x923D, preview: UInt16 = 0x923E
    static let invalid = SonyCard.Failure("Invalid Sony contents reply. Reopen Media or select Standard PTP.")

    struct Reader {
        let data: Data
        var offset = 0
        mutating func take(_ length: Int) throws -> Data {
            guard length >= 0, length <= data.count - offset else { throw invalid }
            let start = data.startIndex + offset
            offset += length
            return data[start..<(start + length)]
        }
        mutating func u32() throws -> UInt32 {
            guard let x = data.le32(at: offset) else { throw invalid }
            offset += 4
            return x
        }
        mutating func u64() throws -> UInt64 {
            let lo = try u32(), hi = try u32()
            return UInt64(lo) | (UInt64(hi) << 32)
        }
    }

    // PTP DeviceInfo contains a length-prefixed UTF-16 extension description.
    static func operations(_ data: Data) throws -> Set<UInt16> {
        guard data.count >= 11, data.le32(at: 2) == 0x11 else { throw invalid }
        let pos = 11 + 2 * Int(data[data.startIndex + 8])
        guard let count = data.le32(at: pos), count <= 4096,
              data.count >= pos + 4 + 2 * Int(count) else { throw invalid }
        return Set((0..<Int(count)).compactMap { data.le16(at: pos + 4 + 2 * $0) })
    }

    static func dateCount(_ data: Data) throws -> UInt32 {
        guard let count = data.le32(at: 0), Int(count) <= (data.count - 4) / 8 else { throw invalid }
        return count
    }

    struct Page {
        var files: [CardFile] = []
        var cursor: UInt64 = 0
        var count = 0
        var ids = Set<UInt32>()
    }
    static func decode(_ data: Data, slot: UInt32, session: String, seen: Set<UInt32>) throws -> Page {
        var r = Reader(data: data, offset: 0x90)
        var page = Page()
        page.count = Int(try r.u32())
        guard page.count <= 100 else { throw invalid }
        for _ in 0..<page.count {
            _ = try r.u32()
            let id = try r.u32()
            _ = try r.take(20)
            let created = try r.u64(), modified = try r.u64()
            page.cursor = created
            _ = try r.take(20)
            let locked = try r.u32() != 0
            let dummy = try r.u32() != 0
            let marks = Int(try r.u32())
            _ = try r.take(marks)
            let count = Int(try r.u32())
            guard count <= 256 else { throw invalid }
            let include = !dummy && !seen.contains(id) && page.ids.insert(id).inserted
            for _ in 0..<count {
                let fid = try r.u32() & 0xffff
                let length = Int(try r.u32())
                guard length <= 4096 else { throw invalid }
                let bytes = try r.take(length)
                _ = try r.u32()
                let size = try r.u64()
                _ = try r.take(32) // Do not log or retain UMID.
                for len in [8, 76, 16] {
                    if try r.u32() != 0 { _ = try r.take(len) }
                }
                guard include, size > 0, size <= UInt64(Int64.max), bytes.last == 0,
                      let path = String(data: bytes.dropLast(), encoding: .utf8),
                      !path.contains("\0"), !path.contains("\\"), !path.split(separator: "/").contains(".."),
                      let name = path.split(separator: "/").last else { continue }
                let key = "remote/\(session)/\(slot)/\(id)/\(fid)/\(name)"
                let file = CardFile(path: key, protected: locked, storage: "Slot \(slot)",
                    folder: (path as NSString).deletingLastPathComponent, bytes: Int64(size),
                    stamp: created == 0 ? "" : "\(created)-\(modified)")
                if file.supported { page.files.append(file) }
            }
        }
        return page
    }

    struct Address {
        let content: UInt32
        let packed: UInt32
        init(_ file: CardFile, session: String) throws {
            let p = file.path.split(separator: "/")
            guard p.count == 6, p[0] == "remote", p[1] == session,
                  let slot = UInt32(p[2]), (1...2).contains(slot),
                  let id = UInt32(p[3]), let fid = UInt16(p[4]) else {
                throw SonyCard.Failure("Camera session changed. Reopen the card.")
            }
            content = id
            packed = (slot << 24) | UInt32(fid)
        }
        func chunk(offset: Int64, length: Int, size: Int64) throws -> [UInt32] {
            guard offset >= 0, size > offset, length > 0, length <= 4_194_304,
                  Int64(length) <= size - offset else { throw invalid }
            let last: UInt32 = Int64(length) == size - offset ? 0x8000_0000 : 0
            return [content, packed, UInt32(truncatingIfNeeded: offset), UInt32(offset >> 32), UInt32(length) | last]
        }
    }
}

extension PTPCardReader {
    typealias Remote = SonyRemoteContents

    func sonyPages(slot: UInt32) -> CardPages {
        var cursor: UInt64 = 0
        var seen = Set<UInt32>()
        var started = false
        var finished = false
        var pageNumber = 0
        return CardPages { [self] in
            guard sony, slot == 1 || slot == 2 else { throw Remote.invalid }
            guard !finished else { return CardPages.Batch(files: [], more: false) }
            if !started {
                let info = try await read(0x1001, [], "GetDeviceInfo")
                let ops = try Remote.operations(info)
                let missing = [Remote.dates, Remote.list, Remote.original].filter { !ops.contains($0) }
                let summary = [Remote.dates, Remote.list, Remote.original, Remote.preview].map {
                    String(format: "%04X=%d", $0, ops.contains($0) ? 1 : 0)
                }.joined(separator: " ")
                CameraLog.add("Sony V3 slot \(slot) \(summary)")
                guard missing.isEmpty else {
                    throw SonyCard.Failure("Sony Remote Transfer not advertised. Choose Standard PTP or USB MTP.")
                }
                supportsSonyPreview = ops.contains(Remote.preview)
                let data = try await read(Remote.dates, [slot], "923B Dates")
                let dates = try Remote.dateCount(data)
                CameraLog.add("Sony V3 slot \(slot) date entries \(dates)")
                guard dates > 0 else {
                    finished = true
                    return CardPages.Batch(files: [], more: false, note: "Slot \(slot) has no dates. No list requested.")
                }
                started = true
            }
            guard pageNumber < 10_000 else { throw Remote.invalid }
            let params: [UInt32] = [UInt32(truncatingIfNeeded: cursor), UInt32(cursor >> 32), 100, slot, 0]
            let raw = try await read(Remote.list, params, "923C Contents", timeout: 30)
            let page = try Remote.decode(raw, slot: slot, session: session, seen: seen)
            let stuck = page.count == 100 && page.cursor <= cursor
            finished = page.count < 100 || stuck
            pageNumber += 1
            cursor = page.cursor
            seen.formUnion(page.ids)
            let note = "Sony · Slot \(slot) · \(seen.count) items" + (stuck ? " · Incomplete list, cursor stalled" : "")
            CameraLog.add("Sony V3 \(note), page \(pageNumber), \(page.files.count) files")
            return CardPages.Batch(files: page.files, more: !finished, note: note)
        }
    }

    func sonyPreview(_ file: CardFile, thumbnail: Bool) async throws -> Data {
        let a = try Remote.Address(file, session: session)
        guard sony, supportsSonyPreview else { throw SonyCard.Failure("No Sony thumbnail support.") }
        return try await read(Remote.preview, [a.content, a.packed, thumbnail ? 1 : 2], "923E Preview")
    }

    func sonyOriginal(_ file: CardFile) async throws -> (URL, Int64?) {
        let a = try Remote.Address(file, session: session)
        guard sony, let size = file.bytes, size > 0 else { throw Remote.invalid }
        let key = (model?.mediaCameraName ?? "Sony") + "|" + file.identity
        let part = try await CardCache.shared.url(file.versioned ? key : UUID().uuidString, ext: "sdio")
        defer { if !file.versioned { try? FileManager.default.removeItem(at: part) } }
        let url = try await CardChunks.download(to: part, size: size, chunk: 4_194_304) { offset, length in
            let params = try a.chunk(offset: offset, length: length, size: size)
            return try await self.read(Remote.original, params, "923D Original", timeout: 45)
        }
        return (url, size)
    }
}
