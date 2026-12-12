import SwiftUI

/// Manual focus: distance readout, focus scale with A/B marks, a draggable focus ring, Sony-style
/// near/far steps, and the assists (peaking, magnify, grid, AF once).
struct FocusPanel: View {
    @Environment(CameraModel.self) private var camera

    var body: some View {
        @Bindable var camera = camera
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

            if camera.isDemo {
                FocusScale(position: camera.focusPosition, marks: camera.marks)
            } else {
                Text("Steps moved since connecting. Marks A and B replay the steps back to a saved point.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            FocusRing(enabled: camera.focusMode == .mf) { delta in camera.nudgeFocus(by: delta) }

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

            Divider()

            HStack(spacing: 10) {
                Toggle(isOn: $camera.peaking) {
                    Label("Peaking", systemImage: "sparkles")
                }
                .toggleStyle(.button)
                Menu {
                    Picker("Peaking colour", selection: $camera.peakingColor) {
                        ForEach(CameraModel.PeakingColor.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    Circle().fill(camera.peakingColor.color)
                        .overlay(Circle().strokeBorder(Color.secondary.opacity(0.4)))
                        .frame(width: 22, height: 22)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Peaking colour, \(camera.peakingColor.rawValue)")
                Spacer(minLength: 0)
                Button {
                    camera.magnification = camera.magnification >= 10 ? 1 : (camera.magnification >= 5 ? 10 : 5)
                } label: {
                    Label(camera.magnification > 1 ? "×\(Int(camera.magnification))" : "Magnify", systemImage: "plus.magnifyingglass")
                }
                .buttonStyle(.bordered)
                .tint(camera.magnification > 1 ? .accentColor : .secondary)
                Toggle(isOn: $camera.grid) {
                    Image(systemName: "grid")
                }
                .toggleStyle(.button)
                .accessibilityLabel("Grid")
            }
            .font(.subheadline)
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

/// A ribbed ring you drag sideways like a lens focus ring. Left = nearer, right = farther.
private struct FocusRing: View {
    let enabled: Bool
    let onDelta: (Double) -> Void
    @State private var offset: CGFloat = 0
    @State private var lastX: CGFloat?

    var body: some View {
        Canvas { ctx, size in
            let spacing: CGFloat = 9
            let start = offset.truncatingRemainder(dividingBy: spacing)
            var x = start - spacing
            while x < size.width + spacing {
                let mid = size.width / 2
                let falloff = 1 - min(abs(x - mid) / mid, 1)
                var p = Path()
                p.move(to: CGPoint(x: x, y: size.height * 0.2))
                p.addLine(to: CGPoint(x: x, y: size.height * 0.8))
                ctx.stroke(p, with: .color(.primary.opacity(0.15 + 0.55 * falloff)), lineWidth: 2)
                x += spacing
            }
            var center = Path()
            center.move(to: CGPoint(x: size.width / 2, y: 2))
            center.addLine(to: CGPoint(x: size.width / 2, y: size.height - 2))
            ctx.stroke(center, with: .color(.accentColor), lineWidth: 3)
        }
        .frame(height: 56)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(alignment: .leading) { edgeLabel("Near").padding(.leading, 10) }
        .overlay(alignment: .trailing) { edgeLabel("Far").padding(.trailing, 10) }
        .opacity(enabled ? 1 : 0.4)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard enabled else { return }
                    let dx = value.location.x - (lastX ?? value.location.x)
                    lastX = value.location.x
                    offset += dx
                    // ~600 pt of drag sweeps the whole range; fast flicks move further.
                    let speed = abs(value.velocity.width)
                    let gain = speed > 900 ? 1.8 : 1.0
                    onDelta(Double(dx) / 600 * gain)
                }
                .onEnded { _ in lastX = nil }
        )
        .accessibilityElement()
        .accessibilityLabel("Focus ring")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onDelta(0.015)
            case .decrement: onDelta(-0.015)
            @unknown default: break
            }
        }
    }

    private func edgeLabel(_ text: String) -> some View {
        Text(text).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color(.secondarySystemGroupedBackground).opacity(0.9), in: Capsule())
            .allowsHitTesting(false)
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
