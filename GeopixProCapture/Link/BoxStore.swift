import SwiftUI
import Observation

/// The single source of truth: owns the WebSocket to the hub box, applies the protocol rules from
/// IOS_HANDOFF.md §3 (hi → snap → tsync, 4 s ping, 10 s dead link, 1–8 s backoff, 2 s ack timeout)
/// and keeps one `BoxState` per box (0 = hub, 1…4 = Box Link members).
@MainActor
@Observable
final class BoxStore {
    enum LinkState: Equatable {
        case connecting, live, reconnecting
    }

    /// The path commands take right now (BLE_HANDOFF.md §1): router > box WiFi > Bluetooth.
    enum Transport: Equatable {
        case none, router, boxWiFi, bluetooth

        var title: String {
            switch self {
            case .none: return "Offline"
            case .router: return "WiFi router"
            case .boxWiFi: return "Box WiFi"
            case .bluetooth: return "Bluetooth"
            }
        }

        var symbol: String {
            switch self {
            case .none: return "wifi.slash"
            case .router: return "wifi.router"
            case .boxWiFi: return "wifi"
            case .bluetooth: return "dot.radiowaves.left.and.right"
            }
        }
    }

    struct Toast: Identifiable, Equatable {
        let id = UUID()
        let text: String
    }

    static let host = "192.168.4.1"
    static let socketURL = URL(string: "ws://192.168.4.1/ws")!

    private static let pingInterval: TimeInterval = 4
    private static let deadAfter: TimeInterval = 10
    private static let ackTimeout: TimeInterval = 2
    static let busyTimeout: TimeInterval = 25
    private static let memberHiInterval: TimeInterval = 4
    private static let maxFrameBytes = 200

    private(set) var link: LinkState = .connecting
    private(set) var lastLinkError: String?
    private(set) var everConnected = false
    /// Linked for a while but no snapshot yet: the box is not answering (e.g. pairing not finished on the box).
    private(set) var snapshotLate = false
    @ObservationIgnored private var liveSince = Date.distantPast
    static let snapshotLateAfter: TimeInterval = 10
    private(set) var boxes: [Int: BoxState] = [0: BoxState()]
    private(set) var current = 0
    private(set) var pendingKeys: Set<String> = []
    private(set) var busyActions: Set<String> = []
    private(set) var sensorHistory: [Int: [SensorSample]] = [:]
    private(set) var isDemo = false
    private(set) var transport: Transport = .none
    let ble = BLELink()
    let lan = LANBrowser()
    var toast: Toast?

    @ObservationIgnored private var socket: WebSocketLink?
    @ObservationIgnored private var socketOpen = false
    @ObservationIgnored private var socketKind: Transport = .boxWiFi
    @ObservationIgnored private var seenLANCount = 0
    @ObservationIgnored private var pending: [String: (previous: Double?, deadline: Date)] = [:]
    @ObservationIgnored private var busyDeadline: [String: Date] = [:]
    @ObservationIgnored private var ackToasts: [String: String] = [:]
    /// Box name sent and not answered yet.
    @ObservationIgnored private var pendingName: String?
    @ObservationIgnored private var chunks: [Int: (id: String, count: Int, pieces: [Int: String])] = [:]
    @ObservationIgnored private var lastRx = Date()
    @ObservationIgnored private var lastPing = Date()
    @ObservationIgnored private var backoff: TimeInterval = 1
    @ObservationIgnored private var reconnectAt: Date?
    @ObservationIgnored private var lastMemberHi: [Int: Date] = [:]
    /// Last "hi" to the hub; asked again while its first snapshot has not arrived.
    @ObservationIgnored private var lastHubHi = Date.distantPast
    static let hubHiInterval: TimeInterval = 4
    @ObservationIgnored private var lastStatus: [Int: Date] = [:]
    /// Trigger lists every member's camera, so all members are watched while it is on screen.
    @ObservationIgnored var triggerWatching = false
    private var activeWatches: Set<Int> {
        triggerWatching && current == 0 ? watched.union(hub.members.map(\.slot)) : watched
    }
    /// Member boxes whose live status is wanted besides the current one (boxes assigned to cameras).
    @ObservationIgnored private var watched: Set<Int> = []
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var demoBox: DemoBox?
    @ObservationIgnored private var demoTick = 0
    @ObservationIgnored let liveActivity = LiveActivityController()

    // MARK: Accessors

    var hub: BoxState { boxes[0] ?? BoxState() }
    var box: BoxState { boxes[current] ?? BoxState() }
    func state(_ index: Int) -> BoxState { boxes[index] ?? BoxState() }
    var isLive: Bool { link == .live }

    func label(of index: Int) -> String {
        if index == 0 { return hub.label.isEmpty ? "A" : hub.label }
        return hub.members.first { $0.slot == index }?.label ?? "\(index)"
    }

    /// A member is reachable when the hub says so; the hub is reachable while the link is live.
    func isOnline(_ index: Int) -> Bool {
        index == 0 ? isLive : (hub.members.first { $0.slot == index }?.online ?? false)
    }

    /// The current box is reachable and its status really is its own (name matches the hub's list), so
    /// firing or changing it cannot reach another box.
    var currentIsConfirmed: Bool {
        isLive && isOnline(current) && box.hasSnapshot && box.label == label(of: current)
    }

    /// Box index for a label: 0 for the hub, else the Box Link slot; nil when no such box is known.
    func index(ofLabel label: String) -> Int? {
        if label == self.label(of: 0) { return 0 }
        return hub.members.first { $0.label == label }?.slot
    }

    /// Labels of the hub and its members, in order (A, B, C …).
    var knownLabels: [String] {
        guard hub.hasSnapshot || isDemo else { return [] }
        return [label(of: 0)] + hub.members.map(\.label)
    }

    /// Keeps the live status (distance, detect) of these boxes coming, e.g. the boxes assigned to cameras.
    func watch(labels: Set<String>) {
        watched = Set(labels.compactMap { index(ofLabel: $0) }.filter { $0 > 0 })
    }

    func isPending(_ key: String, box index: Int? = nil) -> Bool {
        pendingKeys.contains("\(index ?? current)|\(key)")
    }

    func isBusy(_ key: String, box index: Int? = nil) -> Bool {
        busyActions.contains("\(index ?? current)|\(key)")
    }

    /// The phone's local wall time sent as if it were UTC (the box stores local time that way).
    static var localEpoch: Int { Int(Date().timeIntervalSince1970) + TimeZone.current.secondsFromGMT() }

    // MARK: Lifecycle

    /// The app controls the box over Bluetooth (NimBLE) only: one link that also works in the
    /// background. Router credentials are still sent from Device (over that Bluetooth link), and
    /// camera live view uses WiFi on its own; the box WebSocket is no longer opened.
    static let bluetoothOnly = true

    func start() {
        guard !started else { return }
        started = true
        ble.onEvent = { [weak self] event in self?.onBLE(event) }
        ble.onLog = { CameraLog.add($0) }
        ble.helloFrame = { [weak self] in
            guard let ui = self?.cachedUI(box: 0) else { return BLELink.plainHello }
            return "{\"t\":\"hi\",\"k\":\(JSONText.string(ui))}"
        }
        if ProcessInfo.processInfo.arguments.contains("-demo") {
            startDemo()
        } else if Self.bluetoothOnly {
            link = .connecting
            ble.startIfPaired()
        } else {
            lan.start()
            if ble.isEnabled { ble.start() }
            connect()
        }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                self?.tick()
            }
        }
    }

    /// Called when the app comes back to the foreground. iOS freezes sockets while the screen is
    /// locked, so a link that is not clearly alive is rebuilt at once with the backoff reset.
    func appBecameActive() {
        liveActivity.appDidBecomeActive()
        guard started, !isDemo else { return }
        if Self.bluetoothOnly {
            ble.resumeIfIdle()
            if ble.isOpen, link != .live { becameActive(.bluetooth) }
            return
        }
        lan.start()
        // Prefer WiFi again in the foreground; Bluetooth stays up either way.
        if !socketOpen || (transport != .bluetooth && Date().timeIntervalSince(lastRx) > 3) {
            backoff = 1
            connect()
        }
    }

    func appEnteredBackground() {
        liveActivity.appDidEnterBackground()
        if started, !isDemo, Self.bluetoothOnly { ble.enteredBackground() }
    }

    private func refreshLiveActivity() {
        liveActivity.update(from: hub, name: hub.name ?? "Geopix \(label(of: 0))", linkLive: isLive)
    }

    @ObservationIgnored private var reconnectHint: Task<Void, Never>?

    func reconnectNow() {
        guard !isDemo else { return }
        if Self.bluetoothOnly {
            if ble.isOpen { sendHi(box: 0); return }
            ble.retrySaved()
            showToast("Looking for the box…")
            reconnectHint?.cancel()
            reconnectHint = Task { [weak self] in
                try? await Task.sleep(for: .seconds(12))
                guard !Task.isCancelled, let self, !self.isDemo, !self.ble.isOpen else { return }
                self.showToast("Box not reached yet. Check that it is on and nearby.")
            }
            return
        }
        backoff = 1
        connect()
    }

    /// Built-in demo box: the whole app works without hardware (also what App Review sees).
    func startDemo() {
        socket?.close()
        socket = nil
        socketOpen = false
        transport = .none
        reconnectAt = nil
        boxes = [0: BoxState()]
        current = 0
        sensorHistory = [:]
        isDemo = true
        link = .live
        everConnected = true
        liveSince = Date()
        snapshotLate = false
        let demo = DemoBox { [weak self] msg, index in
            MainActor.assumeIsolated { self?.handle(msg, box: index) }
        }
        demoBox = demo
        demo.receive(t: "hi", k: nil, v: nil, box: 0)
    }

    func stopDemo() {
        guard isDemo else { return }
        isDemo = false
        liveActivity.endNow()
        demoBox = nil
        boxes = [0: BoxState()]
        current = 0
        sensorHistory = [:]
        everConnected = false
        backoff = 1
        if Self.bluetoothOnly {
            link = .connecting
            ble.startIfPaired()
        } else {
            lan.start()
            if ble.isEnabled { ble.start() }
            connect()
        }
        if ble.isOpen { becameActive(.bluetooth) }
    }

    /// Opens the WebSocket: to the box on the router when Bonjour found it, else to the box's own WiFi.
    private func connect() {
        socket?.close()
        socket = nil
        socketOpen = false
        reconnectAt = nil
        if !ble.isOpen { link = everConnected ? .reconnecting : .connecting }
        let target = lan.box(label: hub.label.isEmpty ? nil : hub.label)
        socketKind = target == nil ? .boxWiFi : .router
        let socket = WebSocketLink(url: target?.url ?? Self.socketURL) { [weak self] event in
            MainActor.assumeIsolated { self?.onLink(event) }
        }
        self.socket = socket
        socket.open()
    }

    private func onLink(_ event: WebSocketLink.Event) {
        switch event {
        case .open:
            socketOpen = true
            becameActive(socketKind)
        case .text(let text):
            lastRx = Date()
            receive(text)
        case .closed(let reason):
            socket = nil
            socketOpen = false
            lastLinkError = reason
            // With Bluetooth up, WiFi is retried slowly in the background of the link.
            reconnectAt = Date().addingTimeInterval(ble.isOpen ? 15 : backoff)
            backoff = min(backoff * 2, 8)
            if ble.isOpen {
                becameActive(.bluetooth)
            } else {
                lostLink()
            }
        }
    }

    /// Which member each slot held last, to notice when the hub puts another box there.
    @ObservationIgnored private var slotLabels: [Int: String] = [:]
    /// The box the states in `boxes` came from.
    @ObservationIgnored private var lastBLEHub: UUID?

    private func onBLE(_ event: BLELink.Event) {
        guard !isDemo else { return }
        switch event {
        case .open:
            if !socketOpen {
                // Nothing of the previous box may show up under the new one.
                if lastBLEHub != ble.rememberedID { resetBoxes() }
                lastBLEHub = ble.rememberedID
                clearInFlight()
                snapshotLate = false
                becameActive(.bluetooth, snapshotFollows: true)
            }
        case .text(let text):
            // Always handled: in the background a stale WiFi socket may still look open.
            if transport == .bluetooth { lastRx = Date() }
            receive(text)
        case .closed(let reason):
            guard !socketOpen else { return }
            lastLinkError = reason
            lostLink()
            reconnectAt = Date()
        }
    }

    private func resetBoxes() {
        boxes = [0: BoxState()]
        current = 0
        slotLabels.removeAll()
        watched.removeAll()
        sensorHistory.removeAll()
    }

    /// Requests and half-received frames of the link that just ended.
    private func clearInFlight() {
        pending.removeAll()
        pendingKeys.removeAll()
        lastStatus.removeAll()
        lastMemberHi.removeAll()
        chunks.removeAll()
        ackToasts.removeAll()
        pendingName = nil
        busyActions.removeAll()
        busyDeadline.removeAll()
    }

    /// `snapshotFollows`: BLELink opens on the box's snapshot and hands it over right after.
    private func becameActive(_ kind: Transport, snapshotFollows: Bool = false) {
        transport = kind
        link = .live
        everConnected = true
        lastLinkError = nil
        lastRx = Date()
        lastPing = Date()
        // The box sends nothing by itself: ask for the snapshot (without sections when cached).
        if snapshotFollows { lastHubHi = Date() } else { sendHi(box: 0) }
        if current > 0 { requestMemberSnapshot(current) }
    }

    private func lostLink() {
        transport = .none
        link = .reconnecting
        busyActions.removeAll()
        busyDeadline.removeAll()
    }

    private func receive(_ text: String) {
        if text.hasPrefix("#") {
            handleChunk(text)
        } else if let msg = JSONText.parse(text) {
            handle(msg, box: 0)
        }
    }

    // MARK: Router and Bluetooth setup

    /// Sends router credentials to the box. Bluetooth only: the link is encrypted (BLE_HANDOFF.md §2).
    @discardableResult
    func joinRouter(ssid: String, password: String) -> Bool {
        guard ble.isOpen else {
            showToast("Connect the box over Bluetooth first")
            return false
        }
        let frame = "{\"t\":\"net\",\"s\":\(JSONText.string(ssid)),\"p\":\(JSONText.string(password))}"
        guard ble.send(frame) else {
            showToast("Network name or password is too long")
            return false
        }
        let id = "0|net"
        busyActions.insert(id)
        busyDeadline[id] = Date().addingTimeInterval(Self.busyTimeout)
        ackToasts[id] = "Saved. The box is joining your WiFi…"
        return true
    }

    /// Gives the linked box its name, or takes it away (nil: back to its letter). The box answers with ack or err.
    @discardableResult
    func rename(_ name: BoxName?) -> Bool {
        guard hub.nameCode != nil else { return false }
        let code = name?.code ?? ""
        if isDemo {
            demoBox?.rename(code)
        } else {
            guard link == .live, transmit("{\"t\":\"name\",\"n\":\(JSONText.string(code))}") else {
                showToast("Not connected")
                return false
            }
        }
        pendingName = code
        let id = "0|name"
        busyActions.insert(id)
        busyDeadline[id] = Date().addingTimeInterval(Self.busyTimeout)
        ackToasts[id] = name.map { "The box is now \($0.full)" } ?? "Name removed"
        return true
    }

    func forgetRouter() {
        act("net.forget", box: 0, busy: true, toast: "The box forgot your WiFi")
    }

    func setBoxWiFi(_ on: Bool) {
        act("ap", on ? 1 : 0, box: 0, busy: true, toast: on ? "Box WiFi is on" : "Box WiFi is off")
    }

    func forgetBluetooth() {
        ble.forget()
        lastBLEHub = nil
        resetBoxes()
        clearInFlight()
    }

    // MARK: Schema cache

    private static func schemaKey(_ ui: String) -> String { "schema.\(ui)" }

    private func cachedUI(box index: Int) -> String? {
        guard let ui = UserDefaults.standard.string(forKey: "schema.last.\(index)"),
              UserDefaults.standard.data(forKey: Self.schemaKey(ui)) != nil else { return nil }
        return ui
    }

    private func sendHi(box index: Int) {
        if index == 0 {
            lastHubHi = Date()
            sendFrame(t: "hi", k: cachedUI(box: 0), box: 0)
        } else {
            requestMemberSnapshot(index)
        }
    }

    /// Full snapshots fill the cache; a snapshot without sections (box saw our `sc`) is completed from it.
    /// `sc` is the box's schema id (BLE_HANDOFF.md §2); older firmware sends none, so nothing is cached.
    private func withCachedSchema(_ msg: JSONObject, box index: Int) -> JSONObject {
        guard let ui = msg.str("sc") else { return msg }
        UserDefaults.standard.set(ui, forKey: "schema.last.\(index)")
        if let sections = msg.arr("sections") {
            if let data = try? JSONSerialization.data(withJSONObject: sections) {
                UserDefaults.standard.set(data, forKey: Self.schemaKey(ui))
            }
            return msg
        }
        guard let data = UserDefaults.standard.data(forKey: Self.schemaKey(ui)),
              let sections = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return msg }
        var full = msg
        full["sections"] = sections
        return full
    }

    private func tick() {
        let now = Date()
        if isDemo {
            demoTick += 1
            let fast = ["TRAIL MODE", "MULTI BOX"].contains(box.mode)
            if fast || demoTick % 2 == 0 { demoBox?.tick(current: current, watched: activeWatches) }
            lastRx = now
        } else if link == .live {
            if now.timeIntervalSince(lastPing) >= Self.pingInterval {
                lastPing = now
                sendFrame(t: "ping", box: 0)
            }
            // Bluetooth has its own supervision timeout; only a silent WebSocket is dropped here.
            if socketOpen, now.timeIntervalSince(lastRx) > Self.deadAfter {
                socket?.close()
                onLink(.closed(reason: "No data from the box for 10 s"))
            }
            // The first "hi" can be lost (box still finishing the pairing, or a snapshot cut off
            // over Bluetooth): ask again instead of staying on "Loading the box…".
            if !hub.hasSnapshot, now.timeIntervalSince(lastHubHi) >= Self.hubHiInterval {
                sendHi(box: 0)
            }
            let late = !hub.hasSnapshot && now.timeIntervalSince(liveSince) >= Self.snapshotLateAfter
            if late != snapshotLate { snapshotLate = late }
            if current > 0, !(boxes[current]?.hasSnapshot ?? false), isOnline(current),
               now.timeIntervalSince(lastMemberHi[current] ?? .distantPast) >= Self.memberHiInterval {
                requestMemberSnapshot(current)
            }
            // Boxes assigned to cameras: ask again when a member's status has gone quiet.
            for index in activeWatches where index != current && isOnline(index) {
                let quiet = now.timeIntervalSince(lastStatus[index] ?? .distantPast) > 3
                if quiet, now.timeIntervalSince(lastMemberHi[index] ?? .distantPast) >= Self.memberHiInterval {
                    requestMemberSnapshot(index)
                }
            }
        }
        if !isDemo, !socketOpen, !Self.bluetoothOnly {
            // A box just showed up on the router: try it now instead of waiting for the backoff.
            if lan.boxes.count != seenLANCount {
                seenLANCount = lan.boxes.count
                if lan.box(label: hub.label.isEmpty ? nil : hub.label) != nil { reconnectAt = now }
            }
            if let at = reconnectAt, now >= at { connect() }
        }

        for (id, entry) in pending where now >= entry.deadline {
            revert(id, previous: entry.previous)
            showToast("Box did not respond")
        }
        for (id, deadline) in busyDeadline where now >= deadline {
            busyDeadline[id] = nil
            busyActions.remove(id)
            ackToasts[id] = nil
            if id == "0|mc.t1" { showToast("The box did not confirm. Check the photos before shooting again.") }
        }
    }

    // MARK: Incoming

    private func handle(_ msg: JSONObject, box index: Int) {
        guard let type = msg.str("t") else { return }
        switch type {
        case "snap":
            var s = boxes[index] ?? BoxState()
            s.applySnapshot(withCachedSchema(msg, box: index))
            boxes[index] = s
            if index == 0 { dropReplacedMembers() }
            if index == 0 { backoff = 1 }
            if index == 0, !isDemo, !s.label.isEmpty { ble.renamed(to: s.shownName) }
            sendFrame(t: "act", k: "tsync", v: Double(Self.localEpoch), box: index)
            if index == 0 { refreshLiveActivity() }
        case "st":
            var s = boxes[index] ?? BoxState()
            s.applyStatus(msg)
            boxes[index] = s
            // Renamed on the box itself.
            if index == 0, !isDemo, !s.label.isEmpty { ble.renamed(to: s.shownName) }
            if index == 0 { dropReplacedMembers() }
            lastStatus[index] = Date()
            recordSample(index, s)
            if index == 0 { refreshLiveActivity() }
        case "cfg":
            guard let k = msg.str("k"), let v = msg.num("v") else { return }
            if pending["\(index)|\(k)"] == nil { boxes[index, default: BoxState()].cfg[k] = v }
        case "ack":
            guard let k = msg.str("k") else { return }
            let id = "\(index)|\(k)"
            clearPending(id)
            if let v = msg.num("v") { boxes[index, default: BoxState()].cfg[k] = v }
            if k == "name", let code = pendingName {
                pendingName = nil
                boxes[index, default: BoxState()].dev["nm"] = code
                if index == 0, !isDemo { ble.renamed(to: state(index).shownName) }
            }
            let wasBusy = busyActions.contains(id)
            busyActions.remove(id)
            busyDeadline[id] = nil
            if let text = msg.str("msg") ?? ackToasts.removeValue(forKey: id) {
                showToast(text)
            } else if wasBusy {
                showToast("Done")
            }
        case "err":
            let k = msg.str("k") ?? ""
            let id = "\(index)|\(k)"
            if let entry = pending[id] { revert(id, previous: entry.previous) }
            busyActions.remove(id)
            busyDeadline[id] = nil
            ackToasts[id] = nil
            if k == "name" { pendingName = nil }
            showToast(msg.str("msg") ?? "Not applied")
        case "bl":
            let n = msg.str("n") ?? "?"
            switch msg.str("r") {
            case "P": showToast("Box \(n) added")
            case "N": showToast("Box \(n) declined")
            case "S": showToast("On box \(n): open CONNECT › Multi Box (older firmware: CONNECT › Phone Link or Setting › Box Link) and stay on that screen, then add again")
            case "J": showToast("Turn on Join hub on box \(n) first")
            default: break
            }
        default:
            break // pong, bh
        }
    }

    /// The hub put another box in a slot: what was stored for that slot belongs to the old one.
    private func dropReplacedMembers() {
        for member in hub.members {
            let slot = member.slot
            let known = slotLabels.updateValue(member.label, forKey: slot)
            guard let known, known != member.label else { continue }
            boxes[slot] = nil
            sensorHistory[slot] = nil
            chunks[slot] = nil
            lastStatus[slot] = nil
            lastMemberHi[slot] = nil
            for id in pending.keys where id.hasPrefix("\(slot)|") { clearPending(id) }
        }
    }

    /// Member frames: `#<slot>|<id>|<idx>|<cnt>|<text piece>`.
    private func handleChunk(_ text: String) {
        let parts = text.dropFirst().split(separator: "|", maxSplits: 4, omittingEmptySubsequences: false)
        guard parts.count == 5, let slot = Int(parts[0]), let idx = Int(parts[2]), let count = Int(parts[3]), count > 0 else { return }
        let id = String(parts[1])
        var buffer = chunks[slot]
        if buffer == nil || buffer?.id != id || buffer?.count != count {
            buffer = (id: id, count: count, pieces: [:])
        }
        buffer?.pieces[idx] = String(parts[4])
        guard let full = buffer, full.pieces.count >= count else {
            chunks[slot] = buffer
            return
        }
        chunks[slot] = nil
        let joined = full.pieces.keys.sorted().compactMap { full.pieces[$0] }.joined()
        if let msg = JSONText.parse(joined) { handle(msg, box: slot) }
    }

    private func recordSample(_ index: Int, _ s: BoxState) {
        guard let d = s.distance else { return }
        let bulb = (s.trail?.int("ss") == 1) || (s.multi?.int("ss") == 3)
        var list = sensorHistory[index] ?? []
        let now = Date()
        list.append(SensorSample(time: now, distance: d, background: s.background, detected: s.detected, bulbOpen: bulb))
        list.removeAll { now.timeIntervalSince($0.time) > 31 }
        sensorHistory[index] = list
    }

    // MARK: Outgoing

    /// Sends one frame. Frames over 200 bytes make the box drop the client, so they are refused here.
    @discardableResult
    private func sendFrame(t: String, k: String? = nil, v: Double? = nil, rev: Int? = nil, box index: Int) -> Bool {
        if isDemo {
            demoBox?.receive(t: t, k: k, v: v, box: index)
            return true
        }
        // Remote and app on the same phone share one pairing: forgetting it would drop the app too.
        // Another phone can be forgotten freely.
        if k == "bt.fp", state(index).remoteSharesApp == true {
            showToast("This phone also runs the app. Turn the phone remote off instead.")
            return false
        }
        guard link == .live, socketOpen || ble.isOpen else {
            showToast("Not connected")
            return false
        }
        var parts = ["\"t\":\(JSONText.string(t))"]
        if let k { parts.append("\"k\":\(JSONText.string(k))") }
        if let v { parts.append("\"v\":\(JSONText.number(v))") }
        if let rev { parts.append("\"r\":\(rev)") }
        if index > 0 { parts.append("\"b\":\(index)") }
        let frame = "{" + parts.joined(separator: ",") + "}"
        guard transmit(frame) else {
            showToast("Not applied")
            return false
        }
        return true
    }

    /// Frames go out on WiFi when its socket is open, otherwise on Bluetooth (≤ 180 bytes there).
    @discardableResult
    private func transmit(_ frame: String) -> Bool {
        if socketOpen, let socket {
            guard frame.utf8.count <= Self.maxFrameBytes else { return false }
            socket.send(frame)
            return true
        }
        return ble.send(frame)
    }

    /// Pessimistic setting change: the row is marked pending and reverts unless an ack arrives in 2 s.
    func set(_ key: String, _ value: Double, box index: Int? = nil) {
        let index = index ?? current
        let id = "\(index)|\(key)"
        let previous = pending[id]?.previous ?? boxes[index]?.cfg[key]
        guard sendFrame(t: "set", k: key, v: value, box: index) else { return }
        boxes[index, default: BoxState()].cfg[key] = value
        pending[id] = (previous, Date().addingTimeInterval(Self.ackTimeout))
        pendingKeys.insert(id)
    }

    /// Runs an action. `busy` shows a spinner until ack/err (25 s safety, or `timeout`); `toast` is shown on ack.
    /// Camera commands (`mc.*`) carry the camera list revision when the box reports one, so a box whose
    /// cameras changed in between refuses them (BLE_HANDOFF.md §9).
    func act(_ key: String, _ value: Double? = nil, box index: Int? = nil, busy: Bool = false,
             timeout: TimeInterval = BoxStore.busyTimeout, toast: String? = nil) {
        let index = index ?? current
        let id = "\(index)|\(key)"
        let rev = index == 0 && key.hasPrefix("mc.") ? hub.st.int("mcRev") : nil
        guard sendFrame(t: "act", k: key, v: value, rev: rev, box: index) else { return }
        if busy {
            busyActions.insert(id)
            busyDeadline[id] = Date().addingTimeInterval(timeout)
        }
        if let toast { ackToasts[id] = toast }
    }

    func open(launch: Int, title: String? = nil, box index: Int? = nil) {
        act("open", Double(launch), box: index)
        if let title { showToast("Opening \(title) on the box") }
    }

    func beep(_ index: Int) {
        act("beep", box: index)
        showToast("Box \(label(of: index)) is beeping")
    }

    func select(box index: Int) {
        guard index != current else { return }
        current = index
        if index == 0 {
            sendFrame(t: "hi", box: 0)
        } else {
            requestMemberSnapshot(index)
        }
    }

    private func requestMemberSnapshot(_ index: Int) {
        lastMemberHi[index] = Date()
        if isDemo {
            demoBox?.receive(t: "hi", k: nil, v: nil, box: index)
            return
        }
        guard link == .live else { return }
        transmit("{\"t\":\"hi\",\"b\":\(index)}")
    }

    private func clearPending(_ id: String) {
        pending[id] = nil
        pendingKeys.remove(id)
    }

    private func revert(_ id: String, previous: Double?) {
        clearPending(id)
        let parts = id.split(separator: "|", maxSplits: 1)
        guard parts.count == 2, let index = Int(parts[0]) else { return }
        boxes[index, default: BoxState()].cfg[String(parts[1])] = previous
    }

    // MARK: Toast

    func showToast(_ text: String) {
        let t = Toast(text: text)
        toast = t
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(2200))
            guard !Task.isCancelled else { return }
            if self?.toast?.id == t.id { self?.toast = nil }
        }
    }
}
