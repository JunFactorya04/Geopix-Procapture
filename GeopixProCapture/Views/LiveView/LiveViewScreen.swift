import SwiftUI

// MARK: - Viewfinder

/// Live picture of one camera with focus point, peaking/zebra, histogram and the exposure readout.
/// `badge` (e.g. "Box A · Detected") replaces the LIVE pill and turns the frame orange.
struct Viewfinder: View {
    @Environment(CameraModel.self) private var camera
    var badge: String? = nil
    var onReconnect: (() -> Void)? = nil
    /// As large as the parent allows, in the picture's own shape, instead of a fixed 3:2 frame.
    var fill = false
    /// Full screen monitor: no rounded corners, no LIVE pill or exposure capsule (the bars show them).
    var minimal = false
    /// Fill the whole screen: a 3:2 picture loses a strip at the top and bottom, but there are no bars.
    var cover = false
    /// Console: only the focus frame on the picture; LiveCard shows the values below it.
    var clean = false

    /// Width over height of the picture, so that all of it shows, as on the camera's screen. In Video never
    /// higher than 16:9: that is what the camera records, also when its dial is on Photo and it sends 3:2.
    /// nil = all the room (offline message).
    static func shape(of camera: CameraModel) -> CGFloat? {
        if camera.isOffline { return nil }
        let video = camera.captureMode == .video
        if !camera.isDemo, let size = camera.frame?.size, size.width > 0, size.height > 0 {
            return video ? max(size.width / size.height, 16 / 9) : size.width / size.height
        }
        return video ? 16 / 9 : 3 / 2
    }

    /// Where the focus point, a place on the picture, is in a view that may cut the picture or have bars.
    private func focusPlace(in size: CGSize) -> CGPoint {
        guard !camera.isDemo, let picture = camera.frame?.size else { return camera.focusPoint }
        return TouchAF.viewPoint(image: camera.focusPoint, viewSize: size, imageSize: picture, fill: fill)
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let place = focusPlace(in: size)
            ZStack {
                Group {
                    if camera.isOffline {
                        OfflineFeed(message: camera.lastError, onReconnect: onReconnect)
                    } else if !camera.isDemo {
                        if let frame = camera.frame {
                            Image(uiImage: frame).resizable().aspectRatio(contentMode: fill ? .fill : .fit)
                        } else {
                            ZStack {
                                Color.black
                                VStack(spacing: 10) {
                                    if !camera.cameraName.isEmpty {
                                        CameraPicture(name: camera.cameraName, height: 54)
                                    }
                                    ProgressView("Connecting to \(camera.cameraName.isEmpty ? "camera" : CameraCatalog.friendlyName(camera.cameraName))…")
                                        .tint(.white).foregroundStyle(.white)
                                }
                            }
                        }
                    } else {
                        DemoSceneView(focus: camera.focusPosition, peaking: false, peakingColor: .clear)
                    }
                }
                    .overlay {
                        // Peaking and zebra from the analyser, stretched over the picture it came from.
                        if !camera.isOffline, let overlay = camera.assist.overlay, camera.peaking || camera.zebra {
                            Image(decorative: overlay, scale: 1)
                                .resizable()
                                .interpolation(.medium)
                                .aspectRatio(contentMode: fill ? .fill : .fit)
                                .shadow(color: camera.peakingColor.color.opacity(0.6), radius: 1)
                        }
                    }
                    .frame(width: size.width, height: size.height)
                    .background(Color.black)
                    .clipped()
                    .scaleEffect(camera.isOffline ? 1 : camera.magnification, anchor: UnitPoint(x: place.x, y: place.y))
                    .animation(.smooth, value: camera.magnification)
                // Offline there is only the message and its button: nothing is drawn over them.
                if !camera.isOffline {
                    if camera.grid { GridOverlay().allowsHitTesting(false) }
                    FocusFrame(magnified: camera.magnification > 1, afActive: camera.focusMode != .mf,
                               sharp: camera.focusMode == .mf && camera.assist.inFocus)
                        .frame(width: 54, height: 54)
                        .position(x: place.x * size.width, y: place.y * size.height)
                        .animation(.snappy, value: camera.focusPoint)
                        .allowsHitTesting(false)
                    if clean { movieSwitch } else if minimal { minimalOverlays } else { overlays }
                }
                LinkBanner()
                    .padding(.top, minimal ? 40 : 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)
                if let hint = camera.touchAFHint {
                    Text(hint)
                        .font(.footnote.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .padding(.horizontal, 24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, minimal ? 70 : (clean ? 10 : 44))
                        .allowsHitTesting(false)
                        .task(id: hint) {
                            try? await Task.sleep(for: .seconds(4))
                            if camera.touchAFHint == hint { camera.touchAFHint = nil }
                        }
                }
                if camera.loupe && camera.magnification == 1 && !camera.isOffline {
                    // On the live card never more than a good quarter of the picture's width.
                    let side: CGFloat = clean ? min(112, size.width * 0.28) : 112
                    let edge: CGFloat = side / 2 + (clean ? 8 : 14)
                    LoupeView(source: camera.captureMode == .video && camera.lut.isActive ? camera.frame?.cgImage : camera.assist.source, point: camera.focusPoint, inFocus: camera.assist.inFocus, side: side)
                        // Full screen: lower, clear of the AF / MAG keys and the top bar.
                        .position(x: camera.focusPoint.x > 0.6 ? edge : size.width - edge, y: minimal ? size.height * 0.5 : (clean ? edge : 92))
                        .allowsHitTesting(false)
                }
            }
            .onAppear { camera.scheduleDemoRender() }
            .task(id: ObjectIdentifier(camera)) {
                let shown = camera
                shown.viewers += 1
                defer { shown.viewers -= 1 }
                while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
            }
            .contentShape(Rectangle())
            .gesture(
                SpatialTapGesture().onEnded { value in
                    // The camera's AF frame follows, on the picture itself (a grid tile may show bars).
                    let imageSize = camera.isDemo ? CGSize(width: 3, height: 2) : (camera.frame?.size ?? CGSize(width: 3, height: 2))
                    let point = TouchAF.imagePoint(tap: value.location, viewSize: size, imageSize: imageSize, fill: fill, fit: !fill)
                    // The simulated scene takes any shape.
                    let shown = camera.isDemo ? CGPoint(x: value.location.x / size.width, y: value.location.y / size.height) : point
                    camera.focusPoint = CGPoint(x: min(max(shown.x, 0.05), 0.95), y: min(max(shown.y, 0.05), 0.95))
                    camera.touchFocus(at: point)
                }
            )
        }
        .modifier(FrameShape(ratio: fill ? (cover ? nil : Self.shape(of: camera)) : 3 / 2))
        .clipShape(RoundedRectangle(cornerRadius: minimal || clean ? 0 : 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.orange, lineWidth: badge == nil || clean ? 0 : 3)
                .allowsHitTesting(false)
        }
        .animation(.snappy, value: badge)
        .modifier(ShutterFlash(trigger: camera.flash))
        // Offline the message and Reconnect must be reachable.
        .accessibilityElement(children: camera.isOffline ? .contain : .ignore)
        .accessibilityLabel(camera.isOffline ? "Camera offline" : "Live view. Focus \(camera.focusDistanceText). Tap to move the focus point; with AF on, the camera focuses there.")
        .frame(maxWidth: fill ? .infinity : nil, maxHeight: fill ? .infinity : nil)
    }

    @ViewBuilder
    private var movieSwitch: some View {
        if camera.captureMode == .video, camera.cameraInMovieMode == false {
            Label("Set the camera's Photo/Movie switch to Movie", systemImage: "video.slash")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .foregroundStyle(.black)
                .background(Color.yellow, in: Capsule())
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 10)
                .allowsHitTesting(false)
        }
    }

    /// Histogram (top left, under the monitor's top bar) and the movie-dial warning only.
    private var minimalOverlays: some View {
        VStack(alignment: .leading) {
            if camera.showHistogram {
                HistogramView(histogram: camera.assist.histogram, compact: true)
                    .frame(width: 110, height: 54)
            }
            Spacer()
            if camera.captureMode == .video, camera.cameraInMovieMode == false {
                Label("Set the camera's Photo/Movie switch to Movie", systemImage: "video.slash")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .foregroundStyle(.black)
                    .background(Color.yellow, in: Capsule())
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 60)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.top, 34)
        .padding(.leading, 10)
        .allowsHitTesting(false)
    }

    private var overlays: some View {
        VStack {
            HStack {
                Text(badge ?? (camera.isDemo ? "DEMO" : "LIVE"))
                    .font(.caption2.weight(.bold))
                    .textCase(.uppercase)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(badge != nil ? Color.orange : (camera.isDemo ? Color.gray : Color.red), in: Capsule())
                    .foregroundStyle(badge != nil ? Color.black : Color.white)
                if camera.captureMode == .video, let look = camera.lut.label {
                    Text(look)
                        .font(.caption2.weight(.bold)).lineLimit(1)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .foregroundStyle(.white)
                        .background(.black.opacity(0.45), in: Capsule())
                }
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
            if camera.captureMode == .video, camera.cameraInMovieMode == false {
                Label("Set the camera's Photo/Movie switch to Movie", systemImage: "video.slash")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .foregroundStyle(.black)
                    .background(Color.yellow, in: Capsule())
            }
            if camera.showHistogram {
                HStack {
                    HistogramView(histogram: camera.assist.histogram, compact: true)
                        .frame(width: 104, height: 52)
                    Spacer()
                }
            }
            HStack(spacing: 12) {
                if camera.captureMode == .video {
                    HStack(spacing: 4) {
                        Circle().fill(camera.recording ? Color.red : Color.white.opacity(0.5)).frame(width: 8, height: 8)
                        if camera.recording { RecordTimer() } else { Text("STBY") }
                    }
                    .frame(width: 64, alignment: .leading)
                    Text(camera.movieFormat ?? "Video")
                }
                ForEach([CameraModel.Setting.shutter, .aperture, .iso, .ev], id: \.self) { s in
                    Text(camera.value(s))
                }
                Spacer()
                if camera.captureMode == .photo {
                    Text("\(camera.shots)").contentTransition(.numericText()).animation(.snappy, value: camera.shots)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .font(.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.black.opacity(0.45), in: Capsule())
        }
        .padding(10)
        .allowsHitTesting(false)
    }
}

/// The camera's link dropped: say so instead of showing the demo lens.
private struct OfflineFeed: View {
    let message: String?
    let onReconnect: (() -> Void)?

    var body: some View {
        ZStack {
            Color.black
            VStack(spacing: 8) {
                Image(systemName: "wifi.exclamationmark").font(.title2)
                Text("Camera offline").font(.headline)
                if let message {
                    Text(message).font(.caption).multilineTextAlignment(.center).lineLimit(6).minimumScaleFactor(0.8)
                        .foregroundStyle(.white.opacity(0.7))
                }
                if let onReconnect {
                    Button("Reconnect", action: onReconnect)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
            }
            .foregroundStyle(.white)
            .padding()
        }
    }
}

struct ShutterFlash: ViewModifier {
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
            ctx.stroke(p, with: .color(.white.opacity(0.5)), lineWidth: 1)
        }
    }
}

private struct FocusFrame: View {
    let magnified: Bool
    let afActive: Bool
    /// MF focus confirmation: the frame turns green at the sharpness peak.
    var sharp = false

    var body: some View {
        ZStack {
            ForEach(0..<4, id: \.self) { corner in
                CornerShape()
                    .stroke(afActive || sharp ? Color.green : Color.white, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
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

/// Copies the camera connection log (CameraLog) to the clipboard.
struct CopyLogButton: View {
    var compact = false
    @State private var copied = false

    var body: some View {
        Button {
            UIPasteboard.general.string = CameraLog.text()
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(2))
                copied = false
            }
        } label: {
            if compact {
                Label(copied ? "Copied" : "Copy log", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .font(.footnote.weight(.semibold))
            } else {
                Label(copied ? "Copied" : "Copy connection log", systemImage: copied ? "checkmark" : "doc.on.doc")
            }
        }
        .sensoryFeedback(.success, trigger: copied) { _, new in new }
    }
}

/// A frame of the given shape, or (nil) whatever size the parent offers.
private struct FrameShape: ViewModifier {
    let ratio: CGFloat?

    func body(content: Content) -> some View {
        if let ratio {
            content.aspectRatio(ratio, contentMode: .fit)
        } else {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// "Reconnecting" over the kept last picture, or a hint to use the cable when WiFi stays slow.
private struct LinkBanner: View {
    @Environment(CameraModel.self) private var camera

    var body: some View {
        Group {
            if camera.linkHealth == .reconnecting, camera.frame != nil {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini).tint(.white)
                    Text("Reconnecting… \(camera.reconnectAttempt)/\(CameraModel.maxReconnects)").monospacedDigit()
                }
            } else if camera.suggestCable {
                Label("Weak WiFi. A USB-C cable gives a steadier picture.", systemImage: "cable.connector")
            } else if let hint = camera.shotHint {
                Label(hint, systemImage: "photo.badge.exclamationmark")
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: 320)
            }
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(.black.opacity(0.6), in: Capsule())
        .opacity(camera.linkHealth == .reconnecting && camera.frame != nil || camera.suggestCable || camera.shotHint != nil ? 1 : 0)
        .animation(.easeInOut(duration: 0.2), value: camera.linkHealth)
        .accessibilityElement(children: .combine)
    }
}
