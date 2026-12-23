import SwiftUI
import UIKit

/// Full screen live view. The phone turns to landscape by itself: one camera gets the picture with
/// zoom/AF on the left and settings + shutter on the right; two cameras split the screen in halves
/// with Shoot both. The status of the boxes assigned to each camera (mode, shots, Detect) stays visible.
struct LandscapeMonitor: View {
    @Environment(CameraRig.self) private var rig
    @Environment(\.dismiss) private var dismiss
    let slots: [CameraSlot]
    @State private var shootBoth = 0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if slots.count >= 2 {
                VStack(spacing: 6) {
                    HStack(spacing: 10) {
                        CloseButton { dismiss() }
                        Spacer()
                        Button {
                            shootBoth += 1
                            rig.shootAll()
                        } label: {
                            Label("Shoot both", systemImage: "circle.inset.filled").font(.subheadline.weight(.bold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .sensoryFeedback(.impact(weight: .heavy), trigger: shootBoth)
                    }
                    HStack(spacing: 6) {
                        ForEach(slots.prefix(2)) { slot in
                            SplitPane(slot: slot).environment(slot.model)
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
            } else if let slot = slots.first {
                SingleLandscape(slot: slot, onClose: { dismiss() }).environment(slot.model)
            }
        }
        .environment(\.colorScheme, .dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear { OrientationLock.set(.landscape) }
        .onDisappear {
            // Covered by the photo review (which restores landscape itself), not closed.
            if !OrientationLock.reviewOpen { OrientationLock.set(.portrait) }
        }
    }
}

/// Lets the app turn to landscape only while the full screen monitor is open.
@MainActor
enum OrientationLock {
    static var mask: UIInterfaceOrientationMask = .portrait
    /// The photo review is up: it lets the phone turn either way and puts the old mask back on close.
    static var reviewOpen = false

    static func set(_ newMask: UIInterfaceOrientationMask) {
        mask = newMask
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        for window in scene.windows {
            var vc = window.rootViewController
            while let next = vc {
                next.setNeedsUpdateOfSupportedInterfaceOrientations()
                vc = next.presentedViewController
            }
        }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: newMask)) { _ in }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        MainActor.assumeIsolated { OrientationLock.mask }
    }
}

private struct CloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.headline).foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(.ultraThinMaterial, in: Circle())
        }
        .accessibilityLabel("Close full screen")
    }
}

// MARK: - One camera

/// The picture fills the screen; a thin info bar on top, one row of small setting cells at the
/// bottom, round AF / MAG keys and the shutter floating on the right.
private struct SingleLandscape: View {
    @Environment(CameraModel.self) private var camera
    @Environment(BoxStore.self) private var store
    let slot: CameraSlot
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Viewfinder(badge: camera.captureMode == .video ? nil : detectBadge(slot: slot, store: store), fill: true, minimal: true)
                .ignoresSafeArea()
            VStack(spacing: 0) {
                MonitorTopBar(slot: slot)
                HStack(spacing: 10) {
                    Spacer()
                    RoundKey(title: "AF") { camera.autofocusOnce() }
                        .accessibilityLabel("Autofocus once")
                    RoundKey(title: camera.magnification > 1 ? "MAG\n\(Int(camera.magnification))×" : "MAG") {
                        if camera.magnification >= (CameraModel.zoomLevels.last ?? 10) { camera.magnification = 1 } else { camera.zoom(1) }
                    }
                    .accessibilityLabel("Magnify, now \(Int(camera.magnification)) times")
                }
                .padding(.top, 8)
                Spacer(minLength: 0)
                HStack(alignment: .bottom, spacing: 12) {
                    Spacer()
                    LastShotButton(size: 40, hostOrientation: .landscape)
                    MonitorShutter()
                }
                .padding(.bottom, 8)
                MonitorBottomBar(onClose: onClose)
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 4)
        }
    }
}

/// Camera, fps, Photo / REC time, format, focus, shots and the linked boxes, in one thin line.
private struct MonitorTopBar: View {
    @Environment(CameraModel.self) private var camera
    @Environment(BoxStore.self) private var store
    let slot: CameraSlot

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 5) {
                CameraPicture(name: slot.reportedName, brand: slot.entry?.brand, height: 15)
                Text(slot.title).fontWeight(.bold).lineLimit(1)
            }
            HStack(spacing: 4) {
                Circle().fill(camera.statusColor(offline: slot.isOffline)).frame(width: 7, height: 7)
                Text(camera.isDemo ? "demo" : String(format: "%.1f fps", camera.fps)).monospacedDigit()
            }
            .frame(width: 70, alignment: .leading)
            divider
            if camera.captureMode == .video {
                HStack(spacing: 4) {
                    Circle().fill(camera.recording ? Color.red : Color.white.opacity(0.5)).frame(width: 7, height: 7)
                    if camera.recording { RecordTimer() } else { Text("STBY") }
                }
                .foregroundStyle(camera.recording ? Color.red : Color.white)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(camera.recording ? Color.red : Color.orange))
                Text(camera.movieFormat ?? "Video")
                if let look = camera.lut.label { Text("LUT \(look)").foregroundStyle(.orange) }
            } else {
                Text("PHOTO").foregroundStyle(.orange)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.orange))
                Text(camera.value(.drive))
            }
            divider
            Text(camera.focusMode == .mf ? "MF \(camera.focusDistanceText)" : camera.focusMode.rawValue)
            if camera.captureMode == .photo {
                divider
                Text("\(camera.shots) shots").monospacedDigit()
            }
            Spacer(minLength: 6)
            if camera.captureMode == .photo {
                ForEach(slot.boxes, id: \.self) { label in boxText(label) }
            }
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.white)
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(.black.opacity(0.6), in: UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10))
    }

    private var divider: some View { Rectangle().fill(.white.opacity(0.3)).frame(width: 1, height: 12) }

    private func boxText(_ label: String) -> some View {
        let index = store.index(ofLabel: label)
        let online = index.map { store.isOnline($0) } ?? false
        let box = index.map { store.state($0) } ?? BoxState()
        let status = BoxTile.status(found: index != nil, online: online, box: box)
        return HStack(spacing: 4) {
            Text("Box \(label) · \(BoxTile.modeTitle(box.mode)) ·")
            Text(status.text).foregroundStyle(status.detect ? Color.orange : status.color)
            if box.running { Text("· \(box.shots)").monospacedDigit() }
        }
    }
}

/// White shutter (photo) or a REC / stop key (video).
private struct MonitorShutter: View {
    @Environment(CameraModel.self) private var camera

    var body: some View {
        Button {
            if camera.captureMode == .video { camera.toggleRecording() } else { camera.shoot() }
        } label: {
            ZStack {
                Circle().strokeBorder(Color.white, lineWidth: 3).frame(width: 60, height: 60)
                if camera.captureMode == .video {
                    if camera.recording {
                        RoundedRectangle(cornerRadius: 4).fill(Color.red).frame(width: 22, height: 22)
                    } else {
                        Circle().fill(Color.red).frame(width: 46, height: 46)
                    }
                } else {
                    Circle().fill(Color.white).frame(width: 48, height: 48)
                }
            }
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.impact(weight: .heavy), trigger: camera.shots)
        .sensoryFeedback(.impact(weight: .heavy), trigger: camera.recording)
        .accessibilityLabel(camera.captureMode == .video ? (camera.recording ? "Stop recording" : "Start recording") : "Take a photo")
    }
}

/// Round outline key over the picture (AF, MAG).
private struct RoundKey: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .bold))
                .multilineTextAlignment(.center)
                .foregroundStyle(.white)
                .frame(width: 46, height: 46)
                .background(.black.opacity(0.25), in: Circle())
                .overlay(Circle().strokeBorder(Color.white, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
    }
}

/// One row of small cells: Back, exposure, WB, focus, peaking, Photo/Video; grid in Photo, LUT and
/// the camera's recording format in Video.
private struct MonitorBottomBar: View {
    @Environment(CameraModel.self) private var camera
    let onClose: () -> Void

    private var video: Bool { camera.captureMode == .video }

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onClose) {
                cell(nil, "‹ Back")
            }
            .buttonStyle(.plain)
            .frame(maxWidth: 70)
            .accessibilityLabel("Close full screen")
            ForEach(video ? [CameraModel.Setting.iso, .aperture, .shutter, .wb] : [.iso, .aperture, .shutter, .ev, .wb], id: \.self) { s in
                Menu {
                    Picker(s.rawValue, selection: Binding(get: { camera.settings[s] ?? 0 }, set: { camera.set(s, index: $0) })) {
                        ForEach(Array(camera.options(s).enumerated()), id: \.offset) { i, v in Text(v).tag(i) }
                    }
                } label: { cell(s.rawValue.uppercased(), camera.value(s)) }
                .accessibilityLabel("\(s.rawValue) \(camera.value(s))")
            }
            Menu {
                Picker("Focus", selection: Binding(get: { camera.focusMode }, set: { camera.setFocusMode($0) })) {
                    ForEach(CameraModel.FocusMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            } label: { cell("FOCUS", camera.focusMode.rawValue) }
            Menu {
                Button("Off") { camera.peaking = false }
                ForEach(CameraModel.PeakingColor.allCases, id: \.self) { c in
                    Button(c.rawValue) { camera.peaking = true; camera.peakingColor = c }
                }
            } label: { cell("PEAK", camera.peaking ? camera.peakingColor.rawValue : "Off") }
            if video {
                Menu { LUTMenu() } label: { cell("LUT", camera.lut.label ?? "Off") }
                    .accessibilityLabel("LUT \(camera.lut.label ?? "off")")
                Menu {
                    ForEach([CameraModel.MovieSetting.file, .rate, .quality]) { s in Menu(s.rawValue) { MovieOptions(setting: s) } }
                } label: { cell("FORMAT", camera.movieFormat ?? "--") }
                Menu { MovieOptions(setting: .profile) } label: { cell("PROFILE", camera.movieValues[.profile] ?? "--") }
            } else {
                Button { camera.grid.toggle() } label: { cell("GRID", camera.grid ? "ON" : "OFF") }
                    .buttonStyle(.plain)
                    .accessibilityLabel(camera.grid ? "Grid lines on" : "Grid lines off")
            }
            Menu {
                Picker("Mode", selection: Binding(get: { camera.captureMode }, set: { camera.setCaptureMode($0) })) {
                    ForEach(CameraModel.CaptureMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            } label: { cell("MODE", camera.captureMode.rawValue) }
        }
        .frame(height: 42)
    }

    private func cell(_ title: String?, _ value: String) -> some View {
        VStack(spacing: 0) {
            if let title { Text(title).font(.system(size: 8, weight: .semibold)).foregroundStyle(.white.opacity(0.6)) }
            Text(value).font(.caption.weight(.bold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7)
        }
        .modifier(MonitorCellStyle())
    }
}

private struct MonitorCellStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(white: 0.11).opacity(0.85), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.white.opacity(0.08)))
    }
}

// MARK: - Two cameras

private struct SplitPane: View {
    @Environment(CameraModel.self) private var camera
    @Environment(BoxStore.self) private var store
    let slot: CameraSlot

    var body: some View {
        VStack(spacing: 4) {
            Viewfinder(badge: camera.captureMode == .video ? nil : detectBadge(slot: slot, store: store), fill: true, minimal: true)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .bottomLeading) {
                    if camera.captureMode == .photo { BoxStatusStack(labels: slot.boxes).padding(8) }
                }
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(slot.title).font(.caption.weight(.bold)).lineLimit(1)
                    Text([CameraModel.Setting.iso, .aperture, .shutter].map { camera.value($0) }.joined(separator: " · "))
                        .font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
                .foregroundStyle(.white)
                Spacer(minLength: 2)
                Button { camera.autofocusOnce() } label: { Text("AF").font(.caption.weight(.bold)).frame(minWidth: 36, minHeight: 32) }
                    .buttonStyle(.bordered).tint(.white)
                if camera.captureMode == .video {
                    Button { camera.toggleRecording() } label: {
                        Image(systemName: camera.recording ? "stop.fill" : "record.circle").frame(minWidth: 44, minHeight: 32)
                    }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .accessibilityLabel(camera.recording ? "Stop recording" : "Start recording")
                } else {
                    Button { camera.shoot() } label: {
                        Image(systemName: "circle.inset.filled").frame(minWidth: 44, minHeight: 32)
                    }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .disabled(slot.isOffline)
                    .accessibilityLabel("Shoot \(slot.title)")
                }
            }
        }
    }
}

// MARK: - Boxes

/// Small glass cards for the boxes assigned to a camera: mode, running shots, Detect.
private struct BoxStatusStack: View {
    @Environment(BoxStore.self) private var store
    let labels: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(labels, id: \.self) { label in
                let index = store.index(ofLabel: label)
                let online = index.map { store.isOnline($0) } ?? false
                let box = index.map { store.state($0) } ?? BoxState()
                let status = BoxTile.status(found: index != nil, online: online, box: box)
                HStack(spacing: 6) {
                    Text("Box \(label)").font(.caption.weight(.bold))
                    Text(BoxTile.modeTitle(box.mode)).font(.caption2).foregroundStyle(.white.opacity(0.7))
                    if box.running {
                        Text("\(box.shots) shots").font(.caption.weight(.bold).monospacedDigit())
                            .contentTransition(.numericText())
                    }
                    Text(status.text).font(.caption2.weight(.heavy)).foregroundStyle(status.detect ? Color.orange : status.color)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.black.opacity(0.55), in: Capsule())
                .overlay(Capsule().strokeBorder(status.detect ? Color.orange : .clear, lineWidth: 1.5))
                .accessibilityElement(children: .combine)
            }
        }
        .allowsHitTesting(false)
    }
}
