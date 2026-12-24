import Foundation

final class Fake: TeamTransport {
  var rows: [TeamRow] = [["group": "gpx", "vlan-id": "101", "comment": "owner"]]
  var fail = true
  var version = "7.26 (stable)"
  func call(_ method: String, _ path: String, _ fields: TeamRow?) async throws -> [TeamRow] {
    switch (method, path) {
    case ("GET", "system/resource"): return [["version": version]]
    case ("GET", "system/package"): return [["name": "wifi-qcom"]]
    case ("GET", "system/clock"):
      let t = TeamClock.string(Date()).split(separator: " ")
      return [["date": String(t[0]), "time": String(t[1]), "gmt-offset": "+08:00"]]
    case ("GET", "ip/address"):
      return (1...6).map { ["address": "10.77.\($0).1/24", "interface": "gpx\($0)"] }
    case ("GET", "ip/firewall/filter"):
      return [["action": "drop", "chain": "forward", "comment": "GPX-DENY"]]
    case ("GET", "interface/wifi/registration-table"): return [["vlan-id": "101"]]
    case ("GET", TeamRouter.keys): return rows
    case ("PUT", TeamRouter.keys):
      var r = fields!
      r[".id"] = "*F"
      rows.append(r)
      if fail {
        fail = false
        throw TeamError("timeout after write")
      }
    case ("PATCH", TeamRouter.keys + "/*F"): rows[1]["expires"] = fields!["expires"]
    case ("DELETE", TeamRouter.keys + "/*F"): rows.remove(at: 1)
    default: fatalError(path)
    }
    return []
  }
}
@main struct Tests {
  static func main() async throws {
    var s = TeamSession(name: "Taipei", end: Date().addingTimeInterval(3600))
    let m = try s.make("Minh", occupied: [])
    let link = m.invite.link
    let clean = try TeamInvite.parse(link)
    precondition(
      clean == m.invite && m.key.count == 18 && !link.contains(m.key) && !link.contains(m.name))
    let web = m.invite.publicLink
    let legacy = "https://geopix.tw/invite/#v1.\(m.id.uuidString).2.\(m.invite.until)"
    precondition(m.invite.message.contains(web))
    for input in [web, legacy, URL(string:web)!.absoluteString, m.invite.code, m.invite.message, "  " + link, URL(string: link)!.absoluteString] {
      let result = try TeamInvite.parse(input)
      precondition(result == clean)
    }
    precondition(!m.invite.message.contains(m.key))
    for bad in [
      web + "&code=x", web + "#extra", web.replacingOccurrences(of: "https:", with: "http:"),
      web.replacingOccurrences(of: "geopix.tw", with: "geopix.tw.fake"),
      web.replacingOccurrences(of: "geopix.tw", with: "a@geopix.tw"),
      legacy + ".bad", web.replacingOccurrences(of: "GPX-2-", with: "GPX-7-"),
      link + "x", link + "?x", link + "#x", link + "/test", link + "\n" + link,
      link.replacingOccurrences(of: "geopix:", with: "http:"),
      link.replacingOccurrences(of: "//", with: "//abc@"),
      link.replacingOccurrences(of: "GPX-2-", with: "GPX-1-"),
      link.replacingOccurrences(of: "invite/", with: "other/"),
      link.replacingOccurrences(of: "GPX-", with: "BAD-"),
    ] {
      precondition((try? TeamInvite.parse(bad)) == nil)
    }
    precondition((try? TeamInvite.parse(link, now: s.end)) == nil)
    s.members.append(m)
    precondition((try? s.make(" minh ", occupied: [])) == nil)
    let spare = try s.make("B", occupied: ["103"])
    precondition(spare.vlan == "104")
    for n in 3...6 {
      let a = try s.make(String(n), occupied: [])
      precondition(a.invite.area == n)
      s.members.append(a)
    }
    precondition((try? s.make("overflow", occupied: [])) == nil)
    let f = Fake()
    let r = TeamRouter(api: f)
    f.version = "7.25.1"
    do {
      _ = try await r.inspect()
      fatalError()
    } catch {}
    f.version = "7.26"
    do {
      try await r.issue(m)
      fatalError()
    } catch { precondition(f.rows.count == 2) }
    try await r.issue(m)
    precondition(f.rows.count == 2 && r.matches(m, f.rows))
    f.rows[1]["vlan-id"] = "101"
    do {
      try await r.revoke(m)
      fatalError()
    } catch {}
    f.rows[1]["vlan-id"] = "102"
    try await r.revoke(m)
    try await r.revoke(m)
    precondition(f.rows.count == 1 && f.rows.first?["comment"] == "owner")
    print(
      "PASS HTTPS, legacy HTTPS, custom URL, code, message, QR payload, expiry, allocation, capacity, firmware gate, ambiguous write, retry, revoke and owner preservation"
    )
  }
}
