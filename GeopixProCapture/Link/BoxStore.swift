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

    struct Toast: Identifiable, Equatable {
        let id = UUID()
        let text: String
    }

    static let host = "192.168.4.1"
    static let socketURL = URL(string: "ws://192.168.4.1/ws")!

    private static let pingInterval: TimeInterval = 4
    private static let deadAfter: TimeInterval = 10
    private static let ackTimeout: TimeInterval = 2
    private static let busyTimeout: TimeInterval = 25
    private static let memberHiInterval: TimeInterval = 4
    private static let maxFrameBytes = 200

    private(set) var link: LinkState = .connecting
    private(set) var lastLinkError: String?
    private(set) var everConnected = false
    private(set) var boxes: [Int: BoxState] = [0: BoxState()]
    private(set) var current = 0
    private(set) var pendingKeys: Set<String> = []
    private(set) var busyActions: Set<String> = []
    private(set) var sensorHistory: [Int: [SensorSample]] = [:]
    private(set) var isDemo = false
    var toast: Toast?

    @ObservationIgnored private var socket: WebSocketLink?
    @ObservationIgnored private var pending: [String: (previous: Double?, deadline: Date)] = [:]
    @ObservationIgnored private var busyDeadline: [String: Date] = [:]
    @ObservationIgnored private var ackToasts: [String: String] = [:]
    @ObservationIgnored private var chunks: [Int: (id: String, count: Int, pieces: [Int: String])] = [:]
    @ObservationIgnored private var lastRx = Date()
    @ObservationIgnored private var lastPing = Date()
    @ObservationIgnored private var backoff: TimeInterval = 1
    @ObservationIgnored private var reconnectAt: Date?
    @ObservationIgnored private var lastMemberHi: [Int: Date] = [:]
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

    func isPending(_ key: String, box index: Int? = nil) -> Bool {
        pendingKeys.contains("\(index ?? current)|\(key)")
    }

    func isBusy(_ key: String, box index: Int? = nil) -> Bool {
        busyActions.contains("\(index ?? current)|\(key)")
    }

    /// The phone's local wall time sent as if it were UTC (the box stores local time that way).
    static var localEpoch: Int { Int(Date().timeIntervalSince1970) + TimeZone.current.secondsFromGMT() }

    // MARK: Lifecycle

    func start() {
        guard !started else { return }
        started = true
        if ProcessInfo.processInfo.arguments.contains("-demo") {
            startDemo()
        } else {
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
        if link != .live || Date().timeIntervalSince(lastRx) > 3 {
            backoff = 1
            connect()
        }
    }

    func appEnteredBackground() {
        liveActivity.appDidEnterBackground()
    }

    private func refreshLiveActivity() {
        liveActivity.update(from: hub, name: hub.name ?? "Geopix \(label(of: 0))", linkLive: isLive)
    }

    func reconnectNow() {
        guard !isDemo else { return }
        backoff = 1
        connect()
    }

    /// Built-in demo box: the whole app works without hardware (also what App Review sees).
    func startDemo() {
        socket?.close()
        socket = nil
        reconnectAt = nil
        boxes = [0: BoxState()]
        current = 0
        sensorHistory = [:]
        isDemo = true
        link = .live
        everConnected = true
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
        connect()
    }

    private func connect() {
        socket?.close()
        reconnectAt = nil
        link = everConnected ? .reconnecting : .connecting
        let socket = WebSocketLink(url: Self.socketURL) { [weak self] event in
            MainActor.assumeIsolated { self?.onLink(event) }
        }
        self.socket = socket
        socket.open()
    }

    private func onLink(_ event: WebSocketLink.Event) {
        switch event {
        case .open:
            link = .live
            everConnected = true
            lastLinkError = nil
            lastRx = Date()
            lastPing = Date()
            // The box sends nothing by itself: ask for the snapshot.
            sendFrame(t: "hi", box: 0)
            if current > 0 { requestMemberSnapshot(current) }
        case .text(let text):
            lastRx = Date()
            if text.hasPrefix("#") {
                handleChunk(text)
            } else if let msg = JSONText.parse(text) {
                handle(msg, box: 0)
            }
        case .closed(let reason):
            socket = nil
            link = .reconnecting
            lastLinkError = reason
            busyActions.removeAll()
            busyDeadline.removeAll()
            reconnectAt = Date().addingTimeInterval(backoff)
            backoff = min(backoff * 2, 8)
        }
    }

    private func tick() {
        let now = Date()
        if isDemo {
            demoTick += 1
            let fast = ["TRAIL MODE", "MULTI BOX"].contains(box.mode)
            if fast || demoTick % 2 == 0 { demoBox?.tick(current: current) }
            lastRx = now
        } else if link == .live {
            if now.timeIntervalSince(lastPing) >= Self.pingInterval {
                lastPing = now
                sendFrame(t: "ping", box: 0)
            }
            if now.timeIntervalSince(lastRx) > Self.deadAfter {
                socket?.close()
                onLink(.closed(reason: "No data from the box for 10 s"))
            }
            if current > 0, !(boxes[current]?.hasSnapshot ?? false), isOnline(current),
               now.timeIntervalSince(lastMemberHi[current] ?? .distantPast) >= Self.memberHiInterval {
                requestMemberSnapshot(current)
            }
        } else if let at = reconnectAt, now >= at {
            connect()
        }

        for (id, entry) in pending where now >= entry.deadline {
            revert(id, previous: entry.previous)
            showToast("Box did not respond")
        }
        for (id, deadline) in busyDeadline where now >= deadline {
            busyDeadline[id] = nil
            busyActions.remove(id)
            ackToasts[id] = nil
        }
    }

    // MARK: Incoming

    private func handle(_ msg: JSONObject, box index: Int) {
        guard let type = msg.str("t") else { return }
        switch type {
        case "snap":
            var s = boxes[index] ?? BoxState()
            s.applySnapshot(msg)
            boxes[index] = s
            if index == 0 { backoff = 1 }
            sendFrame(t: "act", k: "tsync", v: Double(Self.localEpoch), box: index)
            if index == 0 { refreshLiveActivity() }
        case "st":
            var s = boxes[index] ?? BoxState()
            s.applyStatus(msg)
            boxes[index] = s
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
            showToast(msg.str("msg") ?? "Not applied")
        case "bl":
            let n = msg.str("n") ?? "?"
            switch msg.str("r") {
            case "P": showToast("Box \(n) added")
            case "N": showToast("Box \(n) declined")
            case "S": showToast("On box \(n): open Setting › Phone Link and stay on that screen, then add again")
            case "J": showToast("Turn on Join hub on box \(n) first")
            default: break
            }
        default:
            break // pong, bh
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
    private func sendFrame(t: String, k: String? = nil, v: Double? = nil, box index: Int) -> Bool {
        if isDemo {
            demoBox?.receive(t: t, k: k, v: v, box: index)
            return true
        }
        guard link == .live, let socket else {
            showToast("Not connected")
            return false
        }
        var parts = ["\"t\":\(JSONText.string(t))"]
        if let k { parts.append("\"k\":\(JSONText.string(k))") }
        if let v { parts.append("\"v\":\(JSONText.number(v))") }
        if index > 0 { parts.append("\"b\":\(index)") }
        let frame = "{" + parts.joined(separator: ",") + "}"
        guard frame.utf8.count <= Self.maxFrameBytes else {
            showToast("Not applied")
            return false
        }
        socket.send(frame)
        return true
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

    /// Runs an action. `busy` shows a spinner until ack/err (25 s safety); `toast` is shown on ack.
    func act(_ key: String, _ value: Double? = nil, box index: Int? = nil, busy: Bool = false, toast: String? = nil) {
        let index = index ?? current
        let id = "\(index)|\(key)"
        guard sendFrame(t: "act", k: key, v: value, box: index) else { return }
        if busy {
            busyActions.insert(id)
            busyDeadline[id] = Date().addingTimeInterval(Self.busyTimeout)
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
        guard link == .live, let socket else { return }
        socket.send("{\"t\":\"hi\",\"b\":\(index)}")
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
