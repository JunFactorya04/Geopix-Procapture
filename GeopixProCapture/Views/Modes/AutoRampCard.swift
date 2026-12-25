import SwiftUI

/// Timelapse › Auto Ramp and Star Focus, one row of two buttons. Auto Ramp opens under the row: the
/// camera's exposure and how far the photos are from the brightness to keep. Star Focus slides up.
struct AutoRampCard: View {
    @Environment(BoxStore.self) private var store
    @Environment(CameraRig.self) private var rig
    /// A preset is still setting the camera: its first photo would be the wrong one to start from.
    let presetRunning: Bool
    /// The preset wants Auto Ramp and the focus on stars.
    @Binding var overnight: Bool
    @State private var stars: CameraSlot?

    var body: some View {
        let ramp = rig.ramp, isOn = isOn
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                RampOpener(title: "Auto Ramp", symbol: "sun.horizon.fill", tint: .orange, status: status, open: isOn) { turn(!isOn) }
                    .disabled(!isOn && (camera == nil || presetRunning))
                RampOpener(title: "Star Focus", symbol: "sparkles", tint: .indigo, status: starStatus, open: false) { stars = camera }
                    .disabled(camera == nil || presetRunning || starsBlocked)
            }
            if isOn, let camera = ramp.camera {
                HStack(spacing: 8) {
                    RampTile(title: "Shutter", value: camera.value(.shutter),
                             limit: "max \(Self.time(ExposureRamp.maxShutter(interval: ramp.currentInterval)))")
                    RampApertureTile(camera: camera)
                    RampISOTile(ramp: ramp, camera: camera)
                }
                HStack(spacing: 12) {
                    RampScale(ramps: [ramp])
                    RampEVMenu(ramps: [ramp]).frame(width: 84)
                }
            }
        }
        .padding(8)
        .card()
        .animation(.snappy, value: isOn)
        // Screenshots.
        .task(id: camera?.id) {
            if DemoMode.launched, UserDefaults.standard.bool(forKey: "demoRamp"), !isOn, camera != nil { turn(true) }
        }
        .task(id: camera?.id) {
            if DemoMode.launched, UserDefaults.standard.bool(forKey: "demoStars"), stars == nil { stars = camera }
        }
        .sheet(item: $stars) { StarFocusView(camera: $0.model, blocked: starsBlocked) }
        .onChange(of: presetRunning) { _, running in
            guard !running, overnight else { return }
            overnight = false
            turn(true, stars: true)
        }
        // Bulb is timed by the box, so the camera's shutter could not follow the light.
        .onChange(of: (store.box.cfg["tp.bulb"] ?? 0) != 0) { _, bulb in if bulb, self.isOn { ramp.stop() } }
    }

    /// In a timelapse; Trail and Multi Box have their own card.
    private var isOn: Bool { rig.ramp.isOn && rig.ramp.bulb == nil }

    /// The camera on screen in Live View, else the first one connected.
    private var camera: CameraSlot? {
        let live = rig.slots.filter { $0.model.connection == .connected }
        return live.first { $0.id == rig.selectedID } ?? live.first
    }

    private func turn(_ on: Bool, stars: Bool = false) {
        guard on, let slot = camera else {
            rig.stopRamps()
            return
        }
        rig.stopRamps()
        if (store.box.cfg["tp.bulb"] ?? 0) != 0 { store.set("tp.bulb", 0) }
        // Pausing and resuming goes to the box this started on, whichever is on screen later.
        let index = store.current
        let sequence = AutoRamp.Sequence(
            state: { [store] in
                guard store.isLive, store.isOnline(index), let box = store.boxes[index] else { return .unknown }
                guard box.mode == "TIMELAPSE", let tp = box.timelapse else { return .stopped }
                return tp.flag("pau") ? .paused : tp.flag("run") ? .running : .stopped
            },
            pause: { [store] in store.act("pause", box: index) },
            resume: { [store] in store.act("start", box: index) })
        rig.ramp.start(slot.model, interval: { [store] in store.box.cfg["tp.int"] ?? 5 }, stars: stars ? sequence : nil,
                       reconnect: { [weak rig, weak slot] in if let slot { rig?.reconnect(slot) } })
    }

    /// Test photos and lens moves would end up in a timelapse that is being shot.
    private var starsBlocked: Bool {
        rig.ramps.contains(where: \.isOn) || (store.box.mode == "TIMELAPSE" && (store.box.timelapse ?? [:]).flag("run"))
    }

    private var starStatus: (String, Color) {
        if camera == nil { return ("No camera", .secondary) }
        switch rig.ramp.starBreak {
        case .none: break
        case .planned: return rig.ramp.phase == .focusing ? ("Focusing…", .orange) : ("When it is dark", .secondary)
        case .focused: return ("Stars in focus", .green)
        case .failed: return ("No star found", .orange)
        }
        return (starsBlocked ? "Before the timelapse" : "Focus on stars", .secondary)
    }

    private var status: (String, Color) {
        isOn ? rig.ramp.status : (camera == nil ? "No camera" : "Off", .secondary)
    }

    private static func time(_ seconds: Double) -> String {
        seconds < 1 ? String(format: "%.1f s", seconds) : "\(Int(seconds)) s"
    }
}
