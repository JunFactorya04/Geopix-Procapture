import Foundation
import Network
import Observation

/// Finds boxes on the user's router with Bonjour (`_geopix._tcp`, BLE_HANDOFF.md §4).
@MainActor
@Observable
final class LANBrowser {
    struct Box: Identifiable, Equatable {
        var id: String { name }
        let name: String
        let label: String
        let url: URL
    }

    static let serviceType = "_geopix._tcp"

    private(set) var boxes: [Box] = []
    @ObservationIgnored private var browser: NWBrowser?

    func start() {
        guard browser == nil else { return }
        let params = NWParameters()
        params.includePeerToPeer = false
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil), using: params)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap(Self.box(from:))
            MainActor.assumeIsolated { self?.boxes = found.sorted { $0.label < $1.label } }
        }
        b.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                MainActor.assumeIsolated {
                    self?.browser?.cancel()
                    self?.browser = nil
                }
            }
        }
        b.start(queue: .main)
        browser = b
    }

    func stop() {
        browser?.cancel()
        browser = nil
        boxes = []
    }

    /// The box with this label, or the only one when the label is not known yet.
    func box(label: String?) -> Box? {
        if let label, !label.isEmpty, let match = boxes.first(where: { $0.label == label }) { return match }
        return boxes.count == 1 ? boxes[0] : nil
    }

    nonisolated private static func box(from result: NWBrowser.Result) -> Box? {
        guard case let .service(name, _, _, _) = result.endpoint else { return nil }
        var txt: [String: String] = [:]
        if case let .bonjour(record) = result.metadata { txt = record.dictionary }
        let label = txt["label"] ?? String(name.split(separator: "-").last ?? "")
        let host = txt["host"] ?? "geopix-\(label.lowercased())"
        let path = txt["path"] ?? "/ws"
        guard let url = URL(string: "ws://\(host).local\(path)") else { return nil }
        return Box(name: txt["name"] ?? name, label: label, url: url)
    }
}
