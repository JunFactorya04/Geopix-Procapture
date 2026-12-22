import SwiftUI

/// Trigger lays out its own controls: trigger outputs with Test buttons, then Bluetooth cards.
struct TriggerSections: View {
    @Environment(BoxStore.self) private var store
    let section: BoxSection
    @State private var showPulseWheel = false

    private static let ownKeys: Set<String> = ["tr.pulse", "tr.test", "tr.test1", "tr.beep",
                                               "bt.sony", "bt.phone", "bt.off", "bt.fs", "bt.fp",
                                               "bt.so", "bt.po"]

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
                testButton("tr.test", toast: "Shutter test requested")
            }
            HStack {
                Text("Half press · G1")
                Spacer()
                testButton("tr.test1", toast: "G1 test requested")
            }
            if let beep = section.items.first(where: { $0.key == "tr.beep" }) {
                SettingRow(item: beep)
            }
        }
        .disabled(!store.currentIsConfirmed)

        Section("Bluetooth") {
            // Decided by what the hub reports, never by its name or firmware version.
            if store.current == 0, let version = box.st.int("mcV"), version > 0 {
                if version != 1 {
                    Text("This box uses a newer camera list. Update the app to manage its cameras.")
                        .foregroundStyle(.secondary)
                } else if let f = ShutterFleet(box.st) {
                    ShutterFleetView(fleet: f, label: box.label)
                        .id(store.ble.rememberedID?.uuidString ?? box.label)
                        .plainListRow()
                } else {
                    Text("Waiting for the camera status…").foregroundStyle(.secondary)
                }
            } else {
                BoxBluetoothCards().plainListRow()
            }
        }

        // Any trigger setting the firmware adds later still shows up.
        SettingsSections(section: section, hiddenKeys: Self.ownKeys, hiddenGroups: ["Bluetooth"])
    }

    private func testButton(_ key: String, toast: String) -> some View {
        Button("Test") { store.act(key, toast: toast) }
            .secondaryActionStyle()
            .disabled(!store.currentIsConfirmed)
    }
}
