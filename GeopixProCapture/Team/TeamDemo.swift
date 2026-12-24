import Foundation

/// A simulated station for `-demo` only (App Review, screenshots, UI tests). It never touches a network
/// or the Keychain.
final class TeamDemo: TeamTransport, @unchecked Sendable {
  static let router = TeamDemo()
  private let lock = NSLock()
  private var next = 2
  private var rows: [TeamRow] = [
    [".id": "*1", "group": "gpx", "vlan-id": "101", "comment": "GPX-OWNER"]
  ]

  static let sample: TeamSession = {
    let end = Date().addingTimeInterval(4 * 3600)
    var session = TeamSession(name: "Studio day", end: end)
    for name in ["Minh", "Lan"] {
      if let member = try? session.make(name, occupied: []) { session.members.append(member) }
    }
    return session
  }()

  /// What the app would have in its Keychain.
  static var account: TeamAccount {
    var account = TeamAccount(
      pin: String(repeating: "a", count: 64), password: String(repeating: "x", count: 24))
    if DemoMode.team == "session" {
      account.session = sample
      sample.members.forEach { router.write($0.payload) }
    }
    return account
  }

  private func write(_ fields: TeamRow) {
    lock.withLock {
      guard !rows.contains(where: { $0["comment"] == fields["comment"] }) else { return }
      rows.append(fields.merging([".id": "*\(next)"]) { a, _ in a })
      next += 1
    }
  }

  func call(_ method: String, _ path: String, _ fields: TeamRow?) async throws -> [TeamRow] {
    try await Task.sleep(for: .milliseconds(60))
    let id = path.split(separator: "/").last.map(String.init)
    switch method {
    case "PUT":
      write(fields ?? [:])
      return []
    case "PATCH":
      lock.withLock {
        for i in rows.indices where rows[i][".id"] == id { rows[i].merge(fields ?? [:]) { _, b in b } }
      }
      return []
    case "DELETE":
      lock.withLock { rows.removeAll { $0[".id"] == id } }
      return []
    default: break
    }
    switch path {
    case "system/resource": return [["version": "7.26 (stable)"]]
    case "system/package": return [["name": "wifi-qcom"]]
    case "system/clock":
      let now = TeamClock.string(Date()).split(separator: " ").map(String.init)
      return [["date": now[0], "time": now[1], "gmt-offset": "+08:00"]]
    case "ip/address":
      return (1...6).map { ["address": "10.77.\($0).1/24", "interface": "gpx\($0)"] }
    case "ip/firewall/filter":
      return [["chain": "forward", "action": "drop", "comment": "GPX-DENY"]]
    case "interface/wifi/registration-table":
      // Two devices (iPhone and camera) for every key that still works.
      let now = TeamClock.string(Date())
      return lock.withLock { rows }.filter { ($0["expires"] ?? "9") > now }
        .flatMap { row in [row, row].map { ["vlan-id": $0["vlan-id"] ?? ""] } }
    case TeamRouter.keys: return lock.withLock { rows }
    default: throw TeamError("Not part of the demo: \(path)")
    }
  }
}
