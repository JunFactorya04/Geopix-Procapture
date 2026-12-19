import SwiftUI

/// Two cameras live at once, one above the other, with Shoot all. Controls opens one camera's console.
struct CameraGridView: View {
    @Environment(CameraRig.self) private var rig
    let onCameras: () -> Void
    @State private var shootAllCount = 0
    @State private var fullScreen = UserDefaults.standard.bool(forKey: "demoFullScreen")

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                ForEach(rig.slots) { slot in
                    CameraTile(slot: slot)
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 12)
        }
        .background(Color(.systemGroupedBackground))
        .fullScreenCover(isPresented: $fullScreen) { LandscapeMonitor(slots: rig.slots) }
        .navigationTitle("Live View")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(action: onCameras) { Label("Cameras", systemImage: "camera.on.rectangle") }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { fullScreen = true } label: { Label("Full screen", systemImage: "arrow.up.left.and.arrow.down.right") }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    shootAllCount += 1
                    rig.shootAll()
                } label: {
                    Label("Shoot all", systemImage: "circle.inset.filled").labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .sensoryFeedback(.impact(weight: .heavy), trigger: shootAllCount)
            }
        }
    }
}

/// One camera in the grid: name and settings, live picture, fps and the quick buttons.
private struct CameraTile: View {
    @Environment(CameraRig.self) private var rig
    @Environment(BoxStore.self) private var store
    let slot: CameraSlot

    var body: some View {
        let camera = slot.model
        let badge = detectBadge(slot: slot, store: store)
        VStack(spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                CameraPicture(name: slot.reportedName, brand: slot.entry?.brand, height: 34, dimmed: slot.isOffline)
                    .overlay(alignment: .bottomTrailing) {
                        Circle().fill(camera.statusColor(offline: slot.isOffline))
                            .frame(width: 9, height: 9)
                            .overlay(Circle().strokeBorder(Color(.systemBackground), lineWidth: 1.5))
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(slot.title).font(.headline).lineLimit(1)
                    Text([CameraModel.Setting.iso, .shutter, .aperture, .wb].map { camera.value($0) }.joined(separator: " · "))
                        .font(.caption.weight(.semibold).monospacedDigit())
                    Text("\(camera.focusMode.rawValue) · \(camera.shots) shots · \(slot.entry?.detail ?? "Demo lens")")
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                NavigationLink(value: slot.id) {
                    VStack(spacing: 2) {
                        Image(systemName: "slider.horizontal.3")
                        Text("Controls").font(.caption2.weight(.bold))
                    }
                    .frame(width: 64, height: 40)
                }
                .buttonStyle(.bordered)
                .tint(.primary)
            }
            Viewfinder(badge: badge, onReconnect: slot.isOffline ? ({ rig.reconnect(slot) } as () -> Void) : nil)
                .frame(maxHeight: 176)
            HStack(spacing: 8) {
                Text(camera.isDemo ? "demo" : String(format: "%.1f fps", camera.fps))
                    .font(.caption.weight(.bold).monospacedDigit())
                    .frame(width: 64, alignment: .leading)
                Button {
                    camera.magnification = camera.magnification > 1 ? 1 : 2
                } label: {
                    Label(camera.magnification > 1 ? "×2" : "Zoom", systemImage: "plus.magnifyingglass").font(.caption.weight(.bold))
                        .fixedSize().frame(minHeight: 32)
                }
                .buttonStyle(.bordered).tint(.primary)
                .accessibilityLabel(camera.magnification > 1 ? "Zoom out" : "Zoom in")
                Button {
                    camera.autofocusOnce()
                } label: {
                    Label("AF", systemImage: "scope").font(.caption.weight(.bold)).fixedSize().frame(minHeight: 32)
                }
                .buttonStyle(.bordered).tint(.primary)
                Spacer(minLength: 0)
                Button {
                    camera.shoot()
                } label: {
                    Label("Shoot", systemImage: "circle.inset.filled").font(.subheadline.weight(.bold)).fixedSize().frame(minHeight: 32)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(slot.isOffline)
                .sensoryFeedback(.impact(weight: .heavy), trigger: camera.shots)
            }
            .labelStyle(.titleAndIcon)
        }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(badge != nil ? Color.orange : .clear, lineWidth: 2))
        .environment(camera)
        .onChange(of: camera.cameraName) { _, _ in rig.cameraNameChanged(slot) }
    }
}
