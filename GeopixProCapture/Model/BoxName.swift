import Foundation

/// The name a user gives a box: "GEOPIX-" (fixed) + 1 to 3 letters + "-" + a number from 01 to 99,
/// for example GEOPIX-TNA-01 (BLE_HANDOFF.md §10). Only the part after "GEOPIX-" is sent and stored.
/// The one-letter label ("A") stays the box's name inside Multi Box.
struct BoxName: Equatable {
    static let brand = "GEOPIX-"

    let letters: String
    let number: Int

    var code: String { letters + "-" + String(format: "%02d", number) }
    var full: String { Self.brand + code }

    init?(letters: String, number: Int) {
        let upper = letters.uppercased()
        guard (1...3).contains(upper.utf8.count), upper.utf8.allSatisfy({ (65...90).contains($0) }),
              (1...99).contains(number) else { return nil }
        self.letters = upper
        self.number = number
    }

    /// "TNA-01", as the box reports it.
    init?(code: String) {
        let parts = code.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1].utf8.count == 2, let number = Int(parts[1]) else { return nil }
        self.init(letters: String(parts[0]), number: number)
        guard self.code == code else { return nil }
    }

    /// What a letters field may hold while typing: A to Z only, three at most.
    static func typed(_ text: String) -> String {
        String(text.uppercased().unicodeScalars.filter { ("A"..."Z").contains($0) }.prefix(3).map(Character.init))
    }

    /// Name shown for a box: its own name when it has one, else the letter.
    static func shown(code: String?, label: String) -> String {
        code.flatMap { BoxName(code: $0) }?.full ?? brand + label
    }
}
