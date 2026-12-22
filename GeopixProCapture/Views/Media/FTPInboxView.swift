import SwiftUI

/// Wi-Fi inbox: the values to type on the camera, what is arriving, what arrived. Fixed-size rows
/// and monospaced numbers, so nothing moves while files land.
struct FTPInboxView: View {
    private let inbox = FTPInbox.shared
    @State private var showSteps = UserDefaults.standard.bool(forKey: "demoInboxSteps")
    @State private var confirmNewPassword = false

    var body: some View {
        List {
            Section {
                Toggle(isOn: Binding(get: { inbox.isOn }, set: { $0 ? inbox.start() : inbox.stop() })) {
                    Label("Receive over Wi-Fi", systemImage: "wifi.circle")
                }
                .accessibilityIdentifier("Inbox switch")
                statusRow
                if inbox.pausedWhileAway {
                    Label {
                        Text("Paused while Geopix was in the background, so the camera marked those shots as failed. On the camera: FTP Transfer › Transfer Status: Only Failed Transfer › OK to send them again.")
                            .font(.footnote)
                    } icon: {
                        Image(systemName: "exclamationmark.arrow.triangle.2.circlepath").foregroundStyle(.orange)
                    }
                }
                if let incoming = inbox.incoming { incomingRow(incoming) }
            } footer: {
                Text("Keep Geopix open on screen while photos arrive: iOS doesn't let an app receive in the background. Leaving pauses the inbox (you get a notice); coming back opens it again.")
            }

            Section {
                if inbox.addresses.isEmpty {
                    LabeledContent("Host Name") {
                        Text("Join Wi-Fi or turn on Personal Hotspot").foregroundStyle(.orange)
                    }
                }
                ForEach(inbox.addresses) { address in
                    LabeledContent {
                        Text(address.ip).font(.body.monospacedDigit().weight(.semibold)).textSelection(.enabled)
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Host Name")
                            Text(address.label).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                value("Port", String(inbox.port))
                value("User", inbox.user)
                LabeledContent("Password") {
                    HStack(spacing: 10) {
                        Text(inbox.password).font(.body.monospacedDigit().weight(.semibold))
                        Button {
                            confirmNewPassword = true
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("New password")
                    }
                }
                value("Secure Protocol", "Off")
                value("Passive Mode", "On")
            } header: {
                Text("Type on the camera")
            } footer: {
                Text("The camera and this iPhone must be on the same network. In the field: turn on Personal Hotspot and join it from the camera.")
            }

            Section {
                DisclosureGroup(isExpanded: $showSteps) {
                    VStack(alignment: .leading, spacing: 8) {
                        step(1, "MENU › Network › Wi-Fi › Access Point Set.: join this iPhone's hotspot (or the same Wi-Fi).")
                        step(2, "MENU › Network › FTP Transfer › FTP Transfer Func. › Server Setting › Server 1: Host Name, Port, Secure Protocol Off, User Info Settings, Passive Mode On.")
                        step(3, "FTP Function: On. RAW+J Transfer Target: RAW+JPEG (or RAW).")
                        step(4, "Send each shot as you lock it (firmware 6.00+): Auto FTP Transfer On · Auto FTP Target › Still Image: Protect Only. Then the Protect key sends it.")
                        step(5, "Or later in one go: FTP Transfer › Target Img (Protect): Only Protected Img. · Transfer Status: Only Non-transfer › OK.")
                        step(6, "One shot from playback: assign FTP Trans. (This Img.) to a custom key.")
                        step(7, "Camera says the transfer failed? Open Geopix, then FTP Transfer › Transfer Status: Only Failed Transfer › OK.")
                    }
                    .padding(.vertical, 4)
                } label: {
                    Label("Sony α7 IV and newer: steps", systemImage: "list.number")
                }
            } footer: {
                Text("Canon, Nikon and Fujifilm cameras with FTP transfer use the same values.")
            }

            Section {
                if inbox.received.isEmpty {
                    Text("Nothing yet").foregroundStyle(.secondary)
                }
                ForEach(inbox.received) { item in receivedRow(item) }
            } header: {
                HStack {
                    Text("Received")
                    Spacer()
                    Text("\(inbox.addedCount) in Media").monospacedDigit()
                }
            }
        }
        .navigationTitle("Wi-Fi Inbox")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { inbox.refreshAddresses() }
        .confirmationDialog("Make a new password?", isPresented: $confirmNewPassword, titleVisibility: .visible) {
            Button("New password") { inbox.newPassword() }
        } message: {
            Text("You will have to type the new one on the camera.")
        }
    }

    private var statusRow: some View {
        let (symbol, color, text): (String, Color, String) = {
            switch inbox.state {
            case .off: return ("pause.circle", .secondary, "Off")
            case .starting: return ("hourglass", .secondary, "Starting…")
            case .waiting: return ("antenna.radiowaves.left.and.right", .accentColor, "Waiting for the camera")
            case .connected(let ip): return ("checkmark.circle.fill", .green, "Camera connected · \(ip)")
            case .failed(let message): return ("exclamationmark.triangle.fill", .orange, message)
            }
        }()
        return HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 24)
            Text(text).font(.subheadline).lineLimit(2).minimumScaleFactor(0.85)
            Spacer(minLength: 0)
        }
        .frame(minHeight: 36)
        .accessibilityElement(children: .combine)
    }

    private func incomingRow(_ i: FTPInbox.Incoming) -> some View {
        HStack(spacing: 10) {
            ProgressView().frame(width: 24)
            Text(i.name).font(.subheadline.weight(.semibold)).lineLimit(1)
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 1) {
                Text(ByteCountFormatter.string(fromByteCount: i.bytes, countStyle: .file))
                Text(i.bytesPerSecond > 0 ? ByteCountFormatter.string(fromByteCount: Int64(i.bytesPerSecond), countStyle: .file) + "/s" : " ")
                    .foregroundStyle(.secondary)
            }
            .font(.caption.monospacedDigit())
            .frame(width: 86, alignment: .trailing)
        }
        .frame(minHeight: 36)
    }

    private func receivedRow(_ item: FTPInbox.Item) -> some View {
        let (symbol, color, note): (String, Color, String) = {
            switch item.status {
            case .added: return ("checkmark.circle.fill", .green, "")
            case .duplicate: return ("equal.circle", .secondary, "Already in Media")
            case .failed: return ("exclamationmark.triangle.fill", .orange, "Failed: send again")
            }
        }()
        let ext = (item.name as NSString).pathExtension.uppercased()
        return HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).lineLimit(1)
                if !note.isEmpty { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
            Text(MediaFile.rawExtensions.contains(ext) ? "RAW" : ext)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 34)
            Text(item.bytes > 0 ? ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file) : "–")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private func value(_ title: String, _ text: String) -> some View {
        LabeledContent(title) {
            Text(text).font(.body.monospacedDigit().weight(.semibold)).textSelection(.enabled)
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(n)")
                .font(.caption.weight(.bold))
                .frame(width: 20, height: 20)
                .background(Color.accentColor.opacity(0.15), in: Circle())
            Text(text).font(.subheadline)
        }
    }
}

/// On Media while the inbox is on: one fixed-height line, tap to open the inbox.
struct InboxStrip: View {
    let inbox: FTPInbox

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "wifi.circle.fill")
                .font(.title3)
                .foregroundStyle(inbox.incoming != nil ? Color.accentColor : (inbox.state == .waiting ? Color.secondary : Color.green))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(inbox.incoming.map { "Receiving \($0.name)" } ?? "Wi-Fi inbox on")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(inbox.addresses.first.map { "\($0.ip) · port \(String(inbox.port))" } ?? "No network")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text("\(inbox.addedCount)")
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .frame(width: 44, alignment: .trailing)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .frame(height: 58)
        .card()
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
