import SwiftUI

/// A camera belongs to a box. The last card is the selected box's HID role.
struct BoxBluetoothCards: View {
    @Environment(BoxStore.self) private var store

    var body: some View {
        let box = store.box
        let indices = store.current == 0 ? [0] + store.hub.members.map(\.slot) : [store.current]
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10, alignment: .top), GridItem(.flexible(), alignment: .top)], spacing: 10) {
                ForEach(indices, id: \.self) { index in
                    PeerCard(index: index, isCamera: true)
                        .id("cam-\(index)-\(store.label(of: index))")
                }
                PeerCard(index: store.current, isCamera: false)
            }
            if store.current != 0 {
                Button("Show all boxes") { store.select(box: 0) }.buttonStyle(.borderless)
            }
            if !box.multiLink, box.bleActive {
                Button("Turn Bluetooth off") { store.act("bt.off") }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .disabled(!store.currentIsConfirmed)
            }
            Text("Test fires Box " + store.label(of: store.current) + ". G2 can also fire connected Bluetooth shutters.")
                .font(.footnote).foregroundStyle(.secondary)
            Text(footnote(box))
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { store.triggerWatching = true }
        .onDisappear { store.triggerWatching = false }
    }

    private func footnote(_ box: BoxState) -> String {
        if box.multiLink {
            return "Camera and phone remote work together: each shot fires the camera first, then presses the phone's shutter once. Bulb runs on the camera only."
        }
        return "This box firmware links one at a time: pairing the phone remote turns the camera link off, and back. Update the box for both at once."
    }
}

private struct PeerCard: View {
    @Environment(BoxStore.self) private var store
    let index: Int
    let isCamera: Bool
    @State private var pendingID: String?
    private var title: String { isCamera ? "Camera" : "Phone remote" }
    private var pairKey: String { isCamera ? "bt.sony" : "bt.phone" }
    private var offKey: String { isCamera ? "bt.so" : "bt.po" }

    private func valid(_ label: String) -> Bool {
        store.isLive && store.isOnline(index) && store.label(of: index) == label &&
        store.state(index).label == label && store.state(index).hasSnapshot && store.current == index
    }

    /// "Sony α7 IV" when the box names the paired body, else "Camera".
    private func cameraTitle(_ box: BoxState) -> String {
        if let m = CameraCatalog.model(id: box.st.str("bsP")) { return m.displayName }
        if let n = box.st.str("bsN"), !n.isEmpty { return CameraCatalog.friendlyName(n) }
        return title
    }

    var body: some View {
        let box = store.state(index)
        let label = store.label(of: index)
        let online = store.isLive && store.isOnline(index)
        let ready = online && box.label == label && (box.multiLink || box.hasSnapshot)
        let link: PeerLink = ready ? (isCamera ? box.sonyLink : box.remoteLink) : .off
        let paired = ready && (box.bondMask & (isCamera ? 1 : 2)) != 0
        let busy = store.isBusy(pairKey, box: index)
        let uuid = store.isDemo ? "demo" : store.ble.rememberedID?.uuidString
        let profile = box.st.str("bsP") ?? box.st.str("bsN") ?? "unknown"
        let identity = "cameraPlacement.v2." + (uuid ?? "") + "." + label + "." + profile
        let state: String = {
            if !ready { return online ? "Waiting for status" : "Offline" }
            switch link {
            case .linked: return "Connected"
            case .waiting:
                let left = isCamera ? box.sonySecondsLeft : box.remoteSecondsLeft
                return left > 0 ? "Connecting… off in \(left) s" : "Connecting…"
            case .off: return paired ? "Paired" : "Not paired"
            }
        }()

        VStack(alignment: .leading, spacing: 10) {
            if isCamera && ready && uuid != nil && (paired || link == .linked) {
                CameraPlacement(key: identity, label: label).id(identity).font(.caption)
            } else {
                Text("Box " + label).font(.caption).foregroundStyle(.secondary)
            }
            if isCamera && ready {
                // The paired body when the box reports it (bsP profile ID, bsN model, bsB maker S/C/N).
                CameraPicture(name: box.st.str("bsN"), brand: box.st.str("bsB") ?? "Sony", profileID: box.st.str("bsP"), height: 36,
                              dimmed: link == .off)
                    .overlay(alignment: .bottomTrailing) {
                        Circle().fill(link == .linked ? Color.green : (link == .waiting ? Color.blue : Color.gray))
                            .frame(width: 10, height: 10)
                            .overlay(Circle().strokeBorder(Color(.secondarySystemGroupedBackground), lineWidth: 1.5))
                    }
            } else {
                IconTile(symbol: isCamera ? "camera" : "iphone", color: link == .linked ? .green : (link == .waiting ? .blue : .gray), size: 36)
                    .symbolEffect(.pulse, isActive: link == .waiting)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(isCamera && ready ? cameraTitle(box) : title).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                Text(state).font(.footnote).foregroundStyle(link == .linked ? Color.green : Color.secondary)
                    .lineLimit(2).minimumScaleFactor(0.8)
            }
            if index != store.current {
                Button("Select Box " + label) {
                    if store.isOnline(index), store.label(of: index) == label { store.select(box: index) }
                }.secondaryActionStyle().disabled(!online)
            } else if !valid(label) || !ready {
                ProgressView().opacity(online ? 1 : 0).frame(maxWidth: .infinity, minHeight: 36)
            } else if box.multiLink, link != .off {
                Button("Turn off") { if valid(label) { store.act(offKey, box: index) } }
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .secondaryActionStyle()
                    .disabled(!store.isLive)
            } else {
                Button {
                    guard valid(label) else { return }
                    if isCamera {
                        store.act(pairKey, box: index, busy: true)
                        store.showToast("Working… a new camera takes about 10 s")
                    } else {
                        store.act(pairKey, box: index, busy: true, toast: "Now join \"GEOPIX-<box> REMOTE\" in the phone's Bluetooth settings")
                    }
                } label: {
                    HStack(spacing: 6) {
                        if busy { ProgressView().controlSize(.small) }
                        Text(busy ? "Pairing…" : (isCamera && paired ? "Connect" : "Pair"))
                    }
                    .frame(maxWidth: .infinity, minHeight: 36)
                }
                .primaryActionStyle()
                .disabled(busy || link == .linked || !store.isLive)
            }

            if isCamera && index == store.current {
                Button("Forget camera", role: .destructive) { pendingID = identity }
                .buttonStyle(.borderless)
                .font(.footnote)
                .frame(maxWidth: .infinity, minHeight: 32)
                .disabled(!paired || !valid(label) || busy)
                .alert("Forget camera on Box " + label + "?", isPresented: Binding(
                    get: { pendingID != nil }, set: { if !$0 { pendingID = nil } })) {
                    Button("Cancel", role: .cancel) {}
                    Button("Forget", role: .destructive) { [target = pendingID] in
                        if valid(label), target == identity, paired { store.act("bt.fs", box: index) }
                    }
                }
            } else if !isCamera {
                ForgetRemoteButton(index: index, label: label, enabled: paired && valid(label) && !busy)
                    .frame(maxWidth: .infinity, minHeight: 32)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title), \(state)")
    }
}

/// Forgets the phone used as shutter remote. When that phone is the one running this app, the pairing is
/// shared and only turning the remote off is offered; older firmware cannot tell, so the user is asked.
struct ForgetRemoteButton: View {
    @Environment(BoxStore.self) private var store
    let index: Int
    let label: String
    let enabled: Bool
    @State private var asking = false

    var body: some View {
        let shared = store.state(index).remoteSharesApp
        Group {
            if shared == true {
                Text("Shared with this app")
                    .foregroundStyle(.secondary)
                    .accessibilityHint("Turn the remote off instead of forgetting it")
            } else {
                Button("Forget phone", role: .destructive) { asking = true }
                    .buttonStyle(.borderless)
                    .disabled(!enabled)
            }
        }
        .font(.footnote)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .alert("Forget the phone remote on Box \(label)?", isPresented: $asking) {
            if shared == nil {
                Button("It is another phone: forget", role: .destructive) { send("bt.fp") }
                Button("It is this iPhone: turn off only") { send("bt.po") }
            } else {
                Button("Forget", role: .destructive) { send("bt.fp") }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(shared == nil
                 ? "If this iPhone is the remote, forgetting it can also disconnect this app from the box."
                 : "That phone has to pair again to be used as a remote. This app stays connected.")
        }
    }

    private func send(_ key: String) {
        guard enabled, store.label(of: index) == label, store.state(index).label == label else { return }
        store.act(key, box: index)
    }
}

/// The note belongs to this installation and camera position, not a unique body serial.
struct CameraPlacement: View {
    let label: String
    /// The fleet cards already say which camera this is, so they show only the note.
    var noteOnly = false
    @AppStorage private var note: String
    @State private var editing = false
    @State private var draft = ""

    init(key: String, label: String, noteOnly: Bool = false) {
        self.label = label
        self.noteOnly = noteOnly
        _note = AppStorage(wrappedValue: "", key)
    }

    var body: some View {
        Button {
            draft = note
            editing = true
        } label: {
            Label((noteOnly ? "" : "Box \(label) · ") + (note.isEmpty ? "Name this position" : note),
                  systemImage: "mappin.and.ellipse")
                .lineLimit(1)
        }
        .buttonStyle(.borderless)
        .alert("Camera position · Box \(label)", isPresented: $editing) {
            TextField("Finish line · left", text: $draft)
            Button("Save") {
                note = String(draft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saved on this iPhone for this camera position. Check the note after swapping bodies.")
        }
    }
}
