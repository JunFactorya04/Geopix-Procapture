import Foundation

/// Camera settings that go with a timelapse preset. The connected camera gets the nearest values it offers.
struct CameraRecipe: Equatable {
    enum Shutter: Equatable {
        /// The camera meters each frame (mode A).
        case auto
        case seconds(Double)
        /// The box holds the shutter.
        case bulb
    }

    var shutter: Shutter
    var aperture: Double
    var iso: Double
    var ev: Double = 0

    var mode: String { shutter == .auto ? "A" : "M" }

    // MARK: Matching the camera's own lists (Sony, Canon USB and Canon CCAPI spell values differently)

    /// "1/125", `30"`, `0"5`, `2.5"` → seconds.
    static func seconds(_ text: String) -> Double? {
        if text.hasPrefix("1/") { return Double(text.dropFirst(2)).flatMap { $0 > 0 ? 1 / $0 : nil } }
        guard text.contains("\"") else { return nil }
        let parts = text.split(separator: "\"", omittingEmptySubsequences: true)
        return Double(parts.joined(separator: "."))
    }

    /// "f/2.8" (app, Sony) or "f2.8" (Canon CCAPI).
    static func fNumber(_ text: String) -> Double? {
        guard text.lowercased().hasPrefix("f") else { return nil }
        return Double(text.dropFirst().drop { $0 == "/" })
    }

    /// "-0.7", "±0" or Canon CCAPI's "-0_2/3".
    static func stops(_ text: String) -> Double? {
        if text.hasPrefix("±") { return 0 }
        guard let slash = text.firstIndex(of: "/") else { return Double(text) }
        let negative = text.hasPrefix("-")
        let body = text.drop { $0 == "-" || $0 == "+" }
        let pieces = body.split { $0 == "_" || $0 == " " }
        guard let last = pieces.last, let den = Double(text[text.index(after: slash)...]), den > 0,
              let num = Double(last.prefix { $0 != "/" }) else { return nil }
        let whole = pieces.count > 1 ? Double(pieces[0]) ?? 0 : 0
        return (negative ? -1 : 1) * (whole + num / den)
    }

    /// Index of the option nearest to `target`; exposure values are compared in stops.
    static func nearest(_ target: Double, in options: [String], logarithmic: Bool = true,
                        _ parse: (String) -> Double?) -> Int? {
        options.indices
            .compactMap { i -> (Int, Double)? in
                guard let v = parse(options[i]) else { return nil }
                if logarithmic { return v > 0 && target > 0 ? (i, abs(log2(v / target))) : nil }
                return (i, abs(v - target))
            }
            .min { $0.1 < $1.1 }?.0
    }

    static func isBulb(_ text: String) -> Bool { text.lowercased() == "bulb" }

    static func isMode(_ text: String, _ mode: String) -> Bool {
        let t = text.lowercased()
        return t == mode.lowercased() || (mode == "A" && t == "av")
    }

    func index(for setting: CameraModel.Setting, in options: [String]) -> Int? {
        switch setting {
        case .mode: return options.firstIndex { Self.isMode($0, mode) }
        case .shutter:
            switch shutter {
            case .auto: return nil
            case .bulb: return options.firstIndex(where: Self.isBulb)
            case .seconds(let s): return Self.nearest(s, in: options, Self.seconds)
            }
        case .aperture: return Self.nearest(aperture, in: options, Self.fNumber)
        case .iso: return Self.nearest(iso, in: options) { Double($0) }
        case .ev: return Self.nearest(ev, in: options, logarithmic: false, Self.stops)
        case .wb: return options.firstIndex { $0.lowercased() == "daylight" }
        case .drive: return options.firstIndex { $0.lowercased() == "single" }
        }
    }

    /// What to set by hand when the camera does not take it from the app.
    func byHand(_ setting: CameraModel.Setting) -> String {
        switch setting {
        case .mode: return "mode \(mode)"
        case .shutter: return shutter == .bulb ? "Bulb" : "shutter"
        case .aperture: return "aperture"
        case .iso: return "ISO"
        case .ev: return "EV"
        case .wb: return "white balance"
        case .drive: return "single shot"
        }
    }

    /// Mode first (it decides what the camera accepts), then the rest.
    var settings: [CameraModel.Setting] {
        shutter == .auto ? [.aperture, .iso, .ev, .wb, .drive] : [.shutter, .aperture, .iso, .wb, .drive]
    }
}

struct TimelapsePreset: Identifiable {
    let name: String
    let values: [(String, Double)]
    let recipe: CameraRecipe
    /// From daylight through the night: Auto Ramp comes on with it, and focuses on the stars once it is dark.
    var overnight = false
    var id: String { name }

    /// Daylight scenes let the camera meter; night ones are fixed. Milky Way and night sky stay under the
    /// time stars start to trail on a wide lens, with the ISO that exposure needs at f/2.8. The camera
    /// times them itself (no Bulb under 30 s), so the interval, start to start, leaves it 3 to 4 s to spare.
    static let all: [TimelapsePreset] = [
        .init(name: "Night city 2 s", values: [("tp.bulb", 0), ("tp.int", 2)],
              recipe: .init(shutter: .seconds(1), aperture: 8, iso: 100)),
        .init(name: "Clouds 3 s", values: [("tp.bulb", 0), ("tp.int", 3)],
              recipe: .init(shutter: .auto, aperture: 8, iso: 100)),
        .init(name: "Sunset 5 s", values: [("tp.bulb", 0), ("tp.int", 5)],
              recipe: .init(shutter: .auto, aperture: 8, iso: 100, ev: -0.7)),
        // Wide open from the start: the aperture stays the same all night.
        .init(name: "Day to Milky Way", values: [("tp.bulb", 0), ("tp.int", 16), ("tp.shots", 0)],
              recipe: .init(shutter: .auto, aperture: 2.8, iso: 100), overnight: true),
        .init(name: "Milky Way 13 s", values: [("tp.bulb", 0), ("tp.int", 16)],
              recipe: .init(shutter: .seconds(13), aperture: 2.8, iso: 6400)),
        .init(name: "Night sky 25 s", values: [("tp.bulb", 0), ("tp.int", 29)],
              recipe: .init(shutter: .seconds(25), aperture: 2.8, iso: 3200)),
        .init(name: "Building 60 s", values: [("tp.bulb", 0), ("tp.int", 60)],
              recipe: .init(shutter: .auto, aperture: 8, iso: 100)),
    ]
}

/// Puts a recipe on every connected camera, then reads back what each one really took.
@MainActor
@Observable
final class CameraRecipeRunner {
    enum State: Equatable {
        case idle
        case working(String)
        /// `complete` = the camera reports every value that was asked for.
        case done(String, complete: Bool)
    }

    private(set) var state: State = .idle
    var isWorking: Bool { if case .working = state { true } else { false } }
    @ObservationIgnored private var task: Task<Void, Never>?
    /// A camera reports its settings about every 2 s.
    @ObservationIgnored var settle: Duration = .seconds(4)

    func apply(_ recipe: CameraRecipe, to cameras: [(name: String, model: CameraModel)]) {
        task?.cancel()
        guard !cameras.isEmpty else {
            state = .idle
            return
        }
        state = .working("Setting " + cameras.map(\.name).joined(separator: ", ") + "…")
        task = Task { [weak self, settle] in
            var lines: [String] = []
            var complete = true
            for (name, model) in cameras {
                guard let missing = await Self.set(recipe, on: model, settle: settle) else { return }
                complete = complete && missing.isEmpty
                var taken = [CameraModel.Setting.shutter, .aperture, .iso]
                    .filter { recipe.shutter != .auto || $0 != .shutter }
                    .filter { !missing.contains($0) }
                    .map { $0 == .iso ? "ISO " + model.value($0) : model.value($0) }
                if !missing.contains(.mode) { taken.insert(model.value(.mode), at: 0) }
                var line = name + ": " + (taken.isEmpty ? "nothing changed" : taken.joined(separator: " · "))
                if !missing.isEmpty { line += ". Set by hand: " + missing.map(recipe.byHand).joined(separator: ", ") }
                lines.append(line)
            }
            guard !Task.isCancelled else { return }
            self?.state = .done(lines.joined(separator: "\n"), complete: complete)
        }
    }

    /// Returns the settings the camera did not take, nil when cancelled.
    private static func set(_ recipe: CameraRecipe, on model: CameraModel, settle: Duration) async -> [CameraModel.Setting]? {
        // Autofocus hunts in the dark and between frames: keep the focus the user set.
        if model.focusMode != .mf { model.setFocusMode(.mf) }
        if !CameraRecipe.isMode(model.value(.mode), recipe.mode), let i = recipe.index(for: .mode, in: model.options(.mode)) {
            model.set(.mode, index: i)
            // The lists of the other settings change with the mode.
            try? await Task.sleep(for: settle)
            if Task.isCancelled { return nil }
        }
        var asked: [CameraModel.Setting: String] = [:]
        for setting in recipe.settings {
            let options = model.options(setting)
            guard let i = recipe.index(for: setting, in: options) else { continue }
            asked[setting] = options[i]
            if model.value(setting) != options[i] {
                model.set(setting, index: i)
                try? await Task.sleep(for: .milliseconds(150))
                if Task.isCancelled { return nil }
            }
        }
        try? await Task.sleep(for: settle)
        if Task.isCancelled { return nil }
        guard model.connection == .connected else { return [.mode] + recipe.settings }
        var missing = recipe.settings.filter { asked[$0] == nil || model.value($0) != asked[$0] }
        if !CameraRecipe.isMode(model.value(.mode), recipe.mode) { missing.insert(.mode, at: 0) }
        return missing
    }
}
