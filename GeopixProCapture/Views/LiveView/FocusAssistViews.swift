import SwiftUI

/// Sharpness meter with peak hold, like the focus guides on pro monitors: the bar is the sharpness
/// inside the focus frame, the tick is the best value reached. Turn the ring until the bar meets the
/// tick and goes green. Tap to reset the peak (new subject).
struct FocusMeter: View {
    @Environment(CameraModel.self) private var camera

    var body: some View {
        let assist = camera.assist
        let scaleMax = max(assist.peak * 1.15, 0.05)
        let value = min(1, assist.score / scaleMax)
        let peakPos = min(1, assist.peak / scaleMax)
        let tint: Color = assist.inFocus ? .green : (assist.hint == .pastPeak ? .orange : .accentColor)

        Button {
            assist.resetPeak()
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("Sharpness").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
                    Spacer(minLength: 4)
                    Image(systemName: hintSymbol(assist.hint)).foregroundStyle(tint)
                    Text(assist.hint.text).font(.footnote.weight(.semibold)).foregroundStyle(tint)
                }
                GeometryReader { geo in
                    let w = geo.size.width
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color(.tertiarySystemFill))
                        Capsule().fill(tint.gradient)
                            .frame(width: max(8, w * value))
                            .animation(.snappy(duration: 0.15), value: value)
                        if assist.peak > 0 {
                            RoundedRectangle(cornerRadius: 1.5).fill(Color.primary)
                                .frame(width: 3, height: 18)
                                .offset(x: w * peakPos - 1.5)
                        }
                    }
                }
                .frame(height: 12)
                Sparkline(values: assist.history, tint: tint)
                    .frame(height: 26)
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sharpness \(Int(assist.level * 100)) percent of peak. \(assist.hint.text)")
        .accessibilityHint("Double tap to reset the peak")
        .sensoryFeedback(.success, trigger: assist.inFocus) { old, new in !old && new }
    }

    private func hintSymbol(_ hint: FocusAssist.Hint) -> String {
        switch hint {
        case .inFocus: return "checkmark.circle.fill"
        case .sharper: return "arrow.up.right"
        case .pastPeak: return "arrow.uturn.backward"
        case .search: return "dial.low"
        case .waiting: return "hourglass"
        }
    }
}

private struct Sparkline: View {
    let values: [Double]
    let tint: Color

    var body: some View {
        Canvas { ctx, size in
            guard values.count > 1 else { return }
            let step = size.width / CGFloat(89)
            var line = Path()
            for (i, v) in values.enumerated() {
                let p = CGPoint(x: CGFloat(i) * step, y: size.height * (1 - CGFloat(v)) * 0.9 + 1)
                if i == 0 { line.move(to: p) } else { line.addLine(to: p) }
            }
            var area = line
            area.addLine(to: CGPoint(x: CGFloat(values.count - 1) * step, y: size.height))
            area.addLine(to: CGPoint(x: 0, y: size.height))
            area.closeSubpath()
            ctx.fill(area, with: .color(tint.opacity(0.15)))
            ctx.stroke(line, with: .color(tint), lineWidth: 1.5)
        }
        .accessibilityHidden(true)
    }
}

/// RGB + luminance histogram with clipping warnings, drawn the way camera bodies do (on black).
struct HistogramView: View {
    let histogram: FocusAnalyzer.Histogram
    var compact = false

    var body: some View {
        Canvas { ctx, size in
            let all = histogram.luma + histogram.red + histogram.green + histogram.blue
            // Ignore the end bins when scaling so one clipped spike doesn't flatten the rest.
            let inner = all.enumerated().filter { $0.offset % FocusAnalyzer.Histogram.bins > 0 && $0.offset % FocusAnalyzer.Histogram.bins < FocusAnalyzer.Histogram.bins - 1 }.map(\.element)
            let top = max(inner.max() ?? 0, 0.0001)
            func path(_ bins: [Float]) -> Path {
                var p = Path()
                let step = size.width / CGFloat(bins.count - 1)
                p.move(to: CGPoint(x: 0, y: size.height))
                for (i, v) in bins.enumerated() {
                    p.addLine(to: CGPoint(x: CGFloat(i) * step, y: size.height * (1 - min(1, CGFloat(v / top)) * 0.95)))
                }
                p.addLine(to: CGPoint(x: size.width, y: size.height))
                p.closeSubpath()
                return p
            }
            if !compact {
                for i in 1...3 {
                    let x = size.width * CGFloat(i) / 4
                    ctx.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height)) },
                               with: .color(.white.opacity(0.12)), lineWidth: 0.5)
                }
            }
            ctx.blendMode = .plusLighter
            ctx.fill(path(histogram.red), with: .color(.red.opacity(0.55)))
            ctx.fill(path(histogram.green), with: .color(.green.opacity(0.55)))
            ctx.fill(path(histogram.blue), with: .color(.blue.opacity(0.65)))
            ctx.blendMode = .normal
            ctx.stroke(path(histogram.luma), with: .color(.white.opacity(0.9)), lineWidth: 1)
        }
        .overlay(alignment: .topLeading) { clipMark(histogram.shadowsClipped, edge: .leading) }
        .overlay(alignment: .topTrailing) { clipMark(histogram.highlightsClipped, edge: .trailing) }
        .padding(compact ? 4 : 8)
        .background(Color.black.opacity(compact ? 0.55 : 0.9), in: RoundedRectangle(cornerRadius: compact ? 8 : 12, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel("Histogram. Shadows clipped \(percent(histogram.shadowsClipped)), highlights clipped \(percent(histogram.highlightsClipped))")
    }

    @ViewBuilder
    private func clipMark(_ fraction: Float, edge: HorizontalEdge) -> some View {
        if fraction > 0.003 {
            HStack(spacing: 3) {
                if edge == .trailing && !compact { Text(percent(fraction)) }
                Image(systemName: edge == .leading ? "arrowtriangle.left.fill" : "arrowtriangle.right.fill")
                if edge == .leading && !compact { Text(percent(fraction)) }
            }
            .font(.system(size: compact ? 7 : 10, weight: .bold).monospacedDigit())
            .foregroundStyle(edge == .leading ? Color.blue : Color.red)
        }
    }

    private func percent(_ f: Float) -> String { String(format: "%.1f%%", f * 100) }
}

/// Picture-in-picture magnifier: a crop of the latest frame around the focus point.
struct LoupeView: View {
    let source: CGImage?
    let point: CGPoint
    let inFocus: Bool
    var side: CGFloat = 112
    static let zoom: CGFloat = 4

    var body: some View {
        ZStack {
            Color.black
            if let crop = cropped() {
                Image(decorative: crop, scale: 1).resizable().interpolation(.high).scaledToFill()
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(inFocus ? Color.green : Color.white, lineWidth: 2))
        .overlay(alignment: .bottomTrailing) {
            Text("×\(Int(Self.zoom))").font(.caption2.weight(.bold)).foregroundStyle(.white)
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(.black.opacity(0.6), in: Capsule()).padding(4)
        }
        .shadow(color: .black.opacity(0.4), radius: 4)
    }

    /// Square crop whose side is the viewfinder width ÷ zoom × (loupe size ÷ viewfinder width) ≈ width × 0.08.
    private func cropped() -> CGImage? {
        guard let source else { return nil }
        let side = CGFloat(source.width) * 0.31 / Self.zoom
        let cx = point.x * CGFloat(source.width), cy = point.y * CGFloat(source.height)
        let rect = CGRect(x: min(max(cx - side / 2, 0), CGFloat(source.width) - side),
                          y: min(max(cy - side / 2, 0), CGFloat(source.height) - side),
                          width: side, height: side).integral
        return source.cropping(to: rect)
    }
}

/// Focus-assist card: full histogram plus the peaking, zebra, loupe, magnify and grid controls.
struct FocusAssistCard: View {
    @Environment(CameraModel.self) private var camera

    var body: some View {
        @Bindable var camera = camera
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Focus assist").font(.headline)
                Spacer()
                Toggle(isOn: $camera.showHistogram) { Label("Histogram", systemImage: "chart.bar.xaxis") }
                    .toggleStyle(.button)
                    .labelStyle(.iconOnly)
                    .accessibilityLabel("Histogram on viewfinder")
            }
            HistogramView(histogram: camera.assist.histogram)
                .frame(height: 96)

            row("Peaking", symbol: "sparkles", isOn: $camera.peaking) {
                Picker("Peaking level", selection: $camera.peakingLevel) {
                    ForEach(CameraModel.PeakingLevel.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 150)
                .disabled(!camera.peaking)
                Menu {
                    Picker("Peaking colour", selection: $camera.peakingColor) {
                        ForEach(CameraModel.PeakingColor.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    Circle().fill(camera.peakingColor.color)
                        .overlay(Circle().strokeBorder(Color.secondary.opacity(0.4)))
                        .frame(width: 22, height: 22)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Peaking colour, \(camera.peakingColor.rawValue)")
            }

            row("Zebra", symbol: "line.diagonal", isOn: $camera.zebra) {
                Picker("Zebra level", selection: $camera.zebraLevel) {
                    ForEach([90, 95, 100], id: \.self) { Text("\($0)%").tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 150)
                .disabled(!camera.zebra)
                Color.clear.frame(width: 44, height: 44)
            }

            HStack(spacing: 8) {
                Toggle(isOn: $camera.loupe) { Label("Loupe", systemImage: "circle.dashed.inset.filled") }
                    .toggleStyle(.button)
                Button {
                    camera.magnification = camera.magnification >= 10 ? 1 : (camera.magnification >= 5 ? 10 : 5)
                } label: {
                    Label(camera.magnification > 1 ? "×\(Int(camera.magnification))" : "Magnify", systemImage: "plus.magnifyingglass")
                }
                .buttonStyle(.bordered)
                .tint(camera.magnification > 1 ? .accentColor : .secondary)
                Spacer(minLength: 0)
                Toggle(isOn: $camera.grid) { Image(systemName: "grid") }
                    .toggleStyle(.button)
                    .accessibilityLabel("Grid")
            }
            .font(.subheadline)
            .frame(minHeight: 44)

            Text("Peaking, zebra and the sharpness meter are computed on this iPhone from the live picture, so they work the same with every camera.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding()
        .card()
    }

    private func row<Trailing: View>(_ title: String, symbol: String, isOn: Binding<Bool>,
                                     @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 10) {
            Toggle(isOn: isOn) { Label(title, systemImage: symbol) }
                .toggleStyle(.button)
                .frame(minWidth: 112, alignment: .leading)
            Spacer(minLength: 0)
            trailing()
        }
        .font(.subheadline)
        .frame(minHeight: 44)
    }
}
