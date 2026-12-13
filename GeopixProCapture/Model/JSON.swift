import Foundation

/// Messages from the box are small, loosely typed JSON. We keep them as plain dictionaries
/// (the settings UI is schema-driven, so the key list is never hard-coded).
typealias JSONObject = [String: Any]

extension Dictionary where Key == String, Value == Any {
    func num(_ key: String) -> Double? {
        guard let value = self[key], !(value is NSNull) else { return nil }
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s) }
        return nil
    }

    func int(_ key: String) -> Int? { num(key).map { Int($0) } }

    func flag(_ key: String) -> Bool {
        guard let value = self[key] else { return false }
        if let n = value as? NSNumber { return n.doubleValue != 0 }
        if let s = value as? String { return !s.isEmpty && s != "0" }
        return false
    }

    func str(_ key: String) -> String? {
        if let s = self[key] as? String { return s }
        if let n = self[key] as? NSNumber { return n.stringValue }
        return nil
    }

    func obj(_ key: String) -> JSONObject? { self[key] as? JSONObject }
    func arr(_ key: String) -> [Any]? { self[key] as? [Any] }
    func isNull(_ key: String) -> Bool { self[key] == nil || self[key] is NSNull }
}

enum JSONText {
    static func parse(_ text: String) -> JSONObject? {
        guard let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? JSONObject
    }

    /// Numbers are written the way the box prints them (`%g`-like), so 0.1 * 3 never goes out as
    /// 0.30000000000000004 and frames stay well under the 200-byte limit.
    static func number(_ value: Double) -> String {
        if value.isNaN || value.isInfinite { return "0" }
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        var s = String(format: "%.6f", value)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    static func string(_ value: String) -> String {
        var out = "\""
        for ch in value.unicodeScalars {
            switch ch {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if ch.value < 0x20 { out += String(format: "\\u%04x", ch.value) } else { out.unicodeScalars.append(ch) }
            }
        }
        return out + "\""
    }
}
