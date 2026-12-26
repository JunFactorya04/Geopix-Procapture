import SwiftUI
import Observation

/// A camera the app knows how to reach: maker + IP, plus the name it reported last time.
struct CameraEntry: Codable, Hashable, Identifiable {
    var brand: String
    var host: String
    var name: String
    /// Who answered here last time and on how many links in a row (see CameraIdentity), and the network
    /// it was on. Missing in entries saved by older versions.
    var identity: String?
    var identityTimes: Int?
    var network: String?

    var id: String { "\(brand)|\(host)" }
    /// `host` of a camera on the iPhone's USB-C port.
    static let usbHost = "usb"
    static func cable(_ host: String) -> Bool { host == usbHost || host.hasPrefix("usb:") }
    var isUSB: Bool { Self.cable(host) }
    var deviceID: String? { host.hasPrefix("usb:") ? String(host.dropFirst(4)) : nil }
    var cameraBrand: CameraBrand { CameraBrand(rawValue: brand) ?? .canon }

    /// A Sony added without an IP: looked for on the phone's network when connecting.
    var needsSearch: Bool { host.isEmpty && cameraBrand == .sony }

    /// "Canon · CCAPI · 172.20.10.3"
    var detail: String {
        if isUSB { return "\(brand) · USB-C cable" }
        let proto = cameraBrand == .sony ? "PTP-IP" : "CCAPI"
        return "\(brand) · \(proto) · \(needsSearch ? "finds the IP itself" : host)"
    }

    /// "WiFi · 172.20.10.3"
    var place: String { isUSB ? "USB-C cable" : (host.isEmpty ? "WiFi" : "WiFi · \(host)") }
    var title: String { name.isEmpty ? "\(brand) camera" : CameraCatalog.friendlyName(name) }

    /// The same body at a new address: the router gave it another one.
    func hasMoved(from old: CameraEntry) -> Bool {
        guard let identity, !identity.isEmpty, !isUSB, !old.isUSB, id != old.id else { return false }
        return brand == old.brand && identity == old.identity && name == old.name
    }
}

/// One connected (or demo) camera in the Live View tab, with its own live feed, controls and the
/// Geopix boxes whose sensor detections are shown on it.
@MainActor
@Observable
final class CameraSlot: Identifiable {
    let id = UUID()
    /// nil = the built-in demo lens.
    var entry: CameraEntry?
    let model: CameraModel
    /// Box labels ("A", "B", "C" …) assigned to this camera.
    var boxes: [String] = []

    init(entry: CameraEntry?, model: CameraModel) {
        self.entry = entry
        self.model = model
    }

    /// It has shown pictures: when its link is lost and the camera answers again, it connects by itself.
    @ObservationIgnored var wasLive = false
    @ObservationIgnored var returns = 0

    /// Looking for a camera that was added without an IP.
    @ObservationIgnored var search: Task<Void, Never>?

    var isDemo: Bool { entry == nil }
    var storageKey: String { entry?.id ?? "demo" }

    var title: String {
        if !model.cameraName.isEmpty { return CameraCatalog.friendlyName(model.cameraName) }
        if let entry, !entry.name.isEmpty { return CameraCatalog.friendlyName(entry.name) }
        return isDemo ? "Demo camera" : "Camera"
    }

    var isOffline: Bool { model.isOffline }

    /// Name as the camera reports it ("ILCE-7M4"), for the body picture.
    var reportedName: String { model.cameraName.isEmpty ? (entry?.name ?? "") : model.cameraName }
}

/// Up to two cameras at once (Canon CCAPI and/or Sony PTP-IP), each on its own link. The phone,
/// the cameras and (optionally) the box sit on one network: iPhone hotspot or a router.
@MainActor
@Observable
final class CameraRig {
    static let maxCameras = 2

    private(set) var slots: [CameraSlot] = []
    var selectedID: UUID?
    /// Auto exposure of a running shoot, one per camera; goes on while other tabs are open. Timelapse uses
    /// the first one, Trail and Multi Box ramp every connected camera.
    let ramps = [AutoRamp(), AutoRamp()]
    var ramp: AutoRamp { ramps[0] }
    /// A box is in the middle of a timelapse, trail or multi box shoot.
    @ObservationIgnored var boxShoots: () -> Bool = { false }
    func stopRamps() { for ramp in ramps { ramp.stop() } }
    private(set) var recents: [CameraEntry] = []
    /// Cameras auto-connected once this session (so a manual disconnect is not undone by the scan).
    @ObservationIgnored private var autoTried: Set<String> = []

    private static let recentsKey = "camera.recents"
    private static let boxesKey = "camera.boxes"

    var selected: CameraSlot? { slots.first { $0.id == selectedID } ?? slots.first }
    var isFull: Bool { slots.count >= Self.maxCameras }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.recentsKey),
           let list = try? JSONDecoder().decode([CameraEntry].self, from: data) {
            recents = list
        }
        // Screenshots and UI tests.
        switch UserDefaults.standard.string(forKey: "demoCamera") {
        case "sony":
            addSimulated(name: "Sony ILCE-7M4", loupe: true)
        case "fx30":
            addSimulated(name: "Sony ILME-FX30", loupe: true)
        case "two":
            addSimulated(name: "Canon EOS R6 Mark III", loupe: false)
            addSimulated(name: "Sony ILCE-7M4", loupe: false)
        case "refused":
            addRefused()
        case "stranger":
            addStranger()
        default:
            break
        }
        // Screenshots of the camera list: a few bodies used before (memory only, never saved).
        if DemoMode.launched, recents.isEmpty {
            recents = [CameraEntry(brand: "Sony", host: "192.168.122.1", name: "ILCE-6700"),
                       CameraEntry(brand: "Canon", host: DemoMode.cameraHost(3), name: "Canon EOS R6 Mark III"),
                       CameraEntry(brand: "Sony", host: CameraEntry.usbHost, name: "Sony ZV-E1"),
                       CameraEntry(brand: "Canon", host: "172.20.10.6", name: "Canon EOS R5")]
        }
        if UserDefaults.standard.bool(forKey: "demoReview") {
            addDemo()?.model.loadDemoReviewPhotos()
        }
    }

    func isConnected(_ entry: CameraEntry) -> Bool { slots.contains { $0.entry?.id == entry.id } }

    // MARK: Adding and removing

    func connect(_ entry: CameraEntry) {
        if let existing = slots.first(where: { $0.entry?.id == entry.id }) ?? replugged(entry) {
            selectedID = existing.id
            if existing.isOffline { reconnect(existing) }
            return
        }
        guard !isFull else { return }
        let entry = known(entry)
        let model = CameraModel()
        model.demoAllowed = false
        let slot = CameraSlot(entry: entry, model: model)
        model.identify = { [weak self, weak slot] name, id in
            guard let self, let slot else { return true }
            return self.verify(slot, name: name, id: id)
        }
        model.shootRuns = { [weak self, weak model] in
            guard let self else { return false }
            return self.boxShoots() || self.ramps.contains { $0.isOn && $0.camera === model }
        }
        WorldClock.shared.refresh()
        slot.boxes = assignments[slot.storageKey] ?? []
        slots.append(slot)
        selectedID = slot.id
        open(slot)
        if !entry.needsSearch { remember(entry) }
    }

    private func open(_ slot: CameraSlot) {
        guard let entry = slot.entry else { return }
        slot.search?.cancel()
        guard entry.needsSearch else {
            slot.model.connect(brand: entry.cameraBrand, host: entry.host)
            return
        }
        slot.model.beginSearch()
        slot.search = Task { [weak self, weak slot] in
            let result = await CameraScanner.findSony()
            guard !Task.isCancelled, let self, let slot, self.slots.contains(where: { $0 === slot }) else { return }
            switch result {
            case .host(let host): self.located(slot, at: host)
            case .failed(let message): slot.model.connectionFailed(message)
            }
        }
    }

    /// From here on the slot is an ordinary camera with an IP: it is remembered and keeps its boxes.
    func located(_ slot: CameraSlot, at host: String) {
        guard let old = slot.entry else { return }
        let entry = known(CameraEntry(brand: old.brand, host: host, name: old.name))
        if let other = slots.first(where: { $0 !== slot && $0.entry?.id == entry.id }) {
            remove(slot)
            selectedID = other.id
            if other.isOffline { reconnect(other) }
            return
        }
        slot.entry = entry
        if slot.boxes.isEmpty {
            slot.boxes = assignments[slot.storageKey] ?? []
        } else {
            assignments[slot.storageKey] = slot.boxes
        }
        forget(old)
        remember(entry)
        slot.model.connect(brand: entry.cameraBrand, host: host)
    }

    /// iOS may give a camera a new USB id each time it is plugged in: the dropped slot of the same
    /// body takes the new id (and keeps its boxes) instead of a second slot appearing.
    private func replugged(_ entry: CameraEntry) -> CameraSlot? {
        guard entry.isUSB, let slot = slots.first(where: { $0.isOffline && Self.sameCable($0.entry, entry) }) else { return nil }
        let boxes = slot.boxes
        slot.entry = entry
        if !boxes.isEmpty { assignments[slot.storageKey] = boxes }
        remember(entry)
        return slot
    }

    static func sameCable(_ a: CameraEntry?, _ b: CameraEntry) -> Bool {
        guard let a, a.isUSB, b.isUSB, a.brand == b.brand else { return false }
        return a.name == b.name || a.host == CameraEntry.usbHost
    }

    // MARK: Is it the same camera?

    /// The remembered name and identity of a camera the scan only knows by address.
    func known(_ entry: CameraEntry) -> CameraEntry {
        guard let old = recents.first(where: { $0.id == entry.id }) else { return entry }
        var e = entry
        if CameraIdentity.isGeneric(e.name) { e.name = old.name }
        e.identity = e.identity ?? old.identity
        e.identityTimes = e.identityTimes ?? old.identityTimes
        e.network = e.network ?? old.network
        return e
    }

    /// An address can move to another camera (DHCP, another router with the same numbers), so every
    /// WiFi link checks who answered before the app sends it anything.
    func verify(_ slot: CameraSlot, name: String, id: String?) -> Bool {
        guard var entry = slot.entry, !entry.isUSB else { return true }
        let result = CameraIdentity.check(knownName: entry.name, knownID: entry.identity,
                                          times: entry.identityTimes ?? 0, name: name, id: id)
        CameraLog.add("Camera check: \(result.rawValue) (\(name), id \(id.map { "…" + $0.suffix(4) } ?? "none"))")
        guard result != .different else { return false }
        entry.name = name
        if let id {
            entry.identityTimes = result == .same && entry.identity == id ? min((entry.identityTimes ?? 0) + 1, 99) : 1
            entry.identity = id
        }
        entry.network = CameraScanner.currentNetwork()?.subnet
        slot.entry = entry
        if let old = recents.first(where: { entry.hasMoved(from: $0) }) {
            if slot.boxes.isEmpty, let boxes = assignments[old.id] {
                slot.boxes = boxes
                assignments[slot.storageKey] = boxes
            }
            if let left = slots.first(where: { $0 !== slot && $0.isOffline && $0.entry?.id == old.id }) { remove(left) }
        }
        remember(entry)
        return true
    }

    /// A camera found by the scan that was used before connects by itself, once per app session.
    func autoConnect(_ found: [CameraEntry]) {
        // The demo's list shows a camera that is Online; there is nothing behind it to link to.
        guard !DemoMode.launched else { return }
        NetworkBook.shared.refresh()
        guard NetworkBook.shared.autoConnect else { return }
        for entry in found where !isFull && !isConnected(entry) && !autoTried.contains(entry.id) {
            guard recents.contains(where: { $0.id == entry.id }) else { continue }
            autoTried.insert(entry.id)
            connect(entry)
        }
    }

    /// Keeps the Online marks of cameras used before right while the app is open, whatever tab is on
    /// screen, and takes back a camera that was switched off and on.
    func watch(_ scanner: CameraScanner) async {
        while !Task.isCancelled {
            let busy = Set(slots.filter { !$0.isOffline }.compactMap { $0.entry?.id })
            scanner.inUse(busy)
            for slot in slots where slot.model.isLive {
                slot.wasLive = true
                slot.returns = 0
            }
            await scanner.check(recents.filter { !busy.contains($0.id) })
            guard !Task.isCancelled else { return }
            for slot in slots where slot.isOffline && slot.wasLive && slot.returns < 3 && slot.model.stranger == nil {
                guard let entry = slot.entry, scanner.found.contains(where: { $0.id == entry.id }) else { continue }
                slot.returns += 1
                CameraLog.add("\(entry.detail) answers again, connecting")
                reconnect(slot)
            }
            try? await Task.sleep(for: .seconds(8))
        }
    }

    @discardableResult
    func addDemo() -> CameraSlot? {
        if let demo = slots.first(where: { $0.isDemo }) {
            selectedID = demo.id
            return demo
        }
        guard !isFull else { return nil }
        let slot = CameraSlot(entry: nil, model: CameraModel())
        slot.boxes = assignments[slot.storageKey] ?? ["A"]
        slots.append(slot)
        selectedID = slot.id
        return slot
    }

    /// Simulated camera feed through the real frame pipeline (screenshots).
    private func addSimulated(name: String, loupe: Bool) {
        let model = CameraModel()
        model.loupe = loupe
        model.zebra = loupe
        let slot = CameraSlot(entry: CameraEntry(brand: name.hasPrefix("Sony") ? "Sony" : "Canon", host: DemoMode.cameraHost(slots.count + 3), name: name),
                              model: model)
        slot.boxes = slots.isEmpty ? ["A"] : ["B"]
        slots.append(slot)
        if selectedID == nil { selectedID = slot.id }
        Task { @MainActor in model.startSimulatedCamera(name: name) }
    }

    /// A Sony on a router that has not been paired yet (screenshots and UI tests).
    private func addRefused() {
        let model = CameraModel()
        model.demoAllowed = false
        let entry = CameraEntry(brand: "Sony", host: "192.168.1.20", name: "Sony camera")
        model.lastError = SonyPTPTransport.message(for: PTPError.initFailed(1), host: entry.host)
        slots.append(CameraSlot(entry: entry, model: model))
    }

    /// A camera with another identity at the same address (screenshots and UI tests).
    private func addStranger() {
        let model = CameraModel()
        model.demoAllowed = false
        let entry = CameraEntry(brand: "Sony", host: DemoMode.cameraHost(4), name: "Sony ILCE-7M4")
        model.refuse(CameraIdentity(name: "Sony ILCE-6700", id: nil))
        slots.append(CameraSlot(entry: entry, model: model))
    }

    /// Asked for by the user. After "another camera answered here" it also means: use that one.
    func reconnect(_ slot: CameraSlot) {
        if let other = slot.model.stranger, var entry = slot.entry {
            entry.name = other.name
            entry.identity = other.id
            entry.identityTimes = nil
            slot.entry = entry
            remember(entry)
        }
        open(slot)
    }

    // MARK: Leaving and coming back to the app

    /// iOS freezes sockets soon after the app leaves the screen. Like camera monitor apps we keep
    /// the link for a short grace (quick app switches stay live), then close it cleanly, and on
    /// return reopen it straight to the remembered IP with the last frame still on screen.
    static let backgroundGrace: Duration = .seconds(25)
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var parkTask: Task<Void, Never>?
    @ObservationIgnored private var parked = false

    /// None in the demo: its cameras are pretended, and a reconnect would replace the message it shows.
    private var realSlots: [CameraSlot] {
        DemoMode.launched ? [] : slots.filter { $0.entry != nil && !$0.model.isSimulated }
    }

    func appEnteredBackground() {
        guard !realSlots.isEmpty, parkTask == nil else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "GeopixCameras") { [weak self] in
            MainActor.assumeIsolated { self?.park() }
        }
        parkTask = Task { [weak self] in
            try? await Task.sleep(for: Self.backgroundGrace)
            guard !Task.isCancelled else { return }
            self?.park()
        }
    }

    private func park() {
        parkTask?.cancel()
        parkTask = nil
        for slot in realSlots { slot.model.suspend() }
        parked = true
        endBackgroundTask()
    }

    func appBecameActive() {
        parkTask?.cancel()
        parkTask = nil
        endBackgroundTask()
        let wasParked = parked
        parked = false
        for slot in realSlots {
            guard let entry = slot.entry, slot.model.stranger == nil else { continue }
            if entry.needsSearch {
                if slot.isOffline || wasParked { open(slot) }
            } else if wasParked || slot.isOffline {
                slot.model.resume(brand: entry.cameraBrand, host: entry.host)
            } else {
                // Still "connected" but the socket may have died: give frames a moment, then reopen.
                Task { [weak slot] in
                    try? await Task.sleep(for: .milliseconds(1500))
                    guard let slot, let entry = slot.entry, slot.model.connection == .connected, !slot.model.isLive else { return }
                    slot.model.resume(brand: entry.cameraBrand, host: entry.host)
                }
            }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    func remove(_ slot: CameraSlot) {
        slot.search?.cancel()
        for ramp in ramps where ramp.camera === slot.model { ramp.stop() }
        slot.model.disconnect()
        slots.removeAll { $0.id == slot.id }
        if selectedID == slot.id { selectedID = slots.first?.id }
        if let entry = slot.entry { autoTried.insert(entry.id) }
    }

    func shootAll() {
        for slot in slots where !slot.isOffline { slot.model.shoot() }
    }

    // MARK: Recently used

    /// Keeps the newest name the camera reported, newest first, at most 6.
    func remember(_ entry: CameraEntry) {
        guard !entry.host.hasPrefix("demo-") else { return }
        var e = entry
        if let old = recents.first(where: { $0.id == entry.id }), e.name.isEmpty { e.name = old.name }
        // One row per camera, whatever id iOS or address the router gave it last time.
        recents.removeAll { $0.id == entry.id || Self.sameCable($0, entry) || e.hasMoved(from: $0) }
        recents.insert(e, at: 0)
        if recents.count > 6 { recents.removeLast(recents.count - 6) }
        saveRecents()
    }

    func cameraNameChanged(_ slot: CameraSlot) {
        guard var entry = slot.entry, !slot.model.cameraName.isEmpty, entry.name != slot.model.cameraName else { return }
        entry.name = slot.model.cameraName
        slot.entry = entry
        remember(entry)
    }

    /// Deleted from the list: the link ends too, and it does not come back by itself.
    func delete(_ entry: CameraEntry) {
        if let slot = slots.first(where: { $0.entry?.id == entry.id }) { remove(slot) }
        autoTried.insert(entry.id)
        forget(entry)
    }

    func forget(_ entry: CameraEntry) {
        recents.removeAll { $0.id == entry.id }
        saveRecents()
    }

    private func saveRecents() {
        if let data = try? JSONEncoder().encode(recents) {
            UserDefaults.standard.set(data, forKey: Self.recentsKey)
        }
    }

    // MARK: Boxes per camera

    private var assignments: [String: [String]] {
        get { (UserDefaults.standard.dictionary(forKey: Self.boxesKey) as? [String: [String]]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: Self.boxesKey) }
    }

    func toggle(box label: String, on slot: CameraSlot) {
        if slot.boxes.contains(label) {
            slot.boxes.removeAll { $0 == label }
        } else {
            slot.boxes.append(label)
            slot.boxes.sort()
        }
        var all = assignments
        all[slot.storageKey] = slot.boxes
        assignments = all
    }

    /// Every box label assigned to any camera (the box store keeps their status streaming).
    var assignedBoxLabels: Set<String> { Set(slots.flatMap(\.boxes)) }
}
