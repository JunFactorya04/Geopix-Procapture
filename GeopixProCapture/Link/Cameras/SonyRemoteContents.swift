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

    /// Capture times in the camera's own clock (Unix ms as if it were UTC), as sent.
    static func dateValues(_ data: Data) -> [UInt64] {
        let count = Int(data.le32(at: 0) ?? 0)
        return (0..<count).compactMap { i in
            guard let lo = data.le32(at: 4 + 8 * i), let hi = data.le32(at: 8 + 8 * i) else { return nil }
            return UInt64(lo) | (UInt64(hi) << 32)
        }
    }

    /// One shot of the list: when it was taken (UTC ms) and its files (RAW, JPEG …).
    struct Item {
        let id: UInt32
        let created: UInt64
        var files: [CardFile] = []
    }

    struct Page {
        var items: [Item] = []
        var files: [CardFile] { items.flatMap(\.files) }
        /// Camera clock minus UTC (ms) of the first and last shot, when plausible.
        var firstOffset: Int64?
        var lastOffset: Int64?
        var cursor: UInt64 = 0
        var count = 0
        var ids = Set<UInt32>()
    }
    static func decode(_ data: Data, slot: UInt32, session: String, seen: Set<UInt32>) throws -> Page {
        var r = Reader(data: data, offset: 0x90)
        var page = Page()
        page.count = Int(try r.u32())
        guard page.count <= 100 else { throw invalid }
        for index in 0..<page.count {
            _ = try r.u32()
            let id = try r.u32()
            _ = try r.take(20)
            let created = try r.u64(), modified = try r.u64()
            page.cursor = created
            let local = try r.u64()
            _ = try r.take(12)
            if created > 0, local > 0, created < 1 << 60, local < 1 << 60 {
                let offset = Int64(local) - Int64(created)
                let plausible = abs(offset) <= Int64(SonyNewestFirst.margin) ? offset : nil
                if index == 0 { page.firstOffset = plausible }
                page.lastOffset = plausible
            }
            let locked = try r.u32() != 0
            let dummy = try r.u32() != 0
            let marks = Int(try r.u32())
            _ = try r.take(marks)
            let count = Int(try r.u32())
            guard count <= 256 else { throw invalid }
            let include = !dummy && !seen.contains(id) && page.ids.insert(id).inserted
            var item = Item(id: id, created: created)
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
                if file.supported { item.files.append(file) }
            }
            if include { page.items.append(item) }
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

/// Walks a slot from the newest shot back, although the camera only lists shots *after* a given
/// time, oldest first. The time line is cut into windows (lower, upper], newest window first; each
/// window is read forward and handed out reversed. The date list only decides where to cut: a
/// wrong guess costs extra requests, never a missing shot, because the windows always join up and
/// the last one starts at 0.
@MainActor
final class SonyNewestFirst {
    typealias Page = SonyRemoteContents.Page
    typealias Fetch = @MainActor (UInt64, Set<UInt32>) async throws -> Page

    /// The camera's clock is never further than this ahead of UTC.
    nonisolated static let margin: UInt64 = 14 * 3_600_000
    /// One request returns 100 shots: 99 in the window plus one past its end.
    private static let window = 99

    private let dates: [UInt64]
    /// One date per shot (cut every 99 shots) or one per day (cut at days)?
    private let perShot: Bool
    private let fetch: Fetch
    private var upper = UInt64.max
    private var offset: Int64?
    private var days = 1
    private(set) var seen = Set<UInt32>()
    private(set) var finished = false
    private(set) var stalled = false

    init?(dates raw: [UInt64], fetch: @escaping Fetch) {
        dates = raw.filter { $0 > 0 && $0 < 1 << 60 }.sorted()
        guard !dates.isEmpty else { return nil }
        perShot = Set(dates.map { $0 / 86_400_000 }).count < dates.count
        self.fetch = fetch
    }

    /// The next shots back in time: at least 30 unless the card ends.
    func next() async throws -> [CardFile] {
        var files: [CardFile] = []
        var shots = 0
        while !finished && shots < 30 {
            do {
                let items = try await readWindow()
                shots += items.count
                files += items.flatMap(\.files)
            } catch {
                // Hand over what is already read; the error comes back with the next request.
                if files.isEmpty { throw error }
                break
            }
        }
        return files
    }

    /// Camera clock to a UTC cursor that is not later than the shot itself.
    private func utc(_ date: UInt64) -> UInt64 {
        let back = perShot ? offset ?? Int64(Self.margin) : Int64(Self.margin)
        return UInt64(max(0, Int64(date) - back))
    }

    private func nextLower() -> UInt64 {
        guard let top = dates.lastIndex(where: { utc($0) <= upper }) else { return 0 }
        var i = top - (perShot ? Self.window : days)
        while i > 0 {
            let lower = utc(dates[i])
            if lower < upper { return lower }
            i -= 1
        }
        return 0
    }

    private func readWindow() async throws -> [SonyRemoteContents.Item] {
        var ready: Page?
        var lower: UInt64
        if upper == .max, perShot, let last = dates.last {
            // The first look learns the clock offset, then the cut is exact.
            let probe = UInt64(max(0, Int64(last) - Int64(Self.margin)))
            let page = try await fetch(probe, [])
            offset = page.lastOffset
            lower = max(probe, nextLower())
            if lower == probe { ready = page }
        } else if upper == .max, let last = dates.last {
            lower = utc(last)
        } else {
            lower = nextLower()
        }

        var ids = seen
        var rows: [SonyRemoteContents.Item] = []
        var cursor = lower
        var last: UInt64?
        var stuck = false
        var firstOffset: Int64?
        while true {
            let page: Page
            if let first = ready { page = first } else { page = try await fetch(cursor, ids) }
            ready = nil
            if cursor == lower { firstOffset = page.firstOffset }
            var fresh = false
            for item in page.items where item.created <= upper && ids.insert(item.id).inserted {
                rows.append(item)
                fresh = true
            }
            if page.count < 100 || page.cursor > upper { break }
            if page.cursor <= cursor { stuck = true; break }
            if page.cursor == last, !fresh {
                // 100 or more shots share one time stamp: step over it and say the list has a gap.
                stuck = true
                cursor = page.cursor
            } else {
                // One ms back: a burst cut by the page end has more shots with the same time.
                last = page.cursor
                cursor = page.cursor - 1
            }
        }
        // Everything arrived: only now move on, so a retry after an error reads this window again.
        seen = ids
        stalled = stalled || stuck
        if let firstOffset { offset = firstOffset }
        days = rows.count < 30 ? days * 2 : 1
        upper = lower
        finished = lower == 0
        return rows.enumerated().sorted {
            $0.element.created == $1.element.created ? $0.offset > $1.offset : $0.element.created > $1.element.created
        }.map(\.element)
    }
}

extension PTPCardReader {
    /// Sessions that were lost while starting mid-list. One can be the WiFi; after a second one the
    /// plain listing is used until the app restarts.
    private static var lostStarts = Set<String>()
    private static var oldestFirst: Bool { lostStarts.count >= 2 }

    typealias Remote = SonyRemoteContents

    func sonyPages(slot: UInt32) -> CardPages {
        // Newest first. Without usable dates, or when the camera refuses to start mid-list, the
        // whole slot is read from the start, oldest first.
        var newest: SonyNewestFirst?
        var cursor: UInt64 = 0
        var seen = Set<UInt32>()
        var started = false
        var finished = false
        var pageNumber = 0
        let fetch: SonyNewestFirst.Fetch = { [self] cursor, seen in
            guard pageNumber < 10_000 else { throw Remote.invalid }
            pageNumber += 1
            let params: [UInt32] = [UInt32(truncatingIfNeeded: cursor), UInt32(cursor >> 32), 100, slot, 0]
            let raw = try await read(Remote.list, params, "923C Contents", timeout: 30)
            return try Remote.decode(raw, slot: slot, session: session, seen: seen)
        }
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
                    throw SonyCard.Failure("This camera does not offer its memory card this way. Choose Standard PTP or USB MTP.")
                }
                supportsSonyPreview = ops.contains(Remote.preview)
                let data = try await read(Remote.dates, [slot], "923B Dates")
                let count = try Remote.dateCount(data)
                CameraLog.add("Sony V3 slot \(slot) date entries \(count)")
                guard count > 0 else {
                    finished = true
                    return CardPages.Batch(files: [], more: false, note: "Memory card \(slot) is empty.")
                }
                if !Self.oldestFirst { newest = SonyNewestFirst(dates: Remote.dateValues(data), fetch: fetch) }
                started = true
            }
            if let walk = newest {
                do {
                    let files = try await walk.next()
                    finished = walk.finished
                    Self.lostStarts = []
                    let note = "Memory card \(slot) · \(walk.seen.count) items, newest first"
                        + (walk.stalled ? " · Incomplete list, cursor stalled" : "")
                    CameraLog.add("Sony V3 \(note), \(pageNumber) requests, \(files.count) files")
                    return CardPages.Batch(files: files, more: !finished, note: note)
                } catch {
                    // Busy is not a refusal: asking again later gives the newest shots.
                    guard walk.seen.isEmpty, !Task.isCancelled,
                          (error as? SonyCard.Failure)?.isBusy != true else { throw error }
                    CameraLog.add("Sony V3 newest first failed: \(error.localizedDescription). Reading oldest first.")
                    // A refused request leaves the session usable: go on at once. After a lost link
                    // the next visit (new session) tries once more.
                    guard error is SonyCard.Failure else {
                        Self.lostStarts.insert(session)
                        throw error
                    }
                    newest = nil
                }
            }
            let page = try await fetch(cursor, seen)
            let stuck = page.count == 100 && page.cursor <= cursor
            finished = page.count < 100 || stuck
            cursor = page.cursor
            seen.formUnion(page.ids)
            let note = "Memory card \(slot) · \(seen.count) items, oldest first" + (stuck ? " · Incomplete list, cursor stalled" : "")
            CameraLog.add("Sony V3 \(note), page \(pageNumber), \(page.files.count) files")
            return CardPages.Batch(files: page.files, more: !finished, note: note)
        }
    }

    func sonyPreview(_ file: CardFile, thumbnail: Bool) async throws -> Data {
        let a = try Remote.Address(file, session: session)
        guard sony, supportsSonyPreview else { throw SonyCard.Failure("No Sony thumbnail support.") }
        return try await read(Remote.preview, [a.content, a.packed, thumbnail ? 1 : 2], "923E Preview")
    }

    /// The same file in this session, after a dropped link. The list is asked for the moment it was
    /// taken, and name, size and dates must all match.
    private func foundRemote(_ file: CardFile) async throws -> CardFile {
        let p = file.path.split(separator: "/")
        guard p.count == 6, p[1] != session, sony, !Self.oldestFirst, let slot = UInt32(p[2]),
              let created = file.stamp.split(separator: "-").first.flatMap({ UInt64($0) }), created > 0 else { return file }
        _ = try await read(Remote.dates, [slot], "923B Dates")
        let from = created - 1
        let raw = try await read(Remote.list, [UInt32(truncatingIfNeeded: from), UInt32(from >> 32), 100, slot, 0], "923C Contents", timeout: 30)
        let page = try Remote.decode(raw, slot: slot, session: session, seen: [])
        guard let same = page.files.first(where: { $0.identity == file.identity }) else {
            throw SonyCard.Failure("File changed. Reopen the card.")
        }
        return same
    }

    func sonyOriginal(_ file: CardFile) async throws -> (URL, Int64?) {
        let file = try await foundRemote(file)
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
