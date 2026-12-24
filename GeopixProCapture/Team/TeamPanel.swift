import NetworkExtension
import SwiftUI
import VisionKit

struct TeamPanel: View {
  @Environment(Navigator.self) private var nav
  @Bindable var station: TeamStation
  @Binding var team: Bool
  @State private var link = ""
  @State private var invite: TeamInvite?
  @State private var password = ""
  @State private var scanning = false
  @State private var name = ""
  @State private var end = Date().addingTimeInterval(4 * 3600)
  @State private var guest = ""
  @State private var ending = false
  @State private var leaving = false
  @State private var removing: TeamMember?
  @State private var showing: UUID?
  @AppStorage("gpx.guest.area") private var joined = 0

  var body: some View {
    // Questions and sheets belong to the list: a row scrolled out of view could not show them.
    List {
      if station.busy || !station.message.isEmpty {
        HStack(spacing: 10) {
          if station.busy { ProgressView() }
          Text(station.busy ? "Working…" : station.message).font(.footnote)
        }
      }
      Group {
        // A running session comes first; otherwise most people are here to join one.
        if invite == nil, station.account.session != nil {
          owner.disabled(station.locked)
          invitation
        } else {
          invitation
          if invite == nil { owner.disabled(station.locked) }
        }
      }
      .disabled(station.busy)
    }
      .onAppear {
        station.load()
        if DemoMode.team == "invite", let member = TeamDemo.sample.members.first {
          preview(member.invite.link)
        }
      }
      .onChange(of: nav.teamLink, initial: true) { _, value in
        if let value {
          preview(value)
          nav.teamLink = nil
        }
      }
      .sheet(isPresented: $scanning) {
        QRScannerView(
          prompt: "Scan a GeoPix Team invitation",
          onFound: { value in
            scanning = false
            preview(value)
          }, onCancel: { scanning = false })
      }
      .alert(
        "Remove guest access?",
        isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
        presenting: removing
      ) { m in
        Button("Remove", role: .destructive) {
          station.run {
            try await station.remove(m)
            try await station.refresh()
          }
        }
        Button("Cancel", role: .cancel) {}
      }
      .alert("End session for all guests?", isPresented: $ending) {
        Button("End session", role: .destructive) { station.run { try await station.end() } }
        Button("Cancel", role: .cancel) {}
      }
      .alert("Remove the GPX-FIELD configuration from this iPhone?", isPresented: $leaving) {
        Button("Leave", role: .destructive) {
          NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: TeamInvite.ssid)
          joined = 0
          station.message = "Configuration removal requested. Check Wi-Fi in Settings."
        }
        Button("Cancel", role: .cancel) {}
      }
  }

  func preview(_ raw: String) {
    invite = nil
    password = ""
    station.message = ""
    do {
      invite = try TeamInvite.parse(raw)
      link = ""
    } catch { station.message = error.localizedDescription }
  }

  /// Leaves the invitation once this iPhone has an address in the invited area.
  private func arrive(_ i: TeamInvite, tries: Int) async throws {
    for n in 1...tries {
      if CameraScanner.currentNetwork()?.subnet == i.subnet && i.end > Date() {
        joined = i.area
        password = ""
        invite = nil
        team = false
        return
      }
      if n < tries { try await Task.sleep(for: .milliseconds(500)) }
    }
    throw TeamError(
      "Expected \(i.subnet).x. Check Wi-Fi and the guest key. Forget the previous GPX-FIELD network if needed."
    )
  }

  @ViewBuilder var invitation: some View {
    if let i = invite {
      Section("Invitation • GPX-FIELD") {
        Text("Area \(i.area) • \(i.end.formatted())")
        Text(
          "Confirm the sender and get your key privately. Joining can interrupt camera transfers. Enter the same key on your cameras."
        ).font(.footnote)
        SecureField("Guest Wi-Fi key", text: $password).textInputAutocapitalization(.never)
        Button("Join Wi-Fi") {
          let key = password
          station.run {
            _ = try TeamInvite.parse(i.link)
            do {
              try await WiFiJoiner.join(.init(ssid: TeamInvite.ssid, password: key))
            } catch {
              throw TeamError(JoinNetworkView.message(error, ssid: TeamInvite.ssid))
            }
            try await arrive(i, tries: 24)
          }
        }.disabled(password.count != 18)
        Button("I joined in iPhone Settings") {
          station.run { try await arrive(i, tries: 1) }
        }
        Button("Cancel", role: .cancel) {
          password = ""
          invite = nil
        }
      }
    } else {
      Section("Join a shoot") {
        TextField("Paste invite link or GPX code", text: $link)
          .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
        Button("Preview invitation") { preview(link) }.disabled(link.isEmpty)
        Button("Scan QR") { scanning = true }
          .disabled(
            !DataScannerViewController.isSupported || !DataScannerViewController.isAvailable)
        if joined != 0 { Button("Leave GPX-FIELD", role: .destructive) { leaving = true } }
      }
    }
  }

  @ViewBuilder var owner: some View {
    Section("Station owner • 10.77.1.1") {
      if station.account.session == nil && !station.ready {
        TextField("Certificate SHA-256 (hex)", text: $station.account.pin)
          .autocorrectionDisabled().textInputAutocapitalization(.never)
        SecureField("gpx-api password", text: $station.account.password)
      }
      Button(station.ready ? "Refresh station" : "Check router") {
        station.account.pin = station.account.pin.lowercased().filter {
          !$0.isWhitespace && $0 != ":"
        }
        station.run { try await station.refresh() }
      }
      if station.ready && station.account.session == nil {
        Toggle("I verified isolation using two devices", isOn: $station.account.verified)
          .onChange(of: station.account.verified) { _, _ in try? station.account.save() }
        Text(
          "Verify each phone reaches its own camera and neither can reach the other area. Repeat after changing the router."
        ).font(.caption)
        Button("Change router credentials") {
          station.account.verified = false
          station.ready = false
        }
      }
    }
    if let session = station.account.session {
      Section(session.name) {
        Text("Ends \(session.end.formatted()) • Owner + \(session.members.count)/5 guests")
        ForEach(session.members) { m in
          DisclosureGroup {
            if station.confirmed.contains(m.id), m.invite.end > Date() {
              ShareLink(item: m.invite.message) { Label("Share invitation", systemImage: "square.and.arrow.up") }
              Button("Copy web link") { UIPasteboard.general.string = m.invite.publicLink }
              Button("Copy offline link") { UIPasteboard.general.string = m.invite.link }
              Button("Copy code") { UIPasteboard.general.string = m.invite.code }
              DisclosureGroup("Show offline QR") { QRCodeView(text: m.invite.link).frame(height: 200) }
              Button(showing == m.id ? "Hide key" : "Show private Wi-Fi key") {
                showing = showing == m.id ? nil : m.id
              }
              if showing == m.id { Text(m.key).monospaced().privacySensitive() }
              Text("Send the key separately. Anyone with it can enter this area until expiry.")
                .font(.caption)
            } else if station.ready && m.invite.end > Date() {
              Button("Retry provisioning") {
                station.run {
                  try await station.router.issue(m)
                  try await station.refresh()
                }
              }
            } else {
              Text("Expired or awaiting router check")
            }
            Button("Remove guest", role: .destructive) { removing = m }
          } label: {
            VStack(alignment: .leading) {
              Text(m.name)
              Text(
                "Area \(m.invite.area) • \(station.counts[m.vlan].map(String.init) ?? "—") clients at last check"
              ).font(.caption)
            }
          }
        }
        if session.end > Date() {
          TextField("Guest name", text: $guest)
          Button("Add guest") {
            station.run {
              try await station.add(guest)
              guest = ""
            }
          }
          .disabled(!station.ready || guest.isEmpty || session.members.count >= 5)
        }
        Button("End session", role: .destructive) { ending = true }
      }
    } else if station.ready && station.account.verified {
      Section("New session") {
        TextField("Shoot name", text: $name)
        DatePicker("Ends", selection: $end, in: Date()...Date().addingTimeInterval(86400))
        Button("Create session") {
          station.run {
            station.account.session = TeamSession(name: name, end: end)
            try station.account.save()
          }
        }.disabled(
          name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || end.timeIntervalSinceNow < 60)
      }
    }
  }
}
