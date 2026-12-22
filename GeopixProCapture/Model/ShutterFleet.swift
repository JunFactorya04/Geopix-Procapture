import Foundation

/// The shutter targets of one box: up to three among CAM 1-3 and the phone remote (docs/BLE_HANDOFF.md §9).
/// Only the hub's `mcV: 1` with three valid rows makes one; never infer it from a name or firmware version.
struct ShutterFleet {
    struct Camera: Identifiable, Equatable {
        let id: Int
        let state: Int
        let brand: Int
        /// Half-press lead and full-press hold, ms.
        let focus: Int
        let hold: Int
        /// End of the paired address: tells two bodies of the same brand apart.
        let suffix: String
        /// Name the body advertised when it was paired (`camN`); nil when the box does not report it.
        let name: String?
        /// Own timing instead of the box's shared Focus Delay / Shutter pulse (`camO`); nil when not reported.
        let overrides: Int?

        var ownFocus: Bool { (overrides ?? 0) & 1 != 0 }
        var ownHold: Bool { (overrides ?? 0) & 2 != 0 }
        var bit: Int { 1 << (id - 1) }
        var title: String { ["Camera", "Sony", "Canon", "Nikon"][brand] }
        /// "Sony α7 IV" when the box names the body, else the brand.
        var bodyName: String { name.map(CameraCatalog.friendlyName) ?? title }
        var assigned: Bool { brand > 0 }
        var online: Bool { state == 3 }
        /// Holds one of the three places: scanning, connecting, ready or reconnecting.
        var active: Bool { [1, 2, 3, 5].contains(state) }
        /// Nikon remotes have no half press.
        var hasHalfPress: Bool { brand != 3 }
        var label: String {
            ["Empty", "Scanning…", "Connecting…", "Connected", "Paused", "Reconnecting…",
             "Full", "No match", "Several found", "Failed", "Not saved"][state]
        }
    }

    static let phoneBit = 8

    let cameras: [Camera]
    let free: Int
    /// Phone remote (HID): 0 off, 1 waiting, 2 connected.
    let phone: Int

    /// Bitmask of the targets that can fire now.
    var ready: Int {
        cameras.reduce(phone == 2 ? Self.phoneBit : 0) { $0 | ($1.online ? $1.bit : 0) }
    }

    /// The box scans and connects one camera at a time.
    var busy: Bool { cameras.contains { $0.state == 1 || $0.state == 2 } }

    /// A group shot needs 1-3 targets, all of them ready.
    func permits(_ mask: Int) -> Bool {
        (1...15).contains(mask) && mask.nonzeroBitCount <= 3 && mask & ready == mask
    }

    init?(_ st: JSONObject) {
        guard (st["mcV"] as? Int) == 1,
              let free = st["mcFree"] as? Int, (0...3).contains(free),
              let phone = st["bh"] as? Int, (0...2).contains(phone),
              let rows = st["cams"] as? [[Any]], rows.count == 3 else { return nil }
        // Optional, and never a reason to refuse the list.
        let names = st["camN"] as? [String] ?? []
        let own = st["camO"] as? [Int] ?? []
        var cameras: [Camera] = []
        for (i, row) in rows.enumerated() {
            guard row.count == 5,
                  let state = row[0] as? Int, (0...10).contains(state),
                  let brand = row[1] as? Int, (0...3).contains(brand),
                  let focus = row[2] as? Int, (0...300).contains(focus),
                  let hold = row[3] as? Int, (0...500).contains(hold),
                  let suffix = row[4] as? String, suffix.count <= 12,
                  state != 3 || (brand != 0 && !suffix.isEmpty) else { return nil }
            let name = names.count == 3 && brand != 0 && !names[i].isEmpty ? names[i] : nil
            cameras.append(Camera(id: i + 1, state: state, brand: brand, focus: focus, hold: hold,
                                  suffix: suffix, name: name, overrides: own.count == 3 ? own[i] : nil))
        }
        guard cameras.filter(\.online).count + (phone == 2 ? 1 : 0) <= 3 else { return nil }
        self.cameras = cameras
        self.free = free
        self.phone = phone
    }
}
