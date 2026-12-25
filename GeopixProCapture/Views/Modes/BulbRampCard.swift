import SwiftUI

/// Trail and Multi Box › Auto Ramp: the box holds the shutter, so the ISO of every connected camera follows
/// the light. One row while off; on, the exposure opens under it.
struct BulbRampCard: View {
    @Environment(BoxStore.self) private var store
    @Environment(CameraRig.self) private var rig
    /// "TRAIL MODE" or "MULTI BOX".
    let mode: String

    var body: some View {
        let ramps = Self.active(rig, mode)
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                RampOpener(title: "Auto Ramp", symbol: "sun.horizon.fill", tint: .orange, status: status(ramps), open: !ramps.isEmpty) {
                    turn(ramps.isEmpty)
                }
                .disabled(ramps.isEmpty && cameras.isEmpty)
                if !ramps.isEmpty { RampEVMenu(ramps: ramps).frame(width: 84) }
            }
            if !ramps.isEmpty {
                HStack(spacing: 8) {
                    ForEach(ramps, id: \.cameraID) { ramp in
                        if let camera = ramp.camera {
                            RampISOTile(ramp: ramp, camera: camera, name: ramps.count > 1 ? name(of: camera) : nil)
                        }
                    }
                    if ramps.count == 1, let camera = ramps[0].camera { RampApertureTile(camera: camera) }
                    RampScale(ramps: ramps).padding(.horizontal, 4)
                }
            }
        }
        .padding(ramps.isEmpty ? 4 : 8)
        .card()
        .animation(.snappy, value: ramps.count)
        // A camera that connects during the shoot joins.
        .onChange(of: cameras.map(\.id), initial: true) {
            if !Self.active(rig, mode).isEmpty { join() }
            // Screenshots.
            else if DemoMode.launched, UserDefaults.standard.bool(forKey: "demoRamp"), !cameras.isEmpty { turn(true) }
        }
    }

    /// The ramps this mode has running.
    static func active(_ rig: CameraRig, _ mode: String) -> [AutoRamp] {
        rig.ramps.filter { $0.isOn && $0.bulb?.mode == mode && $0.camera != nil }
    }

    private var cameras: [CameraSlot] { rig.slots.filter { $0.model.connection == .connected } }

    private func name(of camera: CameraModel) -> String {
        rig.slots.first { $0.model === camera }?.title ?? "ISO"
    }

    private func status(_ ramps: [AutoRamp]) -> (String, Color) {
        guard let first = ramps.first else { return (cameras.isEmpty ? "No camera" : "Off", .secondary) }
        // The camera that needs a look speaks first.
        return ramps.map(\.status).first { $0.1 == .orange } ?? first.status
    }

    private func turn(_ on: Bool) {
        rig.stopRamps()
        if on { join() }
    }

    private func join() {
        let index = store.current
        let bulb = Self.active(rig, mode).first?.bulb ?? AutoRamp.BulbBox(
            mode: mode,
            isRunning: { [store, mode] in store.bulbSession(mode, box: index) != nil },
            isOpen: { [store, mode] in store.bulbSession(mode, box: index) == true })
        let ev = Self.active(rig, mode).first?.ev ?? 0
        for slot in cameras where !rig.ramps.contains(where: { $0.isOn && $0.camera === slot.model }) {
            guard let ramp = rig.ramps.first(where: { !$0.isOn }) else { return }
            ramp.start(slot.model, interval: { [store, mode] in store.box.cfg[mode == "TRAIL MODE" ? "tl.int" : "mb.minb"] ?? 5 }, bulb: bulb,
                       reconnect: { [weak rig, weak slot] in if let slot { rig?.reconnect(slot) } })
            ramp.ev = ev
        }
    }
}

extension AutoRamp {
    var cameraID: ObjectIdentifier? { camera.map(ObjectIdentifier.init) }
}

extension BoxStore {
    /// The box that holds the camera's shutter: true = open, false = between two exposures, nil = stopped or
    /// out of reach. In Multi Box that is the Main box, whichever box is on screen.
    func bulbSession(_ mode: String, box index: Int) -> Bool? {
        guard isLive else { return nil }
        if mode == "TRAIL MODE" {
            guard isOnline(index), state(index).mode == mode, state(index).running else { return nil }
            return state(index).trail?.int("ss") == 1
        }
        let session: Int
        if hub.mode == mode, hub.multi?.int("role") ?? Int(hub.cfg["mb.role"] ?? 0) == MultiRole.main.rawValue {
            session = hub.multi?.int("ss") ?? 0
        } else if let main = hub.members.first(where: { $0.online && $0.multiState > 0 && $0.multiRole == MultiRole.main.rawValue }) {
            session = main.multiState - 1
        } else {
            return nil
        }
        return session == 0 ? nil : session == 3
    }
}
