import Foundation

/// One of the 166 camera and film looks baked from the A7 IV colour files (Tools/looks/bake.py).
struct CameraLook: Codable, Identifiable, Hashable, Sendable {
    /// "cam:" and the source file's name; this is what a recipe stores.
    let id: String
    /// The film or style, one picture in the app, and which of its variants this is ("" = the only one).
    let title: String
    let variant: String
    let brand: String
    let name: String
    /// What the look is for: Portrait, Landscape, Street...
    let group: String
    /// R5 source simulation statistics. Not measured on the A7 IV or in GeoPix.
    let mean: Double
    let p95: Double
    let offset: Int
    let length: Int

    var family: String { brand + "/" + title }
}

enum CameraLooks {
    /// Points per side of the packed cubes.
    static let size = 25

    static let all: [CameraLook] = {
        guard let url = file("CameraLooks", "json"), let data = try? Data(contentsOf: url) else { return [] }
        guard let rows = try? JSONDecoder().decode([CameraLook].self, from: data),
              Set(rows.map(\.id)).count == rows.count else { return [] }
        return rows
    }()
    /// Group names in the order of the index.
    static let groups: [String] = all.reduce(into: []) { if $0.last != $1.group { $0.append($1.group) } }
    private static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    private static let families = Dictionary(grouping: all, by: \.family)
    private static let blob: Data = file("CameraLooks", "bin").flatMap { try? Data(contentsOf: $0, options: .alwaysMapped) } ?? Data()

    static func look(_ id: String?) -> CameraLook? { id.flatMap { byID[$0] } }

    /// The look and its variants (Portra 400: B, NB, Linear...), in order.
    static func variants(_ look: CameraLook) -> [CameraLook] { families[look.family] ?? [look] }

    static func matches(_ query: String) -> [CameraLook] {
        let terms = tokens(query)
        guard !terms.isEmpty else { return [] }
        return all.filter { row in
            let index = searchIndex[row.id] ?? ""
            return terms.allSatisfy { index.contains($0) }
        }
    }

    private static func tokens(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }
    private static let searchIndex = Dictionary(uniqueKeysWithValues: all.map { row in
        let words = tokens([row.name, row.title, row.variant, row.brand, row.group, row.id].joined(separator: " "))
        return (row.id, words.joined(separator: " ") + " " + words.joined())
    })

    static func cube(_ look: CameraLook) -> LUTCube? {
        guard look.offset >= 0, look.length > 0, look.offset <= blob.count, look.length <= blob.count - look.offset else { return nil }
        let start = blob.startIndex + look.offset
        return unpack(blob.subdata(in: start..<start + look.length))
    }

    /// Raw DEFLATE of 10 bit values stored as 16 bit differences along red: all low bytes, then all high bytes.
    static func unpack(_ packed: Data) -> LUTCube? {
        let count = size * size * size * 3
        guard let raw = try? (packed as NSData).decompressed(using: .zlib) as Data, raw.count == count * 2 else { return nil }
        var values = [Float](repeating: 1, count: size * size * size * 4)
        let valid = raw.withUnsafeBytes { bytes -> Bool in
            let b = bytes.bindMemory(to: UInt8.self)
            var line: (UInt16, UInt16, UInt16) = (0, 0, 0)
            var at = 0
            for point in 0..<count / 3 {
                if point % size == 0 { line = (0, 0, 0) }
                line.0 &+= UInt16(b[at]) | UInt16(b[count + at]) << 8
                line.1 &+= UInt16(b[at + 1]) | UInt16(b[count + at + 1]) << 8
                line.2 &+= UInt16(b[at + 2]) | UInt16(b[count + at + 2]) << 8
                guard line.0 < 1024, line.1 < 1024, line.2 < 1024 else { return false }
                values[point * 4] = Float(line.0) / 1023
                values[point * 4 + 1] = Float(line.1) / 1023
                values[point * 4 + 2] = Float(line.2) / 1023
                at += 3
            }
            return true
        }
        return valid ? LUTCube(size: size, data: values.withUnsafeBufferPointer { Data(buffer: $0) }) : nil
    }

    private static func file(_ name: String, _ ext: String) -> URL? {
        Bundle.main.url(forResource: name, withExtension: ext)
            ?? Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "Looks")
    }
}
