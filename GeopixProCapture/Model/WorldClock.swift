import CoreLocation
import Network
import Observation

/// The real time (internet time servers, else the iPhone's clock) and the place the phone is in with its time zone.
@MainActor
@Observable
final class WorldClock: NSObject {
    static let shared = WorldClock()

    // MARK: Time

    /// Real time at one moment. It goes on with the phone's own counter, so a changed iPhone clock does not matter.
    private struct Anchor {
        var utc: Date
        var at: ContinuousClock.Instant
    }
    private var anchor: Anchor?
    @ObservationIgnored private var asking: Task<Void, Never>?
    @ObservationIgnored private var askedAt = Date.distantPast
    @ObservationIgnored private var placeDeadline = Date.distantPast

    nonisolated static let servers = ["time.apple.com", "time.google.com"]

    var now: Date {
        guard let anchor else { return Date() }
        return anchor.utc.addingTimeInterval((ContinuousClock.now - anchor.at).seconds)
    }

    /// An answer is still expected; it never takes longer than a few seconds.
    var isSettling: Bool { asking != nil || Date() < placeDeadline }

    /// App on screen, or a camera connects: ask again when the last answer is old.
    func refresh() {
        guard !DemoMode.launched else { return }
        refreshPlace()
        let age = anchor.map { (ContinuousClock.now - $0.at).seconds } ?? .infinity
        guard asking == nil, age > 3600, Date().timeIntervalSince(askedAt) > 30 else { return }
        askedAt = Date()
        asking = Task {
            for server in Self.servers {
                guard let answer = await NTP.ask(server) else { continue }
                CameraLog.add(String(format: "Time server %@: iPhone clock %+.2f s", server,
                                     Date().timeIntervalSince(answer.utc) - (ContinuousClock.now - answer.at).seconds))
                anchor = Anchor(utc: answer.utc, at: answer.at)
                break
            }
            if anchor == nil { CameraLog.add("Time server: no answer, using the iPhone clock") }
            asking = nil
        }
    }

    // MARK: Place

    struct Place: Codable, Equatable {
        var name: String
        var zone: String?
        var latitude: Double
        var longitude: Double

        func distance(_ other: CLLocation) -> Double {
            CLLocation(latitude: latitude, longitude: longitude).distance(from: other)
        }
    }

    enum Access { case unasked, allowed, denied }
    private(set) var access: Access = .unasked
    private(set) var place: Place?
    @ObservationIgnored private var fixedAt = Date.distantPast
    @ObservationIgnored private let manager = CLLocationManager()
    private static let placeKey = "clock.place"
    /// A place looked up before is good for a new position this near; the lookup needs the internet.
    nonisolated static let near = 20_000.0

    /// The place's own time zone; without a fresh place, the iPhone's.
    var zone: TimeZone {
        if let id = place?.zone, let zone = TimeZone(identifier: id), Date().timeIntervalSince(fixedAt) < 6 * 3600 { return zone }
        return .autoupdatingCurrent
    }

    override init() {
        super.init()
        guard !DemoMode.launched else {
            access = .allowed
            place = Place(name: "Taipei, Taiwan", zone: "Asia/Taipei", latitude: 25.03, longitude: 121.56)
            fixedAt = .distantFuture
            return
        }
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        readAccess()
    }

    /// The Device page is the first screen that shows the place: iOS asks there, once.
    func askForPlace() {
        guard access == .unasked, !DemoMode.launched else { return }
        manager.requestWhenInUseAuthorization()
    }

    private func readAccess() {
        switch manager.authorizationStatus {
        case .notDetermined: access = .unasked
        case .authorizedAlways, .authorizedWhenInUse: access = .allowed
        default: access = .denied
        }
    }

    private func refreshPlace() {
        guard access == .allowed, Date().timeIntervalSince(fixedAt) > 15 * 60, Date() > placeDeadline else { return }
        placeDeadline = Date().addingTimeInterval(8)
        manager.requestLocation()
    }

    private func located(_ location: CLLocation) async {
        if let known = Self.saved(near: location) {
            settle(known)
            return
        }
        let mark = try? await CLGeocoder().reverseGeocodeLocation(location, preferredLocale: Locale(identifier: "en_US")).first
        let at = location.coordinate
        guard let mark else {
            // No internet: the position alone, and the iPhone's time zone.
            settle(Place(name: Self.degrees(at.latitude, at.longitude), zone: nil, latitude: at.latitude, longitude: at.longitude), keep: false)
            fixedAt = Date().addingTimeInterval(-14 * 60) // ask again soon
            return
        }
        var parts: [String] = []
        for part in [mark.locality ?? mark.administrativeArea, mark.country] { if let part, !parts.contains(part) { parts.append(part) } }
        settle(Place(name: parts.isEmpty ? Self.degrees(at.latitude, at.longitude) : parts.joined(separator: ", "),
                     zone: mark.timeZone?.identifier, latitude: at.latitude, longitude: at.longitude))
    }

    private func settle(_ new: Place, keep: Bool = true) {
        place = new
        fixedAt = Date()
        placeDeadline = .distantPast
        if keep, let data = try? JSONEncoder().encode(new) { UserDefaults.standard.set(data, forKey: Self.placeKey) }
    }

    private static func saved(near location: CLLocation) -> Place? {
        guard let data = UserDefaults.standard.data(forKey: placeKey), let place = try? JSONDecoder().decode(Place.self, from: data),
              place.distance(location) < near else { return nil }
        return place
    }

    nonisolated static func degrees(_ latitude: Double, _ longitude: Double) -> String {
        String(format: "%.2f° %@, %.2f° %@", abs(latitude), latitude < 0 ? "S" : "N", abs(longitude), longitude < 0 ? "W" : "E")
    }

    /// "UTC+8", "UTC+5:30"
    nonisolated static func utcText(_ seconds: Int) -> String {
        let minutes = abs(seconds) / 60
        return "UTC" + (seconds < 0 ? "-" : "+") + "\(minutes / 60)" + (minutes % 60 == 0 ? "" : String(format: ":%02d", minutes % 60))
    }
}

extension WorldClock: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            readAccess()
            refreshPlace()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        Task { @MainActor in await located(location) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            CameraLog.add("Location: \(error.localizedDescription)")
            placeDeadline = .distantPast
            fixedAt = max(fixedAt, Date().addingTimeInterval(-14 * 60))
        }
    }
}

extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}

// MARK: - Time servers

/// Network Time Protocol (RFC 5905), the simple client side.
enum NTP {
    /// Seconds from 1900 to 1970.
    static let era = 2_208_988_800.0

    /// `cookie` comes back in the answer, so an answer to another question is not taken for ours.
    static func request(cookie: UInt64) -> Data {
        var d = Data(count: 40)
        d[0] = 0x23 // version 4, client
        withUnsafeBytes(of: cookie.bigEndian) { d.append(contentsOf: $0) }
        return d
    }

    /// The server's time in the middle of its work, or nil for an answer that cannot be used.
    static func parse(_ data: Data, cookie: UInt64) -> Date? {
        let b = [UInt8](data)
        guard b.count >= 48, b[0] & 7 == 4, b[0] >> 6 != 3, (1...15).contains(b[1]), number(b, 24) == cookie else { return nil }
        let received = number(b, 32), sent = number(b, 40)
        guard sent != 0, sent >= received else { return nil }
        return date(received + (sent - received) / 2)
    }

    private static func number(_ b: [UInt8], _ at: Int) -> UInt64 { b[at..<at + 8].reduce(0) { $0 << 8 | UInt64($1) } }

    /// The 32-bit seconds start over in 2036: small numbers belong to the time after it.
    static func date(_ stamp: UInt64) -> Date {
        let seconds = Double(stamp >> 32) + (stamp >> 63 == 0 ? 4_294_967_296 : 0)
        return Date(timeIntervalSince1970: seconds - era + Double(stamp & 0xFFFF_FFFF) / 4_294_967_296)
    }

    struct Answer {
        var utc: Date
        var at: ContinuousClock.Instant
        var trip: Double
    }

    /// Three questions; the quickest answer is the most exact one.
    static func ask(_ server: String) async -> Answer? {
        var best: Answer?
        for _ in 0..<3 {
            guard let answer = try? await withTimeout(1.5, "time server", { try await once(server) }) else {
                if best == nil { return nil }
                continue
            }
            if answer.trip < best?.trip ?? 1 { best = answer }
        }
        return best
    }

    private static func once(_ server: String) async throws -> Answer {
        let link = NWConnection(host: NWEndpoint.Host(server), port: 123, using: .udp)
        return try await withTaskCancellationHandler {
            defer { link.cancel() }
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let once = OnceFlag()
                link.stateUpdateHandler = { state in
                    switch state {
                    case .ready: if once.claim() { cont.resume() }
                    case .failed(let error): if once.claim() { cont.resume(throwing: error) }
                    case .cancelled: if once.claim() { cont.resume(throwing: CancellationError()) }
                    default: break // .waiting: no network yet, the time limit ends it
                    }
                }
                link.start(queue: .global(qos: .userInitiated))
            }
            let cookie = UInt64.random(in: 1...UInt64.max)
            let start = ContinuousClock.now
            link.send(content: request(cookie: cookie), completion: .idempotent)
            let (data, end): (Data, ContinuousClock.Instant) = try await withCheckedThrowingContinuation { cont in
                link.receiveMessage { data, _, _, error in
                    if let data { cont.resume(returning: (data, .now)) } else { cont.resume(throwing: error ?? NWError.posix(.ENODATA)) }
                }
            }
            guard let utc = parse(data, cookie: cookie) else { throw NWError.posix(.EBADMSG) }
            let trip = end - start
            return Answer(utc: utc, at: start + trip / 2, trip: trip.seconds)
        } onCancel: {
            link.cancel()
        }
    }
}
