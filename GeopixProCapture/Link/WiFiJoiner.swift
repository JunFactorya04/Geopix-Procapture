import Foundation
import NetworkExtension

/// Joins the box's own WiFi (`GEOPIX-<label>`) from inside the app with NEHotspotConfiguration.
enum WiFiJoiner {
    struct Credentials: Equatable {
        var ssid: String
        var password: String
    }

    static func join(_ credentials: Credentials) async throws {
        let config = NEHotspotConfiguration(ssid: credentials.ssid, passphrase: credentials.password, isWEP: false)
        config.joinOnce = false
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NEHotspotConfigurationManager.shared.apply(config) { error in
                if let error = error as NSError?,
                   !(error.domain == NEHotspotConfigurationErrorDomain
                     && error.code == NEHotspotConfigurationError.alreadyAssociated.rawValue) {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    /// Parses the standard `WIFI:T:WPA;S:<ssid>;P:<pass>;;` QR text (any field order, `\` escapes).
    static func parseQR(_ text: String) -> Credentials? {
        guard text.uppercased().hasPrefix("WIFI:") else { return nil }
        var fields: [String: String] = [:]
        var key = "", value = "", inValue = false, escaped = false
        for ch in text.dropFirst(5) {
            if escaped {
                if inValue { value.append(ch) } else { key.append(ch) }
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if !inValue && ch == ":" {
                inValue = true
            } else if ch == ";" {
                if !key.isEmpty { fields[key.uppercased()] = value }
                key = ""; value = ""; inValue = false
            } else if inValue {
                value.append(ch)
            } else {
                key.append(ch)
            }
        }
        guard let ssid = fields["S"], !ssid.isEmpty else { return nil }
        return Credentials(ssid: ssid, password: fields["P"] ?? "")
    }
}
