import SwiftUI

/// Dashboard: everything about the box at a glance — what runs, battery, sensor, radios, linked boxes.
struct DashboardView: View {
    @Environment(BoxStore.self) private var store
    @Environment(Navigator.self) private var nav

    var body: some View {
        Group {
            if store.hub.hasSnapshot {
                content
            } else {
                ConnectView()
            }
        }
        .navigationTitle("Dashboard")
    }

    private var content: some View {
        let box = store.box
        return ScrollView {
            VStack(spacing: 12) {
                BoxHeader { nav.show(.boxes) }
                if store.current > 0 && !box.hasSnapshot {
                    MemberStatusCard()
                } else {
                    OnTheBoxRow()
                    if box.running || box.mode != "MENU" { QuickActions() }
                    HStack(alignment: .top, spacing: 12) {
                        BatteryCard(box: box)
                        RadioCard(box: box)
                    }
                    if box.sensorOn { SensorCard(box: box) }
                    if store.current == 0 && !box.members.isEmpty { LinkedBoxesCard() }
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 24)
            .animation(.snappy, value: box.sensorOn)
            .animation(.snappy, value: box.mode)
        }
        .background(Color(.systemGroupedBackground))
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                HStack(spacing: 8) {
                    BrandBadge(size: 26)
                    LinkPill()
                }
            }
            ToolbarItem(placement: .topBarTrailing) { StatusCluster() }
        }
    }
}

/// Start / Stop for the mode open on the box, right from the dashboard.
private struct QuickActions: View {
    @Environment(BoxStore.self) private var store

    var body: some View {
        let box = store.box
        let startable = ["AUTO SHOOT", "TIMELAPSE", "TRAIL MODE", "MULTI BOX"].contains(box.mode)
        if startable {
            HStack(spacing: 12) {
                StartButton(disabled: box.running || !store.isLive) { store.act("start") }
                TwoTapStopButton(disabled: !box.running || !store.isLive) { store.act("stop") }
            }
        }
    }
}

private struct DashCard<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .card()
    }
}

private struct BatteryCard: View {
    let box: BoxState

    var body: some View {
        DashCard(title: "Battery", symbol: "battery.75") {
            HStack(spacing: 12) {
                Gauge(value: Double(box.battery ?? 0), in: 0...100) {
                    EmptyView()
                } currentValueLabel: {
                    Text("\(box.battery ?? 0)").monospacedDigit().rollingNumber(box.battery)
                }
                .gaugeStyle(.accessoryCircularCapacity)
                .tint(box.batteryLow ? .red : .green)
                VStack(alignment: .leading, spacing: 2) {
                    Text(box.batteryMV.map { String(format: "%.2f V", Double($0) / 1000) } ?? "--")
                        .font(.headline).monospacedDigit()
                    Text(stateText).font(.footnote).foregroundStyle(.secondary)
                }
            }
            if box.minutesLeft > 0 {
                Text("About \(Fmt.minutesLong(box.minutesLeft)) left").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var stateText: String {
        switch box.chargeState {
        case "C": return "Charging"
        case "F": return "Full"
        case "D": return "On battery"
        case "N": return box.batteryLow ? "Charge soon" : "OK"
        default: return "Checking…"
        }
    }
}

private struct RadioCard: View {
    let box: BoxState

    var body: some View {
        DashCard(title: "Links", symbol: "antenna.radiowaves.left.and.right") {
            VStack(alignment: .leading, spacing: 8) {
                row("wifi", "Phones", "\(box.wifiClients)", on: box.wifiClients > 0)
                row("point.3.connected.trianglepath.dotted", "ESP-NOW", box.espNow ? "On" : "Off", on: box.espNow)
                row("dot.radiowaves.left.and.right", "BLE",
                    box.bleTarget == "OFF" ? "Off" : box.bleTarget + (box.bleUp ? "" : "…"), on: box.bleUp)
            }
        }
    }

    private func row(_ symbol: String, _ title: String, _ value: String, on: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(on ? Color.blue : Color.secondary).frame(width: 20)
            Text(title).font(.subheadline)
            Spacer(minLength: 4)
            Text(value).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct SensorCard: View {
    let box: BoxState

    var body: some View {
        DashCard(title: "Sensor", symbol: "sensor") {
            HStack(alignment: .firstTextBaseline) {
                Text(Fmt.meters(box.distance)).font(.system(size: 34, weight: .bold)).monospacedDigit()
                    .rollingNumber(Fmt.meters(box.distance))
                Text("m").font(.title3.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if box.detected {
                    Chip(text: "Detected", tone: .orange)
                } else if let eng = box.engine {
                    Chip(text: eng, tone: eng == "ARMED" ? .green : .orange)
                }
            }
            DistanceBar(distance: box.distance, background: box.background, filter: nil)
            StatGrid(items: [
                .init(value: box.amplitude.map(String.init) ?? "--", label: "Signal"),
                .init(value: box.hz.map(String.init) ?? "--", label: "Hz", warn: (box.hz ?? 0) + 20 < (box.hzTarget ?? 0)),
                .init(value: box.noise.map(String.init) ?? "--", label: "Noise cm"),
            ])
        }
    }
}

private struct LinkedBoxesCard: View {
    @Environment(BoxStore.self) private var store

    var body: some View {
        DashCard(title: "Linked boxes", symbol: "square.stack.3d.up") {
            ForEach(store.hub.members) { m in
                Button {
                    store.select(box: m.slot)
                } label: {
                    HStack(spacing: 10) {
                        Circle().fill(m.online ? Color.green : Color.secondary.opacity(0.5)).frame(width: 8, height: 8)
                        Text("Box \(m.label)").font(.body.weight(.semibold))
                        Text(m.online ? Fmt.modeName(m.mode) : "out of reach")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Spacer()
                        if m.running { Chip(text: "Running", tone: .green) }
                        Text(m.battery.map { "\($0)%" } ?? "--").font(.subheadline).monospacedDigit()
                    }
                    .frame(minHeight: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}
