import SwiftUI

/// Live View: camera preview with manual-focus tools first (MF is the most used control on a shoot),
/// then exposure settings and the shutter.
struct LiveViewScreen: View {
    @Environment(CameraModel.self) private var camera
    @State private var editing: CameraModel.Setting?
    @State private var showConnect = false

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(spacing: 14) {
                if camera.isDemo { DemoBanner { showConnect = true } }
                if let error = camera.lastError {
                    HStack(alignment: .top) {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        CopyLogButton(compact: true)
                    }
                }
                Viewfinder()
                FocusPanel()
                FocusAssistCard().id("assist")
                ExposureBar(editing: $editing)
                ShutterRow()
            }
            .padding(.horizontal)
            .padding(.bottom, 24)
        }
        .onAppear {
            // Screenshots: `-place.anchor assist` opens the screen scrolled to the focus-assist card.
            if let anchor = UserDefaults.standard.string(forKey: "place.anchor"), !anchor.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { proxy.scrollTo(anchor, anchor: .top) }
            }
        }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Live View")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { setting in
            OptionWheelSheet(setting: setting)
        }
        .sheet(isPresented: $showConnect) { CameraConnectSheet() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showConnect = true
                } label: {
                    Label(camera.isDemo ? "Connect camera" : camera.cameraName,
                          systemImage: camera.connection == .connected ? "camera.fill" : "camera")
                }
            }
        }
    }
}

private struct DemoBanner: View {
    let onConnect: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "camera.badge.ellipsis").font(.title3).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Demo camera").font(.subheadline.weight(.semibold))
                Text("No camera is linked yet. Everything here works on a simulated lens so you can try the controls.")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("Connect a camera", action: onConnect)
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.borderless)
                    .padding(.top, 2)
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
                Group {
                    if !camera.isDemo {
                        if let frame = camera.frame {
                            Image(uiImage: frame).resizable().scaledToFill()
                        } else {
                            ZStack {
                                Color.black
                                ProgressView("Connecting to \(camera.cameraName.isEmpty ? "camera" : camera.cameraName)…")
                                    .tint(.white).foregroundStyle(.white)
                            }
                        }
                    } else {
                        DemoSceneView(focus: camera.focusPosition, peaking: false, peakingColor: .clear)
                    }
                }
                    .overlay {
                        // Peaking and zebra from the analyser, stretched over the picture it came from.
                        if let overlay = camera.assist.overlay, camera.peaking || camera.zebra {
                            Image(decorative: overlay, scale: 1)
                                .resizable()
                                .interpolation(.medium)
                                .scaledToFill()
                                .shadow(color: camera.peakingColor.color.opacity(0.6), radius: 1)
                        }
                    }
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .scaleEffect(camera.magnification, anchor: UnitPoint(x: camera.focusPoint.x, y: camera.focusPoint.y))
                    .animation(.smooth, value: camera.magnification)
                if camera.grid { GridOverlay().allowsHitTesting(false) }
                FocusFrame(magnified: camera.magnification > 1, afActive: camera.focusMode != .mf,
                           sharp: camera.focusMode == .mf && camera.assist.inFocus)
                    .frame(width: 54, height: 54)
                    .position(x: camera.focusPoint.x * size.width, y: camera.focusPoint.y * size.height)
                    .animation(.snappy, value: camera.focusPoint)
                    .allowsHitTesting(false)
                overlays
                if camera.loupe && camera.magnification == 1 {
                    LoupeView(source: camera.assist.source, point: camera.focusPoint, inFocus: camera.assist.inFocus)
                        .position(x: camera.focusPoint.x > 0.6 ? 70 : size.width - 70, y: 92)
                        .allowsHitTesting(false)
                }
            }
            .onAppear { camera.scheduleDemoRender() }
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
                Text(camera.isDemo ? "DEMO" : (camera.cameraName.isEmpty ? "LIVE" : "LIVE · \(camera.cameraName)"))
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
            if camera.showHistogram {
                HStack {
                    HistogramView(histogram: camera.assist.histogram, compact: true)
                        .frame(width: 104, height: 52)
                    Spacer()
                }
            }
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

/// Pick the camera maker and type the camera's IP. Canon first; other makers are listed as coming.
struct CameraConnectSheet: View {
    @Environment(CameraModel.self) private var camera
    @Environment(\.dismiss) private var dismiss
    @AppStorage("camera.brand") private var brandRaw = CameraBrand.canon.rawValue
    @AppStorage("camera.host") private var host = ""

    var body: some View {
        let brand = CameraBrand(rawValue: brandRaw) ?? .canon
        NavigationStack {
            Form {
                Section("Camera") {
                    Picker("Maker", selection: $brandRaw) {
                        ForEach(CameraBrand.allCases) { b in
                            Text(b.available ? b.rawValue : "\(b.rawValue) (coming)").tag(b.rawValue)
                        }
                    }
                    TextField(brand == .sony ? "Camera IP (empty = \(SonyPTPTransport.defaultHost))" : "Camera IP address, e.g. 192.168.4.3", text: $host)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section {
                    Button {
                        camera.connect(brand: brand, host: host)
                        dismiss()
                    } label: {
                        Text("Connect").frame(maxWidth: .infinity)
                    }
                    .disabled(!brand.available || (brand != .sony && host.trimmingCharacters(in: .whitespaces).isEmpty))
                    if !camera.isDemo {
                        Button("Disconnect and use the demo lens", role: .destructive) {
                            camera.disconnect()
                            dismiss()
                        }
                    }
                } footer: {
                    Text(help(for: brand))
                }
                Section {
                    CopyLogButton()
                } footer: {
                    Text("If the camera doesn't connect, copy the log and send it to Geopix support. It lists each connection step and the camera's answers, no photos or passwords.")
                }
            }
            .navigationTitle("Connect camera")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }

    private func help(for brand: CameraBrand) -> String {
        switch brand {
        case .canon:
            return "Canon EOS with Camera Control API (CCAPI) activated. On the camera: Network › Connect to the Geopix box's GEOPIX WiFi (or the same WiFi as this phone), turn on CCAPI, then type the IP the camera shows. Keep the lens switch on AF: the focus buttons drive the lens like manual focus."
        case .sony:
            return "Sony Alpha over WiFi (beta). On the camera: Network › Transfer/Remote › PC Remote Function › PC Remote On. Wi-Fi Direct: join the camera's DIRECT-… WiFi on this iPhone and leave the IP empty. Access Point: put camera and phone on the same router and type the camera's IP. Turn Access Authen. off, or accept the request on the camera screen. The Geopix box stays connected over Bluetooth meanwhile."
        default:
            return "\(brand.rawValue) support is planned. The Live View screen stays the same; only the link to the camera is added."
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
