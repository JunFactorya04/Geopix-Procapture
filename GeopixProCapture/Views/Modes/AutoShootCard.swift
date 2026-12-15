import SwiftUI

/// Auto Shoot live card (open on the box).
struct AutoShootCard: View {
    @Environment(BoxStore.self) private var store

    var body: some View {
        let box = store.box
        VStack(spacing: 8) {
        VStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(box.shots)")
                        .font(.system(size: 30, weight: .bold))
                        .monospacedDigit()
                        .rollingNumber(box.shots)
                    Text("shots").font(.title3.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    chip(box)
                }
                Text(subline(box)).font(.subheadline).foregroundStyle(.secondary)
                DistanceBar(distance: box.distance, background: box.background,
                            filter: (box.cfg["as.filt"] ?? 0) != 0 ? (box.cfg["as.rmin"], box.cfg["as.rmax"]) : nil)
            }
            .padding(.horizontal)
            .padding(.top, 10)

            Divider()
            StatGrid(items: [
                .init(value: box.amplitude.map(String.init) ?? "--", label: "Signal"),
                .init(value: box.hz.map(String.init) ?? "--", label: "Hz",
                      warn: (box.hz ?? 0) + 20 < (box.hzTarget ?? 0)),
                .init(value: box.noise.map(String.init) ?? "--", label: "Noise cm"),
            ])
        }
        .card()

        HStack(spacing: 12) {
            StartButton(disabled: box.running || !store.isLive) { store.act("start") }
            TwoTapStopButton(disabled: !box.running || !store.isLive) { store.act("stop") }
        }
        }
    }

    private func subline(_ box: BoxState) -> String {
        guard let d = box.distance else { return "Sensor starting…" }
        var text = String(format: "%.2f m", d)
        if let b = box.background { text += String(format: " · background %.2f m", b) }
        return text
    }

    @ViewBuilder private func chip(_ box: BoxState) -> some View {
        if box.detected {
            Chip(text: "Detected", tone: .orange)
        } else if box.running {
            Chip(text: "Running", tone: .green)
        } else if let eng = box.engine {
            Chip(text: eng, tone: eng == "ARMED" ? .green : .orange)
        }
    }
}

/// 0–8 m bar: background marker (grey), distance marker (blue), range-filter zone shaded.
struct DistanceBar: View {
    let distance: Double?
    let background: Double?
    let filter: (Double?, Double?)?
    private let maxM = 8.0

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                let w = geo.size.width
                let x: (Double) -> CGFloat = { m in CGFloat(min(max(m / maxM, 0), 1)) * w }
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(.tertiarySystemFill)).frame(height: 8)
                    if let filter, let lo = filter.0, let hi = filter.1, hi > lo {
                        Rectangle().fill(Color.blue.opacity(0.18))
                            .frame(width: max(2, x(hi) - x(lo)), height: 8)
                            .offset(x: x(lo))
                    }
                    if let background {
                        RoundedRectangle(cornerRadius: 1.5).fill(Color.secondary)
                            .frame(width: 3, height: 18)
                            .offset(x: x(background) - 1.5)
                    }
                    if let distance {
                        RoundedRectangle(cornerRadius: 1.5).fill(Color.blue)
                            .frame(width: 4, height: 22)
                            .offset(x: x(distance) - 2)
                    }
                }
                .frame(height: 22)
            }
            .frame(height: 22)
            HStack {
                ForEach([0, 2, 4, 6, 8], id: \.self) { m in
                    Text(m == 8 ? "8 m" : "\(m)")
                    if m != 8 { Spacer() }
                }
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .accessibilityElement()
        .accessibilityLabel("Distance \(distance.map { String(format: "%.2f metres", $0) } ?? "unknown"), background \(background.map { String(format: "%.2f metres", $0) } ?? "unknown")")
    }
}
