import SwiftUI

/// Live View: camera preview with manual-focus tools first (MF is the most used control on a shoot),
/// then exposure settings and the shutter.
struct LiveViewScreen: View {
    @Environment(CameraModel.self) private var camera
    @State private var editing: CameraModel.Setting?

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if camera.isDemo { DemoBanner() }
                Viewfinder()
                FocusPanel()
                ExposureBar(editing: $editing)
                ShutterRow()
            }
            .padding(.horizontal)
            .padding(.bottom, 24)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Live View")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { setting in
            OptionWheelSheet(setting: setting)
        }
    }
}

private struct DemoBanner: View {
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "camera.badge.ellipsis").font(.title3).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Demo camera").font(.subheadline.weight(.semibold))
                Text("No camera is linked yet. Everything here works on a simulated lens so you can try the controls.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

// MARK: - Viewfinder

private struct Viewfinder: View {
    @Environment(CameraModel.self) private var camera

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                DemoSceneView(focus: camera.focusPosition, peaking: camera.peaking, peakingColor: camera.peakingColor.color)
                    .scaleEffect(camera.magnification, anchor: UnitPoint(x: camera.focusPoint.x, y: camera.focusPoint.y))
                    .animation(.smooth, value: camera.magnification)
                if camera.grid { GridOverlay().allowsHitTesting(false) }
                FocusFrame(magnified: camera.magnification > 1, afActive: camera.focusMode != .mf)
                    .frame(width: 54, height: 54)
                    .position(x: camera.focusPoint.x * size.width, y: camera.focusPoint.y * size.height)
                    .animation(.snappy, value: camera.focusPoint)
                    .allowsHitTesting(false)
                overlays
            }
            .contentShape(Rectangle())
            .gesture(
                SpatialTapGesture().onEnded { value in
                    camera.focusPoint = CGPoint(x: min(max(value.location.x / size.width, 0.05), 0.95),
                                                y: min(max(value.location.y / size.height, 0.05), 0.95))
                }
            )
        }
        .aspectRatio(3 / 2, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .modifier(ShutterFlash(trigger: camera.flash))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Live view. Focus \(camera.focusDistanceText). Tap to move the focus point.")
    }

    private var overlays: some View {
        VStack {
            HStack {
                Text(camera.isDemo ? "DEMO" : "LIVE")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(camera.isDemo ? Color.orange : Color.red, in: Capsule())
                    .foregroundStyle(.white)
                Spacer()
                HStack(spacing: 6) {
                    Text(camera.focusMode.rawValue).font(.caption.weight(.bold))
                    Text(camera.focusDistanceText).font(.caption.monospacedDigit())
                        .contentTransition(.numericText())
                    if camera.magnification > 1 {
                        Text("×\(Int(camera.magnification))").font(.caption.weight(.bold))
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .foregroundStyle(.white)
                .background(.black.opacity(0.45), in: Capsule())
            }
            Spacer()
            HStack(spacing: 12) {
                ForEach([CameraModel.Setting.mode, .shutter, .aperture, .iso, .ev], id: \.self) { s in
                    Text(camera.value(s))
                }
                Spacer()
                Text("\(camera.shots)").contentTransition(.numericText()).animation(.snappy, value: camera.shots)
            }
            .font(.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.black.opacity(0.45), in: Capsule())
        }
        .padding(10)
        .allowsHitTesting(false)
    }
}

private struct ShutterFlash: ViewModifier {
    let trigger: Bool
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            .overlay(Color.white.opacity(visible ? 0.8 : 0).allowsHitTesting(false))
            .onChange(of: trigger) { _, _ in
                visible = true
                withAnimation(.easeOut(duration: 0.3)) { visible = false }
            }
    }
}

private struct GridOverlay: View {
    var body: some View {
        Canvas { ctx, size in
            var p = Path()
            for i in 1...2 {
                let x = size.width * CGFloat(i) / 3, y = size.height * CGFloat(i) / 3
                p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height))
                p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y))
            }
            ctx.stroke(p, with: .color(.white.opacity(0.35)), lineWidth: 0.75)
        }
    }
}

private struct FocusFrame: View {
    let magnified: Bool
    let afActive: Bool

    var body: some View {
        ZStack {
            ForEach(0..<4, id: \.self) { corner in
                CornerShape()
                    .stroke(afActive ? Color.green : Color.white, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(Double(corner) * 90))
            }
            if magnified {
                Image(systemName: "plus.magnifyingglass").font(.caption).foregroundStyle(.white)
            }
        }
        .shadow(color: .black.opacity(0.4), radius: 2)
    }

    private struct CornerShape: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            let l = rect.width * 0.28
            p.move(to: CGPoint(x: rect.minX, y: rect.minY + l))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.minX + l, y: rect.minY))
            return p
        }
    }
}

/// Simulated scene: hills (far), track (middle), runner (near). Each layer blurs by its distance from
/// the focus plane; focus peaking outlines whatever is sharp.
struct DemoSceneView: View {
    let focus: Double
    let peaking: Bool
    let peakingColor: Color

    private func blur(_ depth: Double) -> CGFloat { CGFloat(abs(focus - depth) * 26) }
    private func sharp(_ depth: Double) -> Bool { abs(focus - depth) < 0.035 }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack {
                LinearGradient(colors: [Color(red: 0.35, green: 0.55, blue: 0.85), Color(red: 0.98, green: 0.75, blue: 0.5)],
                               startPoint: .top, endPoint: .bottom)
                layer(Hills(), depth: DemoScene.background.depth, fill: Color(red: 0.22, green: 0.38, blue: 0.3))
                layer(Track(), depth: DemoScene.middle.depth, fill: Color(red: 0.75, green: 0.32, blue: 0.25))
                layer(TrackLines(), depth: DemoScene.middle.depth, fill: .white.opacity(0.9), stroke: true)
                layer(Runner(), depth: DemoScene.foreground.depth, fill: Color(red: 0.1, green: 0.12, blue: 0.2))
                    .frame(width: w * 0.22, height: h * 0.62)
                    .position(x: w * 0.5, y: h * 0.62)
            }
        }
    }

    @ViewBuilder
    private func layer<S: Shape>(_ shape: S, depth: Double, fill: Color, stroke: Bool = false) -> some View {
        ZStack {
            if stroke {
                shape.stroke(fill, lineWidth: 2)
            } else {
                shape.fill(fill)
            }
            if peaking && sharp(depth) {
                shape.stroke(peakingColor, lineWidth: 1.5)
                    .shadow(color: peakingColor, radius: 2)
            }
        }
        .blur(radius: blur(depth))
    }

    private struct Hills: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: 0, y: r.height * 0.45))
            p.addCurve(to: CGPoint(x: r.width * 0.45, y: r.height * 0.38),
                       control1: CGPoint(x: r.width * 0.12, y: r.height * 0.22), control2: CGPoint(x: r.width * 0.3, y: r.height * 0.3))
            p.addCurve(to: CGPoint(x: r.width, y: r.height * 0.4),
                       control1: CGPoint(x: r.width * 0.65, y: r.height * 0.2), control2: CGPoint(x: r.width * 0.85, y: r.height * 0.3))
            p.addLine(to: CGPoint(x: r.width, y: r.height * 0.55))
            p.addLine(to: CGPoint(x: 0, y: r.height * 0.55))
            p.closeSubpath()
            return p
        }
    }

    private struct Track: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: r.width * 0.3, y: r.height * 0.5))
            p.addLine(to: CGPoint(x: r.width * 0.7, y: r.height * 0.5))
            p.addLine(to: CGPoint(x: r.width * 1.1, y: r.height))
            p.addLine(to: CGPoint(x: -r.width * 0.1, y: r.height))
            p.closeSubpath()
            return p
        }
    }

    private struct TrackLines: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            for i in 0...4 {
                let t = CGFloat(i) / 4
                p.move(to: CGPoint(x: r.width * (0.3 + 0.4 * t), y: r.height * 0.5))
                p.addLine(to: CGPoint(x: r.width * (-0.1 + 1.2 * t), y: r.height))
            }
            return p
        }
    }

    private struct Runner: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            let w = r.width, h = r.height
            p.addEllipse(in: CGRect(x: w * 0.38, y: 0, width: w * 0.26, height: h * 0.12))
            p.addRoundedRect(in: CGRect(x: w * 0.36, y: h * 0.13, width: w * 0.3, height: h * 0.36), cornerSize: CGSize(width: w * 0.1, height: w * 0.1))
            p.addRoundedRect(in: CGRect(x: w * 0.38, y: h * 0.47, width: w * 0.12, height: h * 0.5), cornerSize: CGSize(width: w * 0.05, height: w * 0.05),
                             transform: CGAffineTransform(translationX: w * 0.42, y: h * 0.45).rotated(by: 0.35).translatedBy(x: -w * 0.42, y: -h * 0.45))
            p.addRoundedRect(in: CGRect(x: w * 0.52, y: h * 0.47, width: w * 0.12, height: h * 0.5), cornerSize: CGSize(width: w * 0.05, height: w * 0.05),
                             transform: CGAffineTransform(translationX: w * 0.58, y: h * 0.45).rotated(by: -0.3).translatedBy(x: -w * 0.58, y: -h * 0.45))
            p.addRoundedRect(in: CGRect(x: w * 0.16, y: h * 0.16, width: w * 0.1, height: h * 0.32), cornerSize: CGSize(width: w * 0.05, height: w * 0.05),
                             transform: CGAffineTransform(translationX: w * 0.38, y: h * 0.17).rotated(by: -0.6).translatedBy(x: -w * 0.38, y: -h * 0.17))
            p.addRoundedRect(in: CGRect(x: w * 0.76, y: h * 0.16, width: w * 0.1, height: h * 0.32), cornerSize: CGSize(width: w * 0.05, height: w * 0.05),
                             transform: CGAffineTransform(translationX: w * 0.64, y: h * 0.17).rotated(by: 0.6).translatedBy(x: -w * 0.64, y: -h * 0.17))
            return p
        }
    }
}
