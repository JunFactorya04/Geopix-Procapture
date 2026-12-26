import SwiftUI

/// Live View tab: no camera → find and connect one; one camera → its console; two → the live grid.
struct LiveTabRoot: View {
    @Environment(CameraRig.self) private var rig
    @Environment(BoxStore.self) private var store
    @State private var showCameras = false
    @Environment(Navigator.self) private var nav

    var body: some View {
        content
            .navigationDestination(for: UUID.self) { id in
                if let slot = rig.slots.first(where: { $0.id == id }) {
                    CameraConsole(slot: slot)
                }
            }
            .sheet(isPresented: $showCameras) {
                NavigationStack { CameraDiscoveryView(inSheet: true) }
            }
            .onChange(of: rig.assignedBoxLabels, initial: true) { _, labels in store.watch(labels: labels) }
            // A Sony or Canon on the USB-C port connects by itself ("plug in and go").
            .task { if USBCameraBrowser.isAllowed { USBCameraBrowser.shared.start() } }
            .onChange(of: USBCameraBrowser.shared.found) { old, found in
                // Do not take the data-cable session from Media.
                guard nav.tab == .live, !MediaLibrary.shared.isImporting else { return }
                for item in found where !old.contains(item) {
                    guard let entry = item.entry, [.sony, .canon].contains(entry.cameraBrand), !rig.isFull, !rig.isConnected(entry) else { continue }
                    rig.connect(entry)
                }
            }
            // Already known to be online when the tab opens: no waiting for a search.
            .onChange(of: CameraScanner.shared.found, initial: true) { _, found in connectKnown(found) }
            .onChange(of: nav.tab) { _, _ in connectKnown(CameraScanner.shared.found) }
            .onChange(of: store.hub.members.count) { _, _ in store.watch(labels: rig.assignedBoxLabels) }
    }

    private func connectKnown(_ found: [CameraEntry]) {
        guard nav.tab == .live, rig.slots.isEmpty else { return }
        rig.autoConnect(found)
    }

    @ViewBuilder
    private var content: some View {
        switch rig.slots.count {
        case 0:
            CameraDiscoveryView(inSheet: false)
        case 1:
            CameraConsole(slot: rig.slots[0], onCameras: { showCameras = true })
        default:
            CameraGridView(onCameras: { showCameras = true })
        }
    }
}

// MARK: - Discovery

/// The cameras used before with their state (Connected, Online, Offline), and new ones answering on the phone's
/// network. The list keeps itself up to date.
struct CameraDiscoveryView: View {
    @Environment(CameraRig.self) private var rig
    @Environment(\.dismiss) private var dismiss
    let inSheet: Bool
    private let scanner = CameraScanner.shared
    @State private var showManual = false

    /// One row of My cameras: a linked camera, or one used before.
    private struct Known: Identifiable {
        let id: String
        let slot: CameraSlot?
        let entry: CameraEntry?
    }

    private var online: [CameraEntry] { USBCameraBrowser.shared.found.compactMap(\.entry) + scanner.found }

    private var mine: [Known] {
        let linked = rig.slots.map { Known(id: $0.entry?.id ?? "demo", slot: $0, entry: $0.entry) }
        let before = rig.recents.filter { r in
            !rig.slots.contains { $0.entry?.id == r.id || CameraRig.sameCable($0.entry, r) }
        }
        return linked + before.map { Known(id: $0.id, slot: nil, entry: $0) }
    }

    private var new: [CameraEntry] {
        let known = rig.recents + rig.slots.compactMap(\.entry)
        return online.filter { e in !known.contains { $0.id == e.id || CameraRig.sameCable($0, e) } }
    }

    /// The camera as it answers now (a cable gives it another id each time).
    private func answering(_ entry: CameraEntry) -> CameraEntry? {
        online.first { $0.id == entry.id || CameraRig.sameCable(entry, $0) }
    }

    var body: some View {
        List {
            Section { SearchHeader(scanner: scanner, search: search) }

            if !mine.isEmpty {
                Section {
                    ForEach(mine) { row($0) }
                        .onDelete { places in
                            let rows = mine
                            for i in places where rows.indices.contains(i) { delete(rows[i]) }
                        }
                } header: {
                    Text("My cameras").textCase(nil)
                }
            }

            Section {
                if new.isEmpty {
                    HStack(spacing: 12) {
                        if scanner.scanning { ProgressView() }
                        Text(scanner.scanning ? "Searching…" : "No new camera").foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                }
                ForEach(new) { entry in
                    CameraRow(name: entry.name, brand: entry.brand, title: entry.title, place: entry.place, state: .online,
                              action: "Connect", disabled: rig.isFull) { connect(entry) }
                }
            } header: {
                Text("New on this network").textCase(nil)
            }

            Section {
                Button("Add camera by IP", systemImage: "plus") { showManual = true }
                    .disabled(rig.isFull)
                if DemoMode.launched {
                    Button("Try the demo camera", systemImage: "play.circle") {
                        rig.addDemo()
                        if inSheet { dismiss() }
                    }
                    .disabled(rig.isFull || rig.slots.contains { $0.isDemo })
                }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(14)
        .navigationTitle(inSheet ? "Cameras" : "Live View")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !mine.isEmpty { ToolbarItem(placement: .topBarLeading) { EditButton() } }
            if inSheet {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .refreshable { search() }
        .task {
            while !Task.isCancelled {
                search()
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .onDisappear { scanner.stop() }
        .sheet(isPresented: $showManual) {
            ManualCameraSheet { entry in connect(entry) }
        }
    }

    @ViewBuilder
    private func row(_ known: Known) -> some View {
        if let slot = known.slot {
            let back = slot.isOffline && (slot.entry.flatMap { answering($0) } != nil)
            CameraRow(name: slot.reportedName, brand: slot.entry?.brand, title: slot.title, place: slot.entry?.place ?? "Demo",
                      state: slot.isOffline ? (back ? .online : .offline) : (slot.model.connection == .connecting ? .connecting : .connected),
                      action: back ? "Connect" : (slot.isOffline ? "Delete" : "Disconnect"), disabled: false) {
                if back {
                    rig.reconnect(slot)
                    if inSheet { dismiss() }
                } else if slot.isOffline {
                    delete(known)
                } else {
                    rig.remove(slot)
                }
            }
        } else if let entry = known.entry {
            let now = answering(entry)
            CameraRow(name: entry.name, brand: entry.brand, title: entry.title, place: entry.place, state: now == nil ? .offline : .online,
                      action: now == nil ? "Delete" : "Connect", disabled: now != nil && rig.isFull) {
                if let now { connect(now) } else { delete(known) }
            }
            // A camera that answers only when it is called (asleep, another subnet).
            .contextMenu {
                Button("Connect", systemImage: "link") { connect(entry) }.disabled(rig.isFull)
                Button("Delete", systemImage: "trash", role: .destructive) { delete(known) }
            }
        }
    }

    private func search() { scanner.scan(first: rig.recents.filter { !rig.isConnected($0) }) }

    private func delete(_ known: Known) {
        withAnimation {
            if let entry = known.entry { rig.delete(entry) } else if let slot = known.slot { rig.remove(slot) }
        }
    }

    private func connect(_ entry: CameraEntry) {
        rig.connect(entry)
        if inSheet { dismiss() }
    }
}

private struct SearchHeader: View {
    let scanner: CameraScanner
    let search: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Radar(active: scanner.scanning)
            VStack(alignment: .leading, spacing: 2) {
                if let net = scanner.network {
                    Text(net.isHotspot ? "Personal Hotspot" : (net.isBoxWiFi ? "Box WiFi" : "WiFi")).font(.headline)
                    Text(net.isBoxWiFi ? "Slow for live view" : net.address)
                        .font(.footnote).monospacedDigit()
                        .foregroundStyle(net.isBoxWiFi ? Color.orange : Color.secondary)
                } else {
                    Text("No WiFi").font(.headline)
                    Text("Join a WiFi or turn on Hotspot").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            Spacer(minLength: 8)
            Button(action: search) { Label("Search", systemImage: "arrow.clockwise").font(.subheadline.weight(.semibold)) }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .tint(.primary)
                .disabled(scanner.scanning)
        }
        .padding(.vertical, 4)
    }
}

/// Rings running outwards while the network is searched.
private struct Radar: View {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !active || reduceMotion)) { context in
            let moving = active && !reduceMotion
            let time = moving ? context.date.timeIntervalSinceReferenceDate / 1.8 : 0
            ZStack {
                ForEach(0..<2, id: \.self) { i in
                    let part: Double = moving ? (time + Double(i) / 2).truncatingRemainder(dividingBy: 1) : (i == 0 ? 0.42 : 0.9)
                    Circle().stroke(Color.accentColor.opacity(moving ? 1 - part : 0.6 - 0.4 * part), lineWidth: 2)
                        .frame(width: 12 + 38 * part, height: 12 + 38 * part)
                }
                Circle().fill(Color.accentColor).frame(width: 12, height: 12)
            }
            .frame(width: 52, height: 52)
        }
        .accessibilityHidden(true)
    }
}

/// Picture, name, where it is, its state and one button.
private struct CameraRow: View {
    enum State: String {
        case connected = "Connected", connecting = "Connecting", online = "Online", offline = "Offline"

        var color: Color {
            switch self {
            case .connected, .connecting: return .accentColor
            case .online: return .green
            case .offline: return .secondary
            }
        }
    }

    let name: String
    let brand: String?
    let title: String
    let place: String
    let state: State
    let action: String
    let disabled: Bool
    let onAction: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            CameraPicture(name: name, brand: brand, height: 32, dimmed: state == .offline)
                .frame(width: 46, height: 34)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(place).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            Spacer(minLength: 4)
            HStack(spacing: 4) {
                Circle().fill(state.color).frame(width: 7, height: 7)
                Text(state.rawValue)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(state.color)
            .fixedSize()
            button.font(.footnote.weight(.semibold)).buttonBorderShape(.capsule).disabled(disabled).fixedSize()
        }
        .padding(.vertical, 4)
        .animation(.snappy, value: state)
    }

    @ViewBuilder
    private var button: some View {
        switch action {
        case "Connect": Button(action, action: onAction).buttonStyle(.borderedProminent)
        case "Delete": Button(action, action: onAction).buttonStyle(.bordered).tint(.red)
        default: Button(action, action: onAction).buttonStyle(.bordered).tint(.primary)
        }
    }
}

/// Maker + IP, for cameras the scan can't see (another subnet, Sony Wi-Fi Direct).
struct ManualCameraSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("camera.brand") private var brandRaw = CameraBrand.canon.rawValue
    @AppStorage("camera.host") private var host = ""
    let onConnect: (CameraEntry) -> Void

    var body: some View {
        let brand = CameraBrand(rawValue: brandRaw) == .sony ? CameraBrand.sony : .canon
        NavigationStack {
            Form {
                Section {
                    Picker("Maker", selection: $brandRaw) {
                        Text("Canon").tag(CameraBrand.canon.rawValue)
                        Text("Sony").tag(CameraBrand.sony.rawValue)
                    }
                    .pickerStyle(.segmented)
                    TextField(brand == .sony ? "Camera IP (empty = find it)" : "Camera IP, e.g. 172.20.10.3", text: $host)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } footer: {
                    Text(brand == .sony
                         ? "Sony Alpha: Network › Remote Shoot Function (PC Remote Function on older menus) › On, Access Authen. off. Leave the IP empty and the app finds the camera. Wi-Fi Direct: join the camera's DIRECT-… WiFi, no pairing. Same hotspot or router: the first time, open Pairing in that menu, tap Connect here and choose OK on the camera."
                         : "Canon EOS with CCAPI activated: Network › Connect to the same hotspot or router as this phone, turn on CCAPI, then type the IP the camera shows.")
                }
            }
            .navigationTitle("Add camera")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Connect") {
                        onConnect(CameraEntry(brand: brand.rawValue, host: host.trimmingCharacters(in: .whitespaces), name: ""))
                        dismiss()
                    }
                    .disabled(brand == .canon && host.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
