import SwiftUI

/// Timelapse › Auto Ramp. Off: one row. On: the camera's exposure and how far the photos are from the
/// brightness to keep, all inside one screen.
struct AutoRampCard: View {
    @Environment(BoxStore.self) private var store
    @Environment(CameraRig.self) private var rig
    /// A preset is still setting the camera: its first photo would be the wrong one to start from.
    let presetRunning: Bool

    var body: some View {
        let ramp = rig.ramp
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "sun.horizon.fill")
                    .symbolRenderingMode(.multicolor)
                    .frame(width: 26)
                Text("Auto Ramp").fixedSize()
                Spacer(minLength: 4)
                Text(status.0)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(status.1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .accessibilityIdentifier("rampStatus")
                Toggle("Auto Ramp", isOn: Binding(get: { ramp.isOn }, set: turn))
                    .labelsHidden()
                    .disabled(!ramp.isOn && (camera == nil || presetRunning))
            }
            if ramp.isOn, let camera = ramp.camera {
                HStack(spacing: 8) {
                    tile("Shutter", camera.value(.shutter), "max \(Self.time(ExposureRamp.maxShutter(interval: ramp.currentInterval)))")
                    apertureTile(camera)
                    isoTile(camera)
                }
                brightness
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, ramp.isOn ? 10 : 6)
        .card()
        .animation(.snappy, value: ramp.isOn)
        // Screenshots.
        .task(id: camera?.id) {
            if DemoMode.launched, UserDefaults.standard.bool(forKey: "demoRamp"), !ramp.isOn, camera != nil { turn(true) }
        }
        // Bulb is timed by the box, so the camera's shutter could not follow the light.
        .onChange(of: (store.box.cfg["tp.bulb"] ?? 0) != 0) { _, bulb in if bulb { ramp.stop() } }
    }

    /// The camera on screen in Live View, else the first one connected.
    private var camera: CameraSlot? {
        let live = rig.slots.filter { $0.model.connection == .connected }
        return live.first { $0.id == rig.selectedID } ?? live.first
    }

    private func turn(_ on: Bool) {
        guard on, let slot = camera else {
            rig.ramp.stop()
            return
        }
        if (store.box.cfg["tp.bulb"] ?? 0) != 0 { store.set("tp.bulb", 0) }
        rig.ramp.start(slot.model, interval: { [store] in store.box.cfg["tp.int"] ?? 5 },
                       reconnect: { [weak rig, weak slot] in if let slot { rig?.reconnect(slot) } })
    }

    private var status: (String, Color) {
        let ramp = rig.ramp
        guard ramp.isOn else { return camera == nil ? ("No camera", .secondary) : ("", .secondary) }
        if ramp.camera?.connection != .connected { return ("Reconnecting, box keeps shooting", .orange) }
        switch ramp.phase {
        case .off: return ("", .secondary)
        case .waiting: return ("Waiting for the first photo", .secondary)
        case .switching: return ("Setting mode M…", .secondary)
        case .needsManual: return ("Set the camera to M", .orange)
        case .limit: return (ramp.ramp.error < 0 ? "At max ISO" : "At fastest shutter", .orange)
        case .running: return ("\(ramp.photos) photos", .green)
        }
    }

    // MARK: Exposure

    private func tile(_ title: String, _ value: String, _ limit: String = "") -> some View {
        VStack(spacing: 1) {
            Text(value).font(.headline).monospacedDigit().rollingNumber(value)
            Text(limit.isEmpty ? title : "\(title) · \(limit)").font(.caption2).foregroundStyle(.secondary)
        }
        .foregroundStyle(Color.primary)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, minHeight: 42)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) \(value)")
    }

    private func apertureTile(_ camera: CameraModel) -> some View {
        Menu {
            Picker("Aperture", selection: Binding(get: { camera.settings[.aperture] ?? 0 },
                                                  set: { camera.set(.aperture, index: $0) })) {
                ForEach(Array(camera.options(.aperture).enumerated()), id: \.offset) { Text($1).tag($0) }
            }
        } label: { tile("Aperture", camera.value(.aperture)) }
            .accessibilityLabel("Aperture \(camera.value(.aperture))")
    }

    private func isoTile(_ camera: CameraModel) -> some View {
        Menu {
            Picker("Max ISO", selection: Binding(get: { rig.ramp.maxISO }, set: { rig.ramp.maxISO = $0 })) {
                ForEach(AutoRamp.isoChoices, id: \.self) { Text("Max ISO \(Int($0))").tag($0) }
            }
        } label: { tile("ISO", camera.value(.iso), "max \(Int(rig.ramp.isoCeiling))") }
            .accessibilityLabel("ISO \(camera.value(.iso))")
    }

    private static func time(_ seconds: Double) -> String {
        seconds < 1 ? String(format: "%.1f s", seconds) : "\(Int(seconds)) s"
    }

    // MARK: Brightness

    /// −2…+2 stops around the brightness to keep; − and + move that brightness by 1/3 stop.
    private var brightness: some View {
        let ramp = rig.ramp.ramp
        let known = ramp.reference != nil
        let place = CGFloat(min(max(ramp.error / 2, -1), 1))
        return HStack(spacing: 10) {
            nudge("moon.fill", "Darker", brighter: false)
            GeometryReader { area in
                let width = area.size.width
                ZStack {
                    Capsule()
                        .fill(LinearGradient(colors: [.indigo, .gray.opacity(0.4), .yellow], startPoint: .leading, endPoint: .trailing))
                        .frame(height: 6)
                    Capsule().fill(Color.primary.opacity(0.6)).frame(width: 2, height: 16)
                    if known {
                        Circle()
                            .fill(abs(ramp.error) < 0.5 ? Color.green : Color.orange)
                            .stroke(Color(.systemBackground), lineWidth: 2)
                            .frame(width: 16, height: 16)
                            .offset(x: place * (width / 2 - 8))
                            .animation(.snappy, value: place)
                    }
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: 30)
            .accessibilityElement()
            .accessibilityLabel("Brightness")
            .accessibilityValue(known ? String(format: "%+.1f stops", ramp.error) : "No photo yet")
            Text(String(format: "%+.1f", ramp.offset))
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 32)
            nudge("sun.max.fill", "Brighter", brighter: true)
        }
    }

    private func nudge(_ symbol: String, _ label: String, brighter: Bool) -> some View {
        Button { rig.ramp.nudge(brighter: brighter) } label: {
            Image(systemName: symbol)
                .foregroundStyle(brighter ? Color.orange : Color.indigo)
                .frame(width: 40, height: 30)
                .background(Color(.tertiarySystemFill), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
