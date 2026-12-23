import Foundation

/// Values a mode needs but its page does not show. Sent when the page opens on a box that has other ones.
enum ModeDefaults {
    /// Trail: tuned sensor values. The range filter is off, or it could block detection unseen.
    /// The box shares all three with Multi Box, so they are sent only from the Trail page.
    static let trail: [(String, Double)] = [("tl.det", 20), ("tl.amp", 200), ("tl.filt", 0)]

    /// Timelapse: Bulb holds the wired half press (G1) as well, after the shared Focus Delay; without
    /// Bulb it is off. A camera on Bluetooth always gets its half press from the box.
    static func timelapse(_ cfg: [String: Double]) -> [(String, Double)] {
        guard (cfg["tp.bulb"] ?? 0) != 0 else { return [("tp.g1", 0)] }
        var values: [(String, Double)] = [("tp.g1", 1)]
        if let delay = cfg["tr.focus"] ?? cfg["as.focus"] { values.append(("tp.g1d", delay)) }
        return values
    }

    /// The ones the box has and that differ: every `set` is written to its flash.
    static func changes(_ wanted: [(String, Double)], from cfg: [String: Double]) -> [(String, Double)] {
        wanted.filter { key, value in cfg[key].map { abs($0 - value) > 0.001 } ?? false }
    }
}
