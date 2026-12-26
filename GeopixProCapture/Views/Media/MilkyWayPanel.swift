import SwiftUI

/// What the finger paints on the picture.
struct MilkyWayBrush: Equatable {
    var sky = false
    /// Part of the picture's width.
    var radius = 0.03
}

/// The stacked picture. With the brush the land is red, and the finger paints land or sky.
struct MilkyWayStage: View {
    let maker: MilkyWayMaker
    let brush: MilkyWayBrush?
    @State private var points: [CGPoint] = []

    var body: some View {
        ZStack {
            if let picture = maker.picture {
                Image(decorative: picture, scale: 1).resizable().scaledToFit()
                    .overlay { if let brush { canvas(brush) } }
                    .overlay(alignment: .topTrailing) { if maker.isBusy { ProgressView().padding(8) } }
            } else if let problem = maker.problem {
                Text(problem).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
            } else {
                ProgressView()
            }
        }
    }

    private func canvas(_ brush: MilkyWayBrush) -> some View {
        GeometryReader { place in
            ZStack {
                if let tint = maker.landTint { Image(decorative: tint, scale: 1).resizable() }
                Path { path in
                    guard let first = points.first else { return }
                    path.move(to: first)
                    // A tap is a dot.
                    if points.count == 1 { path.addLine(to: CGPoint(x: first.x + 0.1, y: first.y)) }
                    path.addLines(points)
                }
                .stroke(brush.sky ? Color.cyan.opacity(0.45) : Color.red.opacity(0.45),
                        style: StrokeStyle(lineWidth: brush.radius * 2 * place.size.width, lineCap: .round, lineJoin: .round))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { points.append($0.location) }
                .onEnded { _ in
                    let size = place.size
                    maker.paint(.init(sky: brush.sky, radius: brush.radius, points: points.map { CGPoint(x: $0.x / size.width, y: $0.y / size.height) }))
                    points = []
                })
        }
        .clipped()
    }
}

/// Sliders of the Milky Way page, one at a time, or the brush.
struct MilkyWayPanel<Choices: View>: View {
    let maker: MilkyWayMaker
    @Binding var brush: MilkyWayBrush?
    @ViewBuilder let choices: Choices
    @State private var tool = Tool.pop

    private enum Tool: String, CaseIterable {
        case denoise = "Denoise", sharpen = "Sharpen", glow = "Glow", pop = "Milky Way", light = "Light"

        var symbol: String {
            switch self {
            case .denoise: return "circle.dotted"
            case .sharpen: return "triangle"
            case .glow: return "building.2"
            case .pop: return "sparkles"
            case .light: return "sun.max"
            }
        }

        var value: WritableKeyPath<MilkyWay.Finish, Double> {
            switch self {
            case .denoise: return \.denoise
            case .sharpen: return \.sharpen
            case .glow: return \.glow
            case .pop: return \.pop
            case .light: return \.light
            }
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            if let now = brush { painting(now) } else { sliders }
        }
    }

    @ViewBuilder private var sliders: some View {
        @Bindable var maker = maker
        HStack(spacing: 8) {
            ForEach(Tool.allCases, id: \.self) { item in
                let value = Int(maker.finish[keyPath: item.value])
                Button { tool = item } label: { MovieCell(item.rawValue, item.symbol, "\(value)", chosen: item == tool) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(item.rawValue) \(value)")
            }
        }
        Slider(value: Binding(get: { maker.finish[keyPath: tool.value] }, set: { maker.finish[keyPath: tool.value] = $0.rounded() }), in: 0...100)
            .accessibilityLabel(tool.rawValue)
            .frame(height: 32)
        HStack(spacing: 8) {
            Menu {
                Picker("Photos", selection: $maker.count) { ForEach(MilkyWayMaker.counts, id: \.self) { Text("\($0)").tag($0) } }
            } label: {
                MovieCell("Photos", "photo.stack", maker.used > 0 && maker.picture != nil ? "\(maker.used)" : "\(maker.count)")
            }
            .accessibilityLabel("Photos \(maker.count)")
            Button { brush = MilkyWayBrush() } label: { MovieCell("Sky", "paintbrush.pointed", maker.strokes.isEmpty ? "Auto" : "Painted") }
                .buttonStyle(.plain)
                .disabled(maker.picture == nil)
                .accessibilityLabel("Paint the sky")
            choices
        }
    }

    @ViewBuilder private func painting(_ now: MilkyWayBrush) -> some View {
        HStack(spacing: 12) {
            Picker("Brush", selection: Binding(get: { now.sky }, set: { brush?.sky = $0 })) {
                Text("Land").tag(false)
                Text("Sky").tag(true)
            }
            .pickerStyle(.segmented)
            Button("Undo", systemImage: "arrow.uturn.backward") { maker.undo() }
                .labelStyle(.iconOnly).buttonStyle(.bordered).disabled(maker.strokes.isEmpty)
            Button("Done") { brush = nil }.buttonStyle(.borderedProminent)
        }
        HStack(spacing: 12) {
            Image(systemName: "circle.fill").font(.system(size: 6))
            Slider(value: Binding(get: { now.radius }, set: { brush?.radius = $0 }), in: 0.004...0.1).accessibilityLabel("Brush size")
            Image(systemName: "circle.fill").font(.system(size: 18))
        }
        .foregroundStyle(.secondary)
    }
}
