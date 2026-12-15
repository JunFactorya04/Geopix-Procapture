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
        .onDisappear { OrientationLock.set(.portrait) }
    }
}

/// Lets the app turn to landscape only while the full screen monitor is open.
@MainActor
enum OrientationLock {
    static var mask: UIInterfaceOrientationMask = .portrait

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

private struct SingleLandscape: View {
    @Environment(CameraModel.self) private var camera
    @Environment(BoxStore.self) private var store
    let slot: CameraSlot
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            // Left: close, zoom, AF, last shot.
            VStack(spacing: 10) {
                CloseButton(action: onClose)
                Spacer(minLength: 0)
                VStack(spacing: 6) {
                    ZoomButtons(tint: .white, height: 40)
                }
                .frame(width: 52)
                Button { camera.autofocusOnce() } label: {
                    Text("AF").font(.subheadline.weight(.bold)).frame(width: 52, height: 40)
                }
                .buttonStyle(.bordered).tint(.white)
                .accessibilityLabel("Autofocus once")
                LastShotButton()
            }
            .frame(width: 60)
            // Middle: the picture, boxes over its bottom-left corner.
            Viewfinder(badge: detectBadge(slot: slot, store: store), fill: true)
                .overlay(alignment: .bottomLeading) {
                    BoxStatusStack(labels: slot.boxes).padding(.leading, 10).padding(.bottom, 44)
                }
            // Right: Photo/Video, settings, shutter.
            VStack(spacing: 6) {
                Picker("Capture", selection: Binding(get: { camera.captureMode }, set: { camera.setCaptureMode($0) })) {
                    Image(systemName: "camera").tag(CameraModel.CaptureMode.photo).accessibilityLabel("Photo")
                    Image(systemName: "video").tag(CameraModel.CaptureMode.video).accessibilityLabel("Video")
                }
                .pickerStyle(.segmented)
                ForEach([CameraModel.Setting.iso, .aperture, .shutter, .ev, .wb], id: \.self) { s in
                    SettingMenu(setting: s)
                }
                Spacer(minLength: 0)
                if camera.captureMode == .video {
                    RecordButton(compact: true)
                } else {
                    Button { camera.shoot() } label: {
                        Circle().fill(Color.white).frame(width: 64, height: 64)
                            .overlay(Circle().strokeBorder(Color.black.opacity(0.25), lineWidth: 3).padding(4))
                    }
                    .buttonStyle(.plain)
                    .sensoryFeedback(.impact(weight: .heavy), trigger: camera.shots)
                    .accessibilityLabel("Take a photo")
                }
            }
            .frame(width: 104)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }
}

/// One setting as a compact button; tapping lists its values.
private struct SettingMenu: View {
    @Environment(CameraModel.self) private var camera
    let setting: CameraModel.Setting

    var body: some View {
        Menu {
            Picker(setting.rawValue, selection: Binding(get: { camera.settings[setting] ?? 0 },
                                                        set: { camera.set(setting, index: $0) })) {
                ForEach(Array(camera.options(setting).enumerated()), id: \.offset) { i, v in Text(v).tag(i) }
            }
        } label: {
            HStack {
                Text(setting.rawValue).font(.caption2.weight(.semibold)).foregroundStyle(.white.opacity(0.6))
                Spacer(minLength: 2)
                Text(camera.value(setting)).font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(.white)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 30)
            .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .accessibilityLabel("\(setting.rawValue) \(camera.value(setting))")
    }
}

// MARK: - Two cameras

private struct SplitPane: View {
    @Environment(CameraModel.self) private var camera
    @Environment(BoxStore.self) private var store
    let slot: CameraSlot

    var body: some View {
        VStack(spacing: 4) {
            Viewfinder(badge: detectBadge(slot: slot, store: store), fill: true)
                .overlay(alignment: .bottomLeading) {
                    BoxStatusStack(labels: slot.boxes).padding(.leading, 8).padding(.bottom, 40)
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
