import SwiftUI

/// The live picture of the console with nothing on it but the focus frame. Below it the picture goes on as a
/// blurred reflection that carries the scopes and the values. Photo and Video have the same card, so
/// switching moves nothing.
struct LiveCard: View {
    @Environment(CameraModel.self) private var camera
    var badge: String? = nil
    var onReconnect: (() -> Void)? = nil

    private static let fullGlass: CGFloat = 44
    private static let leastGlass: CGFloat = 32

    /// A whole 3:2 picture as wide as the card, and its values.
    static func fullHeight(width: CGFloat) -> CGFloat { (width * 2 / 3 + fullGlass).rounded() }

    var body: some View {
        let video = camera.captureMode == .video
        let shape = Viewfinder.shape(of: camera)
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let ratio = shape ?? 3 / 2
            // Offline the message has the whole card.
            let glass = shape == nil ? 0 : max(Self.leastGlass, h - w / ratio)
            // From side to side. A small iPhone lacks a few points for that: there the picture loses a thin
            // strip above and below instead of getting borders. Only far less room (iPhone SE) brings those.
            let whole: CGFloat = max(1, h - glass) * ratio
            let fills: Bool = whole >= w * 0.9
            let picture = CGSize(width: fills ? w : whole, height: max(1, h - glass))
            ZStack(alignment: .top) {
                Color.black
                if shape != nil {
                    if picture.width < w - 1 { LiveReflection(size: CGSize(width: w, height: picture.height), mirrored: false) }
                    LiveReflection(size: CGSize(width: w, height: picture.height), mirrored: true)
                        .frame(width: w, height: glass, alignment: .top)
                        .clipped()
                        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.3)).frame(height: 0.5) }
                        .offset(y: picture.height)
                }
                Viewfinder(badge: badge, onReconnect: onReconnect, fill: true, cover: fills, clean: true)
                    .frame(width: shape == nil ? w : picture.width, height: picture.height)
                if shape != nil {
                    LiveValues(video: video)
                        .padding(.horizontal, 12)
                        .frame(width: w, height: glass)
                        .offset(y: picture.height)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: w, height: h, alignment: .top)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.orange, lineWidth: badge == nil ? 0 : 3)
                .allowsHitTesting(false)
        }
        .animation(.snappy, value: badge)
    }
}

/// The live picture out of focus and darker: upside down as the glass under it, upright beside a narrow one.
private struct LiveReflection: View {
    @Environment(CameraModel.self) private var camera
    let size: CGSize
    let mirrored: Bool

    var body: some View {
        Group {
            if camera.isDemo {
                DemoSceneView(focus: camera.focusPosition, peaking: false, peakingColor: .clear)
            } else if let frame = camera.frame {
                Image(uiImage: frame).resizable().interpolation(.low).scaledToFill()
            } else {
                Color.black
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .scaleEffect(x: 1.12, y: mirrored ? -1.05 : 1.12)
        .blur(radius: 13, opaque: true)
        .saturation(1.4)
        .colorMultiply(Color(white: 0.6))
        .overlay(LinearGradient(colors: [.white.opacity(0.12), .black.opacity(0.22)], startPoint: .top, endPoint: .bottom))
        .frame(width: size.width, height: size.height)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Small histogram and vectorscope, and what the camera is set to.
private struct LiveValues: View {
    @Environment(CameraModel.self) private var camera
    let video: Bool

    var body: some View {
        HStack(spacing: 8) {
            if camera.showHistogram {
                HistogramView(histogram: camera.assist.histogram, compact: true)
                    .frame(width: 68, height: 28)
                VectorscopeView(scope: camera.assist.vector)
                    .frame(width: 28, height: 28)
            }
            // Video says one line more in the same room, so that its picture is as large as in Photo.
            VStack(alignment: .trailing, spacing: 0) {
                if video { recording }
                HStack(spacing: 10) {
                    ForEach([CameraModel.Setting.shutter, .aperture, .iso, .ev], id: \.self) { s in
                        Text(camera.value(s))
                    }
                    Text(camera.focusMode == .mf ? "MF \(camera.focusDistanceText)" : camera.focusMode.rawValue)
                    if camera.magnification > 1 {
                        Text("×\(Int(camera.magnification))").foregroundStyle(MetalRing.amber)
                    } else if !video {
                        Text("\(camera.shots)").foregroundStyle(.white.opacity(0.75)).accessibilityLabel("\(camera.shots) shots")
                    }
                }
                .font(video ? .caption.weight(.semibold) : .footnote.weight(.semibold))
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.65)
        .foregroundStyle(.white)
        .dynamicTypeSize(...DynamicTypeSize.large)
    }

    private var recording: some View {
        HStack(spacing: 10) {
            HStack(spacing: 5) {
                Circle().fill(camera.recording ? Color.red : Color.white.opacity(0.5)).frame(width: 7, height: 7)
                if camera.recording {
                    Text("REC")
                    RecordTimer()
                } else {
                    Text("STBY 00:00")
                }
            }
            Spacer(minLength: 0)
            Text(camera.movieFormat ?? "Video")
            if let look = camera.lut.label { Text(look) }
        }
        .font(.caption2.weight(.semibold))
    }
}

/// Which colours the picture has and how strong: white in the middle, the line is the colour of skin.
struct VectorscopeView: View {
    let scope: FocusAnalyzer.Vectorscope

    var body: some View {
        Canvas { ctx, size in
            let s: CGFloat = min(size.width, size.height)
            let mid = CGPoint(x: size.width / 2, y: size.height / 2)
            var frame = Path(ellipseIn: CGRect(x: mid.x - s * 0.45, y: mid.y - s * 0.45, width: s * 0.9, height: s * 0.9))
            frame.move(to: CGPoint(x: mid.x, y: mid.y - s * 0.4))
            frame.addLine(to: CGPoint(x: mid.x, y: mid.y + s * 0.4))
            frame.move(to: CGPoint(x: mid.x - s * 0.4, y: mid.y))
            frame.addLine(to: CGPoint(x: mid.x + s * 0.4, y: mid.y))
            ctx.stroke(frame, with: .color(.white.opacity(0.35)), lineWidth: 0.5)
            var skin = Path()
            skin.move(to: mid)
            skin.addLine(to: CGPoint(x: mid.x - s * 0.24, y: mid.y - s * 0.36))
            ctx.stroke(skin, with: .color(MetalRing.amber), lineWidth: 0.5)
            let side: Int = FocusAnalyzer.Vectorscope.side
            let cell: CGFloat = s / CGFloat(side)
            for i in scope.cells.indices where scope.cells[i] > 0.02 {
                let col: Int = i % side, row: Int = i / side
                let x: CGFloat = mid.x - s / 2 + CGFloat(col) * cell
                let y: CGFloat = mid.y - s / 2 + CGFloat(row) * cell
                let ink = Self.color(col: col, row: row).opacity(min(1, 0.35 + Double(scope.cells[i])))
                ctx.fill(Path(CGRect(x: x, y: y, width: cell + 0.3, height: cell + 0.3)), with: .color(ink))
            }
        }
        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel("Vectorscope")
    }

    private static func color(col: Int, row: Int) -> Color {
        let half: Double = Double(FocusAnalyzer.Vectorscope.side) / 2
        let cb: Double = (Double(col) + 0.5 - half) / half * 0.7
        let cr: Double = (half - Double(row) - 0.5) / half * 0.7
        let y: Double = 0.62
        let r: Double = y + 1.5748 * cr
        let b: Double = y + 1.8556 * cb
        var g: Double = y - 0.1873 * cb
        g -= 0.4681 * cr
        return Color(red: min(1, max(0, r)), green: min(1, max(0, g)), blue: min(1, max(0, b)))
    }
}
