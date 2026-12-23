import SwiftUI
import Charts

/// "Sensor · last 30 s": distance (blue), background (grey dashed), detect line (red dotted),
/// bulb-open spans (orange), detections (green dots). Built from the `st` frames the app received.
struct SensorChart: View {
    @Environment(BoxStore.self) private var store
    let detectCm: Double?
    /// Which box to plot (default: the one being viewed).
    var box: Int? = nil
    /// Lower plot and tighter card, for a page that has to fit one screen.
    var compact = false

    private struct Span: Identifiable {
        let id: Int
        let start: Double
        let end: Double
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            chart(now: context.date)
        }
    }

    private func chart(now: Date) -> some View {
        let samples = store.sensorHistory[box ?? store.current] ?? []
        let points = samples.map { (t: $0.time.timeIntervalSince(now), s: $0) }.filter { $0.t >= -30 }
        let maxData = points.map { max($0.s.distance, $0.s.background ?? 0) }.max() ?? 0
        let yMax = max(8, (maxData + 0.5).rounded(.up))
        let spans = bulbSpans(points.map { ($0.t, $0.s.bulbOpen) })

        return VStack(alignment: .leading, spacing: 8) {
            Chart {
                ForEach(spans) { span in
                    RectangleMark(xStart: .value("From", span.start), xEnd: .value("To", span.end),
                                  yStart: .value("Bottom", 0), yEnd: .value("Top", yMax))
                        .foregroundStyle(Color.orange.opacity(0.18))
                }
                ForEach(Array(points.enumerated()), id: \.offset) { _, p in
                    if let base = p.s.background {
                        LineMark(x: .value("Time", p.t), y: .value("Metres", base), series: .value("Series", "Background"))
                            .foregroundStyle(Color.gray)
                            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        if let detectCm {
                            LineMark(x: .value("Time", p.t), y: .value("Metres", max(0, base - detectCm / 100)), series: .value("Series", "Detect"))
                                .foregroundStyle(Color.red)
                                .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [1.5, 3]))
                        }
                    }
                    LineMark(x: .value("Time", p.t), y: .value("Metres", p.s.distance), series: .value("Series", "Distance"))
                        .foregroundStyle(Color.blue)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                    if p.s.detected {
                        PointMark(x: .value("Time", p.t), y: .value("Metres", p.s.distance))
                            .foregroundStyle(Color.green)
                            .symbolSize(30)
                    }
                }
            }
            .chartXScale(domain: -30...0)
            .chartYScale(domain: 0...yMax)
            .chartXAxis {
                AxisMarks(values: [-30, -20, -10, 0]) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let v = value.as(Double.self) { Text(v == 0 ? "now" : "\(Int(v)) s") }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let v = value.as(Double.self) { Text("\(Int(v)) m") }
                    }
                }
            }
            .frame(height: compact ? 84 : 160)
            .accessibilityLabel("Sensor distance over the last 30 seconds")

            HStack(spacing: 12) {
                legend("Distance", .blue)
                legend("Background", .gray)
                if detectCm != nil { legend("Detect line", .red) }
                legend("Bulb open", .orange.opacity(0.4))
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(compact ? 10 : 16)
        .card()
    }

    private func legend(_ text: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 9, height: 9)
            Text(text)
        }
    }

    private func bulbSpans(_ seq: [(Double, Bool)]) -> [Span] {
        var spans: [Span] = []
        var start: Double?
        var last = -30.0
        for (t, open) in seq {
            if open, start == nil { start = t }
            if !open, let s = start {
                spans.append(Span(id: spans.count, start: s, end: t))
                start = nil
            }
            last = t
        }
        if let s = start { spans.append(Span(id: spans.count, start: s, end: max(last, s))) }
        return spans
    }
}

/// "Last exposures": bar per exposure, coloured by what closed it.
struct ExposureChart: View {
    let exposures: [Exposure]
    /// Bars only, and the same height with or without exposures.
    var compact = false

    var body: some View {
        if compact {
            Group {
                if exposures.isEmpty {
                    Text("No exposures yet").font(.subheadline).foregroundStyle(.secondary)
                } else {
                    bars.chartYAxis(.hidden)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 56)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .card()
            .accessibilityLabel("Last exposures")
        } else if exposures.isEmpty {
            Text("No exposures yet")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.vertical, 4)
                .card()
        } else {
            VStack(alignment: .leading, spacing: 8) {
                bars
                .chartYAxis {
                    AxisMarks(position: .leading) { value in
                        AxisGridLine()
                        AxisValueLabel { if let v = value.as(Double.self) { Text("\(Int(v)) s") } }
                    }
                }
                .frame(height: 120)
                HStack(spacing: 12) {
                    legend("Sensor", .green)
                    legend("Max Bulb", .orange)
                    legend("Stopped", .gray)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .padding()
            .card()
        }
    }

    private var bars: some View {
        Chart(exposures) { e in
            BarMark(x: .value("Shot", "\(e.id + 1)"), y: .value("Seconds", e.ms / 1000))
                .foregroundStyle(color(e.cause))
                .annotation(position: .top) {
                    Text(String(format: "%.1f", e.ms / 1000)).font(.caption2).foregroundStyle(.secondary)
                }
        }
        .chartXAxis(.hidden)
    }

    private func color(_ cause: String) -> Color {
        switch cause {
        case "D": return .green
        case "X": return .orange
        default: return .gray
        }
    }

    private func legend(_ text: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 9, height: 9)
            Text(text)
        }
    }
}
