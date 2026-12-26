import SwiftUI

/// Timelapse: the planner (shoot time / video length / shots + presets) and the live sequence card.
struct TimelapseSections: View {
    @Environment(BoxStore.self) private var store
    @Environment(CameraRig.self) private var rig
    let section: BoxSection
    @State private var cameraSetup = CameraRecipeRunner()
    /// The chosen preset runs through the night: Auto Ramp follows once the camera is set.
    @State private var overnight = false

    private enum Prompt: Identifiable {
        case shootTime, video, shots
        var id: Int { hashValue }
    }

    @State private var prompt: Prompt?
    @State private var promptText = ""

    var body: some View {
        let box = store.box
        let plan = Plan(box: box, section: section)

        Section {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    tile(title: "Shoot time", value: Fmt.duration(plan.shootSeconds)) { ask(.shootTime) }
                    tile(title: "Video @\(plan.fps)fps", value: plan.shots > 0 ? String(format: "%.0f s", plan.videoSeconds) : "∞") { ask(.video) }
                    tile(title: "Shots", value: plan.shots > 0 ? "\(plan.shots)" : "∞") { ask(.shots) }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(TimelapsePreset.all) { preset in
                            Button(preset.name) {
                                for (k, v) in ModeDefaults.changes(preset.values, from: box.cfg) { store.set(k, v) }
                                rig.stopRamps()
                                overnight = preset.overnight && !cameras.isEmpty
                                cameraSetup.apply(preset.recipe, to: cameras)
                                store.showToast("Preset: \(preset.name)")
                            }
                            .secondaryActionStyle()
                            .controlSize(.small)
                        }
                    }
                }
                .scrollClipDisabled()
                if !rig.ramp.isOn || rig.ramp.bulb != nil { cameraLine }
            }
            .padding(12)
            .card()
            .disabled(!store.isLive)
            .alert(promptTitle, isPresented: Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } })) {
                TextField("Value", text: $promptText).keyboardType(.decimalPad)
                Button("Cancel", role: .cancel) { prompt = nil }
                Button("Set") { [active = prompt] in apply(active, plan: plan) }
            }
            .plainListRow()
        }

        if box.mode == "TIMELAPSE" {
            Section { SequenceCard(plan: plan).plainListRow() }
            Section {
                RunSourceControls(session: TimelapseLog.shared.running ? TimelapseLog.shared.currentSession : TimelapseLog.shared.last)
                    .padding(12).card().plainListRow()
            }
        } else {
            Section { HeadCard(section: section, showsNote: false).plainListRow() }
        }

        Section { AutoRampCard(presetRunning: cameraSetup.isWorking, overnight: $overnight).plainListRow() }
    }

    private var cameras: [(name: String, model: CameraModel)] {
        rig.slots.filter { $0.model.connection == .connected }.map { ($0.title, $0.model) }
    }

    /// What the presets do to the camera; one line, two only with more cameras.
    private var cameraLine: some View {
        let (text, color): (String, Color) = {
            switch cameraSetup.state {
            case .working(let text): return (text, .secondary)
            case .done(let text, let complete): return (text, complete ? .green : .orange)
            case .idle:
                let names = cameras.map(\.name)
                return (names.isEmpty ? "Connect a camera and presets set it too."
                        : "Presets also set " + names.joined(separator: ", ") + ".", .secondary)
            }
        }()
        return Text(text)
            .font(.caption)
            .foregroundStyle(color)
            .lineLimit(1...2)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("cameraSetup")
    }

    private var promptTitle: String {
        switch prompt {
        case .shootTime: return "Shoot time (minutes)"
        case .video: return "Video length (seconds)"
        case .shots: return "Total shots (0 = until Stop)"
        case nil: return ""
        }
    }

    private func ask(_ p: Prompt) {
        let plan = Plan(box: store.box, section: section)
        switch p {
        case .shootTime:
            guard plan.shots > 0 else {
                store.showToast("Set Total Shots first, then the shoot time")
                return
            }
            promptText = String(format: "%.0f", (plan.shootSeconds ?? 0) / 60)
        case .video: promptText = String(format: "%.0f", plan.videoSeconds)
        case .shots: promptText = "\(plan.shots)"
        }
        prompt = p
    }

    private func apply(_ active: Prompt?, plan: Plan) {
        defer { prompt = nil }
        guard let v = Double(promptText.replacingOccurrences(of: ",", with: ".")), v >= 0 else {
            store.showToast("Not a number")
            return
        }
        switch active {
        case .shootTime:
            var interval = v * 60 / Double(plan.shots) - plan.bulbPart
            if interval < 0.5 {
                interval = 0.5
                store.showToast("Too short for this many shots: Interval set to its 0.5 s floor")
            }
            store.set("tp.int", (min(interval, 3600) * 10).rounded() / 10)
        case .video:
            store.set("tp.shots", min(max((v * Double(plan.fps)).rounded(), 1), 10000))
        case .shots:
            store.set("tp.shots", min(max(v.rounded(), 0), 10000))
        case nil:
            break
        }
    }

    private func tile(title: String, value: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Text(value).font(.title3.weight(.bold)).monospacedDigit().rollingNumber(value)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text(title).font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Edit")
    }
}

/// Derived planner numbers. `per` = interval + (bulb ? exposure + settle : 0).
struct Plan {
    let interval: Double
    let shots: Int
    let fps: Int
    let bulbPart: Double

    init(box: BoxState, section: BoxSection) {
        interval = box.cfg["tp.int"] ?? 0
        shots = Int(box.cfg["tp.shots"] ?? 0)
        let bulb = (box.cfg["tp.bulb"] ?? 0) != 0
        bulbPart = bulb ? (box.cfg["tp.exp"] ?? 0) + (box.cfg["tp.settle"] ?? 0) : 0
        let options = section.items.first { $0.key == "tp.fps" }?.options ?? ["24", "25", "30"]
        let idx = Int(box.cfg["tp.fps"] ?? 0)
        fps = Int(options.indices.contains(idx) ? options[idx].filter(\.isNumber) : "25") ?? 25
    }

    var per: Double { interval + bulbPart }
    var shootSeconds: Double? { shots > 0 ? Double(shots) * per : nil }
    var videoSeconds: Double { Double(shots) / Double(max(fps, 1)) }
}

struct SequenceCard: View {
    @Environment(BoxStore.self) private var store
    let plan: Plan
    @State private var movie: TimelapseMovie.Order?

    var body: some View {
        let tp = store.box.timelapse ?? [:]
        let running = tp.flag("run")
        let paused = tp.flag("pau")
        let n = tp.int("n") ?? 0
        let finished = !running && plan.shots > 0 && n >= plan.shots
        let phase = phase(tp: tp, running: running, paused: paused, finished: finished)

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                Text(phase.title).font(.subheadline.weight(.bold)).foregroundStyle(phase.color)
                Spacer()
                if paused {
                    Chip(text: "Paused", tone: .orange)
                } else if running {
                    Chip(text: "Running", tone: .green)
                } else if finished {
                    Chip(text: "Done", tone: .blue)
                } else {
                    Chip(text: "Idle")
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(n)").font(.system(size: 30, weight: .bold)).monospacedDigit().rollingNumber(n)
                Text(plan.shots > 0 ? "/ \(plan.shots)" : "shots").font(.title3.weight(.semibold)).foregroundStyle(.secondary)
            }
            Text(running || paused ? progressLine(tp: tp, n: n) : phase.sub)
                .font(.subheadline).foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.7)
            if plan.shots > 0 {
                ProgressLine(fraction: Double(n) / Double(plan.shots), tint: .green)
            }
            HStack(spacing: 12) {
                if running && !paused {
                    Button { store.act("pause") } label: {
                        Label("Pause", systemImage: "pause.fill").font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .primaryActionStyle()
                    .tint(.orange)
                    .disabled(!store.isLive)
                    TwoTapStopButton(disabled: !store.isLive) { store.act("stop") }
                } else if paused {
                    StartButton(title: "Resume", disabled: !store.isLive) { store.act("start") }
                    TwoTapStopButton(disabled: !store.isLive) { store.act("stop") }
                } else {
                    StartButton(title: finished ? "Start again" : "Start", disabled: !store.isLive) { store.act("start") }
                    if let last = TimelapseLog.shared.last {
                        Button { movie = .init(source: .log(last)) } label: {
                            Label("Results", systemImage: "film.stack").font(.headline).frame(maxWidth: .infinity, minHeight: 40)
                        }
                        .primaryActionStyle()
                        .tint(.indigo)
                        .accessibilityLabel("Results of the last timelapse")
                    }
                }
            }
            .fullScreenCover(item: $movie) { TimelapseMovieView(source: $0.source) }
        }
        .padding(12)
        .card()
    }

    private func phase(tp: JSONObject, running: Bool, paused: Bool, finished: Bool) -> BulbPhase {
        let s = { (ms: Double) in String(format: "%.1f", max(0, ms) / 1000) }
        if tp.flag("exp") { return BulbPhase(title: "Exposing · \(s(tp.num("bl") ?? 0)) s left", color: .orange, big: "", sub: "") }
        if tp.flag("set") { return BulbPhase(title: "Settling · \(s(tp.num("sl") ?? 0)) s", color: .orange, big: "", sub: "") }
        if paused { return BulbPhase(title: "Paused", color: .orange, big: "", sub: "Resume continues from this shot") }
        if running { return BulbPhase(title: "Next shot in \(s(tp.num("next") ?? 0)) s", color: .green, big: "", sub: "") }
        if finished { return BulbPhase(title: "Finished", color: .blue, big: "", sub: "Sequence complete") }
        return BulbPhase(title: "Ready", color: .green, big: "", sub: "Start begins with one full interval")
    }

    private func progressLine(tp: JSONObject, n: Int) -> String {
        let ran = Fmt.duration((tp.num("el") ?? 0) / 1000)
        if paused(tp) { return "Resume continues from this shot · ran \(ran)" }
        guard plan.shots > 0 else { return "Until Stop · ran \(ran)" }
        let left = Double(max(plan.shots - n, 0)) * plan.per
        let done = Date().addingTimeInterval(left).formatted(date: .omitted, time: .shortened)
        return "Done \(done) · \(Fmt.duration(left)) left · ran \(ran) · video \(String(format: "%.0f", plan.videoSeconds)) s"
    }

    private func paused(_ tp: JSONObject) -> Bool { tp.flag("pau") }
}
