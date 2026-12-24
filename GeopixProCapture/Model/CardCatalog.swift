import Foundation

struct CardFile: Identifiable, Hashable {
    let path: String
    var protected = false
    var storage = ""
    var folder = ""
    var bytes: Int64?
    var stamp = ""
    var protectionKnown = true
    var id: String { path }
    /// Card name to show. `storage` itself is part of the saved import identity: never reword it.
    var storageName: String { Self.storageName(storage) }
    static func storageName(_ storage: String) -> String {
        for prefix in ["slot ", "slot", "card", "sd"] where storage.lowercased().hasPrefix(prefix) {
            if let number = Int(storage.dropFirst(prefix.count)) { return "Memory card \(number)" }
        }
        return storage
    }
    var name: String { path.split(separator: "/").last.map(String.init) ?? path }
    var ext: String { (name as NSString).pathExtension.uppercased() }
    var isRaw: Bool { ["ARW","CR2","CR3","DNG","NEF","RAF","ORF","RW2","SRW"].contains(ext) }
    var isJPEG: Bool { ["JPG","JPEG"].contains(ext) }
    var supported: Bool { isRaw || isJPEG || ["HIF","HEIF","HEIC","TIF","TIFF","MOV","MP4","M4V"].contains(ext) }
    var stem: String { (name as NSString).deletingPathExtension.uppercased() }
    var group: String { [storage, folder, stem, isRaw || isJPEG || ["HIF","HEIF","HEIC"].contains(ext) ? "photo" : ext].joined(separator: "\u{1f}") }
    var identity: String { [group, ext, String(bytes ?? -1), stamp].joined(separator: "\u{1f}") }
    func moved(to path: String) -> CardFile {
        CardFile(path: path, protected: protected, storage: storage, folder: folder, bytes: bytes, stamp: stamp,
                 protectionKnown: protectionKnown)
    }
    var versioned: Bool { bytes != nil && !stamp.isEmpty }
}

// A cursor belongs to one presentation of the grid. No command runs until requested.
@MainActor
final class CardPages {
    struct Batch {
        var files: [CardFile]
        var more: Bool
        var note = ""
    }
    let next: () async throws -> Batch
    init(_ next: @escaping () async throws -> Batch) { self.next = next }
    static func catalog(_ load: @escaping () async throws -> [CardFile]) -> CardPages {
        var all: [CardFile]?
        var index = 0
        return CardPages {
            if all == nil {
                let rows = try await load()
                let bySlot = Dictionary(grouping: rows, by: \.storage)
                let slots = bySlot.keys.sorted()
                if slots.count <= 1 { all = rows }
                else {
                    var mixed: [CardFile] = []
                    for i in 0..<(bySlot.values.map(\.count).max() ?? 0) {
                        for slot in slots {
                            if let list = bySlot[slot], i < list.count { mixed.append(list[i]) }
                        }
                    }
                    all = mixed
                }
            }
            let files = all ?? []
            let end = min(index + 60, files.count)
            defer { index = end }
            return Batch(files: Array(files[index..<end]), more: end < files.count)
        }
    }
    func first(_ limit: Int) async throws -> [CardFile] {
        var files: [CardFile] = []
        while files.count < limit {
            try Task.checkCancellation()
            let page = try await next()
            files += page.files
            if !page.more { break }
        }
        return Array(files.prefix(max(0, limit)))
    }
}

// File-level retry is always available. Resume bytes only with a stable file version.
// Recheck the initial bytes after reconnect before appending any further data.
@MainActor
enum CardChunks {
    static func download(to url: URL, size: Int64, chunk: Int = 2_097_152,
                         read: (Int64, Int) async throws -> Data) async throws -> URL {
        guard size > 0, chunk > 0 else { throw URLError(.zeroByteResource) }
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) { try Data().write(to: url) }
        let out = try FileHandle(forUpdating: url)
        defer { try? out.close() }
        var offset = Int64(try out.seekToEnd())
        if offset > 0 {
            let n = Int(min(65_536, offset, size))
            try out.seek(toOffset: 0)
            let stored = try out.read(upToCount: n)
            let fresh = try await read(0, n)
            guard fresh.count == n else { throw URLError(.badServerResponse) }
            if offset > size || stored != fresh {
                try out.truncate(atOffset: 0)
                offset = 0
            }
            try out.seek(toOffset: UInt64(offset))
        }
        while offset < size {
            try Task.checkCancellation()
            let n = Int(min(Int64(chunk), size - offset))
            let data = try await read(offset, n)
            guard data.count == n else { throw URLError(.badServerResponse) }
            try out.write(contentsOf: data)
            offset += Int64(n)
        }
        try out.synchronize()
        let done = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".partial")
        try fm.moveItem(at: url, to: done)
        return done
    }
}
