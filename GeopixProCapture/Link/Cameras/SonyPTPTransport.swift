import UIKit

/// Sony Alpha over WiFi (PTP/IP, port 15740), written from the public PTP standard and openly
/// documented Sony vendor operations. Experimental: verified per camera model on real hardware.
///
/// Camera setup (a7 IV and similar): Menu › Network › Cnct./Remote Sht. › Remote Shoot Function ›
/// Remote Shooting On, Access Authen. off. Wi-Fi Direct: the phone joins the camera's DIRECT-… WiFi,
/// the camera is 192.168.122.1, no pairing. Wi-Fi Access Point (camera and phone on one router): the
/// phone must be paired once, from the camera's Pairing screen, or the camera answers Init Fail 1.
@MainActor
final class SonyPTPTransport: CameraTransport {
    static let defaultHost = "192.168.122.1"

    static let liveViewHandle: UInt32 = 0xFFFF_C002
    static let shotHandle: UInt32 = 0xFFFF_C001

    private weak var model: CameraModel?
    private let host: String
    private let client: PTPChannel
    private(set) lazy var cardReader = PTPCardReader(client, model: model, sony: true)
    private var runTask: Task<Void, Never>?
    private var props: [UInt16: SonyProp] = [:]
    private var nudgeRemainder = 0.0
    private var pendingSteps = 0
    private var ring = FocusRingQueue()
    private var focusRunning = false

    init(host: String, model: CameraModel) {
        self.host = host.isEmpty ? Self.defaultHost : host
        self.model = model
        client = .ip(PTPIPClient())
    }

    /// Over the USB-C cable (ImageCaptureCore) instead of WiFi.
    init(usbDevice: PTPUSBClient, model: CameraModel) {
        host = CameraEntry.usbHost
        self.model = model
        client = .usb(usbDevice)
    }

    private lazy var clockPort = SonyClock.port(client)
    private var pace = LiveViewPace()
    /// Read the settings again at this time (a new file format brings its own list of qualities).
    private var propsDue: Date?
    private var lastJPEG: Data?
    /// WiFi only: the camera's own live-view connection.
    private var feed: SonyLiveFeed?
    /// The camera answers "only what changed" (0x9209 with 1); nil = not asked yet.
    private var deltas: Bool?
    private var propsRead: Task<Bool, Never>?
    private var lastFullRead = Date.distantPast
    private var lastRead = Date.distantPast

    /// One fetch at a time: the app's own shutter and the props poll can both start one.
    private var fetching = false

    // MARK: Lifecycle

    func start() {
        runTask = Task { [weak self] in await self?.run() }
    }

    func stop() {
        runTask?.cancel()
        runTask = nil
        feed?.stop()
        feed = nil
        let client = client
        Task { await client.close() }
    }

    private func run() async {
        do {
            let name: String
            var id: String?
            switch client {
            case .ip(let ip):
                try await ip.connect(host: host, name: "Geopix " + UIDevice.current.name.prefix(20))
                name = await ip.cameraName
                id = await ip.cameraID
            case .usb(let cable):
                try await cable.open()
                name = await cable.cameraName
            }
            let fullName = name.isEmpty ? "Sony" : (name.hasPrefix("Sony") ? name : "Sony \(name)")
            guard !Task.isCancelled, model?.accepts(name: fullName, id: id) == true else { return }
            try await handshake()
            model?.connection = .connected
            await readProps(full: true)
            openFeed()
            while !Task.isCancelled {
                let streaming = feed?.tick(wanted: cardReader.sharesLink(watched: (model?.viewers ?? 0) > 0)) ?? false
                // With the stream running nothing else would notice that the session ended.
                if case .ip(let ip) = client, await !ip.isOpen { throw PTPError.closed }
                if cardReader.holdsLiveView() {
                    try await Task.sleep(for: .milliseconds(60))
                    continue
                }
                var pause = 0.02
                if !streaming {
                    let asked = Date()
                    let fresh = try await liveFrame()
                    pause = LiveViewPace.pause(reply: Date().timeIntervalSince(asked), fresh: fresh)
                }
                await syncProps()
                // Only once pictures come: a camera that breaks the link over its clock is then linked again.
                if model?.isLive == true, (props[SonyPropCode.objectInMemory]?.current ?? 0) <= 0x8000 {
                    await CameraClock.tick(model, key: "sony \(model?.cameraName ?? "") \(host)", port: clockPort)
                }
                if pause > 0 { try? await Task.sleep(for: .seconds(pause)) }
            }
        } catch {
            guard !Task.isCancelled else { return }
            CameraLog.add("Sony failed: \(error.localizedDescription)")
            model?.connectionFailed(Self.message(for: error, host: host))
        }
    }

    /// What the user can do about it. A refusal on a router nearly always means the phone is not paired yet.
    static func message(for error: Error, host: String) -> String {
        guard case PTPError.initFailed(1) = error, host != defaultHost else { return error.localizedDescription }
        return "Pair this phone once. Camera menu: Network › Remote Shoot Function › Pairing. "
            + "Keep that screen open, tap Reconnect here, then choose OK on the camera. Access Authen. must be off."
    }

    /// Sony's "SDIO" connect sequence: phase 1, phase 2, ask for the extended device info, phase 3.
    private func handshake() async throws {
        _ = try await client.transaction(SonyOp.sdioConnect, params: [1, 0, 0], name: "SDIOConnect 1")
        _ = try await client.transaction(SonyOp.sdioConnect, params: [2, 0, 0], name: "SDIOConnect 2")
        var info = try await client.transaction(SonyOp.getExtDeviceInfo, params: [300], name: "GetExtDeviceInfo")
        if !info.ok { info = try await client.transaction(SonyOp.getExtDeviceInfo, params: [200], name: "GetExtDeviceInfo") }
        _ = try await client.transaction(SonyOp.sdioConnect, params: [3, 0, 0], name: "SDIOConnect 3")
    }

    // MARK: Live view

    private func openFeed() {
        guard case .ip = client, !Task.isCancelled else { return }
        let named = props[SonyPropCode.liveViewURL]?.text
        let address = named.flatMap(SonyLiveStream.address)
        CameraLog.add("Live stream address: " + (address.map { "port \($0.port)" } ?? "not named, trying the usual one"))
        let host = host
        feed = SonyLiveFeed(open: { show in
            try await SonyLiveStream.run(host: host, address: address ?? SonyLiveStream.usual, show: show)
        }, show: { [weak self] in self?.showStreamed($0) })
    }

    private func showStreamed(_ jpeg: Data) {
        guard jpeg != lastJPEG else {
            model?.repeatedFrame()
            return
        }
        lastJPEG = jpeg
        model?.showJPEG(jpeg)
    }

    /// A timeout or a closed socket ends the session (a late answer would put every later reply out
    /// of step); the camera model then reopens it. A "busy" answer just skips this frame.
    /// Returns whether the camera had a new picture.
    private func liveFrame() async throws -> Bool {
        let asked = Date()
        let r: PTPIPClient.Response
        do {
            r = try await client.transaction(PTPIP.Op.getObject, params: [Self.liveViewHandle], name: "LiveView", timeout: 4)
        } catch let error as PTPError {
            switch error {
            case .timeout, .closed: throw error
            default: return false
            }
        } catch {
            return false
        }
        guard r.ok, let jpeg = SonyPTP.liveViewJPEG(r.data) else { return false }
        let fresh = jpeg != lastJPEG
        if let line = pace.add(reply: Date().timeIntervalSince(asked), bytes: jpeg.count, fresh: fresh, at: Date()) {
            CameraLog.add(line)
        }
        guard fresh else {
            model?.repeatedFrame()
            return false
        }
        lastJPEG = jpeg
        model?.showJPEG(jpeg)
        return true
    }

    // MARK: Settings

    /// Reads what the camera announced as changed; cameras that announce nothing are asked every 2 s.
    /// Everything is read again now and then, in case an announcement got lost.
    private func syncProps() async {
        var change = (changed: false, announces: false)
        if case .ip(let ip) = client, Date().timeIntervalSince(lastRead) > Self.settle { change = await ip.takeChange() }
        let now = Date()
        let due = propsDue.map { now >= $0 } ?? false
        guard due || SonyPTPTransport.shouldRead(changed: change.changed, announces: change.announces,
                                                 sinceRead: now.timeIntervalSince(lastRead)) else { return }
        propsDue = nil
        await readProps(full: due || now.timeIntervalSince(lastFullRead) > 10)
        // Shots fired by the box (Bluetooth or cable) also wait in the camera: fetch them too.
        if (props[SonyPropCode.objectInMemory]?.current ?? 0) > 0x8000 { await fetchNewShots() }
    }

    /// Several changes in a row are read together.
    nonisolated static let settle = 0.15

    nonisolated static func shouldRead(changed: Bool, announces: Bool, sinceRead: Double) -> Bool {
        changed || sinceRead > (announces ? 10 : 2)
    }

    /// One read at a time, applied in the order the camera answered: a late full list must not undo a
    /// newer change.
    @discardableResult
    private func readProps(full: Bool) async -> Bool {
        let before = propsRead
        let read = Task { [weak self] in
            _ = await before?.value
            return await self?.readPropsNow(full: full) ?? false
        }
        propsRead = read
        return await read.value
    }

    private var cinemaListed = false

    private func readPropsNow(full: Bool) async -> Bool {
        var usesDeltas = false
        if case .ip = client { usesDeltas = !full && deltas != false }
        lastRead = Date()
        if usesDeltas {
            guard let r = try? await client.transaction(SonyOp.getAllExtDevicePropInfo, params: [1], name: "ChangedProps", timeout: 5)
            else { return false }
            if r.ok, let part = SonyPTP.changedProps(r.data) {
                if deltas == nil { CameraLog.add("Sony sends changed settings only: \(part.count) of \(props.count)") }
                deltas = true
                let news = part.filter { props[$0.key] != $0.value }
                props.merge(news) { $1 }
                if !news.isEmpty { applyProps(Set(news.keys)) }
                return true
            }
            CameraLog.add("Sony cannot send changed settings only")
            deltas = false
        }
        // The 0 matters: without it the a7 IV repeats the last question's "only what changed".
        var everything: [UInt32] = []
        if case .ip = client { everything = [0] }
        guard let r = try? await client.transaction(SonyOp.getAllExtDevicePropInfo, params: everything, name: "GetAllProps", timeout: 5),
              r.ok else { return false }
        lastFullRead = Date()
        // Some bodies list over 360 properties: parsed off the main thread so the picture keeps moving.
        let all = await Task.detached(priority: .userInitiated) { SonyPTP.parseAllProps(r.data) }.value
        guard !all.isEmpty else { return false }
        props = SonyPTP.updated(props, with: all)
        let known = CameraModel.Setting.allCases.filter { SonyPTP.code(for: $0).map { props[$0] != nil } ?? false }
        CameraLog.step("Sony props", "\(props.count) parsed from \(r.data.count) bytes; settings found: "
                       + known.map(\.rawValue).joined(separator: " "))
        listCinemaProps()
        applyProps(Set(all.keys))
        return true
    }

    /// Once for a Cinema Line body (FX30): what it reports, to find how it switches Cine EI and Log Shooting.
    private func listCinemaProps() {
        guard !cinemaListed, model?.cameraName.uppercased().contains("ILME") == true else { return }
        cinemaListed = true
        let lines = props.values.filter { $0.code >= 0xD000 }.sorted { $0.code < $1.code }.map { p -> String in
            let list = p.enumeration.prefix(8).map { String($0, radix: 16) }.joined(separator: " ")
            return String(p.code, radix: 16) + "=" + String(p.current, radix: 16) + (list.isEmpty ? "" : "[\(list)]") + (p.writable ? "w" : "")
        }
        for start in stride(from: 0, to: lines.count, by: 20) {
            CameraLog.add("Cinema props " + lines[start..<min(start + 20, lines.count)].joined(separator: " "))
        }
    }

    /// Shows what changed; the rest is left alone, so the screen is not redrawn for nothing.
    private func applyProps(_ news: Set<UInt16>) {
        guard let model else { return }
        for setting in CameraModel.Setting.allCases {
            guard let code = SonyPTP.code(for: setting), news.contains(code), let p = props[code] else { continue }
            var ability = p.enumeration.compactMap { SonyPTP.format(setting, $0) }
            // While the dial decides, the camera may list only its own mode: the app can take over.
            if setting == .mode, props[SonyPropCode.priority] != nil { ability = SonyPTP.programs.map(\.1) }
            if setting == .drive || setting == .mode, news.count > 100 {
                CameraLog.add("Sony \(setting.rawValue): \(String(p.current, radix: 16)) of [" + p.enumeration.map { String($0, radix: 16) }.joined(separator: " ")
                              + "], \(p.writable ? "can" : "can't") be set")
            }
            model.applyRemote(setting, value: SonyPTP.format(setting, p.current), ability: ability.isEmpty ? nil : ability)
        }
        if news.contains(SonyPropCode.exposureProgram), let program = props[SonyPropCode.exposureProgram]?.current {
            // Movie exposure modes are 0x8050…0x8059 (dial on the movie position). In Photo the
            // MOVIE button (REC below) still records on the supported bodies, so the dial need not
            // move: only report movie, never "turn the dial".
            model.cameraInMovieMode = (0x8050...0x805F).contains(program & 0xFFFF) ? true : nil
        }
        if CameraModel.MovieSetting.allCases.contains(where: { news.contains(SonyMovie.code($0)) }) {
            let movie = SonyMovie.read(props)
            if news.contains(SonyPropCode.exposureIndex), let p = props[SonyPropCode.exposureIndex] {
                CameraLog.add("Sony Cine EI: \(p.current) of \(p.enumeration), \(p.writable ? "can" : "can't") be set")
            }
            model.applyMovie(values: movie.values, options: movie.options)
        }
        if let state = props[SonyPropCode.movieRecState]?.current {
            model.applyRecording(state == 1 || state == 3, failed: state == 2)
        }
        if news.contains(SonyPropCode.liveViewQuality) {
            let quality = props[SonyPropCode.liveViewQuality]
            model.smoothLiveView = quality.flatMap { $0.writable && Set([1, 2]).isSubset(of: $0.enumeration) ? $0.current == 1 : nil }
        }
        if news.contains(SonyPropCode.focusMode), let fm = props[SonyPropCode.focusMode]?.current {
            model.focusMode = fm == 1 ? .mf : (fm == 0x8004 ? .afc : .afs)
        }
    }

    func set(_ setting: CameraModel.Setting, value: String) {
        guard let code = SonyPTP.code(for: setting), let raw = SonyPTP.raw(setting, value, in: props[code]) else { return }
        let type = props[code]?.dataType ?? SonyPTP.defaultType(for: setting)
        let payload = SonyPTP.encode(raw, type: type)
        let client = client
        // The mode dial wins until the camera gives the app priority. It lasts until the link ends.
        let priority = setting == .mode ? props[SonyPropCode.priority].flatMap { $0.current == 0 ? $0 : nil } : nil
        propsDue = Date().addingTimeInterval(priority == nil ? 0.6 : 1.5) // shows the camera's value again if it refused
        Task { [weak self] in
            if let priority {
                let r = try? await client.transaction(SonyOp.setExtDevicePropValue, params: [UInt32(SonyPropCode.priority)],
                                                      dataOut: SonyPTP.encode(1, type: priority.dataType), name: "Priority")
                CameraLog.add("Sony: app instead of the mode dial, \(r?.ok == true ? "accepted" : "refused")")
                try? await Task.sleep(for: .milliseconds(300))
            }
            let r = try? await client.transaction(SonyOp.setExtDevicePropValue, params: [UInt32(code)], dataOut: payload, name: "SetProp")
            if setting == .iso || setting == .shutter, r?.ok != true {
                CameraLog.add("Sony \(setting.rawValue) \(value) \(r.map { "refused (0x" + String($0.code, radix: 16) + ")" } ?? "got no answer")")
            }
            if setting == .mode {
                CameraLog.add("Sony mode \(value) (\(String(raw, radix: 16))): \(r?.ok == true ? "accepted" : "refused")")
                self?.propsDue = Date().addingTimeInterval(0.6)
            }
        }
    }

    func setMovie(_ setting: CameraModel.MovieSetting, value: String) {
        let code = SonyMovie.code(setting)
        guard let prop = props[code], let raw = SonyMovie.raw(setting, value, in: prop) else { return }
        let payload = SonyPTP.encode(raw, type: prop.dataType)
        let client = client
        Task { [weak self] in
            let r = try? await client.transaction(SonyOp.setExtDevicePropValue, params: [UInt32(code)], dataOut: payload, name: "Movie \(setting.rawValue)")
            if r?.ok != true { self?.model?.touchAFHint = "The camera refused \(value)." }
            self?.propsDue = Date().addingTimeInterval(0.4)
        }
    }

    func setSmoothLiveView(_ on: Bool) {
        let payload = SonyPTP.encode(on ? 1 : 2, type: props[SonyPropCode.liveViewQuality]?.dataType ?? 0x0002)
        let client = client
        Task {
            _ = try? await client.transaction(SonyOp.setExtDevicePropValue, params: [UInt32(SonyPropCode.liveViewQuality)],
                                              dataOut: payload, name: "LiveViewQuality")
        }
    }

    func setFocusMode(_ mode: CameraModel.FocusMode) {
        let raw: Int64 = mode == .mf ? 1 : (mode == .afc ? 0x8004 : 2)
        let client = client
        Task {
            _ = try? await client.transaction(SonyOp.setExtDevicePropValue, params: [UInt32(SonyPropCode.focusMode)],
                                              dataOut: SonyPTP.encode(raw, type: 0x0004), name: "FocusMode")
        }
        propsDue = Date().addingTimeInterval(0.6)
    }

    // MARK: Focus

    func focusStep(_ step: CameraModel.FocusStep) {
        queueFocus(step.delta < 0 ? -step.weight : step.weight)
    }

    func focusNudge(_ delta: Double) {
        nudgeRemainder += delta / CanonCCAPITransport.nudgePerFineStep
        let whole = Int(nudgeRemainder.rounded(.towardZero))
        guard whole != 0 else { return }
        nudgeRemainder -= Double(whole)
        ring.add(whole)
        runFocus()
    }

    func focusNudgeEnded() {
        nudgeRemainder = 0
        ring.release()
    }

    func focusMove(steps: Int) { queueFocus(steps) }

    /// Fine steps are sent as NearFar values of at most ±7 per command, one command at a time.
    private func queueFocus(_ steps: Int) {
        pendingSteps = max(-140, min(140, pendingSteps + steps))
        runFocus()
    }

    private func runFocus() {
        guard !focusRunning else { return }
        focusRunning = true
        Task { [weak self] in
            while let self, self.pendingSteps != 0 || self.ring.pending != 0 {
                let fromRing = self.ring.pending != 0
                let chunk = fromRing ? self.ring.take() : max(-7, min(7, self.pendingSteps))
                if !fromRing { self.pendingSteps -= chunk }
                let r = try? await self.client.transaction(SonyOp.controlDevice, params: [UInt32(SonyPropCode.nearFar)],
                                                       dataOut: SonyPTP.encode(Int64(chunk), type: 0x0003), name: "NearFar")
                // Buttons and marks count their own steps.
                if fromRing, r?.ok == true { self.model?.focusSteps += chunk }
            }
            self?.focusRunning = false
        }
    }

    // MARK: Star Focus

    func focusDrive(strength: Int, count: Int) async {
        let value = SonyPTP.encode(Int64(count < 0 ? -strength : strength), type: 0x0003)
        for _ in 0..<abs(count) {
            guard !Task.isCancelled else { return }
            _ = try? await client.transaction(SonyOp.controlDevice, params: [UInt32(SonyPropCode.nearFar)], dataOut: value, name: "NearFar")
            try? await Task.sleep(for: .milliseconds(40))
        }
    }

    func magnify(at point: CGPoint?) async -> Bool {
        guard let prop = props[SonyPropCode.focusMagnifier],
              let value = SonyMagnifier.value(at: point, offered: prop.enumeration) else { return false }
        let r = try? await client.transaction(SonyOp.setExtDevicePropValue, params: [UInt32(SonyPropCode.focusMagnifier)],
                                              dataOut: SonyPTP.encode(value, type: prop.dataType), name: "FocusMagnifier")
        CameraLog.add("Sony magnifier \(SonyMagnifier.ratio(value)) of \(prop.enumeration.map(SonyMagnifier.ratio)): \(r?.ok == true ? "OK" : "refused")")
        return r?.ok == true
    }

    // MARK: Touch AF

    func moveAFFrame(to point: CGPoint, thenFocus: Bool) {
        if let area = props[SonyPropCode.focusArea]?.current, TouchAF.sonyFixedAreas.contains(area) {
            model?.touchAFHint = "Set Focus Area to Flexible Spot, Zone or Tracking on the camera to move the AF frame from here."
            return
        }
        let value = TouchAF.sonyValue(point)
        let client = client
        Task {
            _ = try? await client.transaction(SonyOp.controlDevice, params: [UInt32(SonyPropCode.afAreaPosition)],
                                              dataOut: SonyPTP.encode(Int64(value), type: 0x0006), name: "AFAreaPosition")
            guard thenFocus else { return }
            try? await Self.button(client, SonyPropCode.halfPress, down: true)
            try? await Task.sleep(for: .milliseconds(600))
            try? await Self.button(client, SonyPropCode.halfPress, down: false)
        }
    }

    // MARK: Shutter

    func halfPress() {
        let client = client
        Task {
            try? await Self.button(client, SonyPropCode.halfPress, down: true)
            try? await Task.sleep(for: .milliseconds(600))
            try? await Self.button(client, SonyPropCode.halfPress, down: false)
        }
    }

    func shoot(autofocus: Bool) {
        let client = client
        Task { [weak self] in
            try? await Self.button(client, SonyPropCode.halfPress, down: true)
            if autofocus { await self?.waitForFocus() }
            try? await Self.button(client, SonyPropCode.shutter, down: true)
            try? await Task.sleep(for: .milliseconds(120))
            try? await Self.button(client, SonyPropCode.shutter, down: false)
            try? await Self.button(client, SonyPropCode.halfPress, down: false)
            await self?.fetchNewShots()
        }
    }

    /// Shoot as soon as the camera says it is in focus (or that it cannot focus). A camera that does
    /// not say, or takes too long, is shot anyway.
    private func waitForFocus() async {
        guard props[SonyPropCode.focusFound] != nil else {
            try? await Task.sleep(for: .milliseconds(350))
            return
        }
        let start = Date()
        while Date().timeIntervalSince(start) < Self.focusSeconds {
            try? await Task.sleep(for: .milliseconds(40))
            guard await readProps(full: false) else { return }
            if let state = props[SonyPropCode.focusFound]?.current, Self.focusSettled(state) {
                CameraLog.step("Sony AF", "\(state) after \(Int(Date().timeIntervalSince(start) * 1000)) ms")
                return
            }
        }
    }

    nonisolated static let focusSeconds = 0.8

    /// 0xD213: 1 = idle, 2 = in focus (AF-S), 3 = cannot focus, 5 = searching, 6 = in focus (AF-C).
    nonisolated static func focusSettled(_ state: Int64) -> Bool { [2, 3, 6].contains(state) }

    // MARK: Photos

    /// With Still Img. Save Dest. set to "PC+Camera" the body keeps each new shot for the remote:
    /// property 0xD215 goes above 0x8000 while images wait, and object 0xFFFFC001 is the oldest one
    /// (as libgphoto2 does it). Only JPEG results are shown; a RAW-only shot is skipped.
    private func fetchNewShots() async {
        guard !fetching else { return }
        fetching = true
        model?.beginTransfer()
        defer {
            fetching = false
            model?.endTransfer()
        }
        var got = 0
        var rawOnly = 0
        for _ in 0..<24 where !Task.isCancelled && got < 5 {
            // Always the full list here: asking for a shot that is not there can upset the camera.
            guard await readProps(full: true) else { return }
            let waiting = props[SonyPropCode.objectInMemory]?.current ?? 0
            if waiting > 0x8000 {
                // Read the object's format and size first: a big RAW needs more time than a JPEG, and a
                // timed-out read leaves the stream out of step, so never ask again after a timeout.
                let info = try? await client.transaction(PTPIP.Op.getObjectInfo, params: [Self.shotHandle], name: "ShotInfo", timeout: 5)
                let parsed = info.flatMap { $0.ok ? SonyPTP.objectInfo($0.data) : nil }
                if let parsed { CameraLog.step("Sony shot", "format 0x\(String(parsed.format, radix: 16)), \(parsed.size / 1024) KB") }
                let wait = Self.shotTimeout(bytes: parsed?.size ?? 0)
                let obj: PTPIPClient.Response
                do {
                    obj = try await client.transaction(PTPIP.Op.getObject, params: [Self.shotHandle], name: "GetShot", timeout: wait)
                } catch {
                    CameraLog.add("Sony shot download stopped: \(error.localizedDescription)")
                    if parsed?.isJPEG == false { model?.receivedRawOnly() }
                    return
                }
                guard obj.ok else { return }
                if obj.data.le16(at: 0) == 0xD8FF {
                    got += 1
                    model?.received(photo: obj.data, name: CameraModel.shotFileName())
                } else {
                    CameraLog.step("Sony shot", "\(obj.data.count) bytes, not a JPEG (RAW?): skipped")
                    rawOnly += 1
                }
                continue
            }
            if got > 0 { return }
            if rawOnly > 0 {
                model?.receivedRawOnly()
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    /// Time allowed to download one shot: 20 s, plus 2 s per MB past the first 4 MB (slow Wi-Fi).
    nonisolated static func shotTimeout(bytes: UInt32) -> Double {
        let mb = Double(bytes) / 1_000_000
        return 20 + max(0, mb - 4) * 2
    }

    func record(_ start: Bool) {
        let client = client
        Task {
            // The REC button toggles: one press starts, the next stops.
            try? await Self.button(client, SonyPropCode.movieRec, down: true)
            try? await Task.sleep(for: .milliseconds(150))
            try? await Self.button(client, SonyPropCode.movieRec, down: false)
        }
        propsDue = Date().addingTimeInterval(3.5) // did it really start or stop?
    }

    private nonisolated static func button(_ client: PTPChannel, _ code: UInt16, down: Bool) async throws {
        _ = try await client.transaction(SonyOp.controlDevice, params: [UInt32(code)],
                                         dataOut: SonyPTP.encode(down ? 2 : 1, type: 0x0004), name: "Button")
    }
}

// MARK: - Sony codes

enum SonyOp {
    static let sdioConnect: UInt16 = 0x9201
    static let getExtDeviceInfo: UInt16 = 0x9202
    static let setExtDevicePropValue: UInt16 = 0x9205
    static let controlDevice: UInt16 = 0x9207
    static let getAllExtDevicePropInfo: UInt16 = 0x9209
}

enum SonyPropCode {
    static let whiteBalance: UInt16 = 0x5005
    static let fNumber: UInt16 = 0x5007
    static let focusMode: UInt16 = 0x500A
    static let exposureProgram: UInt16 = 0x500E
    static let exposureBias: UInt16 = 0x5010
    static let shutterSpeed: UInt16 = 0xD20D
    static let iso: UInt16 = 0xD21E
    static let halfPress: UInt16 = 0xD2C1   // S1: 2 = down, 1 = up
    static let shutter: UInt16 = 0xD2C2     // S2: 2 = down, 1 = up
    static let priority: UInt16 = 0xD25A       // who decides the mode: 0 = the camera's dial, 1 = the app
    static let nearFar: UInt16 = 0xD2D1     // MF drive, signed steps (negative = near)
    static let objectInMemory: UInt16 = 0xD215 // > 0x8000 while shots wait for the remote
    static let driveMode: UInt16 = 0x5013      // still capture mode (single, continuous, timer)
    static let movieRec: UInt16 = 0xD2C8       // movie REC button: 2 = down, 1 = up
    static let focusArea: UInt16 = 0xD22C      // Wide, Zone, Center, Flexible Spot S/M/L, …
    static let focusFound: UInt16 = 0xD213     // focus state, see SonyPTPTransport.focusSettled
    static let focusMagnifier: UInt16 = 0xD254 // u64: ratio × 10 << 32 | x << 16 | y, on the 640 × 480 grid
    static let liveViewURL: UInt16 = 0xD278    // text: address of the live-view stream
    static let liveViewQuality: UInt16 = 0xD26A // 1 = low (smaller pictures), 2 = high
    static let afAreaPosition: UInt16 = 0xD2DC // touch AF: x << 16 | y on a 640 × 480 grid
}

// MARK: - Sony property data

struct SonyProp: Equatable {
    let code: UInt16
    let dataType: UInt16
    let current: Int64
    let enumeration: [Int64]
    /// The camera accepts a new value right now (get/set and enabled flags of the descriptor).
    var writable = false
    /// Value of a text property.
    var text: String?
}

/// The focus magnifier's value: how much, and where.
enum SonyMagnifier {
    static func ratio(_ value: Int64) -> Double { Double(value >> 32) / 10 }

    /// The strongest magnification on offer at a unit point, or the "off" value for nil.
    static func value(at point: CGPoint?, offered: [Int64]) -> Int64? {
        let ratios = offered.map { $0 >> 32 }
        guard let point else { return ratios.contains(0) ? 0 : ratios.min().map { $0 << 32 } }
        guard let most = ratios.max(), most > 10 else { return nil }
        return most << 32 | Int64(TouchAF.sonyValue(point))
    }
}

/// Live-view timing: how long to wait before asking for the next picture, and a log line that tells
/// a slow WiFi or camera (long replies) from a slow app.
struct LiveViewPace {
    /// Never ask faster than this: Sony live view is at most about 30 pictures a second.
    static let frame = 1.0 / 30
    /// No new picture yet: ask again soon without flooding the camera.
    static let retry = 0.012

    static func pause(reply: Double, fresh: Bool) -> Double {
        fresh ? max(0, frame - reply) : max(retry, frame / 2 - reply)
    }

    private var started: Date?
    private var replies = 0.0
    private var bytes = 0
    private var asked = 0
    private var fresh = 0
    /// Seconds between log lines: often at first, then once a minute.
    private var window = 5.0

    /// Adds one answer; returns a log line when the window is full.
    mutating func add(reply: Double, bytes n: Int, fresh isFresh: Bool, at now: Date) -> String? {
        guard let from = started else {
            started = now
            return nil
        }
        asked += 1
        replies += reply
        bytes += n
        if isFresh { fresh += 1 }
        let elapsed = now.timeIntervalSince(from)
        guard elapsed >= window else { return nil }
        let line = String(format: "Live view: %.1f new pictures/s, %.1f requests/s, reply %.0f ms, %d KB each",
                          Double(fresh) / elapsed, Double(asked) / elapsed, replies / Double(asked) * 1000, bytes / asked / 1024)
        (started, replies, bytes, asked, fresh) = (now, 0, 0, 0, 0)
        window = 60
        return line
    }
}

/// Pure helpers (unit-tested): property list parsing and value formatting.
enum SonyPTP {
    /// Size of an integer PTP data type, nil for strings/arrays.
    static func size(of type: UInt16) -> Int? {
        switch type {
        case 0x0001, 0x0002: return 1
        case 0x0003, 0x0004: return 2
        case 0x0005, 0x0006: return 4
        case 0x0007, 0x0008: return 8
        default: return nil
        }
    }

    static func readValue(_ d: Data, _ o: inout Int, type: UInt16) -> Int64? {
        if let n = size(of: type) {
            guard o + n <= d.count else { return nil }
            let signed = type % 2 == 1
            var v: Int64
            switch n {
            case 1: v = signed ? Int64(Int8(bitPattern: d[d.startIndex + o])) : Int64(d[d.startIndex + o])
            case 2: let u = d.le(UInt16.self, at: o)!; v = signed ? Int64(Int16(bitPattern: u)) : Int64(u)
            case 4: let u = d.le(UInt32.self, at: o)!; v = signed ? Int64(Int32(bitPattern: u)) : Int64(u)
            default: v = Int64(bitPattern: d.le(UInt64.self, at: o)!)
            }
            o += n
            return v
        }
        if type == 0xFFFF { // string: u8 length in UTF-16 units, then the units
            guard o < d.count else { return nil }
            let n = Int(d[d.startIndex + o])
            o += 1 + n * 2
            return o <= d.count ? 0 : nil
        }
        if type & 0x4000 != 0, let n = size(of: type & 0x0FFF) { // array: u32 count, then elements
            guard let c = d.le32(at: o) else { return nil }
            o += 4 + Int(c) * n
            return o <= d.count ? 0 : nil
        }
        return nil
    }

    static func plausible(_ d: Data, at o: Int) -> Bool {
        guard let code = d.le16(at: o), let type = d.le16(at: o + 2) else { return false }
        let codeOK = (0x5000...0x5FFF).contains(code) || (0xD000...0xEFFF).contains(code)
        let typeOK = size(of: type) != nil || type == 0xFFFF || (type & 0x4000 != 0 && size(of: type & 0x0FFF) != nil)
        return codeOK && typeOK
    }

    /// Reply of GetAllExtDevicePropInfo (0x9209): u64 count, then Sony property descriptors.
    /// Newer bodies append a second enumeration list; it is detected by checking that the next
    /// descriptor starts where expected.
    /// PTP ObjectInfo: format code at byte 4, compressed size at byte 8.
    struct ObjectInfo: Equatable {
        let format: UInt16
        let size: UInt32
        var isJPEG: Bool { format == 0x3801 }
    }

    static func objectInfo(_ d: Data) -> ObjectInfo? {
        guard let format = d.le16(at: 4), let size = d.le32(at: 8) else { return nil }
        return ObjectInfo(format: format, size: size)
    }

    /// "Only what changed" (0x9209 with 1): empty is a valid answer; nil = not such a list.
    static func changedProps(_ d: Data) -> [UInt16: SonyProp]? {
        guard let count = d.le(UInt64.self, at: 0), count <= 1000 else { return nil }
        let part = parseAllProps(d)
        return part.count == Int(count) ? part : nil
    }

    /// A list far shorter than the known one is a partial answer: it adds to what is known instead of
    /// replacing it, or settings and the focus state would be forgotten.
    static func updated(_ known: [UInt16: SonyProp], with list: [UInt16: SonyProp]) -> [UInt16: SonyProp] {
        list.count * 2 < known.count ? known.merging(list) { $1 } : list
    }

    static func readText(_ d: Data, at o: Int) -> String? {
        guard o >= 0, o < d.count else { return nil }
        let n = Int(d[d.startIndex + o])
        guard o + 1 + n * 2 <= d.count else { return nil }
        let units = (0..<n).compactMap { d.le16(at: o + 1 + 2 * $0) }
        return String(decoding: units.prefix { $0 != 0 }, as: UTF16.self)
    }

    static func parseAllProps(_ d: Data) -> [UInt16: SonyProp] {
        guard let count = d.le(UInt64.self, at: 0) else { return [:] }
        var out: [UInt16: SonyProp] = [:]
        var o = 8
        for i in 0..<min(Int(count), 1000) {
            guard let code = d.le16(at: o), let type = d.le16(at: o + 2) else { break }
            guard o + 6 <= d.count else { break }
            let writable = d[d.startIndex + o + 4] == 1 && d[d.startIndex + o + 5] == 1
            o += 6 // code, type, get/set, enabled
            guard readValue(d, &o, type: type) != nil else { break }
            let text = type == 0xFFFF ? readText(d, at: o) : nil
            guard let current = readValue(d, &o, type: type), o < d.count else { break }
            let form = d[d.startIndex + o]
            o += 1
            var values: [Int64] = []
            if form == 1 {
                for _ in 0..<3 { guard readValue(d, &o, type: type) != nil else { return out } }
            } else if form == 2 {
                guard let n = d.le16(at: o) else { break }
                o += 2
                for _ in 0..<n { guard let v = readValue(d, &o, type: type) else { return out }; values.append(v) }
                let last = i == Int(count) - 1
                if !last, !plausible(d, at: o), let n2 = d.le16(at: o) {
                    var o2 = o + 2
                    var ok = true
                    for _ in 0..<n2 { if readValue(d, &o2, type: type) == nil { ok = false; break } }
                    if ok, plausible(d, at: o2) { o = o2 }
                }
            }
            out[code] = SonyProp(code: code, dataType: type, current: current, enumeration: values, writable: writable, text: text)
        }
        return out
    }

    /// The JPEG inside a live-view object: u32 offset, u32 size header, else the first SOI…last EOI.
    static func liveViewJPEG(_ d: Data) -> Data? {
        if let off = d.le32(at: 0), let size = d.le32(at: 4), size > 0, Int(off) + Int(size) <= d.count,
           d.le16(at: Int(off)) == 0xD8FF {
            return d.subdata(in: (d.startIndex + Int(off))..<(d.startIndex + Int(off) + Int(size)))
        }
        guard let soi = d.firstRange(of: Data([0xFF, 0xD8])), let eoi = d.lastRange(of: Data([0xFF, 0xD9])),
              eoi.upperBound > soi.lowerBound else { return nil }
        return d.subdata(in: soi.lowerBound..<eoi.upperBound)
    }

    static func encode(_ v: Int64, type: UInt16) -> Data {
        var d = Data()
        switch size(of: type) ?? 4 {
        case 1: d.append(UInt8(truncatingIfNeeded: v))
        case 2: d.appendLE(UInt16(truncatingIfNeeded: v))
        case 8: d.appendLE(UInt64(bitPattern: v))
        default: d.appendLE(UInt32(truncatingIfNeeded: v))
        }
        return d
    }

    static func code(for s: CameraModel.Setting) -> UInt16? {
        switch s {
        case .mode: return SonyPropCode.exposureProgram
        case .shutter: return SonyPropCode.shutterSpeed
        case .aperture: return SonyPropCode.fNumber
        case .iso: return SonyPropCode.iso
        case .ev: return SonyPropCode.exposureBias
        case .wb: return SonyPropCode.whiteBalance
        case .drive: return SonyPropCode.driveMode
        }
    }

    static func defaultType(for s: CameraModel.Setting) -> UInt16 {
        switch s {
        case .shutter, .iso: return 0x0006
        case .ev: return 0x0003
        default: return 0x0004
        }
    }

    static let whiteBalance: [(Int64, String)] = [(2, "Auto"), (4, "Daylight"), (0x8011, "Shade"), (0x8010, "Cloudy"),
                                                  (6, "Tungsten"), (0x8001, "Fluor."), (7, "Flash")]
    static let programs: [(Int64, String)] = [(1, "M"), (2, "P"), (3, "A"), (4, "S")]
    static let drives: [(Int64, String)] = [(0x0001, "Single"), (0x8012, "Cont. Lo"), (0x8015, "Cont. Mid"), (0x0002, "Cont. Hi"),
                                            (0x8010, "Cont. Hi+"), (0x8005, "Timer 2s"), (0x8003, "Timer 5s"), (0x8004, "Timer 10s")]

    /// Camera value → the label the Live View screen shows.
    static func format(_ s: CameraModel.Setting, _ v: Int64) -> String? {
        switch s {
        case .shutter:
            let num = Int(v >> 16 & 0xFFFF), den = Int(v & 0xFFFF)
            guard v != 0, den > 0 else { return v == 0 ? "Bulb" : nil }
            if num == 1 { return "1/\(den)" }
            let sec = Double(num) / Double(den)
            return sec == sec.rounded() ? "\(Int(sec))\"" : String(format: "%.1f\"", sec)
        case .aperture:
            guard v > 0 else { return nil }
            let f = Double(v) / 100
            return f == f.rounded() ? "f/\(Int(f))" : String(format: "f/%.1f", f)
        case .iso:
            if v == 0x00FF_FFFF { return "Auto" }
            let iso = v & 0x00FF_FFFF
            return iso > 0 ? "\(iso)" : nil
        case .ev:
            if v == 0 { return "±0" }
            return String(format: "%+.1f", Double(v) / 1000)
        case .wb:
            return whiteBalance.first { $0.0 == v }?.1
        case .mode:
            return programs.first { $0.0 == v & 0xFFFF }?.1
        case .drive:
            return drives.first { $0.0 == v & 0xFFFF }?.1
        }
    }

    /// The value to send for a label: the camera's own one from its list when it has it. Newer bodies
    /// (A7 IV) put a group number in the high half of the mode and drive values, e.g. 0x18012 for Cont. Lo.
    static func raw(_ s: CameraModel.Setting, _ text: String, in prop: SonyProp?) -> Int64? {
        if let own = prop?.enumeration.first(where: { format(s, $0) == text }) { return own }
        guard let plain = parse(s, text) else { return nil }
        // Not in its list: the same grouping, M 1, P 0x10002, A 0x20003, S 0x30004.
        if s == .mode, let type = prop?.dataType, size(of: type) == 4 { return (plain - 1) << 16 | plain }
        return plain
    }

    /// Label → camera value (inverse of `format`).
    static func parse(_ s: CameraModel.Setting, _ text: String) -> Int64? {
        switch s {
        case .shutter:
            if text == "Bulb" { return 0 }
            if text.hasPrefix("1/"), let den = Int64(text.dropFirst(2)) { return 1 << 16 | den }
            let t = text.replacingOccurrences(of: "\"", with: "")
            guard let sec = Double(t) else { return nil }
            return Int64((sec * 10).rounded()) << 16 | 10
        case .aperture:
            guard let f = Double(text.replacingOccurrences(of: "f/", with: "")) else { return nil }
            return Int64((f * 100).rounded())
        case .iso:
            return text == "Auto" ? 0x00FF_FFFF : Int64(text)
        case .ev:
            if text == "±0" { return 0 }
            guard let ev = Double(text) else { return nil }
            return Int64((ev * 1000).rounded())
        case .wb:
            return whiteBalance.first { $0.1 == text }?.0
        case .mode:
            return programs.first { $0.1 == text }?.0
        case .drive:
            return drives.first { $0.1 == text }?.0
        }
    }
}

extension SonyPTPTransport {
    var canTryCard: Bool { true }
    func listCard(limit: Int) async throws -> [CardFile] {
        try await cardReader.pages().first(limit)
    }

    func cardImage(_ file: CardFile, thumbnail: Bool) async throws -> Data {
        try await cardReader.image(file, thumbnail: thumbnail)
    }

    func cardOriginal(_ file: CardFile) async throws -> (URL, Int64?) {
        try await cardReader.original(file)
    }
}
