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

/// Finds Canon (CCAPI) and Sony (PTP-IP) cameras on the phone's network, lists recently used ones,
/// and offers adding by IP or the demo camera.
struct CameraDiscoveryView: View {
    @Environment(CameraRig.self) private var rig
    @Environment(\.dismiss) private var dismiss
    let inSheet: Bool
    private let scanner = CameraScanner.shared
    @State private var showManual = false

    private var available: [CameraEntry] {
        (USBCameraBrowser.shared.found.compactMap(\.entry) + scanner.found).filter { !rig.isConnected($0) }
    }

    var body: some View {
        List {
            Section { DiscoveryHeader(scanner: scanner) }

            if inSheet && !rig.slots.isEmpty {
                Section("Connected") {
                    ForEach(rig.slots) { slot in
                        HStack(spacing: 12) {
                            CameraIcon(name: slot.reportedName, brand: slot.entry?.brand, online: !slot.isOffline)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(slot.title).font(.body.weight(.semibold))
                                Text(slot.entry?.detail ?? "Built-in demo lens").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Disconnect", role: .destructive) { rig.remove(slot) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                }
            }

            Section {
                if available.isEmpty {
                    HStack(spacing: 12) {
                        if scanner.scanning { ProgressView() } else { Image(systemName: "camera.badge.ellipsis").foregroundStyle(.secondary) }
                        Text(scanner.scanning ? "Looking for cameras…" : "No camera found yet. Turn on the camera's remote function and join this network.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
                ForEach(available) { entry in
                    CameraRow(entry: entry, status: "Ready to connect", online: true, connectDisabled: rig.isFull) {
                        connect(entry)
                    }
                }
            } header: {
                HStack {
                    Text("Available")
                    Spacer()
                    Text("\(available.count) found · up to \(CameraRig.maxCameras) at once").textCase(nil)
                }
            }

            Section {
                Button {
                    showManual = true
                } label: {
                    Label("Add camera by IP", systemImage: "plus.circle")
                }
                .disabled(rig.isFull)
                if DemoMode.launched {
                    Button {
                        rig.addDemo()
                        if inSheet { dismiss() }
                    } label: {
                        Label("Try the demo camera", systemImage: "play.circle")
                    }
                    .disabled(rig.isFull || rig.slots.contains { $0.isDemo })
                }
            }

            if !rig.recents.isEmpty {
                Section("Recently used") {
                    ForEach(rig.recents) { entry in
                        let online = scanner.found.contains { $0.id == entry.id }
                        CameraRow(entry: entry, status: rig.isConnected(entry) ? "Connected" : (online ? "Online" : "Offline"),
                                  online: online, connectDisabled: rig.isFull || rig.isConnected(entry)) {
                            connect(entry)
                        }
                        .swipeActions {
                            Button("Forget", role: .destructive) { rig.forget(entry) }
                        }
                    }
                }
            }

            if scanner.network?.isBoxWiFi == true {
                Section {
                    Label("This phone is on the box's GEOPIX WiFi. Live view will be slow there: use the iPhone hotspot or a router for the cameras. The box stays linked over Bluetooth.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }

            Section {
                CopyLogButton()
            } footer: {
                Text("Canon: activate CCAPI once, then Network › Connect to the same WiFi as this phone. Sony: Network › Remote Shoot Function › Remote Shooting On, Access Authen. off, and join the same WiFi. The first time on a router, open Pairing in that menu, tap Connect here and choose OK on the camera. By cable (USB-C, or Lightning with Apple's USB 3 Camera Adapter): Sony needs USB Connection Mode › Remote Shooting; Canon just needs a data cable with the camera's Wi-Fi off. Both connect by themselves. Cameras used before reconnect by themselves. If the picture keeps dropping on the camera's WiFi: iPhone Settings › Cellular › Wi-Fi Assist off, and turn Auto-Join off for other WiFi networks nearby.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(inSheet ? "Cameras" : "Live View")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    search()
                } label: {
                    Label("Search again", systemImage: "arrow.clockwise")
                }
                .disabled(scanner.scanning)
            }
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

    private func search() { scanner.scan(first: rig.recents.filter { !rig.isConnected($0) }) }

    private func connect(_ entry: CameraEntry) {
        rig.connect(entry)
        if inSheet { dismiss() }
    }
}

private struct DiscoveryHeader: View {
    let scanner: CameraScanner

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Circle().fill(Color.accentColor.opacity(0.15))
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .symbolEffect(.variableColor.iterative, isActive: scanner.scanning)
            }
            .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text("Camera discovery").font(.headline)
                if let net = scanner.network {
                    Label(net.title, systemImage: net.isHotspot ? "personalhotspot" : "wifi")
                        .font(.subheadline)
                } else {
                    Label("Not on WiFi. Turn on Personal Hotspot or join the cameras' router.", systemImage: "wifi.slash")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Text(scanner.scanning ? "Searching for Canon CCAPI and Sony PTP-IP…" : "Searches every 15 s. Pull down to search now.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

/// The camera's own body (from its reported name), flat with no tile behind it, dimmed when offline.
private struct CameraIcon: View {
    let name: String
    let brand: String?
    let online: Bool

    var body: some View {
        CameraPicture(name: name, brand: brand, height: 30, dimmed: !online)
            .frame(width: 44, height: 30)
            .accessibilityHidden(true)
    }
}

private struct CameraRow: View {
    let entry: CameraEntry
    let status: String
    let online: Bool
    let connectDisabled: Bool
    let onConnect: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            CameraIcon(name: entry.name, brand: entry.brand, online: online)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name.isEmpty ? "\(entry.brand) camera" : CameraCatalog.friendlyName(entry.name))
                    .font(.body.weight(.semibold)).lineLimit(1)
                Text(entry.detail).font(.caption).foregroundStyle(.secondary)
                Label(status, systemImage: "circle.fill")
                    .labelStyle(StatusLabelStyle(color: online ? .green : .secondary))
                    .font(.caption)
            }
            Spacer(minLength: 8)
            Button("Connect", action: onConnect)
                .buttonStyle(.bordered)
                .tint(.accentColor)
                .disabled(connectDisabled)
        }
        .padding(.vertical, 2)
    }
}

private struct StatusLabelStyle: LabelStyle {
    let color: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.font(.system(size: 6)).foregroundStyle(color)
            configuration.title.foregroundStyle(color == .green ? Color.green : Color.secondary)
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
