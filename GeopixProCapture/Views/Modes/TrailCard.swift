import SwiftUI

/// What a bulb-style live card shows: the phase line, the big number and the sub line.
struct BulbPhase {
    var title: String
    var color: Color
    var big: String
    var sub: String
}

/// Trail Mode live card.
struct TrailCard: View {
    @Environment(BoxStore.self) private var store

    var body: some View {
        let box = store.box
        let tl = box.trail ?? [:]
        let ss = tl.int("ss") ?? 0
        let el = tl.num("el") ?? 0
        let single = (box.cfg["tl.single"] ?? 0) != 0
        let minB = (box.cfg["tl.minb"] ?? 0) * 1000
        let maxB = (box.cfg["tl.maxb"] ?? 0) * 1000
        let phase = Self.phase(tl: tl, running: box.running, single: single, minBulbMs: minB, maxBulbMs: maxB,
                               restMs: box.cfg["tl.rest"] ?? 0)

        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                Text(phase.title).font(.subheadline.weight(.bold)).textCase(.uppercase).foregroundStyle(phase.color)
                Spacer()
                if ss == 1 {
                    Chip(text: "Bulb", tone: .orange)
                } else if box.running {
                    Chip(text: single ? "Single" : "Auto", tone: single ? .blue : .green)
                } else {
                    Chip(text: "Idle")
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Text(phase.big).font(.system(size: 30, weight: .bold)).monospacedDigit().rollingNumber(phase.big)
                Spacer()
                Text("\(box.shots) shots · \(Fmt.meters(box.distance)) m")
                    .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            }
            Text(phase.sub).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
            ProgressLine(fraction: ss == 1 && maxB > 0 ? el / maxB : 0,
                         marker: maxB > 0 ? minB / maxB : nil)
            if box.running {
                TwoTapStopButton(title: ss == 1 ? "Stop · close shutter" : "Stop", disabled: !store.isLive) { store.act("stop") }
            } else {
                StartButton(title: single ? "Shoot" : "Start Auto", disabled: !store.isLive) { store.act("start") }
            }
        }
        .padding(12)
        .card()
    }

    static func phase(tl: JSONObject, running: Bool, single: Bool, minBulbMs: Double, maxBulbMs: Double, restMs: Double) -> BulbPhase {
        let ss = tl.int("ss") ?? 0
        let el = tl.num("el") ?? 0
        let s = { (ms: Double) in String(format: "%.1f", max(0, ms) / 1000) }
        if ss == 1 {
            if tl.flag("end") {
                return BulbPhase(title: "Runner crossed · closing", color: .orange, big: "\(s(el)) s",
                                 sub: "Shutter closes in \(s(tl.num("endL") ?? 0)) s (End Delay)")
            }
            if el < minBulbMs {
                return BulbPhase(title: "Bulb open · sensor off", color: .orange, big: "\(s(el)) s",
                                 sub: "Sensor goes live in \(s(minBulbMs - el)) s")
            }
            return BulbPhase(title: "Bulb open · watching", color: .orange, big: "\(s(el)) s",
                             sub: "Closes by itself at \(s(maxBulbMs)) s (Max Bulb)")
        }
        if ss == 2 {
            return BulbPhase(title: "Rest", color: .blue, big: "\(s(restMs - el)) s", sub: "Camera writing the frame")
        }
        if running, tl.flag("arun") {
            return BulbPhase(title: "Next shot", color: .green, big: "\(s(tl.num("next") ?? 0)) s", sub: "Auto: repeats until Stop")
        }
        return BulbPhase(title: "Ready", color: .green, big: "--",
                         sub: single ? "Start opens the shutter for one frame" : "Start opens the shutter, then repeats until Stop")
    }
}

/// The Trail page: live card, sensor, exposures and settings on one screen without scrolling.
/// The sensor values are fixed (`ModeDefaults.trail`) and the outputs belong to Trigger.
struct TrailSections: View {
    @Environment(BoxStore.self) private var store
    @Environment(CameraRig.self) private var rig
    let section: BoxSection

    private static let pairs = [("tl.minb", "tl.maxb"), ("tl.rest", "tl.edly")]
    private static let hidden: Set<String> = ["tl.det", "tl.amp", "tl.filt", "tl.rmin", "tl.rmax", "tl.g1", "tl.g1d",
                                              "tl.single", "tl.int", "tl.minb", "tl.maxb", "tl.rest", "tl.edly"]

    var body: some View {
        let box = store.box
        if section.mode == box.mode {
            Section { TrailCard().plainListRow() }
            if box.sensorOn {
                Section { SensorChart(detectCm: box.cfg["tl.det"], compact: true).plainListRow() }
            }
            // Auto Ramp takes its place, so the page still fits one screen.
            if BulbRampCard.active(rig, "TRAIL MODE").isEmpty {
                Section { ExposureChart(exposures: Exposure.list(box.trail?.arr("h")), compact: true).plainListRow() }
            }
        } else {
            Section { HeadCard(section: section, showsNote: false).plainListRow() }
        }
        Section { BulbRampCard(mode: "TRAIL MODE").plainListRow() }
        Section {
            ForEach(["tl.single", "tl.int"], id: \.self) { key in
                if let item = item(key) { SettingRow(item: item) }
            }
            ForEach(Self.pairs, id: \.0) { a, b in
                if let a = item(a), let b = item(b) { SettingPairRow(first: a, second: b) }
            }
        }
        // Anything the firmware adds later still shows up.
        SettingsSections(section: section, hiddenKeys: Self.hidden)
    }

    private func item(_ key: String) -> SettingItem? { section.items.first { $0.key == key } }
}
