import SwiftUI

/// Which originals a timelapse brings into the Library, small enough for the one-screen Timelapse page.
struct RunSourceButton: View {
    @AppStorage("run.originals") private var format = ""
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            Label(format.isEmpty ? "Off" : format, systemImage: "square.and.arrow.down.on.square")
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(minWidth: 64, minHeight: 24)
                .background(Color(.tertiarySystemFill), in: Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(format.isEmpty ? Color.secondary : Color.accentColor)
        .accessibilityLabel("Originals to Library")
        .accessibilityValue(format.isEmpty ? "Off" : format)
        .sheet(isPresented: $open) {
            let log = TimelapseLog.shared
            ScrollView { RunSourceControls(session: log.running ? log.currentSession : log.last).padding() }
                .presentationDetents([.medium, .large])
        }
    }
}

struct RunSourceControls: View {
    var session: TimelapseSession?
    @AppStorage("run.originals") private var format = ""
    @AppStorage("run.during") private var during = false
    @State private var mode: CreateMode?
    @State private var showUSB = false
    private let sync = RunOriginals.shared
    private let log = TimelapseLog.shared

    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            Text("Originals to Library").font(.headline)
            Picker("Originals",selection:$format) {
                Text("Off").tag("")
                Text("JPEG").tag("JPEG")
                Text("RAW").tag("RAW")
            }.pickerStyle(.segmented).disabled(sync.busy)
            if !format.isEmpty {
                Toggle("Fetch during shooting",isOn:$during).disabled(sync.busy)
            }
            if let session {
                Text("\(session.info.camera) · \(session.count) previews · \(session.info.imported?.count ?? 0) originals")
                    .font(.footnote)
                if let first = session.info.firstEXIF, let last = session.info.lastEXIF {
                    Text("\(first) – \(last)").font(.caption2).foregroundStyle(.secondary)
                }
                if !log.running && !format.isEmpty && !sync.busy {
                    HStack {
                        Button("Fetch now") { sync.request(session) }
                        Button("USB transfer") {
                            if USBCameraBrowser.isAllowed { USBCameraBrowser.shared.start() }
                            showUSB = true
                        }
                    }.buttonStyle(.bordered)
                    .confirmationDialog("Choose the camera for this session",isPresented:$showUSB) {
                        ForEach(USBCameraBrowser.shared.found) { device in
                            Button(device.name) { sync.request(session,usb:device.id) }
                        }
                    } message: { Text("Use USB transfer mode after shooting. If no camera appears, reconnect and try again.") }
                }
                if (session.info.imported?.count ?? 0) >= 2 {
                    Menu("Create from this run") {
                        ForEach([CreateMode.milky,.trails,.lapse]) { item in
                            Button(item.rawValue) { mode = item }
                        }
                    }.buttonStyle(.borderedProminent)
                }
            }
            if !sync.message.isEmpty { Text(sync.message).font(.footnote) }
            if sync.busy { Button("Cancel transfer",role:.cancel) { sync.cancel() } }
        }
        .task {
            if USBCameraBrowser.isAllowed && !format.isEmpty { USBCameraBrowser.shared.start() }
        }
        .onChange(of:format) { _, value in
            if let current = log.currentSession {
                current.change {
                    let next: String? = value.isEmpty ? nil : value
                    if $0.syncFormat != next { $0.imported = nil }
                    $0.syncFormat = next
                }
            }
        }
        .fullScreenCover(item:$mode) { chosen in
            if let session { CreateStudio(mode:chosen,run:session) }
        }
    }
}
