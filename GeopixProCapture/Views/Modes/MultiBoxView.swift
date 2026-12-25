import SwiftUI

/// Multi Box: roles per box, Open on all / Pair all, the live card for this box, and paired nodes.
struct MultiBoxSections: View {
    @Environment(BoxStore.self) private var store
    let section: BoxSection

    private struct Row: Identifiable {
        let index: Int
        let label: String
        let online: Bool
        let inMulti: Bool
        let role: MultiRole
        let session: Int?
        var id: Int { index }
    }

    var body: some View {
        let rows = makeRows()
        let reachable = rows.filter(\.online)
        let mains = reachable.filter { $0.role == .main }.count
        let starts = reachable.filter { $0.role == .start }.count
        let allIn = !reachable.isEmpty && reachable.allSatisfy(\.inMulti)
        let pairing = store.box.multi?.flag("scan") ?? false

        Section {
            ForEach(rows) { row in roleRow(row) }
        } header: {
            Text("Boxes in this shoot")
        } footer: {
            Text("Set a role per box, Open on all, then Pair all. Double-tap a box name and that box beeps.")
        }

        Section {
            VStack(spacing: 10) {
                HStack(spacing: 12) {
                    Button {
                        for row in reachable where !row.inMulti { store.open(launch: 1, box: row.index) }
                        store.showToast("Opening Multi Box on every box")
                    } label: {
                        Label("Open on all", systemImage: "arrow.up.right.square").frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .secondaryActionStyle()
                    .disabled(!store.isLive || allIn)

                    Button {
                        for row in reachable { store.act("mb.pair", box: row.index) }
                        store.showToast("Every box is looking for the others (4 s)")
                    } label: {
                        Label(pairing ? "Pairing…" : "Pair all", systemImage: "link").frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .primaryActionStyle()
                    .disabled(!store.isLive || !allIn || pairing)
                }
                ForEach(warnings(mains: mains, starts: starts, any: !reachable.isEmpty), id: \.self) { text in
                    Label(text, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .plainListRow()
        }

        Section { BulbRampCard(mode: "MULTI BOX").plainListRow() }

        let box = store.box
        if box.mode == "MULTI BOX" {
            let role = MultiRole(rawValue: box.multi?.int("role") ?? Int(box.cfg["mb.role"] ?? 0)) ?? .none
            if role == .main {
                Section { MainBoxCard().plainListRow() }
                Section("Last exposures") { ExposureChart(exposures: Exposure.list(box.multi?.arr("h"))).plainListRow() }
            } else if role != .none {
                Section { WatcherCard(role: role).plainListRow() }
            }
            if box.sensorOn {
                Section("Sensor · last 30 s") { SensorChart(detectCm: box.cfg["mb.det"]).plainListRow() }
            }
            Section("Paired in Multi Box") { pairedList(box) }
        } else {
            Section { HeadCard(section: section).plainListRow() }
        }
    }

    private func makeRows() -> [Row] {
        let hub = store.hub
        var rows: [Row] = []
        let hubInMulti = hub.mode == "MULTI BOX"
        rows.append(Row(index: 0, label: store.label(of: 0), online: store.isLive, inMulti: hubInMulti,
                        role: MultiRole(rawValue: Int(hub.cfg["mb.role"] ?? 0)) ?? .none,
                        session: hubInMulti ? (hub.multi?.int("ss") ?? 0) : nil))
        for m in hub.members {
            rows.append(Row(index: m.slot, label: m.label, online: m.online, inMulti: m.multiState > 0,
                            role: MultiRole(rawValue: m.multiRole) ?? .none,
                            session: m.multiState > 0 ? m.multiState - 1 : nil))
        }
        return rows
    }

    private func stateText(_ row: Row) -> String {
        guard row.online else { return "out of reach" }
        guard row.inMulti else { return "Not in Multi Box" }
        switch row.role {
        case .none: return "No role"
        case .main:
            switch row.session ?? 0 {
            case 0: return "Stopped"
            case 1, 2: return "Armed"
            case 3: return "Bulb open"
            default: return "Rest"
            }
        case .start, .flash:
            if row.index == 0, let mb = store.hub.multi {
                if mb.flag("fl") { return "Sent · waiting for Main" }
                if !mb.flag("ms") { return "Main stopped" }
            }
            return "Watching"
        }
    }

    private func roleRow(_ row: Row) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                IconTile(symbol: row.role.symbol, color: Color(hex: row.role.colorHex), size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Box \(row.label)" + (row.index == store.current ? " · on screen" : ""))
                        .font(.body.weight(.semibold))
                    Text(stateText(row)).font(.footnote).foregroundStyle(row.online ? Color.secondary : Color.red)
                }
                .onTapGesture(count: 2) { store.beep(row.index) }
                .accessibilityAction(named: "Beep") { store.beep(row.index) }
                Spacer()
            }
            Picker("Role of box \(row.label)", selection: Binding(
                get: { row.role.rawValue },
                set: { value in
                    store.set("mb.role", Double(value), box: row.index)
                    store.showToast("Box \(row.label): \(MultiRole(rawValue: value)?.title ?? "")")
                })) {
                ForEach(MultiRole.allCases, id: \.rawValue) { role in
                    Text(role.short).tag(role.rawValue)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(!row.online || !store.isLive)
        }
        .padding(.vertical, 4)
    }

    private func warnings(mains: Int, starts: Int, any: Bool) -> [String] {
        guard any else { return [] }
        var list: [String] = []
        if mains == 0 { list.append("No box is Main yet: give the camera box the Main role.") }
        if mains > 1 { list.append("Two boxes are Main: only one may hold the camera.") }
        if starts > 1 { list.append("Two boxes are Start: only one may be the start line.") }
        return list
    }

    @ViewBuilder
    private func pairedList(_ box: BoxState) -> some View {
        let peers = (box.multi?.arr("peers") ?? []).compactMap { $0 as? [Any] }
        if peers.isEmpty {
            Text("None yet: Open on all, then Pair all").foregroundStyle(.secondary)
        } else {
            ForEach(Array(peers.enumerated()), id: \.offset) { _, peer in
                let node = (peer.first as? NSNumber)?.intValue ?? 0
                let role = MultiRole(rawValue: (peer.count > 1 ? peer[1] as? NSNumber : nil)?.intValue ?? 0) ?? .none
                let online = (peer.count > 2 ? peer[2] as? NSNumber : nil)?.boolValue ?? false
                HStack(spacing: 10) {
                    IconTile(symbol: role.symbol, color: Color(hex: role.colorHex), size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(role.title) · ID \(node)").font(.body.weight(.semibold))
                        Text(online ? "Linked" : "Not heard from").font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Chip(text: online ? "Linked" : "Away", tone: online ? .green : .gray)
                }
            }
        }
    }
}

/// Main box live card: like Trail, but the finish line closes the shutter.
struct MainBoxCard: View {
    @Environment(BoxStore.self) private var store

    var body: some View {
        let box = store.box
        let mb = box.multi ?? [:]
        let ss = mb.int("ss") ?? 0
        let el = mb.num("el") ?? 0
        let minB = (box.cfg["mb.minb"] ?? 0) * 1000
        let maxB = (box.cfg["mb.maxb"] ?? 0) * 1000
        let phase = Self.phase(mb: mb, minBulbMs: minB, maxBulbMs: maxB, restMs: box.cfg["mb.rest"] ?? 0)
        let history = Exposure.list(mb.arr("h"))
        let peers = (mb.arr("peers") ?? []).compactMap { $0 as? [Any] }
        let linked = peers.filter { ($0.count > 2 ? $0[2] as? NSNumber : nil)?.boolValue ?? false }.count

        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(phase.title).font(.subheadline.weight(.bold)).textCase(.uppercase).foregroundStyle(phase.color)
                    Spacer()
                    Chip(text: "Main", tone: .orange)
                }
                Text(phase.big).font(.system(size: 34, weight: .bold)).monospacedDigit().rollingNumber(phase.big)
                Text(phase.sub).font(.subheadline).foregroundStyle(.secondary)
                ProgressLine(fraction: ss == 3 && maxB > 0 ? el / maxB : 0, marker: maxB > 0 ? minB / maxB : nil)
                HStack(spacing: 12) {
                    StartButton(disabled: box.running || !store.isLive) { store.act("start") }
                    TwoTapStopButton(disabled: !box.running || !store.isLive) { store.act("stop") }
                }
            }
            .padding()
            Divider()
            StatGrid(items: [
                .init(value: "\(mb.int("n") ?? 0)", label: "Shots"),
                .init(value: history.last.map { String(format: "%.1f s", $0.ms / 1000) } ?? "--", label: "Last bulb"),
                .init(value: "\(linked)", label: "Nodes linked"),
            ])
        }
        .card()
    }

    static func phase(mb: JSONObject, minBulbMs: Double, maxBulbMs: Double, restMs: Double) -> BulbPhase {
        let ss = mb.int("ss") ?? 0
        let el = mb.num("el") ?? 0
        let s = { (ms: Double) in String(format: "%.1f", max(0, ms) / 1000) }
        switch ss {
        case 1, 2:
            return BulbPhase(title: "Armed", color: .green, big: "--", sub: "Waiting for the Start box")
        case 3:
            if mb.flag("end") {
                return BulbPhase(title: "Finish crossed · closing", color: .orange, big: "\(s(el)) s",
                                 sub: "Shutter closes in \(s(mb.num("endL") ?? 0)) s (End Delay)")
            }
            if el < minBulbMs {
                return BulbPhase(title: "Bulb open · sensor off", color: .orange, big: "\(s(el)) s",
                                 sub: "Sensor goes live in \(s(minBulbMs - el)) s")
            }
            return BulbPhase(title: "Bulb open · watching the finish", color: .orange, big: "\(s(el)) s",
                             sub: "Closes by itself at \(s(maxBulbMs)) s (Max Bulb)")
        case 4:
            return BulbPhase(title: "Rest", color: .blue, big: "\(s(restMs - el)) s", sub: "Camera writing the frame")
        default:
            return BulbPhase(title: "Stopped", color: .secondary, big: "--", sub: "Press Start when everything is in place")
        }
    }
}

/// Start / Flash box live card.
struct WatcherCard: View {
    @Environment(BoxStore.self) private var store
    let role: MultiRole

    var body: some View {
        let box = store.box
        HStack(spacing: 12) {
            IconTile(symbol: role.symbol, color: Color(hex: role.colorHex), size: 44)
                .symbolEffect(.bounce, value: box.detected)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(role.title) box").font(.headline)
                Text(box.detected ? "Firing…" : (box.multi?.flag("ms") == false ? "Main stopped" : "Watching"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(box.detected ? Color.orange : Color.green)
                Text(role == .start ? "Sends Start to the Main box when someone crosses" : "Fires the flash when someone crosses")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding()
        .card()
    }
}
