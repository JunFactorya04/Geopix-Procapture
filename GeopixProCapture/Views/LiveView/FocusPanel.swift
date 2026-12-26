import SwiftUI

/// Manual focus: distance readout, sharpness meter, focus scale with A/B marks, a draggable focus
/// ring, Sony-style near/far steps and AF once. Peaking, zebra and the rest are in FocusAssistCard.
struct FocusPanel: View {
    @Environment(CameraModel.self) private var camera

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(camera.isDemo ? "Focus" : "Focus steps").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
                    Text(camera.focusDistanceText)
                        .font(.system(size: 34, weight: .bold))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(.snappy, value: camera.focusDistanceText)
                }
                Spacer()
                Picker("Focus mode", selection: Binding(get: { camera.focusMode }, set: { camera.setFocusMode($0) })) {
                    ForEach(CameraModel.FocusMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }

            FocusMeter()

            if camera.isDemo {
                FocusScale(position: camera.focusPosition, marks: camera.marks)
            } else {
                Text("Steps moved since connecting. Marks A and B replay the steps back to a saved point.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            FocusRing(enabled: camera.focusMode == .mf, kick: camera.ringKick, feel: camera.ringFeel,
                      onEnd: { camera.endFocusNudge() }, onDelta: { camera.nudgeFocus(by: $0) })

            GlassGroup(spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(CameraModel.FocusStep.allCases, id: \.self) { step in
                        Button {
                            camera.step(step)
                        } label: {
                            Image(systemName: step.symbol)
                                .font(.body.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonRepeatBehavior(.enabled)
                        .secondaryActionStyle()
                        .accessibilityLabel(step.label)
                    }
                }
            }
            .disabled(camera.focusMode != .mf)
            .sensoryFeedback(.selection, trigger: camera.focusPosition)

            HStack(spacing: 8) {
                markButton("A")
                markButton("B")
                Spacer(minLength: 4)
                Button {
                    camera.autofocusOnce()
                } label: {
                    Label("AF once", systemImage: "scope").frame(minHeight: 36)
                }
                .secondaryActionStyle()
            }

        }
        .padding()
        .card()
    }

    private func markButton(_ name: String) -> some View {
        let saved = camera.marks[name] != nil
        return Button {
            if saved { camera.recall(name) } else { camera.mark(name) }
        } label: {
            VStack(spacing: 0) {
                Text(name).font(.headline)
                Text(saved ? CameraModel.markText(camera.marks[name] ?? 0, demo: camera.isDemo) : "Set").font(.caption2).monospacedDigit()
            }
            .frame(minWidth: 52, minHeight: 40)
        }
        .buttonStyle(.bordered)
        .tint(saved ? .purple : .secondary)
        .contextMenu {
            Button("Save current focus as \(name)", systemImage: "pin") { camera.mark(name) }
            if saved {
                Button("Clear \(name)", systemImage: "xmark", role: .destructive) { camera.marks[name] = nil }
            }
        }
        .accessibilityLabel(saved ? "Go to focus mark \(name)" : "Save focus mark \(name)")
        .accessibilityHint("Touch and hold for options")
    }
}

/// 0.3 m … ∞ scale with the current position and the saved marks.
private struct FocusScale: View {
    let position: Double
    let marks: [String: Double]
    private let ticks: [Double] = [0, 0.15, 0.3, 0.5, 0.65, 0.8, 1]

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                let w = geo.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(.tertiarySystemFill)).frame(height: 6)
                    Capsule().fill(Color.accentColor.opacity(0.35)).frame(width: max(6, w * position), height: 6)
                    ForEach(marks.sorted(by: { $0.key < $1.key }), id: \.key) { name, value in
                        Text(name)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 18, height: 18)
                            .background(Color.purple, in: Circle())
                            .offset(x: w * value - 9, y: -14)
                    }
                    RoundedRectangle(cornerRadius: 2).fill(Color.accentColor)
                        .frame(width: 4, height: 22)
                        .offset(x: w * position - 2)
                        .animation(.snappy, value: position)
                }
                .frame(height: 22)
            }
            .frame(height: 26)
            .padding(.top, 10)
            HStack {
                ForEach(Array(ticks.enumerated()), id: \.offset) { i, t in
                    Text(CameraModel.distanceText(t).replacingOccurrences(of: ".00", with: ""))
                    if i < ticks.count - 1 { Spacer(minLength: 0) }
                }
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .accessibilityElement()
        .accessibilityLabel("Focus distance \(CameraModel.distanceText(position))")
    }
}

/// A ring turned by the finger. For focus: drag right = farther; a flick keeps it spinning and slowing down,
/// every rib passing the needle gives a click, and the Near/Far step buttons turn it too (`kick`, in focus
/// units). With `onStep` it is a settings dial: drag right = higher here too. The values stand on the ring and move
/// with the finger, so the higher ones are on the left and roll in from there.
struct FocusRing: View {
    let enabled: Bool
    var kick: Double = 0
    var nearLabel = "Near"
    var farLabel = "Far"
    var height: CGFloat = 60
    /// Settings dial: points from one value to the next, and the value `k` places from the current one.
    var pitch: Double = SettingDetents.pitch
    var label: ((Int) -> String?)? = nil
    /// Settings dial: no coasting, snaps to a tooth when let go, no haptic of its own (the value change clicks).
    private var detents: Bool { onStep != nil }
    @State private var teeth = SettingDetents()
    @State private var click = DialClick()
    @GestureState private var touching = false
    /// Drives a lens: speed decides how far, and the ring stops with the finger (see FocusRingFeel).
    var feel: FocusRingFeel? = nil
    var onEnd: (() -> Void)? = nil
    var onStep: ((Int) -> Void)? = nil
    /// Settings dial: how many values are left below and above when the finger comes down.
    var room: (() -> ClosedRange<Int>)? = nil
    var onDelta: (Double) -> Void = { _ in }
    @State private var offset: CGFloat = 0
    /// Where the current value stands under the needle; the ring rolls to it.
    @State private var settled: CGFloat = 0
    @State private var lastX: CGFloat?
    @State private var spin: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Drag distance that sweeps the whole focus range.
    static let fullRange: CGFloat = 600
    /// Drag that brings the next tooth under the needle (one click, one value on the settings dial).
    static let toothTravel = CGFloat(SettingDetents.pitch)
    private var tick: Int { Int((offset / Self.toothTravel).rounded(.down)) }

    var body: some View {
        MetalRing(roll: detents ? Double(settled - offset) : -Double(offset), pitch: detents ? pitch : SettingDetents.pitch,
                  label: label.map { value in { value(-$0) } }, height: height)
        .overlay(alignment: .topLeading) { edgeLabel(nearLabel) }
        .overlay(alignment: .topTrailing) { edgeLabel(farLabel) }
        .opacity(enabled ? 1 : 0.4)
        .contentShape(Rectangle())
        .onChange(of: detents ? 0 : tick) { _, _ in click.tooth() }
        .gesture(
            DragGesture(minimumDistance: 0)
                .updating($touching) { _, active, _ in active = true }
                .onChanged { value in
                    guard enabled else { return }
                    spin?.cancel()
                    if detents {
                        track(value.translation.width)
                        return
                    }
                    let dx = value.location.x - (lastX ?? value.location.x)
                    lastX = value.location.x
                    if let feel {
                        offset += dx
                        onDelta(feel.steps(points: Double(dx), speed: Double(value.velocity.width), tooth: Double(Self.toothTravel))
                                * CanonCCAPITransport.nudgePerFineStep)
                    } else {
                        turn(by: dx, gain: abs(value.velocity.width) > 900 ? 1.8 : 1.0)
                    }
                }
                .onEnded { value in
                    lastX = nil
                    guard enabled else { return }
                    if feel != nil {
                        onEnd?()
                    } else if detents {
                        // The value stays as it was felt: a finger that rolls off adds nothing.
                        finishDial()
                    } else if !reduceMotion {
                        coast(velocity: value.velocity.width)
                    }
                }
        )
        .onChange(of: touching) { _, active in
            if !active && detents { finishDial() }
        }
        .onChange(of: kick) { old, new in
            // Step buttons: roll the ring the same way, at least one rib so small steps still click.
            let pts = CGFloat(new - old) * Self.fullRange
            if detents {
                // Fast repeated taps add up: the ring always ends on the current value.
                settled += pts / Self.toothTravel * CGFloat(pitch)
                animate(by: settled - offset)
                return
            }
            let shown = pts == 0 ? 0 : (pts < 0 ? -1 : 1) * max(abs(pts), Self.toothTravel / 3)
            animate(by: min(max(shown, -90), 90))
        }
        .onDisappear {
            spin?.cancel()
            if detents { finishDial() }
        }
        .onAppear { click.ready() }
        .accessibilityElement()
        .accessibilityLabel(nearLabel == "Near" ? "Focus ring" : "Dial")
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            if let onStep {
                onStep(direction == .increment ? 1 : -1)
                onEnd?()
                return
            }
            switch direction {
            case .increment: onDelta(0.015)
            case .decrement: onDelta(-0.015)
            @unknown default: break
            }
        }
    }

    @State private var dialActive = false
    private func track(_ points: CGFloat) {
        if !dialActive {
            dialActive = true
            spin?.cancel()
            teeth = SettingDetents(room: room?(), travel: pitch)
            click.ready()
        }
        let ended = teeth.isAtEnd
        let clicks = teeth.move(points: Double(points))
        offset = CGFloat(teeth.shown)
        settled = CGFloat(Double(teeth.count) * pitch)
        if clicks != 0 {
            click.tooth()
            onStep?(clicks)
        }
        if teeth.isAtEnd && !ended { click.end() }
    }

    private func finishDial() {
        guard dialActive else { return }
        dialActive = false
        let correction = settled - offset
        teeth = SettingDetents()
        // The cylinder looks the same at every value. Rebase to avoid carrying a partial step.
        offset = -correction
        settled = 0
        animate(by: correction)
        onEnd?()
    }

    private func turn(by dx: CGFloat, gain: Double = 1) {
        offset += dx
        onDelta(Double(dx) / Double(Self.fullRange) * gain)
    }

    /// After a flick the ring keeps turning and slows down, moving focus with it.
    private func coast(velocity: CGFloat) {
        spin?.cancel()
        var v = velocity / 60                       // points per frame at 60 Hz
        guard abs(v) > 2 else { return }
        spin = Task { @MainActor in
            while abs(v) > 0.4, !Task.isCancelled {
                turn(by: v)
                v *= 0.9
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    /// Visual-only roll for the step buttons (focus already moved).
    private func animate(by pts: CGFloat) {
        guard pts != 0 else { return }
        guard !reduceMotion else { offset += pts; return }
        spin?.cancel()
        spin = Task { @MainActor in
            let frames = 12
            var done: CGFloat = 0
            for f in 1...frames where !Task.isCancelled {
                let t = CGFloat(f) / CGFloat(frames)
                let eased = 1 - (1 - t) * (1 - t) * (1 - t)
                let target = pts * eased
                offset += target - done
                done = target
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private func edgeLabel(_ text: String) -> some View {
        Text(text).font(.caption2.weight(.semibold)).foregroundStyle(.white.opacity(0.65)).textCase(.uppercase)
            .padding(.horizontal, 12)
            .frame(height: (height * 0.35).rounded())
            .allowsHitTesting(false)
    }
}

/// What the finger feels on a ring. UIKit's own generators, kept awake: they answer in the same moment, while
/// feedback bound to a changed value waits for the screen to be drawn.
@MainActor
final class DialClick {
    private lazy var tap = UIImpactFeedbackGenerator(style: .rigid)
    private lazy var stop = UIImpactFeedbackGenerator(style: .heavy)

    func ready() {
        tap.prepare()
        stop.prepare()
    }

    func tooth() {
        tap.impactOccurred(intensity: 0.85)
        tap.prepare()
    }

    /// The last value: a thud instead of a click.
    func end() {
        stop.impactOccurred()
        stop.prepare()
    }
}

/// Exposure readout as glass chips; tap one to change it.
struct ExposureBar: View {
    @Environment(CameraModel.self) private var camera
    @Binding var editing: CameraModel.Setting?

    var body: some View {
        GlassGroup(spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(CameraModel.Setting.allCases) { s in
                    Button {
                        editing = s
                    } label: {
                        VStack(spacing: 2) {
                            Text(camera.value(s)).font(.headline.monospacedDigit())
                                .contentTransition(.numericText())
                                .animation(.snappy, value: camera.value(s))
                            Text(s.rawValue).font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .floatingGlass(in: RoundedRectangle(cornerRadius: 14, style: .continuous), interactive: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(s.rawValue) \(camera.value(s))")
                }
            }
        }
    }
}

struct ShutterRow: View {
    @Environment(CameraModel.self) private var camera

    var body: some View {
        HStack {
            LastShotButton()
            Spacer()
            Button {
                camera.shoot()
            } label: {
                ZStack {
                    Circle().strokeBorder(Color.primary.opacity(0.8), lineWidth: 4).frame(width: 78, height: 78)
                    Circle().fill(Color.white).frame(width: 64, height: 64)
                        .shadow(color: .black.opacity(0.15), radius: 2)
                }
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.impact(weight: .heavy), trigger: camera.shots)
            .accessibilityLabel("Take a photo")
            Spacer()
            Color.clear.frame(width: 52, height: 52)
        }
        .padding(.vertical, 6)
    }
}

/// Wheel sheet for one exposure setting.
struct OptionWheelSheet: View {
    @Environment(CameraModel.self) private var camera
    @Environment(\.dismiss) private var dismiss
    let setting: CameraModel.Setting
    @State private var selection = 0

    var body: some View {
        NavigationStack {
            Picker(setting.rawValue, selection: $selection) {
                ForEach(Array(setting.options.enumerated()), id: \.offset) { i, option in
                    Text(option).monospacedDigit().tag(i)
                }
            }
            .pickerStyle(.wheel)
            .labelsHidden()
            .navigationTitle(setting.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        camera.set(setting, index: selection)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.height(300)])
        .onAppear { selection = camera.settings[setting] ?? 0 }
    }
}
