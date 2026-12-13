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
        let history = Exposure.list(tl.arr("h"))

        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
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
                Text(phase.big).font(.system(size: 34, weight: .bold)).monospacedDigit().rollingNumber(phase.big)
                Text(phase.sub).font(.subheadline).foregroundStyle(.secondary)
                ProgressLine(fraction: ss == 1 && maxB > 0 ? el / maxB : 0,
                             marker: maxB > 0 ? minB / maxB : nil)
                if box.running {
                    TwoTapStopButton(title: ss == 1 ? "Stop · close shutter" : "Stop", disabled: !store.isLive) { store.act("stop") }
                } else {
                    StartButton(title: single ? "Shoot" : "Start Auto", disabled: !store.isLive) { store.act("start") }
                }
            }
            .padding()
            Divider()
            StatGrid(items: [
                .init(value: "\(box.shots)", label: "Shots"),
                .init(value: history.last.map { String(format: "%.1f s", $0.ms / 1000) } ?? "--", label: "Last bulb"),
                .init(value: Fmt.meters(box.distance), label: "Distance m"),
            ])
        }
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
