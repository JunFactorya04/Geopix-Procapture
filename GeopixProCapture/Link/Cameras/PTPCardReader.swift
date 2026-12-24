import Foundation
// MARK: - Optional, read-only PTP card access in the current Sony session
// Never substitute the live-view or pending-shot handles for a card object.
enum SonyCard {
    struct Failure: LocalizedError {
        let message: String
        let code: UInt16?
        var isBusy: Bool { code == 0x2019 }
        init(_ message: String, code: UInt16? = nil) { self.message = message; self.code = code }
        var errorDescription: String? { message }
    }

    static func ids(_ data: Data) throws -> [UInt32] {
        guard let n = data.le32(at: 0), n <= 500_000, data.count == 4 + Int(n) * 4 else {
            throw Failure("Invalid PTP list. Reconnect the camera.")
        }
        return (0..<Int(n)).compactMap { data.le32(at: 4 + 4 * $0) }
    }

    static func usable(_ handle: UInt32) -> Bool {
        handle > 0 && handle < 0xFFFF_C000
    }

    static func file(_ data: Data, storage: UInt32, handle: UInt32, session: String) -> CardFile? {
        guard usable(handle), data.le32(at: 0) == storage, data.count > 52,
              let info = EOS.objectInfo(data), !info.isFolder, info.size > 0 else { return nil }
        let count = Int(data[data.startIndex + 52])
        guard count > 1, data.count >= 53 + count * 2,
              data.le16(at: 53 + count * 2 - 2) == 0,
              info.name.utf16.count == count - 1,
              !info.name.contains("/"), !info.name.contains("\\"),
              info.size != .max
        else { return nil }
        let parent = data.le32(at: 38) ?? 0
        let timeStart = 53 + count * 2
        let date = data.count > timeStart + 1 ? data.utf16Z(at: timeStart + 1) : ""
        let file = CardFile(path: "ptpcard/\(session)/\(storage)/\(handle)/\(info.name)",
                            protected: info.protected, storage: String(format: "PTP %08X", storage),
                            folder: String(parent), bytes: Int64(info.size), stamp: date)
        return file.supported ? file : nil
    }

    static func failure(_ op: String, _ code: UInt16) -> Failure {
        let reason: String
        switch code {
        case 0x2005: reason = "Operation unsupported in this mode. Try USB MTP."
        case 0x200F: reason = "Camera denied access. Try USB MTP."
        case 0x2019: reason = "Camera busy. Stop shooting and try again."
        case 0x2013: reason = "Storage unavailable. Check the card."
        case 0x2009: reason = "File changed. Reopen the card."
        default: reason = "Check camera mode and card."
        }
        return Failure(String(format: "%@ (0x%04X). %@", op, code, reason), code: code)
    }
}

@MainActor
final class PTPCardReader {
    let client: PTPChannel
    weak var model: CameraModel?
    let sony: Bool
    let session = UUID().uuidString
    private(set) var busy = 0
    /// The card grid is on screen: live view, which nobody sees then, leaves it the link.
    private(set) var browsing = 0
    private var lastPicture = Date.distantPast
    private var lastBusy = Date.distantPast
    /// Ways to read a part of a file, the next one tried when the camera refuses the first.
    private var partialOps: [UInt16]
    init(_ client: PTPChannel, model: CameraModel?, sony: Bool) {
        self.client = client
        self.model = model
        self.sony = sony
        partialOps = sony ? [0x101B, 0x9211] : [0x101B]
    }

    /// May the live stream run beside the card? Not while the grid is open; during a copy only when
    /// somebody watches the picture.
    func sharesLink(watched: Bool) -> Bool {
        if busy > 0 { lastBusy = Date() }
        return browsing == 0 && (watched || Date().timeIntervalSince(lastBusy) > 2)
    }

    /// Asked before each live picture: no while the card is being read, and once a second while the
    /// grid is open, which keeps the session alive.
    func holdsLiveView() -> Bool {
        if busy > 0 || (browsing > 0 && Date().timeIntervalSince(lastPicture) < 1) { return true }
        lastPicture = Date()
        return false
    }

    /// Call the returned closure when the grid leaves the screen.
    func browse() -> () -> Void {
        browsing += 1
        model?.beginTransfer() // no stall alarm for the slow live picture meanwhile
        var open = true
        return { [self] in
            guard open else { return }
            open = false
            browsing -= 1
            model?.endTransfer()
        }
    }

    private var label: String { sony ? "Sony card" : "Canon card" }
    var supportsSonyPreview = false
    func read(_ op: UInt16, _ params: [UInt32], _ name: String,
                      timeout: Double = 10) async throws -> Data {
        busy += 1
        model?.beginTransfer()
        defer { busy -= 1; model?.endTransfer() }
        for attempt in 0...3 {
            try Task.checkCancellation()
            let r = try await client.transaction(op, params: params, name: label + " " + name, timeout: timeout)
            if r.ok { return r.data }
            if r.code == 0x2019 && attempt < 3 && !(0x923B...0x923E).contains(op) {
                try await Task.sleep(for: .milliseconds(250 << attempt))
                continue
            }
            if op == 0x923B && [0x201D, 0x2013].contains(r.code) {
                throw SonyCard.Failure(String(format: "Sony 923B (0x%04X). No memory card in this slot, or it is unavailable. Check it and retry.", r.code))
            }
            throw SonyCard.failure(name, r.code)
        }
        throw URLError(.badServerResponse)
    }

    func pages() -> CardPages {
        var queues: [(UInt32, [UInt32])] = []
        var prepared = false
        var cursor = 0
        var seen = Set<UInt32>()
        var scanned = 0
        var warnings: [String] = []
        return CardPages { [self] in
            if !prepared {
                queues = []
                warnings = []
                let raw = try await read(PTPIP.Op.getStorageIDs, [], "GetStorageIDs")
                let stores = try SonyCard.ids(raw).filter { $0 != .max && ($0 & 0xffff) != 0 }
                CameraLog.add("\(label) \(stores.count) stores")
                guard !stores.isEmpty else { throw SonyCard.Failure("No storage exposed. Check the card or switch to USB transfer mode.") }
                for storage in stores {
                    do {
                        let data = try await read(PTPIP.Op.getObjectHandles, [storage,0,0], "GetObjectHandles", timeout: 30)
                        let ids = try SonyCard.ids(data).filter(SonyCard.usable)
                        CameraLog.add("\(label) \(storage): \(ids.count) handles")
                        if !ids.isEmpty { queues.append((storage, ids)) }
                    } catch let error as SonyCard.Failure {
                        warnings.append(error.message)
                        CameraLog.add("\(label) \(storage): \(error.message)")
                    }
                }
                guard !queues.isEmpty else {
                    throw SonyCard.Failure(warnings.first ?? "No card objects exposed. Check the card or use USB transfer mode.")
                }
                prepared = true
            }
            var files: [CardFile] = []
            let start = scanned
            while !queues.isEmpty && files.count < 30 && scanned - start < 90 {
                try Task.checkCancellation()
                cursor %= queues.count
                let storage = queues[cursor].0
                guard let h = queues[cursor].1.last else { queues.remove(at: cursor); continue }
                if seen.contains(h) { queues[cursor].1.removeLast(); continue }
                let raw: Data
                do { raw = try await read(PTPIP.Op.getObjectInfo, [h], "GetObjectInfo") }
                catch {
                    if files.isEmpty { throw error }
                    break
                }
                queues[cursor].1.removeLast()
                seen.insert(h)
                scanned += 1
                cursor += 1
                if let file = SonyCard.file(raw, storage: storage, handle: h, session: session) { files.append(file) }
            }
            let total = scanned + queues.reduce(0) { $0 + $1.1.count }
            CameraLog.add("\(label) \(scanned)/\(total) objects • \(files.count) files this page")
            return CardPages.Batch(files: files, more: total > scanned,
                note: (["\(scanned)/\(total) objects"] + warnings).joined(separator: " · "))
        }
    }

    /// The same file in this session: after a dropped link its old address is no longer valid.
    private func found(_ file: CardFile) async throws -> CardFile {
        let p = file.path.split(separator: "/")
        guard p.count == 5, p[0] == "ptpcard", p[1] != session, let storage = UInt32(p[2]), let handle = UInt32(p[3]) else { return file }
        _ = try await read(PTPIP.Op.getStorageIDs, [], "GetStorageIDs")
        let handles = try SonyCard.ids(try await read(PTPIP.Op.getObjectHandles, [storage, 0, 0], "GetObjectHandles", timeout: 30))
        guard handles.contains(handle) else { throw SonyCard.Failure("File changed. Reopen the card.") }
        return file.moved(to: "ptpcard/\(session)/\(storage)/\(handle)/\(p[4])")
    }

    private func address(_ file: CardFile) throws -> (UInt32, UInt32) {
        let p = file.path.split(separator: "/")
        guard p.count == 5, p[0] == "ptpcard", p[1] == session, let storage = UInt32(p[2]),
              let handle = UInt32(p[3]), SonyCard.usable(handle) else {
            throw SonyCard.Failure("Camera session changed. Reopen the card.")
        }
        return (storage, handle)
    }

    func image(_ file: CardFile, thumbnail: Bool) async throws -> Data {
        if file.path.hasPrefix("remote/") { return try await sonyPreview(file, thumbnail: thumbnail) }
        let (_, h) = try address(file)
        if !thumbnail && file.isJPEG && (file.bytes ?? .max) < 20_000_000 {
            return try await read(PTPIP.Op.getObject, [h], "GetObject", timeout: 60)
        }
        return try await read(PTPIP.Op.getThumb, [h], "GetThumb")
    }

    func original(_ file: CardFile) async throws -> (URL, Int64?) {
        if file.path.hasPrefix("remote/") { return try await sonyOriginal(file) }
        let file = try await found(file)
        let (store, h) = try address(file)
        let raw = try await read(PTPIP.Op.getObjectInfo, [h], "GetObjectInfo")
        guard SonyCard.file(raw, storage: store, handle: h, session: session) == file,
              let bytes = file.bytes, bytes < Int64(UInt32.max) else {
            throw SonyCard.Failure("File changed or size unknown. Reopen the card or use USB transfer mode.")
        }
        while let op = partialOps.first, bytes > 2_097_152, file.versioned {
            let key = (model?.mediaCameraName ?? label) + "|" + file.identity
            let url = try await CardCache.shared.url(key, ext: "ptp")
            do {
                let result = try await CardChunks.download(to: url, size: bytes) { offset, length in
                    // Below 4 GB (checked above), so the high half of the offset is 0.
                    let params: [UInt32] = op == 0x101B ? [h, UInt32(offset), UInt32(length)] : [h, UInt32(offset), 0, UInt32(length)]
                    return try await self.read(op, params, "GetPartialObject", timeout: 30)
                }
                return (result, bytes)
            } catch let error as SonyCard.Failure where [0x2005, 0x2009, 0x201D].contains(error.code) {
                // The camera has just described this file, so "invalid handle" too means: not this way.
                CameraLog.add(String(format: "%@ 0x%04X refused", label, op))
                partialOps.removeFirst()
                try? FileManager.default.removeItem(at: url)
            }
        }
        guard bytes <= 128 * 1024 * 1024 else { throw SonyCard.Failure("Use USB transfer for this large file.") }
        let data = try await read(PTPIP.Op.getObject, [h], "GetObject", timeout: SonyPTPTransport.shotTimeout(bytes: UInt32(bytes)) * 2)
        guard data.count == Int(bytes) else { throw SonyCard.Failure("Incomplete transfer. Retry this file.") }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".partial")
        try await Task.detached(priority: .utility) { try data.write(to: url, options: .atomic) }.value
        return (url, bytes)
    }
}
