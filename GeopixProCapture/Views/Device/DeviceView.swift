import SwiftUI
import CoreImage.CIFilterBuiltins

/// Connect tab: how this app reaches the box, the box's own Bluetooth peers, updates, then box facts.
struct DeviceView: View {
    @Environment(BoxStore.self) private var store
    @Environment(\.openURL) private var openURL

    static let guideURL = URL(string: "https://github.com/JunFactorya04/Geopix-Solutions-update/blob/main/USER_GUIDE.md")!
    static let updatesURL = URL(string: "https://github.com/JunFactorya04/Geopix-Solutions-update/releases")!
    static let siteURL = URL(string: "https://www.geopix.tw")!

    var body: some View {
        let box = store.box
        ScrollView {
            VStack(spacing: 16) {
                if !box.hasSnapshot {
                    ContentUnavailableView("No box connected", systemImage: "antenna.radiowaves.left.and.right.slash",
                                           description: Text("Pair it over Bluetooth below, or join its GEOPIX WiFi."))
                        .padding()
                        .card()
                }
                ConnectionCard()
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Box Bluetooth").font(.headline)
                        Spacer()
                        Text(box.hasSnapshot ? box.bleSummary : "—")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(box.bleLinked ? Color.green : Color.secondary)
                    }
                    BoxBluetoothCards()
                }
                .padding()
                .card()
                .disabled(!box.hasSnapshot)
                NavigationLink {
                    List { UpdateSections() }
                        .navigationTitle("Update")
                } label: {
                    HStack(spacing: 12) {
                        IconTile(symbol: "arrow.down.circle", color: .blue, size: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Firmware update").font(.subheadline.weight(.semibold))
                            Text("Installed \(box.firmware ?? "--")").font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .padding()
                    .card()
                }
                .buttonStyle(.plain)
                .disabled(!box.hasSnapshot)
                if box.hasSnapshot {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                        ForEach(tiles(box), id: \.0) { tile in
                            StatTile(title: tile.0, value: tile.1)
                        }
                    }
                }
                if store.isDemo {
                    Button(role: .destructive) {
                        store.stopDemo()
                    } label: {
                        Label("Leave demo and connect to a real box", systemImage: "xmark.circle")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .secondaryActionStyle()
                }
                about
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Connect")
        .toolbar { ToolbarItem(placement: .topBarTrailing) { StatusCluster() } }
    }

    private func tiles(_ box: BoxState) -> [(String, String)] {
        var list: [(String, String)] = []
        list.append(("Name", (box.name ?? "--").replacingOccurrences(of: "GEOPIX-", with: "Box ")))
        list.append(("Firmware", box.firmware ?? "--"))
        let volts = box.batteryMV.map { String(format: " · %.2f V", Double($0) / 1000) } ?? ""
        list.append(("Battery", (box.battery.map { "\($0)%" } ?? "--") + volts))
        list.append(("Clock", Fmt.boxClock(box.clock)))
        list.append(("Uptime", box.uptime.map { Fmt.minutesLong($0 / 60) } ?? "--"))
        list.append(("Memory", box.heap.map { "\($0 / 1024) KB free" } ?? "--"))
        let reportsCharge = box.chargeState != "N"
        if reportsCharge {
            let power: String
            switch box.chargeState {
            case "C": power = "Charging"
            case "F": power = "Full"
            case "D": power = "On battery"
            default: power = "Checking…"
            }
            list.append(("Power", power))
        }
        if box.drainTenths >= 0 {
            list.append(("Drain", String(format: "%.1f %%/h", Double(box.drainTenths) / 10)))
        } else if reportsCharge {
            list.append(("Drain", "Measuring…"))
        }
        if box.minutesLeft > 0 {
            list.append(("Time left", Fmt.minutesLong(box.minutesLeft)))
        }
        return list
    }

    private var about: some View {
        VStack(spacing: 14) {
            BrandBadge(size: 64)
            Text("Geopix Pro Capture").font(.title2.weight(.bold))
            Text("An intelligent automated camera triggering system designed for sports and event photography, delivering precise, fast, and reliable captures so you never miss a moment.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack(alignment: .top, spacing: 14) {
                QRCodeView(text: Self.guideURL.absoluteString)
                    .frame(width: 96, height: 96)
                    .accessibilityLabel("QR code of the user guide")
                VStack(alignment: .leading, spacing: 6) {
                    Text("User guide").font(.headline)
                    Text("Every mode, the phone app, linking boxes and updates. Scan with another phone, or tap to open when this phone is back online.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { openURL(Self.guideURL) }
            .padding()
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack(spacing: 12) {
                Button { openURL(Self.updatesURL) } label: {
                    Text("Firmware & updates").frame(maxWidth: .infinity, minHeight: 36)
                }
                Button { openURL(Self.siteURL) } label: {
                    Text("www.geopix.tw").frame(maxWidth: .infinity, minHeight: 36)
                }
            }
            .secondaryActionStyle()

            Text("App \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                .font(.caption).foregroundStyle(.tertiary)
        }
        .padding()
        .card()
    }
}

struct StatTile: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.footnote).foregroundStyle(.secondary)
            Text(value).font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                .rollingNumber(value)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .card()
        .accessibilityElement(children: .combine)
    }
}

struct QRCodeView: View {
    let text: String

    var body: some View {
        if let image = Self.make(text) {
            Image(uiImage: image)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .padding(6)
                .background(.white, in: RoundedRectangle(cornerRadius: 8))
        } else {
            Image(systemName: "qrcode").resizable().scaledToFit()
        }
    }

    static func make(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
