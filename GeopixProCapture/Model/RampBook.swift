import Foundation
import Observation

/// The tuning of each mode and the shoots it is learned from. Stays on the iPhone.
@MainActor
@Observable
final class RampBook {
    static let shared = RampBook(root: DemoMode.launched ? nil : URL.applicationSupportDirectory.appendingPathComponent("ramp", isDirectory: true))

    /// Newest first.
    private(set) var shoots: [RampShoot] = []
    private(set) var tunings: [RampShoot.Kind: ExposureRamp.Tuning] = [:]
    /// Ramps that are on, by camera: what they need to go on after the app was closed.
    @ObservationIgnored private(set) var running: [String: AutoRamp.Saved] = [:]
    /// nil = memory only (demo).
    private let root: URL?
    private let writer = DispatchQueue(label: "GeoPix.RampBook", qos: .utility)

    static let kept = 30
    /// Fewer photos are a test, not a shoot.
    static let fewest = 20

    init(root: URL?) {
        self.root = root
        guard let root else {
            if DemoMode.launched { shoots = Self.demoShoots() }
            return
        }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let decoder = JSONDecoder()
        if let data = try? Data(contentsOf: root.appendingPathComponent("tuning.json")),
           let saved = try? decoder.decode([String: ExposureRamp.Tuning].self, from: data) {
            for (key, tuning) in saved {
                if let kind = RampShoot.Kind(rawValue: key) { tunings[kind] = tuning }
            }
        }
        if let data = try? Data(contentsOf: root.appendingPathComponent("running.json")) {
            running = (try? decoder.decode([String: AutoRamp.Saved].self, from: data)) ?? [:]
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        shoots = files.filter { $0.lastPathComponent.hasPrefix("shoot-") }
            .compactMap { try? decoder.decode(RampShoot.self, from: Data(contentsOf: $0)) }
            .sorted { $0.started > $1.started }
    }

    func tuning(_ kind: RampShoot.Kind) -> ExposureRamp.Tuning { tunings[kind] ?? .init() }

    func set(_ tuning: ExposureRamp.Tuning, for kind: RampShoot.Kind) {
        tunings[kind] = tuning == .init() ? nil : tuning
        guard let root else { return }
        let saved = Dictionary(uniqueKeysWithValues: tunings.map { ($0.key.rawValue, $0.value) })
        try? JSONEncoder().encode(saved).write(to: root.appendingPathComponent("tuning.json"), options: .atomic)
    }

    func shoots(_ kind: RampShoot.Kind) -> [RampShoot] { shoots.filter { $0.kind == kind } }

    /// Also called now and then during a shoot: the app may be closed before its end.
    func keep(_ shoot: RampShoot) {
        guard shoot.samples.count >= Self.fewest else { return }
        if let i = shoots.firstIndex(where: { $0.id == shoot.id }) { shoots[i] = shoot } else { shoots.insert(shoot, at: 0) }
        let old = shoots.dropFirst(Self.kept)
        shoots.removeLast(old.count)
        guard let root else { return }
        let gone = old.map { Self.file(root, $0) }, file = Self.file(root, shoot)
        writer.async {
            for url in gone { try? FileManager.default.removeItem(at: url) }
            try? JSONEncoder().encode(shoot).write(to: file, options: .atomic)
        }
    }

    /// nil = that camera's ramp was turned off.
    func remember(_ saved: AutoRamp.Saved?, camera: String) {
        guard saved != nil || running[camera] != nil else { return }
        running[camera] = saved
        guard let root else { return }
        try? JSONEncoder().encode(running).write(to: root.appendingPathComponent("running.json"), options: .atomic)
    }

    private static func file(_ root: URL, _ shoot: RampShoot) -> URL {
        root.appendingPathComponent("shoot-\(shoot.id.uuidString).json")
    }

    // MARK: Demo

    /// Made-up sunsets with passing clouds.
    static func demoShoots() -> [RampShoot] {
        let isos: [Double] = [100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250, 1600, 2000, 2500, 3200]
        let shutters = (-24...8).map { pow(2, Double($0) / 3) }
        return RampShoot.Kind.allCases.flatMap { kind in
            (0..<3).map { n -> RampShoot in
                let bulb = kind != .timelapse, interval = bulb ? 15.0 : 5.0
                var shoot = RampShoot(kind: kind, started: Date().addingTimeInterval(-86400 * Double(n + 1)), interval: interval,
                                      maxISO: 3200, shutters: shutters, isos: isos, tuning: .init())
                shoot.samples = (0..<400).map { i in
                    let x = Double(i) / 400
                    let sun: Double = (bulb ? 4.0 : 9.0) / (1 + exp((x - 0.5) * 10))
                    let clouds: Double = 0.35 * sin(Double(i) * (0.5 + 0.1 * Double(n)))
                    // The camera followed, in steps of 1/3 and a little behind.
                    let behind = max(i - 8, 0)
                    let gone: Double = (bulb ? 4.0 : 9.0) * (1 - 1 / (1 + exp((Double(behind) / 400 - 0.5) * 10)))
                    let followed = (gone * 0.9 * 3).rounded(.down) / 3
                    let time = bulb ? [6.0, 4, 9, 5, 13][i % 5] : pow(2, followed - 7)
                    let level: Double = sun + clouds - (bulb ? 9 : 5) + (bulb ? log2(time) : -5) + followed
                    return .init(t: Double(i) * interval, level: level, clipped: 0.002, shutter: time, iso: bulb ? 100 * pow(2, followed) : 100, live: nil,
                                 ev: n == 0 && x > 0.6 ? 2.0 / 3 : 0)
                }
                return shoot
            }
        }
    }
}
