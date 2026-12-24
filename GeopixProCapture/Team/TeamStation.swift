import CryptoKit
import Foundation
import Observation
import Security

struct TeamAccount: Codable {
  var pin = ""
  var password = ""
  /// Certificate of the router the isolation test was done on: another router needs its own test.
  var verifiedPin: String?
  var verified: Bool {
    get { !pin.isEmpty && verifiedPin == pin }
    set { verifiedPin = newValue ? pin : nil }
  }
  var session: TeamSession?
  static var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "tw.geopix.procapture.team.v1",
      kSecAttrAccount as String: "gpx-owner",
    ]
  }
  static func load() throws -> Self {
    if DemoMode.launched { return TeamDemo.account }
    var q = query
    q[kSecReturnData as String] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &result)
    if status == errSecItemNotFound { return Self() }
    guard status == errSecSuccess, let bytes = result as? Data else {
      throw TeamError("Unlock Keychain and reopen Network.")
    }
    return try JSONDecoder().decode(Self.self, from: bytes)
  }
  func save() throws {
    if DemoMode.launched { return }
    let attrs =
      [
        kSecValueData as String: try JSONEncoder().encode(self),
        kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
      ] as [String: Any]
    var status = SecItemUpdate(Self.query as CFDictionary, attrs as CFDictionary)
    if status == errSecItemNotFound {
      status = SecItemAdd(Self.query.merging(attrs) { _, b in b } as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw TeamError("Cannot update Keychain.") }
  }
}

private final class TeamTLS: NSObject, URLSessionTaskDelegate {
  let pin: String
  init(_ pin: String) { self.pin = pin }
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
  func urlSession(
    _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    let space = challenge.protectionSpace
    guard space.host == "10.77.1.1",
      space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
      let trust = space.serverTrust,
      let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
      let leaf = chain.first,
      SHA256.hash(data: SecCertificateCopyData(leaf) as Data).map({ String(format: "%02x", $0) })
        .joined() == pin,
      SecTrustSetAnchorCertificates(trust, [leaf] as CFArray) == errSecSuccess,
      SecTrustEvaluateWithError(trust, nil)
    else {
      completionHandler(.cancelAuthenticationChallenge, nil)
      return
    }
    completionHandler(.useCredential, URLCredential(trust: trust))
  }
}

struct TeamHTTPS: TeamTransport {
  let account: TeamAccount
  func call(_ method: String, _ path: String, _ fields: TeamRow?) async throws -> [TeamRow] {
    guard CameraScanner.currentNetwork()?.subnet == "10.77.1", account.pin.count == 64,
      !account.password.isEmpty, let url = URL(string: "https://10.77.1.1/rest/" + path)
    else {
      throw TeamError("Join the owner area and enter the router fingerprint and API password.")
    }
    let config = URLSessionConfiguration.ephemeral
    config.allowsCellularAccess = false
    config.urlCredentialStorage = nil
    config.httpShouldSetCookies = false
    config.timeoutIntervalForResource = 12
    let session = URLSession(
      configuration: config, delegate: TeamTLS(account.pin), delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    var req = URLRequest(url: url)
    req.httpMethod = method
    req.setValue(
      "Basic " + Data(("gpx-api:" + account.password).utf8).base64EncodedString(),
      forHTTPHeaderField: "Authorization")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    if let fields { req.httpBody = try JSONEncoder().encode(fields) }
    let (data, response) = try await session.data(for: req)
    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200...299).contains(code) else {
      throw TeamError("Router HTTP \(code). Check API access and refresh.")
    }
    if data.isEmpty { return [] }
    let json = try JSONSerialization.jsonObject(with: data)
    let rows: [[String: Any]]
    if let list = json as? [[String: Any]] {
      rows = list
    } else if let row = json as? [String: Any] {
      rows = [row]
    } else {
      throw TeamError("Unexpected router response.")
    }
    return rows.map { row in row.compactMapValues { $0 as? String } }
  }
}

@MainActor @Observable final class TeamStation {
  var account = TeamAccount()
  var busy = false
  var ready = false
  var message = ""
  var counts: [String: Int] = [:]
  var confirmed = Set<UUID>()
  var locked = false
  private var loaded = false
  /// Reads the Keychain once, when Team is first shown.
  func load() {
    guard !loaded else { return }
    loaded = true
    do { account = try TeamAccount.load() } catch {
      locked = true
      message = error.localizedDescription
    }
  }
  var router: TeamRouter {
    TeamRouter(api: DemoMode.launched ? TeamDemo.router : TeamHTTPS(account: account))
  }
  func run(_ action: @escaping @MainActor () async throws -> Void) {
    guard !busy else { return }
    busy = true
    message = ""
    Task {
      defer { busy = false }
      do { try await action() } catch {
        message = error.localizedDescription
        ready = false
        confirmed.removeAll()
      }
    }
  }
  func refresh() async throws {
    let rows = try await router.inspect()
    let online = try await router.list("interface/wifi/registration-table")
    counts = Dictionary(grouping: online.compactMap { $0["vlan-id"] }, by: { $0 }).mapValues(
      \.count)
    confirmed = Set((account.session?.members ?? []).filter { router.matches($0, rows) }.map(\.id))
    try account.save()
    ready = true
    message = "Router checked • \(counts.values.reduce(0,+)) Wi-Fi clients"
  }
  func add(_ name: String) async throws {
    guard var s = account.session else { return }
    let rows = try await router.inspect()
    let m = try s.make(
      name, occupied: Set(rows.filter { $0["group"] == "gpx" }.compactMap { $0["vlan-id"] }))
    s.members.append(m)
    account.session = s
    try account.save()  // Commit intent before a potentially ambiguous network timeout.
    try await router.issue(m)
    try await refresh()
  }
  func remove(_ member: TeamMember) async throws {
    try await router.revoke(member)
    account.session?.members.removeAll { $0.id == member.id }
    try account.save()
    confirmed.remove(member.id)
  }
  func end() async throws {
    for m in account.session?.members ?? [] { try await remove(m) }
    account.session = nil
    try account.save()
    message = "Guest keys removed. Owner Wi-Fi stays active."
  }
}
