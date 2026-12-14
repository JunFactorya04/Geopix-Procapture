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
                    Text("Pair the box over Bluetooth, then put it on your WiFi router from the Device tab. Outdoors, the box's own GEOPIX WiFi works too.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                VStack(alignment: .leading, spacing: 14) {
                    step(1, "Turn the box on and open CONNECT › Phone Link.")
                    step(2, "Tap Pair over Bluetooth and type the 6-digit code shown on the box.")
                    step(3, "Later the app connects by itself: on your router, over Bluetooth, or on the box WiFi.")
                }
                .padding()
                .card()

                Button {
                    showPair = true
                } label: {
                    Label("Pair over Bluetooth", systemImage: "dot.radiowaves.left.and.right")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .primaryActionStyle()

                Button {
                    showJoin = true
                } label: {
                    Label("Join box WiFi", systemImage: "wifi").frame(maxWidth: .infinity, minHeight: 44)
                }
                .secondaryActionStyle()

                Button {
                    store.reconnectNow()
                } label: {
                    Label("Try again", systemImage: "arrow.clockwise").frame(maxWidth: .infinity, minHeight: 44)
                }
                .secondaryActionStyle()

                Button {
                    store.startDemo()
                } label: {
                    Label("Try the demo box", systemImage: "play.rectangle").frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderless)

                HStack(spacing: 8) {
                    LinkPill()
                    if let error = store.lastLinkError, store.link != .live {
                        Text(error).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }

                if store.lastLinkError != nil, store.link != .live {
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
    let onFound: (String) -> Void
    let onCancel: () -> Void

    var body: some View {
        ZStack(alignment: .top) {
            QRScannerRepresentable(onFound: onFound)
                .ignoresSafeArea()
            HStack {
                Text("Point at the QR code on the box")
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
