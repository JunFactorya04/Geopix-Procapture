import SwiftUI

/// One settings row, exactly as the box describes it in `snap.sections[].items[]`.
struct SettingItem: Identifiable {
    enum Kind: String {
        case toggle, number, select, list, time, days, action, group, unknown
    }

    let id: String
    let key: String?
    let kind: Kind
    let label: String
    let unit: String?
    let min: Double?
    let max: Double?
    let step: Double?
    let dec: Int?
    let options: [String]
    let when: String?
    let danger: Bool
    let confirm: Bool
    let accent: Bool
    let phoneTime: Bool

    init(json: JSONObject, index: Int) {
        key = json.str("k")
        kind = Kind(rawValue: json.str("type") ?? "") ?? .unknown
        label = json.str("label") ?? key ?? ""
        unit = json.str("unit")
        min = json.num("min")
        max = json.num("max")
        step = json.num("step")
        dec = json.int("dec")
        options = (json.arr("options") ?? []).compactMap { ($0 as? String) ?? ($0 as? NSNumber)?.stringValue }
        when = json.str("when")
        danger = json.flag("danger")
        confirm = json.flag("confirm")
        accent = json.flag("accent")
        phoneTime = json.flag("phoneTime")
        id = key.map { "\($0)#\(index)" } ?? "group#\(index)#\(label)"
    }

    /// `when` rule: "k" (truthy), "k=v", "k!=v".
    func isVisible(in cfg: [String: Double]) -> Bool {
        guard let rule = when, !rule.isEmpty else { return true }
        if let r = rule.range(of: "!=") {
            let k = String(rule[..<r.lowerBound]), v = Double(rule[r.upperBound...]) ?? 0
            return (cfg[k] ?? 0) != v
        }
        if let r = rule.range(of: "=") {
            let k = String(rule[..<r.lowerBound]), v = Double(rule[r.upperBound...]) ?? 0
            return (cfg[k] ?? 0) == v
        }
        return (cfg[rule] ?? 0) != 0
    }

    var decimals: Int {
        if let dec { return dec }
        guard let step, step != step.rounded() else { return 0 }
        return step < 0.1 ? 2 : 1
    }

    func format(_ value: Double?) -> String {
        guard let value else { return "--" }
        let text = String(format: "%.\(decimals)f", value)
        guard let unit, !unit.isEmpty else { return text }
        return "\(text) \(unit)"
    }

    func clamp(_ value: Double) -> Double {
        var v = value
        if let min { v = Swift.max(min, v) }
        if let max { v = Swift.min(max, v) }
        return v
    }

    /// Values for the number wheel. Every step when there are ≤ 400 of them, otherwise a ladder whose
    /// step grows with the value (≈4 %, rounded to 1/2/5×10ⁿ). The current value is always included.
    func wheelValues(current: Double?) -> [Double] {
        let lo = min ?? 0, hi = max ?? Swift.max(lo + 100, current ?? 0)
        let st = (step ?? 1) > 0 ? (step ?? 1) : 1
        var values: [Double] = []
        if (hi - lo) / st <= 400 {
            var i = 0.0
            while lo + i * st <= hi + st * 1e-6 {
                values.append(Self.clean(lo + i * st))
                i += 1
            }
        } else {
            var v = lo
            while v <= hi + 1e-9 {
                values.append(Self.clean(v))
                let raw = Swift.max(st, abs(v) * 0.04)
                var inc = Self.nice(raw)
                inc = Swift.max(st, (inc / st).rounded() * st)
                let next = ((v + inc) / inc).rounded(.down) * inc
                v = next > v ? next : v + inc
            }
            if values.last.map({ $0 < hi }) ?? true { values.append(hi) }
        }
        if let current, !values.contains(where: { abs($0 - current) < 1e-9 }) {
            values.append(current)
            values.sort()
        }
        return values
    }

    static func nice(_ x: Double) -> Double {
        guard x > 0 else { return 1 }
        let p = pow(10, floor(log10(x)))
        let m = x / p
        let n: Double = m < 1.5 ? 1 : (m < 3.5 ? 2 : (m < 7.5 ? 5 : 10))
        return n * p
    }

    static func clean(_ v: Double) -> Double { (v * 1_000_000).rounded() / 1_000_000 }
}

struct BoxSection: Identifiable {
    let id: String
    let title: String
    let icon: String
    let colorHex: String
    let mode: String?
    let launch: Int
    let note: String?
    let items: [SettingItem]

    init(json: JSONObject) {
        id = json.str("id") ?? UUID().uuidString
        title = json.str("title") ?? id
        icon = json.str("icon") ?? ""
        colorHex = json.str("color") ?? "#8e8e93"
        mode = json.str("mode")
        launch = json.int("launch") ?? -1
        note = json.str("note")
        items = (json.arr("items") ?? []).enumerated().compactMap { index, raw in
            (raw as? JSONObject).map { SettingItem(json: $0, index: index) }
        }
    }

    var color: Color { Color(hex: colorHex) }
    var symbol: String { Icons.symbol(for: icon) }

    /// Items split into titled cards: the first card is "Settings", each `group` starts a new one.
    func cards(cfg: [String: Double], hiddenKeys: Set<String> = [], hiddenGroups: Set<String> = []) -> [(title: String, items: [SettingItem])] {
        var result: [(String, [SettingItem])] = [("Settings", [])]
        for item in items {
            if item.kind == .group {
                result.append((item.label, []))
                continue
            }
            if let k = item.key, hiddenKeys.contains(k) { continue }
            guard item.isVisible(in: cfg) else { continue }
            result[result.count - 1].1.append(item)
        }
        // A hidden group header merges its rows into the previous card.
        var merged: [(title: String, items: [SettingItem])] = []
        for card in result {
            if hiddenGroups.contains(card.0), !merged.isEmpty {
                merged[merged.count - 1].items.append(contentsOf: card.1)
            } else {
                merged.append((card.0, card.1))
            }
        }
        return merged.filter { !$0.items.isEmpty }
    }
}

enum Icons {
    static func symbol(for key: String) -> String {
        switch key {
        case "cam": return "camera"
        case "timer": return "timer"
        case "bolt": return "bolt"
        case "bt": return "dot.radiowaves.left.and.right"
        case "moon": return "moon"
        case "gear": return "gearshape"
        case "net": return "network"
        case "dl": return "arrow.down.to.line"
        case "trail": return "mountain.2"
        case "flag": return "flag"
        case "chip": return "square"
        case "home": return "house"
        default: return "square.dashed"
        }
    }
}

extension Color {
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        let v = UInt64(s, radix: 16) ?? 0x8e8e93
        self.init(.sRGB,
                  red: Double((v >> 16) & 0xff) / 255,
                  green: Double((v >> 8) & 0xff) / 255,
                  blue: Double(v & 0xff) / 255,
                  opacity: 1)
    }
}
