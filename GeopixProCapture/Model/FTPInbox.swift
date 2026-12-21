import SwiftUI
import ImageIO
import UserNotifications

/// The Wi-Fi inbox: an FTP server the camera's own "FTP Transfer" sends to. The person picks the
/// shots on the camera (for example Protect + "Only Protected Img."), so everything that arrives is
/// saved in Media, RAW included, paired with its JPEG by file name.
/// iOS stops it when the app goes to the background; it starts again when the app comes back.
@MainActor
@Observable
final class FTPInbox {
    static let shared = FTPInbox(library: .shared)

    enum State: Equatable {
        case off, starting, waiting
        case connected(String)
        case failed(String)
    }

    struct Item: Identifiable, Equatable {
        enum Status: Equatable { case added, duplicate, failed }
        let id = UUID()
        var name: String
        var bytes: Int64
        var status: Status
    }

    struct Incoming: Equatable {
        var name: String
        var bytes: Int64
        var bytesPerSecond: Double
        var started: Date
    }

    struct Address: Identifiable, Equatable {
        var label: String
        var ip: String
        var id: String { ip }
    }

    private(set) var state: State = .off
    private(set) var incoming: Incoming?
    private(set) var received: [Item] = []
    private(set) var addresses: [Address] = []
    private(set) var port: UInt16 = FTPInbox.defaultPort
    let user = "geopix"
    private(set) var password: String
    var isOn: Bool { state != .off }
    /// The app went to the background while the inbox was on: the camera saw the link fail and
    /// keeps those files as "failed" until they are sent again.
    private(set) var pausedWhileAway = false
    var addedCount: Int { received.filter { $0.status == .added }.count }

    static let defaultPort: UInt16 = 2121
    @ObservationIgnored private let library: MediaLibrary
    @ObservationIgnored private var server: FTPServer?
    @ObservationIgnored private var keptAwake = false
    @ObservationIgnored private var background: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var pauseTask: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var resumeOnActive = false

    init(library: MediaLibrary) {
        self.library = library
        if let saved = UserDefaults.standard.string(forKey: "ftpPassword"), saved.count >= 4 {
            password = saved
        } else {
            password = Self.makePassword()
            UserDefaults.standard.set(password, forKey: "ftpPassword")
        }
        if DemoMode.launched, UserDefaults.standard.bool(forKey: "demoInbox") { fillDemo() }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appBecameActive() }
        })
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appEnteredBackground() }
        })
    }

    static func makePassword() -> String { String(format: "%06d", Int.random(in: 0...999_999)) }

    // MARK: On / off

    func start() {
        guard server == nil else { return }
        let folder = library.folder.appendingPathComponent(".inbox", isDirectory: true)
        // Half-received files from a run iOS ended are never complete: drop them.
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasSuffix(".partial") {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        let s = FTPServer(port: Self.defaultPort, user: user, password: password, folder: folder)
        s.onEvent = { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
        server = s
        state = .starting
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        refreshAddresses()
        s.start()
        keepAwake(true)
    }

    func stop() {
        server?.stop()
        server = nil
        state = .off
        pausedWhileAway = false
        resumeOnActive = false
        incoming = nil
        keepAwake(false)
        endBackground()
    }

    func newPassword() {
        password = Self.makePassword()
        UserDefaults.standard.set(password, forKey: "ftpPassword")
        if server != nil {
            stop()
            start()
        }
    }

    private func appBecameActive() {
        refreshAddresses()
        endPause()
        // Only after a real pause: Control Center or a notification banner also fire this, and
        // restarting then would cut the camera off mid-transfer.
        if resumeOnActive {
            pausedWhileAway = true
            resumeOnActive = false
            server?.stop()
            server = nil
            start()
        }
    }

    /// iOS suspends the app a few seconds after it leaves the screen, and a suspended app can't
    /// answer the camera. Let a file in progress finish (iOS gives ~30 s), then close the link
    /// cleanly and tell the person, rather than leave the camera talking to a frozen app.
    private func appEnteredBackground() {
        guard server != nil, !DemoMode.launched else { return }
        pauseTask = UIApplication.shared.beginBackgroundTask(withName: "Wi-Fi inbox pause") { [weak self] in
            MainActor.assumeIsolated { self?.pauseForBackground() }
        }
        let note = UNMutableNotificationContent()
        note.title = "Wi-Fi Inbox paused"
        note.body = "Open Geopix to keep receiving photos. Shots the camera marks as failed can be sent again."
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "ftp-paused", content: note, trigger: nil))
        Task { @MainActor [weak self] in
            for _ in 0..<50 {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, UIApplication.shared.applicationState == .background else { return }
                if self.incoming == nil { break }
            }
            guard let self, UIApplication.shared.applicationState == .background else { return }
            self.pauseForBackground()
        }
    }

    private func pauseForBackground() {
        if server != nil {
            server?.stop()
            server = nil
            incoming = nil
            resumeOnActive = true
        }
        endBackground()
        endPause()
    }

    private func endPause() {
        guard pauseTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(pauseTask)
        pauseTask = .invalid
    }

    // MARK: Events

    private func handle(_ event: FTPServer.Event) {
        switch event {
        case .ready(let p):
            port = p
            if case .connected = state {} else { state = .waiting }
        case .failed(let message):
            state = .failed(message)
            server?.stop()
            server = nil
            keepAwake(false)
        case .client(let address):
            state = .connected(address)
        case .clientGone:
            if server != nil { state = .waiting }
            incoming = nil
            endBackground()
        case .loginRefused:
            state = .failed("The camera used a wrong user name or password. Check User Info Settings on the camera.")
        case .receiving(let name, let bytes):
            beginBackground()
            if var i = incoming, i.name == name {
                let elapsed = max(Date().timeIntervalSince(i.started), 0.25)
                i.bytes = bytes
                i.bytesPerSecond = Double(bytes) / elapsed
                incoming = i
            } else {
                incoming = Incoming(name: name, bytes: bytes, bytesPerSecond: 0, started: Date())
            }
        case .received(let url, let name, let bytes):
            incoming = nil
            pausedWhileAway = false
            Task { await accept(fileAt: url, name: name, bytes: bytes) }
        case .receiveFailed(let name):
            incoming = nil
            received.insert(Item(name: name, bytes: 0, status: .failed), at: 0)
            endBackground()
        }
    }

    /// Moves a received file into the library, under the camera model its EXIF names.
    func accept(fileAt url: URL, name: String, bytes: Int64) async {
        let camera = await Task.detached(priority: .utility) { Self.cameraName(url) }.value ?? "Wi-Fi inbox"
        let item: Item
        do {
            let shot = try await library.add(fileAt: url, name: name, camera: camera, source: .ftp, expectedBytes: bytes)
            item = Item(name: name, bytes: bytes, status: shot == nil ? .duplicate : .added)
        } catch {
            CameraLog.add("Wi-Fi inbox \(name): \(error.localizedDescription)")
            item = Item(name: name, bytes: bytes, status: .failed)
        }
        received.insert(item, at: 0)
        if received.count > 300 { received.removeLast(received.count - 300) }
        // The next file may already be arriving: keep its background time.
        if incoming == nil { endBackground() }
    }

    /// "Sony ILCE-7M4" from the file's EXIF (JPEG, HEIF and the RAW formats ImageIO reads), named
    /// like Live View names the camera, so its shots share one group and pair by file name.
    nonisolated static func cameraName(_ url: URL) -> String? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
              let model = (tiff[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !model.isEmpty else { return nil }
        return displayName(make: tiff[kCGImagePropertyTIFFMake] as? String, model: model)
    }

    /// ("SONY", "ILCE-7M4") → "Sony ILCE-7M4"; ("Canon", "Canon EOS R6m2") → "Canon EOS R6m2".
    nonisolated static func displayName(make: String?, model: String) -> String {
        guard let word = make?.split(separator: " ").first, !word.isEmpty else { return model }
        let brand = word.prefix(1).uppercased() + word.dropFirst().lowercased()
        return model.lowercased().contains(brand.lowercased()) ? model : "\(brand) \(model)"
    }

    // MARK: Addresses

    func refreshAddresses() {
        if DemoMode.launched, UserDefaults.standard.bool(forKey: "demoInbox") { return }
        addresses = Self.localAddresses()
    }

    /// IPv4 addresses the camera can reach: Wi-Fi (en0) and Personal Hotspot (bridge100).
    nonisolated static func localAddresses() -> [Address] {
        var out: [Address] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  (Int32(ifa.ifa_flags) & IFF_UP) != 0, (Int32(ifa.ifa_flags) & IFF_LOOPBACK) == 0 else { continue }
            let name = String(cString: ifa.ifa_name)
            let label: String
            if name.hasPrefix("bridge") { label = "Personal Hotspot" }
            else if name == "en0" { label = "Wi-Fi" }
            else if name.hasPrefix("en") { label = "Network (\(name))" }
            else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            if ip.hasPrefix("169.254.") { continue }
            out.append(Address(label: label, ip: ip))
        }
        // Hotspot first: it is the usual way in the field.
        return out.sorted { ($0.label == "Personal Hotspot" ? 0 : 1, $0.ip) < ($1.label == "Personal Hotspot" ? 0 : 1, $1.ip) }
    }

    // MARK: Keeping the app awake

    private func keepAwake(_ on: Bool) {
        guard on != keptAwake else { return }
        keptAwake = on
        UIApplication.shared.isIdleTimerDisabled = on
    }

    /// A transfer that is running when the person leaves the app gets the time iOS allows to finish.
    private func beginBackground() {
        guard background == .invalid else { return }
        background = UIApplication.shared.beginBackgroundTask(withName: "Wi-Fi inbox") { [weak self] in
            MainActor.assumeIsolated { self?.endBackground() }
        }
    }

    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    // MARK: Demo

    private func fillDemo() {
        state = .connected("172.20.10.3")
        password = "482915"
        addresses = [Address(label: "Personal Hotspot", ip: "172.20.10.1"), Address(label: "Wi-Fi", ip: "192.168.1.23")]
        incoming = Incoming(name: "DSC01297.ARW", bytes: 21_800_000, bytesPerSecond: 6_400_000, started: Date())
        received = [
            Item(name: "DSC01296.JPG", bytes: 11_400_000, status: .added),
            Item(name: "DSC01296.ARW", bytes: 34_100_000, status: .added),
            Item(name: "DSC01291.JPG", bytes: 10_900_000, status: .added),
            Item(name: "DSC01291.ARW", bytes: 33_800_000, status: .added),
            Item(name: "DSC01288.ARW", bytes: 33_900_000, status: .duplicate),
        ]
    }
}
