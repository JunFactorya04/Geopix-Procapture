import Foundation
import CryptoKit

actor CardCache {
    static let shared = CardCache()
    static func key(_ text: String) -> String {
        // Called for every file of a card: String(format:) here was slow enough to feel.
        let hex = Array("0123456789abcdef".utf8)
        return String(decoding: SHA256.hash(data: Data(text.utf8)).flatMap { [hex[Int($0 >> 4)], hex[Int($0 & 15)]] }, as: UTF8.self)
    }
    private let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("CardImages-v1", isDirectory: true)
    private var writes = 0
    func url(_ key: String, ext: String) throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.appendingPathComponent(Self.key(key)).appendingPathExtension(ext)
    }
    func image(_ key: String) -> Data? {
        guard let file = try? url(key, ext: "thumb"),
              let values = try? file.resourceValues(forKeys: [.contentModificationDateKey]),
              let date = values.contentModificationDate, Date().timeIntervalSince(date) < 7 * 86400 else { return nil }
        return try? Data(contentsOf: file)
    }
    func store(_ data: Data, key: String) {
        guard data.count <= 2_000_000, let file = try? url(key, ext: "thumb") else { return }
        try? data.write(to: file, options: .atomic)
        writes += 1
        if writes % 50 == 1 { prune() }
    }
    func prune() {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys))) ?? []
        var entries: [(URL, Date, Int)] = []
        for file in files {
            guard let values = try? file.resourceValues(forKeys: keys), let date = values.contentModificationDate else { continue }
            if Date().timeIntervalSince(date) > 7 * 86400 { try? fm.removeItem(at: file) }
            else if file.pathExtension == "thumb" { entries.append((file, date, values.fileSize ?? 0)) }
        }
        var bytes = 0
        for item in entries.sorted(by: { $0.1 > $1.1 }) {
            bytes += item.2
            if bytes > 96 * 1024 * 1024 { try? fm.removeItem(at: item.0) }
        }
    }
}
