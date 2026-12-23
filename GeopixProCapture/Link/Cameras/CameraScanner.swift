import Foundation
import Network
import Observation
import Darwin

/// Finds cameras on the network the phone is on (iPhone hotspot, router or the box's WiFi) by asking
/// every address once: Canon answers CCAPI on port 8080, Sony accepts PTP-IP on port 15740.
/// Unicast only, so it needs no multicast entitlement; the Local Network permission covers it.
@MainActor
@Observable
final class CameraScanner {
    struct NetInfo: Equatable {
        let interface: String
        let address: String
        /// The phone itself is the access point (Personal Hotspot).
        let isHotspot: Bool
        /// The phone is on the Geopix box's own WiFi (192.168.4.x): too slow for live view.
        let isBoxWiFi: Bool

        var title: String {
            if isHotspot { return "Personal Hotspot · \(address)" }
            if isBoxWiFi { return "Box WiFi (GEOPIX) · \(address)" }
            return "WiFi · \(address)"
        }

        /// The camera is the access point (Sony Wi-Fi Direct, DIRECT-…).
        var isCameraWiFi: Bool { subnet == "192.168.122" }
        /// First three numbers of the address. A hint which network this is, never proof: iOS does
        /// not tell the app the WiFi name, and many routers use the same numbers.
        var subnet: String { address.split(separator: ".").prefix(3).joined(separator: ".") }
    }

    private(set) var found: [CameraEntry] = []
    private(set) var scanning = false
    private(set) var network: NetInfo?
    private(set) var lastScan: Date?
    @ObservationIgnored private var task: Task<Void, Never>?

    func scan() {
        task?.cancel()
        // Demo box (screenshots, App Review): two pretend cameras on a pretend hotspot.
        if ProcessInfo.processInfo.arguments.contains("-demo") {
            network = Self.currentNetwork()
            found = [CameraEntry(brand: CameraBrand.canon.rawValue, host: DemoMode.cameraHost(3), name: "Canon EOS R6 Mark III"),
                     CameraEntry(brand: CameraBrand.sony.rawValue, host: DemoMode.cameraHost(4), name: "ILCE-7M4")]
            scanning = false
            lastScan = Date()
            return
        }
        let interfaces = Self.interfaces()
        guard let pick = Self.pick(interfaces) else {
            network = nil
            scanning = false
            return
        }
        network = Self.info(pick)
        scanning = true
        let hosts = Self.hosts(addr: pick.addr, mask: pick.mask)
        CameraLog.add("Scan \(hosts.count) addresses on \(pick.name) \(Self.text(pick.addr))")
        task = Task { [weak self] in
            let results = await Self.probe(hosts)
            guard !Task.isCancelled, let self else { return }
            self.found = results.sorted { $0.host.compare($1.host, options: .numeric) == .orderedAscending }
            self.scanning = false
            self.lastScan = Date()
            CameraLog.add("Scan found \(results.count): \(results.map(\.detail).joined(separator: ", "))")
        }
    }

    nonisolated static func info(_ i: Interface) -> NetInfo {
        NetInfo(interface: i.name, address: text(i.addr), isHotspot: i.name.hasPrefix("bridge"),
                isBoxWiFi: (i.addr & 0xFFFF_FF00) == 0xC0A8_0400)
    }

    /// The network this phone is on, read from the phone itself: nothing is sent.
    nonisolated static func currentNetwork() -> NetInfo? {
        if DemoMode.launched {
            return DemoMode.homeNetwork
                ? NetInfo(interface: "en0", address: "192.168.31.95", isHotspot: false, isBoxWiFi: false)
                : NetInfo(interface: "bridge100", address: "172.20.10.1", isHotspot: true, isBoxWiFi: false)
        }
        return pick(interfaces()).map(info)
    }

    func stop() {
        task?.cancel()
        scanning = false
    }

    // MARK: Probing

    private nonisolated static func probe(_ hosts: [String]) async -> [CameraEntry] {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1.2
        config.allowsCellularAccess = false
        let session = URLSession(configuration: config)
        var results: [CameraEntry] = []
        var index = 0
        let batch = 48
        while index < hosts.count, !Task.isCancelled {
            let slice = hosts[index..<min(index + batch, hosts.count)]
            index += batch
            await withTaskGroup(of: CameraEntry?.self) { group in
                for host in slice {
                    group.addTask { await probe(host, session: session) }
                }
                for await entry in group {
                    if let entry { results.append(entry) }
                }
            }
        }
        session.invalidateAndCancel()
        return results
    }

    private nonisolated static func probe(_ host: String, session: URLSession) async -> CameraEntry? {
        if let name = await canonName(host, session: session) {
            return CameraEntry(brand: CameraBrand.canon.rawValue, host: host, name: name)
        }
        if await tcpOpen(host, port: 15740, timeout: 1.0) {
            return CameraEntry(brand: CameraBrand.sony.rawValue, host: host, name: "Sony camera")
        }
        return nil
    }

    private nonisolated static func canonName(_ host: String, session: URLSession) async -> String? {
        guard let url = URL(string: "http://\(host):8080/ccapi/ver100/deviceinformation"),
              let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return (json?["productname"] as? String) ?? "Canon camera"
    }

    private nonisolated static func tcpOpen(_ host: String, port: UInt16, timeout: Double) async -> Bool {
        guard let p = NWEndpoint.Port(rawValue: port) else { return false }
        return await withCheckedContinuation { continuation in
            let connection = NWConnection(host: NWEndpoint.Host(host), port: p, using: .tcp)
            let once = Once()
            let queue = DispatchQueue(label: "geopix.scan")
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.fire() { continuation.resume(returning: true) }
                    connection.cancel()
                case .failed, .waiting:
                    if once.fire() { continuation.resume(returning: false) }
                    connection.cancel()
                case .cancelled:
                    if once.fire() { continuation.resume(returning: false) }
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                if once.fire() { continuation.resume(returning: false) }
                connection.cancel()
            }
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func fire() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if done { return false }
            done = true
            return true
        }
    }

    // MARK: Sony without an IP

    enum SonySearch: Equatable {
        case host(String)
        case failed(String)
    }

    /// Where a Sony added without an IP is: its own address on its DIRECT-… WiFi, else the one camera
    /// that answers on this network.
    nonisolated static func findSony() async -> SonySearch {
        guard let net = pick(interfaces()) else {
            return .failed("This phone is not on WiFi. Join the camera's network, then tap Reconnect.")
        }
        if onWiFiDirect(net.addr) { return .host(SonyPTPTransport.defaultHost) }
        let all = hosts(addr: net.addr, mask: net.mask)
        CameraLog.add("Look for a Sony on \(net.name) \(text(net.addr))")
        var found: [String] = []
        for start in stride(from: 0, to: all.count, by: 48) where !Task.isCancelled {
            await withTaskGroup(of: String?.self) { group in
                for host in all[start..<min(start + 48, all.count)] {
                    group.addTask { await tcpOpen(host, port: PTPIP.port, timeout: 1.0) ? host : nil }
                }
                for await host in group { if let host { found.append(host) } }
            }
        }
        CameraLog.add("Sony found at: \(found.isEmpty ? "none" : found.joined(separator: ", "))")
        return choose(found)
    }

    nonisolated static func onWiFiDirect(_ addr: UInt32) -> Bool { addr & 0xFFFF_FF00 == 0xC0A8_7A00 }

    nonisolated static func choose(_ found: [String]) -> SonySearch {
        switch found.count {
        case 1: return .host(found[0])
        case 0: return .failed("No Sony camera answered on this WiFi. Turn on Remote Shooting on the camera and check it is on the same network.")
        default: return .failed("\(found.count) cameras answered on this WiFi. Pick yours in the camera list.")
        }
    }

    // MARK: Interfaces

    struct Interface { let name: String; let addr: UInt32; let mask: UInt32 }

    /// IPv4 addresses of the phone's network interfaces (host byte order).
    nonisolated static func interfaces() -> [Interface] {
        var list: [Interface] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = pointer.pointee
            guard let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET), let nm = ifa.ifa_netmask else { continue }
            let addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let mask = nm.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            list.append(Interface(name: String(cString: ifa.ifa_name), addr: addr, mask: mask))
        }
        return list
    }

    /// Personal Hotspot (bridge…) first, then WiFi (en0).
    nonisolated static func pick(_ list: [Interface]) -> Interface? {
        list.first { $0.name.hasPrefix("bridge") } ?? list.first { $0.name == "en0" }
    }

    /// Every other address in the subnet; wider subnets are cut to the /24 around the phone.
    nonisolated static func hosts(addr: UInt32, mask: UInt32) -> [String] {
        let m: UInt32 = mask == 0xFFFF_FFFF ? 0xFFFF_FF00 : max(mask, 0xFFFF_FF00)
        let net = addr & m
        let broadcast = net | ~m
        guard broadcast > net + 1 else { return [] }
        return (net + 1 ..< broadcast).filter { $0 != addr }.map { text($0) }
    }

    nonisolated static func text(_ a: UInt32) -> String {
        "\(a >> 24 & 0xFF).\(a >> 16 & 0xFF).\(a >> 8 & 0xFF).\(a & 0xFF)"
    }
}
