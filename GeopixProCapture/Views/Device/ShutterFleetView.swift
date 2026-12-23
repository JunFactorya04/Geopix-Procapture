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
    @State private var naming: ShutterFleet.Camera?
    @State private var draft = ""

    private static let shootKey = "mc.t1"

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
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
        .alert("Camera position", isPresented: Binding(
            get: { naming != nil }, set: { if !$0 { naming = nil } }
        ), presenting: naming) { cam in
            TextField("Finish line · left", text: $draft)
            Button("Save") {
                UserDefaults.standard.set(String(draft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60)),
                                          forKey: placementKey(cam))
            }
            Button("Cancel", role: .cancel) {}
        } message: { cam in
            Text("CAM \(cam.id) · \(cam.bodyName). Saved on this iPhone.")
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

    /// Three rows: who it is and the tick, the state, the button. The rest is in the menu.
    private func cameraCard(_ cam: ShutterFleet.Camera) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            tick("CAM \(cam.id)", bit: cam.bit, enabled: cam.online) {
                Group {
                    if cam.assigned {
                        CameraPicture(name: cam.name, brand: cam.title, height: 26, dimmed: !cam.online)
                    } else {
                        Image(systemName: "camera").font(.body).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 38, height: 28)
            } detail: {
                Text(cam.assigned ? cam.bodyName : "No camera")
            }
            HStack(spacing: 4) {
                status(cam.label, on: cam.online)
                Spacer(minLength: 0)
                PositionNote(key: placementKey(cam)).id(placementKey(cam)).opacity(cam.assigned ? 1 : 0)
            }
            HStack(spacing: 8) {
                mainButton(cam)
                if cam.assigned { options(cam) }
            }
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
                send("mc.p\(cam.id)", toast: "Put one camera in Bluetooth pairing mode…")
            }
        }
    }

    private func options(_ cam: ShutterFleet.Camera) -> some View {
        Menu {
            Button("Name this position", systemImage: "mappin.and.ellipse") {
                draft = UserDefaults.standard.string(forKey: placementKey(cam)) ?? ""
                naming = cam
            }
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
            Image(systemName: "slider.horizontal.3").frame(width: 30, height: 30).contentShape(Rectangle())
        }
        .disabled(fleet.busy)
        .accessibilityLabel("CAM \(cam.id) settings, address ends in \(cam.suffix)")
    }

    private func timingText(_ ms: Int, own: Bool, _ cam: ShutterFleet.Camera) -> String {
        "\(ms) ms" + (cam.overrides == nil || own ? "" : " (shared)")
    }

    private var phoneCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            tick("Phone", bit: ShutterFleet.phoneBit, enabled: fleet.phone == 2) {
                Image(systemName: "iphone").font(.title3).frame(width: 38, height: 28)
            } detail: {
                Text("Shutter remote")
            }
            HStack(spacing: 4) {
                status(["Off", "Waiting…", "Connected"][fleet.phone], on: fleet.phone == 2)
                Spacer(minLength: 0)
                ForgetRemoteButton(index: 0, label: label, enabled: isCurrent && store.hub.bondMask & 2 != 0)
                    .font(.caption)
            }
            if fleet.phone == 0 {
                wideButton("Enable HID", enabled: fleet.free > 0) {
                    send("bt.phone", toast: "Now join \"\(store.hub.shownName) REMOTE\" in the phone's Bluetooth settings")
                }
            } else {
                wideButton("Stop HID", enabled: true) { send("bt.po", toast: "Phone remote stopped") }
            }
        }
        .fleetCard()
    }

    // MARK: Rows

    private func tick(_ title: String, bit: Int, enabled: Bool, @ViewBuilder picture: () -> some View,
                      @ViewBuilder detail: () -> some View) -> some View {
        let on = selected & bit != 0
        // At most 3 fire together; the box never has more than 3 ready targets.
        return Button { selected ^= bit } label: {
            HStack(spacing: 8) {
                picture()
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.subheadline.bold())
                    // The hidden line keeps the row as high when a long name is scaled down.
                    Text(" ").font(.caption).frame(maxWidth: .infinity)
                        .overlay(alignment: .leading) {
                            detail().font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.65)
                        }
                }
                Spacer(minLength: 0)
                Image(systemName: on ? "checkmark.circle.fill" : "circle").imageScale(.large)
            }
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
        Button(action: action) { Text(title).font(.subheadline).lineLimit(1).frame(maxWidth: .infinity, minHeight: 22) }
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
        padding(10).frame(maxWidth: .infinity, alignment: .leading).card()
    }
}

/// The position note of one camera, read-only on the card and edited from its menu.
private struct PositionNote: View {
    @AppStorage private var note: String

    init(key: String) { _note = AppStorage(wrappedValue: "", key) }

    var body: some View {
        Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
    }
}
