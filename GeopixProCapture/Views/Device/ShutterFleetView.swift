import SwiftUI

/// Trigger › Bluetooth for a box that drives several cameras: CAM 1-3 and the phone remote share three
/// shutter places. Every card has the same rows whatever its state, so nothing moves when a value changes.
struct ShutterFleetView: View {
    @Environment(BoxStore.self) private var store
    let fleet: ShutterFleet
    let label: String
    /// Bitmask of the targets picked for "Shoot selected".
    @State private var selected = 0
    @State private var removing: ShutterFleet.Camera?

    private static let shootKey = "mc.t1"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Box " + label).font(.headline)
                Spacer()
                Text("\(3 - fleet.free)/3 shutter targets").font(.subheadline).monospacedDigit()
            }
            .padding(.horizontal, 16) // the list row clips its corners
            Text(fleet.free == 0
                 ? "All 3 places are taken. Pause one target to add another. App control stays connected."
                 : "Put only one camera in remote pairing mode, then tap Pair auto. App control takes no place.")
                .font(.footnote)
                .foregroundStyle(fleet.free == 0 ? Color.orange : Color.secondary)
                .lineLimit(2, reservesSpace: true)
                .padding(.horizontal, 16)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10, alignment: .top), GridItem(.flexible(), alignment: .top)], spacing: 10) {
                ForEach(fleet.cameras) { cameraCard($0) }
                phoneCard
            }
            Button {
                guard fleet.permits(selected) else { return }
                send(Self.shootKey, selected, timeout: 3, toast: "Shutter command sent")
            } label: {
                Label("Shoot selected (\(selected.nonzeroBitCount))", systemImage: "camera.fill")
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .primaryActionStyle()
            .disabled(!fleet.permits(selected) || store.isBusy(Self.shootKey, box: 0))
            Text("Only the ticked targets fire here. The G2 Test above also fires the wired output and every connected shutter.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
        }
        .disabled(!isCurrent)
        .onChange(of: fleet.ready) { _, ready in selected &= ready }
        // Another body in a slot: the ticks were meant for the old one.
        .onChange(of: fleet.cameras.map(\.suffix)) { _, _ in selected = 0 }
        .alert("Remove this camera?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { cam in
            Button("Cancel", role: .cancel) {}
            Button("Remove CAM \(cam.id)", role: .destructive) {
                // The slot may have changed while the question was up.
                guard fleet.cameras[cam.id - 1].suffix == cam.suffix else { return }
                send("mc.f\(cam.id)")
            }
        } message: { cam in
            Text("CAM \(cam.id) · \(cam.bodyName) · \(cam.suffix). The box keeps its Bluetooth pairing.")
        }
    }

    /// This view still shows the hub that is linked now.
    private var isCurrent: Bool {
        store.current == 0 && store.currentIsConfirmed && store.hub.label == label
    }

    private func send(_ key: String, _ value: Int = 0, timeout: TimeInterval = BoxStore.busyTimeout, toast: String? = nil) {
        guard isCurrent, !store.isBusy(key, box: 0) else { return }
        store.act(key, Double(value), box: 0, busy: true, timeout: timeout, toast: toast)
    }

    // MARK: Cards

    private func cameraCard(_ cam: ShutterFleet.Camera) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            tick("CAM \(cam.id)", bit: cam.bit, enabled: cam.online)
            Group {
                if cam.assigned {
                    CameraPicture(name: cam.name, brand: cam.title, height: 36, dimmed: !cam.online)
                } else {
                    Image(systemName: "camera").font(.title).foregroundStyle(.secondary)
                }
            }
            .frame(height: 36)
            Text(cam.assigned ? cam.bodyName : "No camera")
                .font(.caption.bold())
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            CameraPlacement(key: placementKey(cam), label: "\(label) · CAM \(cam.id)", noteOnly: true)
                .id(placementKey(cam))
                .font(.caption)
                .opacity(cam.assigned ? 1 : 0)
                .disabled(!cam.assigned)
                .accessibilityHidden(!cam.assigned)
            HStack(spacing: 4) {
                status(cam.label, on: cam.online)
                Spacer(minLength: 0)
                Text(cam.suffix)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityLabel("Address ends in \(cam.suffix)")
                    .accessibilityHidden(!cam.assigned)
            }
            mainButton(cam)
            timing(cam)
        }
        .fleetCard()
    }

    @ViewBuilder
    private func mainButton(_ cam: ShutterFleet.Camera) -> some View {
        if cam.active {
            wideButton("Pause", enabled: true) { send("mc.d\(cam.id)", toast: "CAM \(cam.id) paused") }
        } else if cam.assigned {
            wideButton("Connect", enabled: fleet.free > 0 && !fleet.busy) {
                send("mc.c\(cam.id)", toast: "Connecting CAM \(cam.id)…")
            }
        } else {
            wideButton("Pair auto", enabled: fleet.free > 0 && !fleet.busy) {
                send("mc.p\(cam.id)", toast: "Looking for a camera in pairing mode…")
            }
        }
    }

    private func timing(_ cam: ShutterFleet.Camera) -> some View {
        Menu {
            if cam.hasHalfPress {
                Menu("Half press · " + timingText(cam.focus, own: cam.ownFocus, cam)) {
                    if cam.overrides != nil {
                        Button("Use shared Focus Delay") { send("mc.h\(cam.id)", -1) }.disabled(!cam.ownFocus)
                    }
                    ForEach([0, 50, 100, 150, 200, 250, 300], id: \.self) { ms in
                        Button("\(ms) ms") { send("mc.h\(cam.id)", ms) }
                    }
                }
            }
            Menu("Hold · " + timingText(cam.hold, own: cam.ownHold, cam)) {
                if cam.overrides != nil {
                    Button("Use shared Shutter pulse") { send("mc.w\(cam.id)", -1) }.disabled(!cam.ownHold)
                }
                ForEach([5, 10, 25, 50, 100, 200, 500], id: \.self) { ms in
                    Button("\(ms) ms") { send("mc.w\(cam.id)", ms) }
                }
            }
            Button("Remove camera", role: .destructive) { removing = cam }
        } label: {
            Label("Settings", systemImage: "slider.horizontal.3").font(.caption).frame(minHeight: 28)
        }
        .disabled(!cam.assigned || fleet.busy)
        .opacity(cam.assigned ? 1 : 0)
        .accessibilityHidden(!cam.assigned)
        .accessibilityLabel("CAM \(cam.id) settings")
    }

    private func timingText(_ ms: Int, own: Bool, _ cam: ShutterFleet.Camera) -> String {
        "\(ms) ms" + (cam.overrides == nil || own ? "" : " (shared)")
    }

    private var phoneCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            tick("Phone", bit: ShutterFleet.phoneBit, enabled: fleet.phone == 2)
            Image(systemName: "iphone").font(.title).frame(height: 36)
            Text("Phone remote").font(.caption.bold()).lineLimit(1)
            Text("Presses the phone's shutter").font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.65)
            status(["Off", "Waiting…", "Connected"][fleet.phone], on: fleet.phone == 2)
            if fleet.phone == 0 {
                wideButton("Enable HID", enabled: fleet.free > 0) {
                    send("bt.phone", toast: "Now join \"GEOPIX-\(label) REMOTE\" in the phone's Bluetooth settings")
                }
            } else {
                wideButton("Stop HID", enabled: true) { send("bt.po", toast: "Phone remote stopped") }
            }
            ForgetRemoteButton(index: 0, label: label, enabled: isCurrent && store.hub.bondMask & 2 != 0)
                .frame(minHeight: 28)
        }
        .fleetCard()
    }

    // MARK: Rows

    private func tick(_ title: String, bit: Int, enabled: Bool) -> some View {
        let on = selected & bit != 0
        // At most 3 fire together; the box never has more than 3 ready targets.
        return Button { selected ^= bit } label: {
            HStack {
                Text(title).font(.subheadline.bold())
                Spacer()
                Image(systemName: on ? "checkmark.circle.fill" : "circle").imageScale(.large)
            }
            .frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!enabled)
        .accessibilityLabel("Select \(title)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func status(_ text: String, on: Bool) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(on ? Color.green : Color.secondary)
            .lineLimit(1)
    }

    private func wideButton(_ title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).lineLimit(1).frame(maxWidth: .infinity, minHeight: 32) }
            .secondaryActionStyle()
            .disabled(!enabled)
    }

    /// The note belongs to this body on this box; another body starts without one.
    private func placementKey(_ cam: ShutterFleet.Camera) -> String {
        let box = store.isDemo ? "demo" : store.ble.rememberedID?.uuidString ?? ""
        return "mc.position.v1.\(box).\(label).\(cam.suffix)"
    }
}

private extension View {
    func fleetCard() -> some View {
        padding(12).frame(maxWidth: .infinity, alignment: .leading).card()
    }
}
