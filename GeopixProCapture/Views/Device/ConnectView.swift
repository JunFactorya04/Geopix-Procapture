import SwiftUI
import VisionKit

/// Shown until the hub's first snapshot arrives: how to reach the box, and an in-app WiFi join.
struct ConnectView: View {
    @Environment(BoxStore.self) private var store
    @State private var showJoin = false
    @State private var showPair = false

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                BrandBadge(size: 72)
                    .symbolEffect(.pulse, isActive: store.link != .live)
                    .padding(.top, 24)
                VStack(spacing: 6) {
                    Text(store.link == .live ? "Loading the box…" : "Connect to your Geopix box")
                        .font(.title2.weight(.bold))
                        .multilineTextAlignment(.center)
                    Text("The app controls the box over Bluetooth. Pair it once; after that it connects by itself, also in the background.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                if store.link == .live, store.snapshotLate {
                    Label("The box is linked but not answering. On the box open CONNECT › Connect to App; if it shows a code, tap Pair over Bluetooth and type it.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .card()
                }

                if let name = store.ble.preferredName {
                    VStack(spacing: 6) {
                        Text(name).font(.headline).monospacedDigit()
                        Text(store.ble.isOpen ? "Loading status…" : store.ble.needsAttention ? "Needs pairing" : "Waiting for this box only")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if let error = store.ble.pairError {
                            Text(error)
                                .font(.footnote)
                                .foregroundStyle(.orange)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .padding()
                    .frame(maxWidth: .infinity)
                    .card()
                } else {
                    VStack(alignment: .leading, spacing: 14) {
                        step(1, "Turn the box on and open CONNECT › Connect to App.")
                        step(2, "Tap Pair over Bluetooth, choose your box and type the 6-digit code it shows.")
                        step(3, "Done. Keep Bluetooth on; the app reconnects to this box only, whenever it is near.")
                    }
                    .padding()
                    .card()
                }

                Button {
                    showPair = true
                } label: {
                    Label(store.ble.saved.isEmpty ? "Pair over Bluetooth" : "Choose box", systemImage: "dot.radiowaves.left.and.right")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .primaryActionStyle()

                Button {
                    store.reconnectNow()
                } label: {
                    Label("Try again", systemImage: "arrow.clockwise").frame(maxWidth: .infinity, minHeight: 44)
                }
                .secondaryActionStyle()

                // The demo box stays for automated tests and App Review (`-demo`), not in the normal app.
                if DemoMode.launched {
                    Button {
                        store.startDemo()
                    } label: {
                        Label("Try the demo box", systemImage: "play.rectangle").frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderless)
                }

                HStack(spacing: 8) {
                    LinkPill()
                    if let error = store.lastLinkError, store.link != .live {
                        Text(error).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }

                if !BoxStore.bluetoothOnly, store.lastLinkError != nil, store.link != .live {
                    // Already on GEOPIX WiFi but no link: almost always the Local Network permission.
                    VStack(alignment: .leading, spacing: 8) {
                        Text("On the GEOPIX WiFi but still not connected? Turn on Local Network for Geopix in Settings.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        OpenSettingsButton(title: "Open Geopix settings")
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card()
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Geopix")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showJoin) { JoinWiFiSheet() }
        .sheet(isPresented: $showPair) { BluetoothPairSheet() }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(Color.accentColor, in: Circle())
            Text(text).font(.subheadline)
        }
    }
}

struct JoinWiFiSheet: View {
    @Environment(BoxStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var ssid = "GEOPIX-"
    @State private var password = ""
    @State private var joining = false
    @State private var error: String?
    @State private var scanning = false

    var body: some View {
        NavigationStack {
            Form {
                if DataScannerViewController.isSupported {
                    Section {
                        Button {
                            scanning = true
                        } label: {
                            Label("Scan the WiFi QR code", systemImage: "qrcode.viewfinder")
                        }
                    } footer: {
                        Text("On the box: CONNECT › Phone Link shows the QR code.")
                    }
                }
                Section("Or type it") {
                    TextField("Network name", text: $ssid)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    SecureField("Password (8 digits)", text: $password)
                        .keyboardType(.numberPad)
                }
                if let error {
                    Section {
                        Text(error).foregroundStyle(.red).font(.footnote)
                        OpenSettingsButton(title: "Open Geopix settings")
                    } footer: {
                        Text("You can also join \(ssid) in Settings › Wi-Fi yourself, then come back: the app connects by itself.")
                    }
                }
                Section {
                    Button {
                        join(WiFiJoiner.Credentials(ssid: ssid, password: password))
                    } label: {
                        HStack {
                            if joining { ProgressView() }
                            Text(joining ? "Joining…" : "Join")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .disabled(joining || ssid.count < 3 || password.count < 8)
                }
            }
            .navigationTitle("Join box WiFi")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .fullScreenCover(isPresented: $scanning) {
                QRScannerView { text in
                    scanning = false
                    if let creds = WiFiJoiner.parseQR(text) {
                        ssid = creds.ssid
                        password = creds.password
                        join(creds)
                    } else {
                        error = "That QR code is not a WiFi code. On the box, open CONNECT › Phone Link."
                    }
                } onCancel: {
                    scanning = false
                }
            }
        }
    }

    private func join(_ creds: WiFiJoiner.Credentials) {
        joining = true
        error = nil
        Task {
            do {
                try await WiFiJoiner.join(creds)
                store.reconnectNow()
                dismiss()
            } catch {
                // Builds signed without the Hotspot Configuration capability (free Apple ID) always land here.
                self.error = "The app couldn't join the WiFi by itself (\(error.localizedDescription))."
            }
            joining = false
        }
    }
}

/// VisionKit live QR scanner.
struct QRScannerView: View {
    var prompt = "Point at the QR code on the box"
    let onFound: (String) -> Void
    let onCancel: () -> Void

    var body: some View {
        ZStack(alignment: .top) {
            QRScannerRepresentable(onFound: onFound)
                .ignoresSafeArea()
            HStack {
                Text(prompt)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .floatingGlass(in: Capsule())
                Spacer()
                Button(action: onCancel) {
                    Image(systemName: "xmark").font(.headline).frame(width: 44, height: 44)
                        .floatingGlass(in: Circle(), interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            .padding()
        }
    }
}

private struct QRScannerRepresentable: UIViewControllerRepresentable {
    let onFound: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFound: onFound) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                           qualityLevel: .balanced,
                                           isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {
        if !vc.isScanning { try? vc.startScanning() }
    }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onFound: (String) -> Void
        private var done = false
        init(onFound: @escaping (String) -> Void) { self.onFound = onFound }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !done else { return }
            for item in addedItems {
                if case .barcode(let code) = item, let text = code.payloadStringValue {
                    done = true
                    dataScanner.stopScanning()
                    onFound(text)
                    return
                }
            }
        }
    }
}

/// Opens this app's page in Settings (Local Network, Bluetooth, Camera switches).
struct OpenSettingsButton: View {
    var title: String
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        } label: {
            Label(title, systemImage: "gear")
        }
    }
}
