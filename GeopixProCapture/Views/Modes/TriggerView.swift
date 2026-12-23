import SwiftUI

/// Trigger lays out its own controls: trigger outputs with Test buttons, then Bluetooth cards.
struct TriggerSections: View {
    @Environment(BoxStore.self) private var store
    let section: BoxSection

    private static let ownKeys: Set<String> = ["tr.pulse", "tr.focus", "tr.test", "tr.test1", "tr.beep",
                                               "bt.sony", "bt.phone", "bt.off", "bt.fs", "bt.fp",
                                               "bt.so", "bt.po"]

    var body: some View {
        let box = store.box
        let fleet = store.current == 0 ? ShutterFleet(box.st) : nil

        // One value each for every mode: Auto Shoot, Timelapse, Trail and the Bluetooth cameras use them too.
        Section("Trigger out") {
            HStack {
                Text("Shutter")
                Spacer()
                if let pulse = item("tr.pulse") { value(pulse) }
                testButton("tr.test", name: "Test shutter", toast: "Shutter test requested")
            }
            HStack {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Focus Delay")
                    Text((box.cfg["as.af"] ?? 0) != 0 ? "Half press before the shutter" : "Used when Auto Shoot focus is AF")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                Spacer()
                if let focus = item("tr.focus") ?? box.section("as")?.items.first(where: { $0.key == "as.focus" }) { value(focus) }
                testButton("tr.test1", name: "Test half press", toast: "Half press sent on the cable")
            }
            if let beep = section.items.first(where: { $0.key == "tr.beep" }) {
                SettingRow(item: beep)
            }
        }
        .disabled(!store.currentIsConfirmed)

        Section {
            // Decided by what the hub reports, never by its name or firmware version.
            if store.current == 0, let version = box.st.int("mcV"), version > 0 {
                if version != 1 {
                    Text("This box uses a newer camera list. Update the app to manage its cameras.")
                        .foregroundStyle(.secondary)
                } else if let fleet {
                    ShutterFleetView(fleet: fleet, label: box.label)
                        .id(store.ble.rememberedID?.uuidString ?? box.label)
                        .plainListRow()
                } else {
                    Text("Waiting for the camera status…").foregroundStyle(.secondary)
                }
            } else {
                BoxBluetoothCards().plainListRow()
            }
        } header: {
            HStack {
                Text("Bluetooth")
                Spacer()
                if let fleet {
                    Text("Box \(box.label) · \(3 - fleet.free)/3 in use")
                        .monospacedDigit()
                        .foregroundStyle(fleet.free == 0 ? Color.orange : Color.secondary)
                }
            }
        }

        // Any trigger setting the firmware adds later still shows up.
        SettingsSections(section: section, hiddenKeys: Self.ownKeys, hiddenGroups: ["Bluetooth"])
    }

    private func item(_ key: String) -> SettingItem? { section.items.first { $0.key == key } }

    private func value(_ item: SettingItem) -> some View {
        NumberSettingButton(item: item).opacity(store.isPending(item.key ?? "") ? 0.5 : 1)
    }

    private func testButton(_ key: String, name: String, toast: String) -> some View {
        Button("Test") { store.act(key, toast: toast) }
            .secondaryActionStyle()
            .controlSize(.small)
            .disabled(!store.currentIsConfirmed)
            .accessibilityLabel(name)
    }
}
