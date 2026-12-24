import Foundation

struct TeamError: LocalizedError {
  var errorDescription: String?
  init(_ message: String) { errorDescription = message }
}

struct TeamInvite: Codable, Equatable {
  let id: UUID
  let area: Int
  let until: Int
  static let ssid = "GPX-FIELD"
  var subnet: String { "10.77.\(area)" }
  var end: Date { Date(timeIntervalSince1970: Double(until)) }
  static let prefix = "geopix://invite/"
  static let web = "https://geopix.tw/invite/"
  var publicLink: String { Self.web + "?code=" + code }
  var code: String { "GPX-\(area)-\(String(until, radix: 36, uppercase: true))-\(id.uuidString)" }
  var link: String { Self.prefix + code }
  var message: String { "GeoPix Team · GPX-FIELD\n" + publicLink + "\nPaste the link or code in Device → Network → Team." }

  static func parse(_ raw: String, now: Date = Date()) throws -> Self {
    let bad = TeamError("Invalid GeoPix invitation. Ask the owner for a new link.")
    guard raw.utf8.count <= 512 else { throw bad }
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    var input = text
    if text.hasPrefix("GeoPix Team · GPX-FIELD\n") {
      let lines = text.components(separatedBy: "\n")
      guard lines.count == 3, lines[1].hasPrefix(prefix) || lines[1].hasPrefix(web),
        lines[2] == "Paste the link or code in Device → Network → Team." else { throw bad }
      input = lines[1]
    }
    let token: String
    if input.hasPrefix(web + "?code=") {
      token = String(input.dropFirst(web.count + 6))
    } else if input.hasPrefix(web + "#v1.") {
      let parts = input.dropFirst(web.count + 4).split(separator: ".", omittingEmptySubsequences: false)
      guard parts.count == 3, let id = UUID(uuidString: String(parts[0])),
        let until = Int(parts[2]), String(until) == parts[2], parts[2].count == 10 else { throw bad }
      token = "GPX-\(parts[1])-\(String(until, radix: 36, uppercase: true))-\(id.uuidString)"
    } else {
      token = input.hasPrefix(prefix) ? String(input.dropFirst(prefix.count)) : input
    }
    let fields = token.split(separator: "-", maxSplits: 3, omittingEmptySubsequences: false)
    guard fields.count == 4, fields[0] == "GPX", let area = Int(fields[1]),
      (2...6).contains(area), let end = Int(fields[2], radix: 36),
      let id = UUID(uuidString: String(fields[3])), Double(end) <= now.timeIntervalSince1970 + 86460
    else { throw bad }
    guard Double(end) > now.timeIntervalSince1970 else { throw TeamError("Invitation expired.") }
    let invite = Self(id: id, area: area, until: end)
    guard invite.code == token else { throw bad }
    return invite
  }
}

struct TeamMember: Identifiable, Codable {
  var id: UUID { invite.id }
  let name: String
  let invite: TeamInvite
  let key: String
  var tag: String { "GPX-" + id.uuidString }
  var vlan: String { String(100 + invite.area) }
  var payload: [String: String] {
    [
      "group": "gpx", "passphrase": key, "vlan-id": vlan, "comment": tag,
      "expires": TeamClock.string(invite.end), "isolation": "no",
    ]
  }
}

enum TeamClock {
  static func formatter() -> DateFormatter {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return f
  }
  static func string(_ date: Date) -> String { formatter().string(from: date) }
  static func check(_ row: [String: String], now: Date = Date()) throws {
    guard row["gmt-offset"] == "+08:00", let date = row["date"], let time = row["time"],
      let instant = formatter().date(from: date + " " + time),
      abs(instant.timeIntervalSince(now)) < 30
    else { throw TeamError("Set the router to Taipei time and correct its clock.") }
  }
}

struct TeamSession: Codable {
  let name: String
  let end: Date
  var members: [TeamMember] = []
  func make(_ raw: String, occupied: Set<String>, now: Date = Date()) throws -> TeamMember {
    let title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty, title.count <= 40,
      !members.contains(where: { $0.name.lowercased() == title.lowercased() }),
      end.timeIntervalSince(now) >= 60, end.timeIntervalSince(now) <= 86400
    else { throw TeamError("Use a unique name and an end time within 1 minute to 24 hours.") }
    guard
      let n = (2...6).first(where: { a in
        !occupied.contains(String(100 + a)) && !members.contains(where: { $0.invite.area == a })
      })
    else { throw TeamError("All five guest areas are reserved.") }
    let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789")
    let key = String((0..<18).map { _ in alphabet.randomElement()! })
    return TeamMember(
      name: title, invite: TeamInvite(id: UUID(), area: n, until: Int(end.timeIntervalSince1970)),
      key: key)
  }
}

typealias TeamRow = [String: String]

protocol TeamTransport {
  func call(_ method: String, _ path: String, _ fields: TeamRow?) async throws -> [TeamRow]
}

struct TeamRouter {
  let api: any TeamTransport
  static let keys = "interface/wifi/security/multi-passphrase"
  func list(_ path: String) async throws -> [TeamRow] { try await api.call("GET", path, nil) }
  func inspect() async throws -> [TeamRow] {
    let system = try await list("system/resource").first
    let numbers =
      system?["version"]?.split(separator: ".").prefix(2).compactMap {
        Int($0.prefix(while: \.isNumber))
      } ?? []
    guard numbers.count == 2, numbers[0] == 7, numbers[1] >= 26,
      try await list("system/package").contains(where: {
        $0["name"] == "wifi-qcom" && $0["disabled"] != "true"
      })
    else { throw TeamError("Requires RouterOS 7.26+ and wifi-qcom.") }
    try TeamClock.check(try await list("system/clock").first ?? [:])
    let nets = try await list("ip/address")
    let rules = try await list("ip/firewall/filter")
    let rows = try await list(Self.keys)
    guard
      (1...6).allSatisfy({ i in
        nets.contains {
          $0["address"] == "10.77.\(i).1/24" && $0["interface"] == "gpx\(i)"
            && $0["disabled"] != "true"
        }
      }),
      rules.contains(where: {
        $0["comment"] == "GPX-DENY" && $0["chain"] == "forward" && $0["action"] == "drop"
          && $0["disabled"] != "true"
      }),
      rows.contains(where: {
        $0["group"] == "gpx" && $0["vlan-id"] == "101" && $0["disabled"] != "true"
      })
    else { throw TeamError("Station profile incomplete. Check VLANs, firewall and owner key.") }
    return rows
  }
  func matches(_ m: TeamMember, _ rows: [TeamRow]) -> Bool {
    let same = rows.filter { $0["group"] == "gpx" && $0["vlan-id"] == m.vlan }
    guard same.count == 1, let r = same.first else { return false }
    return r["comment"] == m.tag && r["expires"] == TeamClock.string(m.invite.end)
      && r["disabled"] != "true" && r["expired"] != "true"
  }
  func issue(_ m: TeamMember) async throws {
    let rows = try await inspect()
    if matches(m, rows) { return }
    guard m.invite.end.timeIntervalSinceNow > 10,
      !rows.contains(where: { $0["group"] == "gpx" && $0["vlan-id"] == m.vlan })
    else { throw TeamError("Area unavailable or invitation expired.") }
    _ = try await api.call("PUT", Self.keys, m.payload)
    guard matches(m, try await list(Self.keys)) else {
      throw TeamError("Key not confirmed. Refresh before sharing.")
    }
  }
  func revoke(_ m: TeamMember) async throws {
    let rows = try await list(Self.keys)
    let targets = rows.filter { $0["comment"] == m.tag }
    if targets.isEmpty {
      let clients = try await list("interface/wifi/registration-table")
      guard !clients.contains(where: { $0["vlan-id"] == nil || $0["vlan-id"] == m.vlan }) else {
        throw TeamError("Area still in use. Verify the router.")
      }
      return
    }
    guard targets.count == 1, let r = targets.first, r["group"] == "gpx", r["vlan-id"] == m.vlan,
      let id = r[".id"], id.first == "*", id.count > 1, id.dropFirst().allSatisfy(\.isHexDigit)
    else { throw TeamError("Router entry changed. Check it manually.") }
    let path = Self.keys + "/" + id
    try TeamClock.check(try await list("system/clock").first ?? [:])
    _ = try await api.call(
      "PATCH", path, ["expires": TeamClock.string(Date().addingTimeInterval(-60))])
    for attempt in 0..<5 {
      let clients = try await list("interface/wifi/registration-table")
      guard clients.allSatisfy({ $0["vlan-id"] != nil }) else {
        throw TeamError("Client VLANs unavailable. Check the station before recycling this area.")
      }
      if !clients.contains(where: { $0["vlan-id"] == m.vlan }) { break }
      if attempt == 4 { throw TeamError("Guest still connected. Refresh and retry removal.") }
      try await Task.sleep(for: .milliseconds(500))
    }
    _ = try await api.call("DELETE", path, nil)
    guard try await !list(Self.keys).contains(where: { $0["comment"] == m.tag }) else {
      throw TeamError("Removal not confirmed.")
    }
  }
}
