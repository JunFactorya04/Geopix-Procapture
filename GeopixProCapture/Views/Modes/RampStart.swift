import SwiftUI

/// Connects Auto Ramp to a box and a camera: from the cards, and again after the app was closed.
extension CameraRig {
    func startTimelapseRamp(_ slot: CameraSlot, store: BoxStore, box index: Int, stars: Bool, resume: AutoRamp.Saved? = nil) {
        // Pausing and resuming goes to the box this started on, whichever is on screen later.
        let state: () -> AutoRamp.Sequence.State = { [store] in
            guard store.isLive, store.isOnline(index), let box = store.boxes[index] else { return .unknown }
            guard box.mode == "TIMELAPSE", let tp = box.timelapse else { return .stopped }
            return tp.flag("pau") ? .paused : tp.flag("run") ? .running : .stopped
        }
        let sequence = AutoRamp.Sequence(state: state, pause: { [store] in store.act("pause", box: index) },
                                         resume: { [store] in store.act("start", box: index) })
        ramp.start(slot.model, interval: { [store] in store.state(index).cfg["tp.int"] ?? 5 }, stars: stars ? sequence : nil,
                   place: place(slot, store, "TIMELAPSE", index),
                   isRunning: { state() == .running || state() == .paused },
                   shots: { [store] in store.rampShots("TIMELAPSE", box: index) }, resume: resume,
                   reconnect: { [weak self, weak slot] in if let slot { self?.reconnect(slot) } })
    }

    /// Does nothing when the camera ramps already or both ramps are taken.
    func startBulbRamp(_ slot: CameraSlot, store: BoxStore, mode: String, box index: Int, ev: Int? = nil, resume: AutoRamp.Saved? = nil) {
        guard !ramps.contains(where: { $0.isOn && $0.camera === slot.model }), let ramp = ramps.first(where: { !$0.isOn }) else { return }
        let bulb = AutoRamp.BulbBox(mode: mode, isRunning: { [store] in store.bulbSession(mode, box: index) != nil },
                                    isOpen: { [store] in store.bulbSession(mode, box: index) == true })
        ramp.start(slot.model, interval: { [store] in store.state(index).cfg[mode == "TRAIL MODE" ? "tl.int" : "mb.minb"] ?? 5 }, bulb: bulb,
                   place: place(slot, store, mode, index),
                   shots: { [store] in store.rampShots(mode, box: index) }, resume: resume,
                   reconnect: { [weak self, weak slot] in if let slot { self?.reconnect(slot) } })
        if let ev { ramp.ev = ev }
    }

    private func place(_ slot: CameraSlot, _ store: BoxStore, _ mode: String, _ index: Int) -> AutoRamp.Place {
        .init(mode: mode, box: index, label: store.label(of: index), camera: slot.storageKey, identity: slot.entry?.identity)
    }

    /// The app was closed during a shoot and the box went on: so does the ramp, with the brightness it had.
    func resumeRamps(_ store: BoxStore) {
        let book = RampBook.shared
        for (key, saved) in book.running where !ramps.contains(where: { $0.isOn && $0.place?.camera == key }) {
            let place = saved.place
            guard Date().timeIntervalSince(saved.date) < AutoRamp.Saved.longest else {
                book.remember(nil, camera: key)
                continue
            }
            guard store.isLive, store.isOnline(place.box), store.label(of: place.box) == place.label,
                  store.rampRuns(place.mode, box: place.box),
                  let slot = slots.first(where: {
                      $0.model.connection == .connected
                          && ($0.storageKey == place.camera || place.identity != nil && $0.entry?.identity == place.identity)
                  }),
                  ramps.allSatisfy({ !$0.isOn || $0.place?.mode == place.mode }) else { continue }
            // Counted from the start again: another shoot, with a light of its own.
            if let then = saved.shots, let now = store.rampShots(place.mode, box: place.box), now < then {
                book.remember(nil, camera: key)
                continue
            }
            if slot.storageKey != key { book.remember(nil, camera: key) }
            if place.mode == "TIMELAPSE" {
                guard !ramp.isOn else { continue }
                startTimelapseRamp(slot, store: store, box: place.box, stars: saved.stars || saved.paused != nil, resume: saved)
            } else {
                startBulbRamp(slot, store: store, mode: place.mode, box: place.box, resume: saved)
            }
            store.showToast("Auto Ramp goes on")
        }
    }

    /// Changes when a ramp from before could go on.
    func resumeKey(_ store: BoxStore) -> String {
        let cameras = slots.filter { $0.model.connection == .connected }.map(\.storageKey)
        let shoots = ["TIMELAPSE", "TRAIL MODE", "MULTI BOX"].flatMap { mode in
            store.boxes.keys.sorted().filter { store.isOnline($0) && store.rampRuns(mode, box: $0) }.map { "\(mode)\($0)" }
        }
        return (cameras + shoots).joined(separator: "|")
    }
}

extension BoxStore {
    func rampRuns(_ mode: String, box index: Int) -> Bool {
        guard mode == "TIMELAPSE" else { return bulbSession(mode, box: index) != nil }
        guard isLive, isOnline(index), state(index).mode == mode, let tp = state(index).timelapse else { return false }
        return tp.flag("run") || tp.flag("pau")
    }

    func rampShots(_ mode: String, box index: Int) -> Int? {
        switch mode {
        case "TIMELAPSE": return state(index).timelapse?.int("n")
        case "TRAIL MODE": return state(index).shots
        // Counted by the Main box, which only tells the app when it is the hub.
        default: return hub.mode == mode ? hub.multi?.int("n") : nil
        }
    }
}
