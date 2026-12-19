import SwiftUI

/// The box's own Bluetooth peers: the Sony camera it fires, and the phone it pairs as a shutter remote.
/// Shown in Trigger and in the Connect tab. With multi-link firmware both run at once and turn off one by one;
/// older firmware has one target at a time, so pairing one side drops the other (said under the cards).
struct BoxBluetoothCards: View {
    @Environment(BoxStore.self) private var store
    @State private var forget: String?

    var body: some View {
        let box = store.box
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                PeerCard(title: "Camera", symbol: "camera", link: box.sonyLink, paired: box.bondMask & 1 != 0,
                         pairKey: "bt.sony", offKey: "bt.so", forgetKey: "bt.fs", forget: $forget)
                PeerCard(title: "Phone remote", symbol: "iphone", link: box.remoteLink, paired: box.bondMask & 2 != 0,
                         pairKey: "bt.phone", offKey: "bt.po", forgetKey: "bt.fp", forget: $forget)
            }
            if !box.multiLink, box.bleActive {
                Button("Turn Bluetooth off") { store.act("bt.off") }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .disabled(!store.isLive)
            }
            Text(footnote(box))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .alert(forget == "bt.fs" ? "Forget the camera?" : "Forget the phone remote?",
               isPresented: Binding(get: { forget != nil }, set: { if !$0 { forget = nil } })) {
            Button("Cancel", role: .cancel) {}
            Button("Forget", role: .destructive) { [key = forget] in if let key { store.act(key) } }
        }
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
    let title: String
    let symbol: String
    let link: PeerLink
    let paired: Bool
    let pairKey: String
    let offKey: String
    let forgetKey: String
    @Binding var forget: String?

    /// "Sony α7 IV" when the box names the paired body, else "Camera".
    private func cameraTitle(_ box: BoxState) -> String {
        if let m = CameraCatalog.model(id: box.st.str("bsP")) { return m.displayName }
        if let n = box.st.str("bsN"), !n.isEmpty { return CameraCatalog.friendlyName(n) }
        return title
    }

    var body: some View {
        let box = store.box
        let busy = store.isBusy(pairKey)
        let isCamera = pairKey == "bt.sony"
        let state: String = {
            switch link {
            case .linked: return "Connected"
            case .waiting:
                let left = isCamera ? box.sonySecondsLeft : box.remoteSecondsLeft
                return left > 0 ? "Connecting… off in \(left) s" : "Connecting…"
            case .off: return paired ? "Paired" : "Not paired"
            }
        }()

        VStack(alignment: .leading, spacing: 10) {
            if isCamera {
                // The paired body when the box reports it (bsP profile ID, bsN model, bsB maker S/C/N).
                CameraPicture(name: box.st.str("bsN"), brand: box.st.str("bsB") ?? "Sony", profileID: box.st.str("bsP"), height: 36,
                              dimmed: link == .off)
                    .overlay(alignment: .bottomTrailing) {
                        Circle().fill(link == .linked ? Color.green : (link == .waiting ? Color.blue : Color.gray))
                            .frame(width: 10, height: 10)
                            .overlay(Circle().strokeBorder(Color(.secondarySystemGroupedBackground), lineWidth: 1.5))
                    }
            } else {
                IconTile(symbol: symbol, color: link == .linked ? .green : (link == .waiting ? .blue : .gray), size: 36)
                    .symbolEffect(.pulse, isActive: link == .waiting)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(isCamera ? cameraTitle(box) : title).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                Text(state).font(.footnote).foregroundStyle(link == .linked ? Color.green : Color.secondary)
                    .lineLimit(2).minimumScaleFactor(0.8)
            }
            if box.multiLink, link != .off {
                Button("Turn off") { store.act(offKey) }
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .secondaryActionStyle()
                    .disabled(!store.isLive)
            } else {
                Button {
                    if isCamera {
                        store.act(pairKey, busy: true)
                        store.showToast("Working… a new camera takes about 10 s")
                    } else {
                        store.act(pairKey, busy: true, toast: "Now join \"GEOPIX Remote\" in the phone's Bluetooth settings")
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

            Button("Forget", role: .destructive) { forget = forgetKey }
                .buttonStyle(.borderless)
                .font(.footnote)
                .frame(maxWidth: .infinity, minHeight: 32)
                .disabled(!paired || !store.isLive)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title), \(state)")
    }
}
