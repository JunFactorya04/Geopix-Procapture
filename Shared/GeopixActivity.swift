import ActivityKit
import SwiftUI

/// Live Activity shared by the app and the widget extension: what the box is doing right now,
/// shown on the Dynamic Island and the Lock Screen.
struct GeopixActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var mode: String
        var symbol: String
        var colorHex: String
        var running: Bool
        var shots: Int
        var battery: Int
        /// One short line: phase, distance or countdown.
        var detail: String
        /// false once the app is suspended and stops receiving updates from the box.
        var linkLive: Bool
    }

    var boxName: String
}

enum ActivityColor {
    static func from(hex: String) -> Color {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        let v = UInt64(s, radix: 16) ?? 0xff9500
        return Color(.sRGB,
                     red: Double((v >> 16) & 0xff) / 255,
                     green: Double((v >> 8) & 0xff) / 255,
                     blue: Double(v & 0xff) / 255,
                     opacity: 1)
    }
}
