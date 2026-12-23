import Foundation
import Network
import Observation

/// A WiFi the user named. Holds no password and no WiFi name read from iOS.
struct SavedNetwork: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    /// First three numbers of the phone's address there (see `NetInfo.subnet`).
    var subnet: String
    var autoConnect = true

    var title: String { name.isEmpty ? "WiFi \(subnet).x" : name }
}

/// The network this iPhone and its cameras are on, and what the user chose for it. Independent of the
/// box, which stays on Bluetooth.
@MainActor
@Observable
final class NetworkBook {
    static let shared = NetworkBook()

    enum Kind { case none, wifi, hotspot, camera, box }

    private(set) var current: CameraScanner.NetInfo?
    private(set) var saved: [SavedNetwork] = []

    private static let key = "network.saved"
    /// nil in the demo: nothing is stored.
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private var monitor: NWPathMonitor?

    init(defaults: UserDefaults? = DemoMode.launched ? nil : .standard, current: CameraScanner.NetInfo? = nil) {
        self.defaults = defaults
        self.current = current
        if let data = defaults?.data(forKey: Self.key),
           let list = try? JSONDecoder().decode([SavedNetwork].self, from: data) {
            saved = list
        } else if DemoMode.homeNetwork {
            saved = [SavedNetwork(name: "Home", subnet: "192.168.31"), SavedNetwork(name: "Studio", subnet: "192.168.1")]
        }
    }

    /// Follows WiFi changes from the first screen that shows them; reads the phone only.
    func watch() {
        refresh()
        guard monitor == nil else { return }
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] _ in Task { @MainActor in self?.refresh() } }
        m.start(queue: DispatchQueue(label: "geopix.network"))
        monitor = m
    }

    func refresh() {
        let now = CameraScanner.currentNetwork()
        if now != current { current = now }
    }

    var kind: Kind {
        guard let current else { return .none }
        if current.isHotspot { return .hotspot }
        if current.isBoxWiFi { return .box }
        return current.isCameraWiFi ? .camera : .wifi
    }

    var entry: SavedNetwork? { current.flatMap { net in saved.first { $0.subnet == net.subnet } } }

    var title: String {
        switch kind {
        case .none: return "Not on WiFi"
        case .hotspot: return "iPhone hotspot"
        case .box: return "Box WiFi"
        case .camera: return "Camera's own WiFi"
        case .wifi: return entry.map { $0.name.isEmpty ? "WiFi" : $0.name } ?? "WiFi"
        }
    }

    /// Cameras used before may link by themselves here. On unless the user turned it off.
    var autoConnect: Bool { entry?.autoConnect ?? true }

    func rename(_ name: String) {
        update { $0.name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(32)) }
    }

    func setAutoConnect(_ on: Bool) { update { $0.autoConnect = on } }

    func forget(_ network: SavedNetwork) {
        saved.removeAll { $0.id == network.id }
        store()
    }

    private func update(_ change: (inout SavedNetwork) -> Void) {
        guard let current else { return }
        if let i = saved.firstIndex(where: { $0.subnet == current.subnet }) {
            change(&saved[i])
        } else {
            var new = SavedNetwork(name: "", subnet: current.subnet)
            change(&new)
            saved.append(new)
        }
        store()
    }

    private func store() {
        guard let defaults, let data = try? JSONEncoder().encode(saved) else { return }
        defaults.set(data, forKey: Self.key)
    }
}
