import SwiftUI

/// Link state pill: Connecting / Live / Reconnecting.
struct LinkPill: View {
    @Environment(BoxStore.self) private var store

    var body: some View {
        let (text, color): (String, Color) = {
            if store.isDemo { return ("Demo", .gray) }
            switch store.link {
            case .live: return (store.transport == .none ? "Live" : store.transport.title, .green)
            case .connecting: return ("Connecting", .orange)
            case .reconnecting: return ("Reconnecting", .orange)
            }
        }()
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
                .symbolEffect(.pulse, isActive: store.link != .live)
            Text(text).font(.footnote.weight(.semibold))
                .contentTransition(.interpolate)
                .animation(.snappy, value: text)
        }
        .padding(.horizontal, 4)
        .accessibilityLabel("Link \(text)")
    }
}

/// WiFi / ESP-NOW / Bluetooth icons and the battery pill, shown in the toolbar on every screen.
struct StatusCluster: View {
    @Environment(BoxStore.self) private var store

    var body: some View {
        let box = store.box
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "wifi")
                    .foregroundStyle(box.wifiClients > 0 ? Color.blue : Color.secondary.opacity(0.5))
                    .accessibilityLabel(box.wifiClients > 0 ? "WiFi on" : "WiFi off")
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .foregroundStyle(box.espNow ? Color.blue : Color.secondary.opacity(0.5))
                    .accessibilityLabel(box.espNow ? "ESP-NOW on" : "ESP-NOW off")
                Image(systemName: "dot.radiowaves.left.and.right")
                    .foregroundStyle(box.bleLinked ? Color.green : (box.bleActive ? Color.blue : Color.secondary.opacity(0.5)))
                    .accessibilityLabel(box.bleActive ? "Bluetooth \(box.bleSummary)" : "Bluetooth off")
            }
            .font(.footnote)
            BatteryPill(box: box)
        }
    }
}

struct BatteryPill: View {
    let box: BoxState

    var body: some View {
        HStack(spacing: 3) {
            // The bolt keeps its slot and the text reserves room for "100%" / "FULL",
            // so the toolbar does not jump when charging starts or the percentage changes width.
            Image(systemName: "bolt.fill").foregroundStyle(.orange)
                .opacity(box.charging ? 1 : 0)
            Image(systemName: batterySymbol)
                .foregroundStyle(box.batteryLow ? Color.red : Color.green)
            Text(box.chargeState == "F" ? "FULL" : (box.battery.map { "\($0)%" } ?? "--"))
                .monospacedDigit()
                .rollingNumber(box.battery)
                .reservingWidth("100%", "FULL")
        }
        .font(.footnote.weight(.semibold))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Battery \(box.battery.map { "\($0) percent" } ?? "unknown")\(box.charging ? ", charging" : "")")
    }

    private var batterySymbol: String {
        let b = box.battery ?? 0
        switch b {
        case 88...: return "battery.100"
        case 63..<88: return "battery.75"
        case 38..<63: return "battery.50"
        case 13..<38: return "battery.25"
        default: return "battery.0"
        }
    }
}

/// One chip per box (label + battery). Tap = switch box, double tap = that box beeps.
struct BoxBar: View {
    @Environment(BoxStore.self) private var store
    var onAdd: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                chip(index: 0, label: store.label(of: 0), battery: store.hub.battery, online: store.isLive)
                ForEach(store.hub.members) { m in
                    chip(index: m.slot, label: m.label, battery: m.battery, online: m.online)
                }
                Button(action: onAdd) {
                    Label("Box", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .fixedSize()
                        .padding(.horizontal, 12)
                        .frame(minHeight: 36)
                        .floatingGlass(in: Capsule(), interactive: true)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .accessibilityLabel("Add a box")
            }
            .padding(.vertical, 2)
            }
        }
        .scrollClipDisabled()
    }

    private func chip(index: Int, label: String, battery: Int?, online: Bool) -> some View {
        let selected = store.current == index
        return HStack(spacing: 6) {
            Circle().fill(online ? Color.green : Color.secondary.opacity(0.5)).frame(width: 7, height: 7)
            Text(label).font(.subheadline.weight(.bold))
            Text(battery.map { "\($0)%" } ?? "--").monospacedDigit()
                .reservingWidth("100%")
                .font(.footnote)
                .foregroundStyle(selected ? Color.white.opacity(0.85) : Color.secondary)
        }
        .foregroundStyle(selected ? Color.white : Color.primary)
        .padding(.horizontal, 12)
        .frame(minHeight: 36)
        .floatingGlass(in: Capsule(), tint: selected ? Color.accentColor : nil, interactive: true)
        .contentShape(Capsule())
        .animation(.snappy, value: selected)
        .onTapGesture(count: 2) { store.beep(index) }
        .onTapGesture { store.select(box: index) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Box \(label), battery \(battery.map { "\($0) percent" } ?? "unknown")\(online ? "" : ", out of reach")")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "Beep") { store.beep(index) }
    }
}

struct LowBatteryBanner: View {
    let box: BoxState

    var body: some View {
        if box.batteryLow, let b = box.battery {
            let left = box.minutesLeft > 0 ? " · about \(Fmt.minutesLong(box.minutesLeft)) left" : ""
            Label("Battery low · \(b)%\(left) · charge soon", systemImage: "battery.25")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

/// Shown instead of a member's content while it is out of reach or still loading through the hub.
struct MemberStatusCard: View {
    @Environment(BoxStore.self) private var store

    var body: some View {
        let label = store.label(of: store.current)
        VStack(alignment: .leading, spacing: 6) {
            if !store.isOnline(store.current) {
                Text("Box \(label) is out of reach").font(.headline)
                Text("The hub cannot hear it. Check it is on, Join hub is ON, and it is within range.")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Box \(label)").font(.headline)
                }
                Text("Loading through the hub…").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .card()
    }
}

/// Box bar + low battery banner, placed at the top of every Modes screen.
struct BoxHeader: View {
    @Environment(BoxStore.self) private var store
    var onAdd: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            BoxBar(onAdd: onAdd)
            LowBatteryBanner(box: store.box)
        }
    }
}

extension View {
    /// Lays the view out at least as wide as the widest sample text (same font), trailing-aligned,
    /// so values like a battery percentage can change length without moving their neighbours.
    func reservingWidth(_ samples: String...) -> some View {
        ZStack(alignment: .trailing) {
            ForEach(samples, id: \.self) { Text($0).monospacedDigit().hidden() }
            self
        }
    }
}
