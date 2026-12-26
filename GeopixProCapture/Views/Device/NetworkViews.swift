import SwiftUI
import NetworkExtension

/// Device tab: the WiFi this iPhone and the cameras share, and which cameras are linked. Works with no
/// box linked. (Connection › WiFi router above is the box's own setting.)
struct NetworkCard: View {
    @Environment(CameraRig.self) private var rig
    @Environment(Navigator.self) private var nav
    /// Live View was tapped in the sheet: the tab changes once the sheet has closed.
    @State private var goLive = false
    @State private var open = UserDefaults.standard.bool(forKey: "demoNetworkOpen") || DemoMode.team != nil
    private let book = NetworkBook.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Network").font(.headline)
                Spacer()
                Button("Open") { open = true }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("Open Network")
            }
            NetworkRow(book: book)
            ForEach(rig.slots) { slot in
                Divider()
                HStack(spacing: 12) {
                    CameraPicture(name: slot.reportedName, brand: slot.entry?.brand, height: 30, dimmed: slot.isOffline)
                        .frame(width: 44, height: 30)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(slot.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(status(slot)).font(.footnote)
                            .foregroundStyle(slot.model.statusColor(offline: slot.isOffline))
                    }
                }
            }
            Text("This iPhone and your cameras. The box stays on Bluetooth.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .card()
        .onAppear { book.watch() }
        .onChange(of: nav.teamLink, initial: true) { _, link in if link != nil { open = true } }
        .sheet(isPresented: $open, onDismiss: {
            guard goLive else { return }
            goLive = false
            nav.tab = .live
        }) {
            NetworkSheet { goLive = true }
        }
    }

    private func status(_ slot: CameraSlot) -> String {
        if slot.model.stranger != nil { return "Different camera" }
        if slot.isOffline { return "Offline" }
        if slot.model.connection == .connecting { return "Connecting…" }
        return "Live"
    }
}

/// Symbol, name and address of the current network.
private struct NetworkRow: View {
    let book: NetworkBook

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(book.kind == .none ? Color.secondary : Color.green)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(book.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(book.current.map(\.address) ?? "Join a WiFi or turn on Personal Hotspot")
                    .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch book.kind {
        case .none: return "wifi.slash"
        case .hotspot: return "personalhotspot"
        case .camera: return "camera"
        case .wifi, .box: return "wifi"
        }
    }
}

// MARK: - Sheet

struct NetworkSheet: View {
    @Environment(Navigator.self) private var nav
    /// My cameras or Team.
    @State private var team = DemoMode.team != nil
    @State private var station = TeamStation()
    @Environment(CameraRig.self) private var rig
    @Environment(\.dismiss) private var dismiss
    /// Called just before the sheet closes to show Live View.
    let onLive: () -> Void
    @State private var scanner = CameraScanner()
    @State private var renaming = false
    @State private var newName = ""
    private let book = NetworkBook.shared

    /// Answering now, then used on this network before; linked ones have their own rows.
    private var others: [(entry: CameraEntry, online: Bool)] {
        let found = scanner.found.filter { !rig.isConnected($0) }.map { (entry: rig.known($0), online: true) }
        let before = rig.recents.filter { r in
            !r.isUSB && r.network != nil && r.network == book.current?.subnet && !rig.isConnected(r)
                && !scanner.found.contains { $0.id == r.id }
        }.map { (entry: $0, online: false) }
        return found + before
    }

    var body: some View {
        NavigationStack {
            Group {
                if team {
                    TeamPanel(station: station, team: $team)
                } else {
                    List {
                        networkSection
                        camerasSection
                        Section {
                            NavigationLink { JoinNetworkView() } label: {
                                row("Join another WiFi", "iOS asks before it switches")
                            }
                            if !book.saved.isEmpty {
                                NavigationLink { SavedNetworksView() } label: {
                                    row("Saved networks", book.saved.map(\.title).joined(separator: ", "))
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(12)
            .navigationTitle("Network")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Network mode", selection: $team) {
                        Text("My cameras").tag(false)
                        Text("Team").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 210)
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .alert("Name this network", isPresented: $renaming) {
                TextField("Home", text: $newName)
                Button("Cancel", role: .cancel) {}
                Button("Save") { book.rename(newName) }
            } message: {
                Text("For you only. Networks are told apart by their address range (\(book.current?.subnet ?? "").x).")
            }
        }
        .onAppear {
            book.watch()
            if nav.teamLink != nil { team = true }
            else if !team { scanner.scan(first: rig.recents.filter { !rig.isConnected($0) }) }
        }
        .onChange(of: nav.teamLink) { _, link in if link != nil { team = true } }
        .onChange(of: team) { _, active in
            if active { scanner.stop() }
            else { book.refresh(); scanner.scan(first: rig.recents.filter { !rig.isConnected($0) }) }
        }
        .onDisappear { scanner.stop() }
        .onChange(of: book.current?.address) { _, _ in if !team { scanner.scan(first: rig.recents.filter { !rig.isConnected($0) }) } }
        .onChange(of: scanner.found) { _, found in if !team { rig.autoConnect(found) } }
    }

    @ViewBuilder
    private var networkSection: some View {
        Section {
            HStack {
                NetworkRow(book: book)
                Spacer(minLength: 8)
                if book.kind == .wifi {
                    Button("Rename") {
                        newName = book.entry?.name ?? ""
                        renaming = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            if book.kind != .none {
                Toggle(isOn: Binding(get: { book.autoConnect }, set: { book.setAutoConnect($0) })) {
                    row("Connect my cameras by itself", "Only cameras you linked before")
                }
            }
        } footer: {
            switch book.kind {
            case .wifi: Text("Shared network: anyone on this WiFi can reach the cameras.")
            case .box: Text("Too slow for live view. Put the cameras and this iPhone on a router or the iPhone hotspot.")
            default: EmptyView()
            }
        }
    }

    private var camerasSection: some View {
        Section {
            ForEach(rig.slots) { slot in
                LinkedCameraRow(slot: slot, onNetwork: book.kind != .none) {
                    rig.selectedID = slot.id
                    onLive()
                    dismiss()
                }
                .swipeActions {
                    Button("Disconnect", role: .destructive) { rig.remove(slot) }
                }
            }
            ForEach(others, id: \.entry.id) { item in
                HStack(spacing: 12) {
                    CameraPicture(name: item.entry.name, brand: item.entry.brand, height: 30, dimmed: !item.online)
                        .frame(width: 44, height: 30)
                        .accessibilityHidden(true)
                    row(item.entry.name.isEmpty ? "\(item.entry.brand) camera" : CameraCatalog.friendlyName(item.entry.name),
                        item.entry.host + (item.online ? "" : " · not answering"))
                    Spacer(minLength: 8)
                    Button("Connect") { rig.connect(item.entry) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(rig.isFull)
                }
            }
            if rig.slots.isEmpty, others.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(scanner.scanning ? "Looking for cameras…"
                         : "No camera answered. Turn on Remote Shooting (Sony) or CCAPI (Canon) and join the same WiFi. Geopix also needs Local Network in Settings.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if !scanner.scanning {
                        OpenSettingsButton(title: "Open Geopix settings").font(.footnote).buttonStyle(.borderless)
                    }
                }
            }
        } header: {
            HStack {
                Text("Cameras")
                Spacer()
                Button {
                    scanner.scan(first: rig.recents.filter { !rig.isConnected($0) })
                } label: {
                    // Both states keep the same width.
                    ZStack {
                        Text("Find").opacity(scanner.scanning ? 0 : 1)
                        if scanner.scanning { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(scanner.scanning)
                .accessibilityLabel("Find cameras")
            }
            .textCase(nil)
        }
    }

    private func row(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
            Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
        }
    }
}

private struct LinkedCameraRow: View {
    @Environment(CameraRig.self) private var rig
    let slot: CameraSlot
    let onNetwork: Bool
    let openLive: () -> Void

    var body: some View {
        let model = slot.model
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                CameraPicture(name: model.stranger?.name ?? slot.reportedName, brand: slot.entry?.brand, height: 30, dimmed: slot.isOffline)
                    .frame(width: 44, height: 30)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.stranger.map { CameraCatalog.friendlyName($0.name) } ?? slot.title)
                        .font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(detail).font(.footnote).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                        .foregroundStyle(model.stranger == nil ? Color.secondary : Color.orange)
                }
                Spacer(minLength: 8)
                action.controlSize(.small)
            }
            if let entry = slot.entry, !entry.isUSB {
                CheckStrip(check: CameraCheck(model, onNetwork: onNetwork), different: model.stranger != nil)
            }
            if slot.isOffline, model.stranger == nil, let error = model.lastError {
                Text(error).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private var detail: String {
        let model = slot.model
        guard let entry = slot.entry else { return "Built-in demo lens" }
        if model.stranger != nil { return "Not the camera you linked here" }
        let place = entry.isUSB ? "USB-C cable" : (entry.host.isEmpty ? "Looking for it" : entry.host)
        switch model.connection {
        case .connected: return "\(place) · \(Int(model.fps.rounded())) fps"
        case .connecting: return "\(place) · connecting…"
        case .demo: return "\(place) · offline"
        }
    }

    @ViewBuilder
    private var action: some View {
        if slot.model.stranger != nil {
            Button("Use it") { rig.reconnect(slot) }.buttonStyle(.bordered)
        } else if slot.isOffline {
            Button("Reconnect") { rig.reconnect(slot) }.buttonStyle(.bordered)
        } else if slot.model.connection == .connecting {
            Button("Cancel") { rig.remove(slot) }.buttonStyle(.bordered)
        } else {
            Button("Live View", action: openLive).buttonStyle(.borderedProminent)
        }
    }
}

/// Network, Answers, Your camera, Live: four equal columns that never change size.
private struct CheckStrip: View {
    let check: CameraCheck
    let different: Bool

    var body: some View {
        HStack(spacing: 6) {
            step("Network", check.network)
            step("Answers", check.answers)
            step(different ? "Different" : "Your camera", check.identity)
            step("Live", check.live)
        }
    }

    private func step(_ title: String, _ state: CameraCheck.State) -> some View {
        VStack(spacing: 4) {
            Capsule().fill(color(state)).frame(height: 3)
            Text(title).font(.caption2).lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(state == .waiting ? Color.secondary : Color.primary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(word(state))")
    }

    private func color(_ state: CameraCheck.State) -> Color {
        switch state {
        case .done: return .green
        case .active: return .yellow
        case .problem: return .orange
        case .waiting: return Color(.systemGray4)
        }
    }

    private func word(_ state: CameraCheck.State) -> String {
        switch state {
        case .done: return "done"
        case .active: return "checking"
        case .problem: return "needs attention"
        case .waiting: return "waiting"
        }
    }
}

// MARK: - Join and saved networks

/// Joins a WiFi the user types. iOS shows its own question; the password is handed to iOS and dropped.
struct JoinNetworkView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var ssid = ""
    @State private var password = ""
    @State private var joining = false
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                TextField("Network name", text: $ssid)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Password", text: $password)
            } footer: {
                Text("iOS asks before it switches and keeps the network on this iPhone. Geopix does not store the password. The box is not changed.")
            }
            Section {
                Button(joining ? "Joining…" : "Join") { join() }
                    .disabled(joining || ssid.isEmpty || !(8...63).contains(password.count))
            } footer: {
                if let problem { Text(problem).foregroundStyle(.orange) }
            }
        }
        .navigationTitle("Join another WiFi")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { password = "" }
    }

    private func join() {
        joining = true
        problem = nil
        let credentials = WiFiJoiner.Credentials(ssid: ssid, password: password)
        Task {
            do {
                try await WiFiJoiner.join(credentials)
                // iOS took the network; the Network page shows the address once the phone is on it.
                dismiss()
            } catch {
                problem = Self.message(error, ssid: credentials.ssid)
            }
            password = ""
            joining = false
        }
    }

    static func message(_ error: Error, ssid: String) -> String {
        let e = error as NSError
        if e.domain == NEHotspotConfigurationErrorDomain, e.code == NEHotspotConfigurationError.userDenied.rawValue {
            return "Cancelled. This iPhone stays on its current network."
        }
        return "Geopix could not join by itself (\(e.localizedDescription)). Join \(ssid) in iPhone Settings › Wi-Fi, then come back here."
    }
}

private struct SavedNetworksView: View {
    private let book = NetworkBook.shared

    var body: some View {
        List {
            Section {
                ForEach(book.saved) { network in
                    HStack {
                        Text(network.title)
                        Spacer()
                        Text("\(network.subnet).x").foregroundStyle(.secondary).monospacedDigit()
                    }
                    .swipeActions {
                        Button("Forget", role: .destructive) { book.forget(network) }
                    }
                }
            } footer: {
                Text("Swipe to forget a name. The WiFi itself stays in iPhone Settings, and your cameras stay remembered.")
            }
        }
        .navigationTitle("Saved networks")
        .navigationBarTitleDisplayMode(.inline)
    }
}
