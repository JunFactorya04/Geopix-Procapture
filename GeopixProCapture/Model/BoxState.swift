import Foundation

/// Everything the app knows about one box (index 0 = the hub the phone is on WiFi with, 1…4 = members).
struct BoxState {
    var dev: JSONObject = [:]
    var st: JSONObject = [:]
    var cfg: [String: Double] = [:]
    var sections: [BoxSection] = []
    var hasSnapshot = false
    var lastSnapshot: Date?

    mutating func applySnapshot(_ msg: JSONObject) {
        dev = msg.obj("dev") ?? [:]
        st = msg.obj("st") ?? [:]
        sections = (msg.arr("sections") ?? []).compactMap { ($0 as? JSONObject).map(BoxSection.init(json:)) }
        var newCfg: [String: Double] = [:]
        for (k, v) in msg.obj("cfg") ?? [:] {
            if let n = v as? NSNumber { newCfg[k] = n.doubleValue }
        }
        cfg = newCfg
        hasSnapshot = true
        lastSnapshot = Date()
    }

    /// `st` frames carry the whole status object; `dev` in them lacks name/fw, so it is merged.
    mutating func applyStatus(_ msg: JSONObject) {
        if let s = msg.obj("st") { st = s }
        if let d = msg.obj("dev") { for (k, v) in d { dev[k] = v } }
    }

    func section(_ id: String) -> BoxSection? { sections.first { $0.id == id } }
}

// MARK: - Typed views onto `st` and `dev`

/// One Bluetooth peer of the box: off, advertising / reconnecting, or linked.
enum PeerLink: Int {
    case off = 0, waiting = 1, linked = 2
}

extension BoxState {
    var mode: String { st.str("mode") ?? "MENU" }
    var running: Bool { st.flag("run") }
    var shots: Int { st.int("shots") ?? 0 }
    var bleTarget: String { st.str("ble") ?? "OFF" }
    var bleUp: Bool { st.flag("bleUp") }
    var bleSecondsLeft: Int { st.int("bleT") ?? 0 }
    var bondMask: Int { st.int("bp") ?? 0 }
    /// The phone remote is a phone that also runs this app on the box, so both share one pairing:
    /// forgetting it would drop the app. nil on firmware that does not say (v2.4.1).
    var remoteSharesApp: Bool? { st.int("bhApp").map { $0 != 0 } }
    /// Firmware with NimBLE multi-link reports each Bluetooth peer on its own ("bs" Sony, "bh" phone remote).
    var multiLink: Bool { st.int("bs") != nil || st.int("bh") != nil }
    var sonyLink: PeerLink { peer("bs", legacy: "SONY") }
    /// Seconds before a waiting peer turns itself off (bsT / bhT on multi-link firmware, else the shared bleT).
    var sonySecondsLeft: Int { st.int("bsT") ?? bleSecondsLeft }
    var remoteSecondsLeft: Int { st.int("bhT") ?? bleSecondsLeft }
    var remoteLink: PeerLink { peer("bh", legacy: "PHONE") }
    var bleActive: Bool { sonyLink != .off || remoteLink != .off }
    var bleLinked: Bool { sonyLink == .linked || remoteLink == .linked }
    /// "Sony", "Canon + Phone", "Phone…" (… = waiting), or "Off".
    var bleSummary: String {
        // Firmware from before `bsB` only links Sony bodies; newer ones name the maker, or none for a mixed group.
        let maker = CameraCatalog.maker(st.str("bsB"))?.rawValue
            ?? (st["bsB"] == nil && st["mcV"] == nil ? "Sony" : "Camera")
        let parts = [(sonyLink, maker), (remoteLink, "Phone")]
            .filter { $0.0 != .off }
            .map { $0.1 + ($0.0 == .linked ? "" : "…") }
        return parts.isEmpty ? "Off" : parts.joined(separator: " + ")
    }
    private func peer(_ key: String, legacy: String) -> PeerLink {
        if multiLink { return PeerLink(rawValue: st.int(key) ?? 0) ?? .off }
        guard bleTarget == legacy else { return .off }
        return bleUp ? .linked : .waiting
    }
    /// Phones on the box's own WiFi. Until that WiFi first starts the box has no WiFi name (`dev.name` is "")
    /// and firmware up to v2.5.1 reports 2 phones that do not exist.
    var wifiClients: Int { name == "" ? 0 : st.int("wifi") ?? 0 }
    var espNow: Bool { st.flag("en") }
    var label: String { st.str("me") ?? "" }
    var joinHub: Bool { st.flag("join") }
    var scanning: Bool { st.flag("scanning") }
    func summary(_ id: String) -> String? { st.obj("sum")?.str(id) }

    var distance: Double? { st.num("d") }
    var sensorOn: Bool { distance != nil }
    var background: Double? { st.num("base") }
    var amplitude: Int? { st.int("amp") }
    var hz: Int? { st.int("hz") }
    var hzTarget: Int? { st.int("hzT") }
    var noise: Int? { st.int("noise") }
    var engine: String? { st.str("eng") }
    var detected: Bool { st.flag("det") }

    var trail: JSONObject? { st.obj("tl") }
    var multi: JSONObject? { st.obj("mb") }
    var timelapse: JSONObject? { st.obj("tp") }

    var members: [MemberInfo] {
        (st.arr("boxes") ?? []).enumerated().compactMap { i, raw in
            (raw as? JSONObject).map { MemberInfo(slot: i + 1, json: $0) }
        }
    }

    var scanResults: [ScanResult] {
        (st.arr("scan") ?? []).enumerated().compactMap { i, raw in
            (raw as? JSONObject).map { ScanResult(index: i, json: $0) }
        }
    }

    // dev
    var battery: Int? { dev.int("bat") }
    var batteryMV: Int? { dev.int("batMv") }
    var chargeState: String { dev.str("bst") ?? "U" }
    var charging: Bool { chargeState == "C" }
    var batteryLow: Bool { (battery ?? 100) < 20 && !charging }
    var minutesLeft: Int { dev.int("left") ?? -1 }
    var drainTenths: Int { dev.int("drain") ?? -1 }
    var name: String? { dev.str("name") }
    /// The user's name for the box ("TNA-01"), empty when none is set; nil on firmware that has no such name.
    var nameCode: String? { dev.str("nm") }
    /// "GEOPIX-TNA-01", or "GEOPIX-A" while the box has no name of its own.
    var shownName: String { BoxName.shown(code: nameCode, label: label) }
    var firmware: String? { dev.str("fw") }
    var heap: Int? { dev.int("heap") }
    var uptime: Int? { dev.int("up") }
    var clock: Int? { dev.int("tm") }
    var hasBatteryTool: Bool { dev.flag("bt") }
    /// Router (STA) link of the box, BLE_HANDOFF.md §2: 0 off, 1 connecting, 2 connected, 3 wrong password, 4 not found.
    /// Firmware that can join a router reports `dev.sta`; up to v2.5.1 none does.
    var hasRouter: Bool { dev.int("sta") != nil }
    var routerState: Int { dev.int("sta") ?? 0 }
    var routerIP: String? { dev.str("ip").flatMap { $0.isEmpty ? nil : $0 } }
    var routerStateText: String {
        switch routerState {
        case 1: return "Connecting…"
        case 2: return routerIP.map { "Connected · \($0)" } ?? "Connected"
        case 3: return "Wrong password"
        case 4: return "Network not found"
        default: return hasRouter ? "Not set up" : "Coming later"
        }
    }

    /// The section whose `mode` is open on the box right now.
    var openSection: BoxSection? { sections.first { $0.mode == mode } }
}

struct MemberInfo: Identifiable {
    let slot: Int
    let label: String
    let online: Bool
    let battery: Int?
    let running: Bool
    let mode: String
    let multiRole: Int
    let multiState: Int
    var id: Int { slot }

    init(slot: Int, json: JSONObject) {
        self.slot = slot
        label = json.str("n") ?? "\(slot)"
        online = json.flag("on")
        battery = json.int("bat")
        running = json.flag("r")
        mode = json.str("m") ?? ""
        multiRole = json.int("mr") ?? 0
        multiState = json.int("ms") ?? 0
    }
}

struct ScanResult: Identifiable {
    let index: Int
    let label: String
    let battery: Int?
    let mode: String
    var id: Int { index }

    init(index: Int, json: JSONObject) {
        self.index = index
        label = json.str("n") ?? "?"
        battery = json.int("bat")
        mode = json.str("m") ?? ""
    }
}

/// One exposure in the `h` history of Trail / Multi Box: duration and cause (D sensor, X Max Bulb, M manual).
struct Exposure: Identifiable {
    let id: Int
    let ms: Double
    let cause: String

    static func list(_ raw: [Any]?) -> [Exposure] {
        (raw ?? []).enumerated().compactMap { i, entry in
            guard let pair = entry as? [Any], let n = pair.first as? NSNumber else { return nil }
            return Exposure(id: i, ms: n.doubleValue, cause: (pair.count > 1 ? pair[1] as? String : nil) ?? "D")
        }
    }
}

/// A distance reading kept for the 30-second sensor chart (the box sends 5 frames/s in Trail).
struct SensorSample: Identifiable {
    let id = UUID()
    let time: Date
    let distance: Double
    let background: Double?
    let detected: Bool
    let bulbOpen: Bool
}

enum MultiRole: Int, CaseIterable {
    case none = 0, start, flash, main

    var title: String {
        switch self {
        case .none: return "None"
        case .start: return "Start"
        case .flash: return "Flash"
        case .main: return "Main"
        }
    }

    var short: String { self == .none ? "—" : title }
    var colorHex: String {
        switch self {
        case .none: return "#8e8e93"
        case .start: return "#34c759"
        case .flash: return "#ffcc00"
        case .main: return "#ff9500"
        }
    }

    var symbol: String {
        switch self {
        case .none: return "square"
        case .start: return "flag"
        case .flash: return "bolt"
        case .main: return "camera"
        }
    }
}
