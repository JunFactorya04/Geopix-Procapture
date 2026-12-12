import SwiftUI

/// Trigger lays out its own controls: trigger outputs with Test buttons, then Bluetooth cards.
struct TriggerSections: View {
    @Environment(BoxStore.self) private var store
    let section: BoxSection
    @State private var showPulseWheel = false
    @State private var forget: String?

    private static let ownKeys: Set<String> = ["tr.pulse", "tr.test", "tr.test1", "tr.beep",
                                               "bt.sony", "bt.phone", "bt.off", "bt.fs", "bt.fp"]

    var body: some View {
        let box = store.box
        let pulse = section.items.first { $0.key == "tr.pulse" }

        Section("Trigger out") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Shutter · G2")
                    if pulse != nil { Text("Pulse width").font(.footnote).foregroundStyle(.secondary) }
                }
                Spacer()
                if let pulse {
                    Button(pulse.format(box.cfg["tr.pulse"])) { showPulseWheel = true }
                        .buttonStyle(.bordered)
                        .monospacedDigit()
                        .opacity(store.isPending("tr.pulse") ? 0.5 : 1)
                        .sheet(isPresented: $showPulseWheel) {
                            NumberWheelSheet(item: pulse, initial: box.cfg["tr.pulse"]) { store.set("tr.pulse", $0) }
                        }
                }
                testButton("tr.test", toast: "Shutter fired")
            }
            HStack {
                Text("Half press · G1")
                Spacer()
                testButton("tr.test1", toast: "Half press fired")
            }
            if let beep = section.items.first(where: { $0.key == "tr.beep" }) {
                SettingRow(item: beep)
            }
        }
        .disabled(!store.isLive)

        Section("Bluetooth") {
            HStack(spacing: 12) {
                bleCard(title: "Camera", symbol: "camera", target: "SONY", paired: box.bondMask & 1 != 0,
                        pairKey: "bt.sony", forgetKey: "bt.fs")
                bleCard(title: "Smartphone", symbol: "iphone", target: "PHONE", paired: box.bondMask & 2 != 0,
                        pairKey: "bt.phone", forgetKey: "bt.fp")
            }
            .plainListRow()
            if box.bleTarget != "OFF" {
                Button("Turn Bluetooth off") { store.act("bt.off") }
                    .disabled(!store.isLive)
            }
        }
        .alert(forget == "bt.fs" ? "Forget the camera?" : "Forget the smartphone?",
               isPresented: Binding(get: { forget != nil }, set: { if !$0 { forget = nil } })) {
            Button("Cancel", role: .cancel) {}
            Button("Forget", role: .destructive) { [key = forget] in if let key { store.act(key) } }
        }

        // Any trigger setting the firmware adds later still shows up.
        SettingsSections(section: section, hiddenKeys: Self.ownKeys, hiddenGroups: ["Bluetooth"])
    }

    private func testButton(_ key: String, toast: String) -> some View {
        Button("Test") { store.act(key, toast: toast) }
            .secondaryActionStyle()
            .disabled(!store.isLive)
    }

    private func bleCard(title: String, symbol: String, target: String, paired: Bool, pairKey: String, forgetKey: String) -> some View {
        let box = store.box
        let active = box.bleTarget == target
        let linked = active && box.bleUp
        let busy = store.isBusy(pairKey)
        let state: String = {
            if linked { return "Connected" }
            if active { return "Connecting… off in \(box.bleSecondsLeft) s" }
            if paired { return "Paired" }
            return "Not paired"
        }()

        return VStack(alignment: .leading, spacing: 10) {
            IconTile(symbol: symbol, color: linked ? .green : (active ? .blue : .gray), size: 36)
                .symbolEffect(.pulse, isActive: active && !linked)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(state).font(.footnote).foregroundStyle(linked ? Color.green : Color.secondary)
                    .lineLimit(2).minimumScaleFactor(0.8)
            }
            Button {
                if pairKey == "bt.sony" {
                    store.act(pairKey, busy: true)
                    store.showToast("Working… a new camera takes about 10 s")
                } else {
                    store.act(pairKey, busy: true, toast: "Now join \"GEOPIX Remote\" in the phone's Bluetooth settings")
                }
            } label: {
                HStack(spacing: 6) {
                    if busy { ProgressView().controlSize(.small) }
                    Text(busy ? "Pairing…" : (pairKey == "bt.sony" && paired ? "Connect" : "Pair"))
                }
                .frame(maxWidth: .infinity, minHeight: 36)
            }
            .primaryActionStyle()
            .disabled(busy || linked || !store.isLive)

            Button("Forget", role: .destructive) { forget = forgetKey }
                .buttonStyle(.borderless)
                .font(.footnote)
                .frame(maxWidth: .infinity)
                .disabled(!paired || !store.isLive)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}
