import SwiftUI

/// Device tab card: which path the app uses now, and setup for Bluetooth and the WiFi router.
struct ConnectionCard: View {
    @Environment(BoxStore.self) private var store
    @State private var showPair = false
    @State private var showRouter = false
    @State private var confirmForgetRouter = false

    var body: some View {
        let box = store.hub
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Connection").font(.headline)
                Spacer()
                Label(store.isDemo ? "Demo" : store.transport.title, systemImage: store.isDemo ? "play.rectangle" : store.transport.symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(store.transport == .none ? Color.secondary : Color.green)
            }

            row(symbol: "dot.radiowaves.left.and.right", title: "Bluetooth",
                detail: bluetoothText, ok: store.ble.isOpen) {
                if store.ble.rememberedID == nil {
                    Button("Pair") { showPair = true }
                } else {
                    Menu("Change") {
                        Button("Pair another box") { showPair = true }
                        Button("Forget this box", role: .destructive) { store.forgetBluetooth() }
                    }
                }
            }

            Divider()

            row(symbol: "wifi.router", title: "WiFi router",
                detail: box.hasSnapshot ? box.routerStateText : "—", ok: box.routerState == 2) {
                if box.routerState == 0 {
                    Button("Set up") { showRouter = true }
                        .disabled(!store.ble.isOpen && !store.isDemo)
                } else {
                    Menu("Change") {
                        Button("Use another network") { showRouter = true }
                        Button("Forget network", role: .destructive) { confirmForgetRouter = true }
                    }
                    .disabled(!store.isLive)
                }
            }

            Divider()

            row(symbol: "wifi", title: "Box WiFi",
                detail: boxWiFiText(box), ok: store.transport == .boxWiFi) {
                EmptyView()
            }

            Text(footnote)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding()
        .card()
        .sheet(isPresented: $showPair) { BluetoothPairSheet() }
        .sheet(isPresented: $showRouter) { RouterSheet() }
        .confirmationDialog("Forget the WiFi network on the box?", isPresented: $confirmForgetRouter, titleVisibility: .visible) {
            Button("Forget network", role: .destructive) { store.forgetRouter() }
        }
    }

    private var bluetoothText: String {
        let ble = store.ble
        switch ble.radio {
        case .off: return "Bluetooth is off on this iPhone"
        case .unauthorized: return "Allow Bluetooth in Settings › Geopix"
        case .unsupported: return "Not available on this device"
        default: break
        }
        if ble.isOpen { return "Connected · keeps the box live in the background" }
        if ble.connectingID != nil || ble.rememberedID != nil { return "Waiting for the box…" }
        return "Not paired"
    }

    private func boxWiFiText(_ box: BoxState) -> String {
        guard box.hasSnapshot else { return "Join GEOPIX-… in the iPhone's WiFi settings" }
        let name = box.name ?? "GEOPIX"
        if store.transport == .boxWiFi { return "\(name) · this iPhone is on it" }
        let n = box.wifiClients
        return n == 0 ? "\(name) · off or no phones" : "\(name) · \(n) phone\(n == 1 ? "" : "s")"
    }

    private var footnote: String {
        "The app controls the box over Bluetooth, also with the screen locked. The router setting puts the box on your WiFi (for updates). The box's own WiFi with its web page is the backup."
    }

    private func row<Action: View>(symbol: String, title: String, detail: String, ok: Bool,
                                   @ViewBuilder action: () -> Action) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(ok ? Color.green : Color.secondary)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            action()
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }
}

/// Lists Geopix boxes advertising over Bluetooth; tapping one pairs (passkey shown on the box).
struct BluetoothPairSheet: View {
    @Environment(BoxStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// The box tapped here; the sheet closes only when that box links, not another one.
    @State private var tapped: UUID?
    /// A box tapped while another one is linked: asks before leaving the linked box.
    @State private var switchTo: BLELink.Found?

    var body: some View {
        let ble = store.ble
        NavigationStack {
            List {
                Section {
                    Label("Tap a box: it shows a 6-digit code, type it when iOS asks. A box paired before links without a code.",
                          systemImage: "info.circle")
                        .font(.subheadline)
                }
                Section {
                    if ble.found.isEmpty {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text(ble.radio == .off ? "Turn on Bluetooth" : "Looking for Geopix boxes…")
                                .foregroundStyle(.secondary)
                        }
                    }
                    ForEach(ble.found) { item in
                        Button {
                            if ble.isOpen, ble.rememberedID == item.id {
                                dismiss()
                            } else if ble.isOpen || ble.connectingID != nil {
                                switchTo = item
                            } else {
                                pick(item.id)
                            }
                        } label: {
                            HStack {
                                Label {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(item.name)
                                        Text(ble.rememberedID == item.id ? "Paired" : "Tap to pair")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                } icon: {
                                    Image(systemName: "shippingbox")
                                }
                                Spacer()
                                if ble.connectingID == item.id {
                                    ProgressView()
                                } else if ble.isOpen, ble.rememberedID == item.id {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                } else {
                                    SignalBars(rssi: item.rssi)
                                }
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                } header: {
                    Text("Nearby boxes")
                }
                if let error = ble.pairError {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle("Pair over Bluetooth")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .confirmationDialog(switchTitle, isPresented: Binding(
                get: { switchTo != nil }, set: { if !$0 { switchTo = nil } }
            ), titleVisibility: .visible) {
                if let item = switchTo {
                    Button("Disconnect and connect \(item.name)") { pick(item.id) }
                }
                Button("Cancel", role: .cancel) { switchTo = nil }
            } message: {
                Text("The app talks to one box at a time. Other boxes join through it in Boxes.")
            }
            .onAppear { ble.scan() }
            .onDisappear { ble.stopScan() }
            .onChange(of: ble.connectingID) { _, id in if id == nil { ble.resumeScan() } }
            .onChange(of: ble.isOpen) { _, open in
                if open, let tapped, ble.rememberedID == tapped { dismiss() }
            }
        }
    }

    private func pick(_ id: UUID) {
        switchTo = nil
        tapped = id
        store.ble.connect(id)
    }

    private var switchTitle: String {
        let ble = store.ble
        let current = ble.found.first { $0.id == (ble.connectingID ?? ble.rememberedID) }?.name ?? "the current box"
        return "Disconnect \(current)?"
    }
}

private struct SignalBars: View {
    let rssi: Int

    var body: some View {
        let level = rssi > -60 ? 3 : (rssi > -75 ? 2 : 1)
        Image(systemName: "cellularbars", variableValue: Double(level) / 3)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Signal \(level) of 3")
    }
}

/// Sends the router's name and password to the box over Bluetooth.
struct RouterSheet: View {
    @Environment(BoxStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var ssid = ""
    @State private var password = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Network name", text: $ssid)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Password", text: $password)
                } footer: {
                    Text("2.4 GHz network. The name and password go to the box over the encrypted Bluetooth link and stay on the box.")
                }
            }
            .navigationTitle("WiFi router")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Join") {
                        if store.joinRouter(ssid: ssid, password: password) { dismiss() }
                    }
                    .disabled(ssid.isEmpty || ssid.utf8.count > 32 || password.utf8.count > 63)
                }
            }
        }
    }
}
