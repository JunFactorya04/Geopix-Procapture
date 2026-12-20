import Foundation

/// Canon EOS over the USB-C cable: the EOS PTP extensions libgphoto2 and EOS Utility use, sent
/// through ImageCaptureCore (`PTPUSBClient`). One cable gives live view, shutter, exposure settings,
/// MF drive, new shots and the card. Works on bodies that need no CCAPI activation.
///
/// Camera setup: a data cable, the camera on (Wi-Fi off), no extra USB mode needed on most bodies.
@MainActor
final class CanonPTPUSBTransport: CameraTransport {
    private weak var model: CameraModel?
    private let client: PTPChannel
    private var runTask: Task<Void, Never>?
    /// Current EOS property values (code → raw value) and what the camera accepts.
    private var values: [UInt32: UInt32] = [:]
    private var lists: [UInt32: [UInt32]] = [:]
    private var newObjects: [UInt32] = []
    private var fetching = false
    private var nudgeRemainder = 0.0
    private var lastEvent = Date.distantPast

    init(usbDevice: PTPUSBClient, model: CameraModel) {
        self.model = model
        client = .usb(usbDevice)
    }

    // MARK: Lifecycle

    func start() {
        runTask = Task { [weak self] in await self?.run() }
    }

    func stop() {
        runTask?.cancel()
        runTask = nil
        let client = client
        Task {
            _ = try? await client.transaction(EOSOp.setDevicePropValueEx, dataOut: EOS.propPayload(EOSProp.evfOutput, 0), name: "EVF off")
            _ = try? await client.transaction(EOSOp.setRemoteMode, params: [0], name: "RemoteMode 0")
            await client.close()
        }
    }

    private func run() async {
        do {
            guard case .usb(let cable) = client else { return }
            try await cable.open()
            let name = await cable.cameraName
            model?.cameraName = name.isEmpty ? "Canon" : (name.hasPrefix("Canon") ? name : "Canon \(name)")
            let remote = try await client.transaction(EOSOp.setRemoteMode, params: [1], name: "RemoteMode 1")
            guard remote.ok else {
                throw PTPError.timeout(String(format: "Canon refused remote mode (0x%04X)", remote.code))
            }
            _ = try await client.transaction(EOSOp.setEventMode, params: [1], name: "EventMode 1")
            await pollEvents()          // the first poll lists every property and its choices
            _ = try await client.transaction(EOSOp.setDevicePropValueEx, dataOut: EOS.propPayload(EOSProp.evfOutput, 2), name: "EVF to PC")
            model?.connection = .connected
            while !Task.isCancelled {
                try await liveFrame()
                if Date().timeIntervalSince(lastEvent) > 0.4 {
                    await pollEvents()
                    if !newObjects.isEmpty { await fetchNewShots() }
                }
                try? await Task.sleep(for: .milliseconds(30))
            }
        } catch {
            guard !Task.isCancelled else { return }
            CameraLog.add("Canon USB failed: \(error.localizedDescription)")
            model?.connectionFailed(error.localizedDescription)
        }
    }

    // MARK: Live view

    /// "Not ready" / "busy" answers (live view still starting, focusing, saving) skip a frame;
    /// a timeout ends the session and the camera model reopens it.
    private func liveFrame() async throws {
        let r: PTPIPClient.Response
        do {
            r = try await client.transaction(EOSOp.getViewFinderData, params: [0x0020_0000], name: "LiveView", timeout: 4)
        } catch let error as PTPError {
            if case .timeout = error { throw error }
            return
        } catch {
            return
        }
        guard r.ok, let jpeg = EOS.liveViewJPEG(r.data) else { return }
        model?.showJPEG(jpeg)
    }

    // MARK: Events

    private func pollEvents() async {
        lastEvent = Date()
        guard let r = try? await client.transaction(EOSOp.getEvent, name: "GetEvent", timeout: 5), r.ok else { return }
        for event in EOS.parseEvents(r.data) {
            switch event {
            case .propValue(let code, let value): values[code] = value
            case .propList(let code, let list): lists[code] = list
            case .objectAdded(let handle): newObjects.append(handle)
            }
        }
        applySettings()
    }

    private func applySettings() {
        guard let model else { return }
        if let movie = values[EOSProp.fixedMovie] { model.cameraInMovieMode = movie != 0 }
        for setting in CameraModel.Setting.allCases {
            guard let code = EOS.prop(for: setting) else { continue }
            let ability = (lists[code] ?? []).compactMap { EOS.format(setting, $0) }
            model.applyRemote(setting, value: values[code].flatMap { EOS.format(setting, $0) },
                              ability: ability.isEmpty ? nil : ability)
        }
    }

    // MARK: Settings

    /// Video in the app switches the body to movie on its own (bodies with a stills/movie
    /// switch ignore it; then the live hint asks to move the switch).
    func setMovieMode(_ on: Bool) {
        let client = client
        Task {
            _ = try? await client.transaction(on ? EOSOp.movieSelectOn : EOSOp.movieSelectOff, name: on ? "Movie mode" : "Stills mode")
        }
    }

    func record(_ start: Bool) {
        let client = client
        Task {
            _ = try? await client.transaction(EOSOp.setDevicePropValueEx,
                                              dataOut: EOS.propPayload(EOSProp.recordStatus, start ? 4 : 0),
                                              name: start ? "Record start" : "Record stop")
        }
    }

    func set(_ setting: CameraModel.Setting, value: String) {
        guard let code = EOS.prop(for: setting), let raw = EOS.parse(setting, value) else { return }
        let client = client
        Task { _ = try? await client.transaction(EOSOp.setDevicePropValueEx, dataOut: EOS.propPayload(code, raw), name: "Set \(setting.rawValue)") }
    }

    func setFocusMode(_ mode: CameraModel.FocusMode) {
        // EOS bodies take the AF/MF choice from the lens switch; the app's MF ring still drives the lens.
        model?.focusMode = mode
    }

    // MARK: Focus

    func focusStep(_ step: CameraModel.FocusStep) {
        let code: UInt32
        switch step {
        case .nearLarge: code = 3
        case .nearMedium: code = 2
        case .nearSmall: code = 1
        case .farSmall: code = 0x8001
        case .farMedium: code = 0x8002
        case .farLarge: code = 0x8003
        }
        model?.focusSteps += step.delta < 0 ? -step.weight : step.weight
        drive(code, times: 1)
    }

    func focusNudge(_ delta: Double) {
        nudgeRemainder += delta / CanonCCAPITransport.nudgePerFineStep
        let fine = Int(nudgeRemainder.rounded(.towardZero))
        guard fine != 0 else { return }
        nudgeRemainder -= Double(fine)
        model?.focusSteps += fine
        drive(fine < 0 ? 1 : 0x8001, times: min(abs(fine), 10))
    }

    private func drive(_ code: UInt32, times: Int) {
        let client = client
        Task {
            for _ in 0..<times {
                _ = try? await client.transaction(EOSOp.driveLens, params: [code], name: "DriveLens")
            }
        }
    }

    // MARK: Shutter

    func halfPress() {
        let client = client
        Task {
            _ = try? await client.transaction(EOSOp.remoteReleaseOn, params: [1, 0], name: "Half press")
            try? await Task.sleep(for: .milliseconds(600))
            _ = try? await client.transaction(EOSOp.remoteReleaseOff, params: [1], name: "Half release")
        }
    }

    func shoot(autofocus: Bool) {
        let client = client
        let noAF: UInt32 = autofocus ? 0 : 1
        Task { [weak self] in
            _ = try? await client.transaction(EOSOp.remoteReleaseOn, params: [1, noAF], name: "Half press")
            if autofocus { try? await Task.sleep(for: .milliseconds(350)) }
            _ = try? await client.transaction(EOSOp.remoteReleaseOn, params: [2, noAF], name: "Full press")
            _ = try? await client.transaction(EOSOp.remoteReleaseOff, params: [2], name: "Full release")
            _ = try? await client.transaction(EOSOp.remoteReleaseOff, params: [1], name: "Half release")
            await self?.pollEvents()
        }
    }

    // MARK: Photos

    /// New files reported by the camera (shots from the app, the box or the camera's own button).
    /// RAW+JPEG adds two objects: only the JPEG is downloaded for review.
    private func fetchNewShots() async {
        guard !fetching else { return }
        fetching = true
        model?.beginTransfer()
        defer {
            fetching = false
            model?.endTransfer()
        }
        let handles = newObjects
        newObjects.removeAll()
        var rawOnly = 0
        var got = 0
        for handle in handles where !Task.isCancelled {
            guard let info = await objectInfo(handle) else { continue }
            guard info.isJPEG else {
                if !info.isFolder { rawOnly += 1 }
                continue
            }
            let wait = SonyPTPTransport.shotTimeout(bytes: info.size)
            guard let r = try? await client.transaction(PTPIP.Op.getObject, params: [handle], name: "GetShot", timeout: wait),
                  r.ok, r.data.le16(at: 0) == 0xD8FF else { continue }
            got += 1
            model?.received(photo: r.data, name: info.name.isEmpty ? CameraModel.shotFileName() : info.name)
        }
        if got == 0, rawOnly > 0 { model?.receivedRawOnly() }
    }

    private func objectInfo(_ handle: UInt32) async -> EOS.ObjectInfo? {
        guard let r = try? await client.transaction(PTPIP.Op.getObjectInfo, params: [handle], name: "ObjectInfo", timeout: 5),
              r.ok else { return nil }
        return EOS.objectInfo(r.data)
    }

    // MARK: Card

    var canBrowseCard: Bool { true }

    /// Newest files on the first card, folders skipped. Paths look like "ptp/<handle>/IMG_0001.JPG".
    func listCard(limit: Int) async throws -> [CardFile] {
        let s = try await client.transaction(PTPIP.Op.getStorageIDs, name: "StorageIDs", timeout: 8)
        guard s.ok, let storage = EOS.u32Array(s.data).first(where: { $0 & 0xFFFF != 0 }) else { return [] }
        let h = try await client.transaction(PTPIP.Op.getObjectHandles, params: [storage, 0, 0], name: "ObjectHandles", timeout: 30)
        guard h.ok else { return [] }
        var files: [CardFile] = []
        for handle in EOS.u32Array(h.data).reversed() where files.count < limit {
            guard let info = await objectInfo(handle), !info.isFolder else { continue }
            files.append(CardFile(path: "ptp/\(handle)/\(info.name)", protected: info.protected))
        }
        return files
    }

    func cardImage(_ file: CardFile, thumbnail: Bool) async throws -> Data {
        guard let handle = EOS.handle(of: file) else { throw URLError(.badURL) }
        if !thumbnail, !file.isRaw, let info = await objectInfo(handle), info.size < 20_000_000 {
            let r = try await client.transaction(PTPIP.Op.getObject, params: [handle], name: "GetObject",
                                                 timeout: SonyPTPTransport.shotTimeout(bytes: info.size))
            if r.ok { return r.data }
        }
        let r = try await client.transaction(PTPIP.Op.getThumb, params: [handle], name: "GetThumb", timeout: 10)
        guard r.ok, !r.data.isEmpty else { throw URLError(.cannotDecodeContentData) }
        return r.data
    }

    func cardOriginal(_ file: CardFile) async throws -> (URL, Int64?) {
        guard let handle = EOS.handle(of: file) else { throw URLError(.badURL) }
        let size = await objectInfo(handle)?.size ?? 0
        model?.beginTransfer()
        defer { model?.endTransfer() }
        let r = try await client.transaction(PTPIP.Op.getObject, params: [handle], name: "GetOriginal",
                                             timeout: SonyPTPTransport.shotTimeout(bytes: size) * 2)
        guard r.ok else { throw URLError(.badServerResponse) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".partial")
        try r.data.write(to: url)
        return (url, Int64(r.data.count))
    }
}

// MARK: - EOS codes and parsing

enum EOSOp {
    static let setDevicePropValueEx: UInt16 = 0x9110
    static let setRemoteMode: UInt16 = 0x9114
    static let setEventMode: UInt16 = 0x9115
    static let getEvent: UInt16 = 0x9116
    static let remoteReleaseOn: UInt16 = 0x9128
    static let remoteReleaseOff: UInt16 = 0x9129
    static let getViewFinderData: UInt16 = 0x9153
    static let driveLens: UInt16 = 0x9155
    static let movieSelectOn: UInt16 = 0x9133   // stills → movie, no parameters (libgphoto2 "eosmoviemode")
    static let movieSelectOff: UInt16 = 0x9134
}

enum EOSProp {
    static let aperture: UInt32 = 0xD101
    static let shutter: UInt32 = 0xD102
    static let iso: UInt32 = 0xD103
    static let ev: UInt32 = 0xD104
    static let mode: UInt32 = 0xD105
    static let wb: UInt32 = 0xD109
    static let evfOutput: UInt32 = 0xD1B0
    static let recordStatus: UInt32 = 0xD1B8   // EVFRecordStatus: 4 = record to card, 0 = stop
    static let fixedMovie: UInt32 = 0xD1C2     // body is in movie mode (switch or remote)
}

enum EOS {
    enum Event: Equatable {
        case propValue(UInt32, UInt32)
        case propList(UInt32, [UInt32])
        case objectAdded(UInt32)
    }

    /// GetEvent data: records of [size][type][payload…], ending with a type-0 record.
    static func parseEvents(_ d: Data) -> [Event] {
        var out: [Event] = []
        var o = 0
        while let size = d.le32(at: o), let type = d.le32(at: o + 4), size >= 8, o + Int(size) <= d.count {
            if type == 0 { break }
            switch type {
            case 0xC189:
                if let code = d.le32(at: o + 8), let value = d.le32(at: o + 12) { out.append(.propValue(code, value)) }
            case 0xC18A:
                if let code = d.le32(at: o + 8), let count = d.le32(at: o + 16), count < 512 {
                    let list = (0..<Int(count)).compactMap { d.le32(at: o + 20 + 4 * $0) }
                    out.append(.propList(code, list))
                }
            case 0xC181, 0xC1A7:
                if let handle = d.le32(at: o + 8) { out.append(.objectAdded(handle)) }
            default:
                break
            }
            o += Int(size)
        }
        return out
    }

    /// Live view data: records of [size][type][bytes]; type 1 is the JPEG frame.
    static func liveViewJPEG(_ d: Data) -> Data? {
        var o = 0
        while let size = d.le32(at: o), let type = d.le32(at: o + 4), size > 8, o + Int(size) <= d.count {
            if type == 1 {
                let jpeg = d.subdata(in: d.startIndex + o + 8 ..< d.startIndex + o + Int(size))
                if jpeg.le16(at: 0) == 0xD8FF { return jpeg }
            }
            o += Int(size)
        }
        // Some bodies send the bare JPEG.
        return d.le16(at: 0) == 0xD8FF ? d : nil
    }

    static func propPayload(_ code: UInt32, _ value: UInt32) -> Data {
        var d = Data()
        d.appendLE(UInt32(12))
        d.appendLE(code)
        d.appendLE(value)
        return d
    }

    /// PTP array: count, then 32-bit values.
    static func u32Array(_ d: Data) -> [UInt32] {
        guard let n = d.le32(at: 0), n < 100_000 else { return [] }
        return (0..<Int(n)).compactMap { d.le32(at: 4 + 4 * $0) }
    }

    struct ObjectInfo: Equatable {
        let format: UInt16
        let size: UInt32
        let name: String
        /// PTP ProtectionStatus 0x0001 = read-only (locked with the camera's Protect key).
        var protected = false
        var isJPEG: Bool { format == 0x3801 }
        var isFolder: Bool { format == 0x3001 }
    }

    /// PTP ObjectInfo: format at 4, protection at 6, size at 8, file name (PTP string) at 52.
    static func objectInfo(_ d: Data) -> ObjectInfo? {
        guard let format = d.le16(at: 4), let size = d.le32(at: 8) else { return nil }
        var name = ""
        if d.count > 52 {
            let chars = Int(d[d.startIndex + 52])
            if chars > 0 { name = d.utf16Z(at: 53) }
        }
        return ObjectInfo(format: format, size: size, name: name, protected: d.le16(at: 6) == 0x0001)
    }

    static func handle(of file: CardFile) -> UInt32? {
        let parts = file.path.split(separator: "/")
        guard parts.count >= 2, parts[0] == "ptp" else { return nil }
        return UInt32(parts[1])
    }

    static func prop(for s: CameraModel.Setting) -> UInt32? {
        switch s {
        case .aperture: return EOSProp.aperture
        case .shutter: return EOSProp.shutter
        case .iso: return EOSProp.iso
        case .ev: return EOSProp.ev
        case .mode: return EOSProp.mode
        case .wb: return EOSProp.wb
        case .drive: return nil
        }
    }

    // Canon value codes step 8 per stop; +3 / +5 are thirds, +4 a half stop.
    static let apertures = ["1", "1.1", "1.2", "1.4", "1.6", "1.8", "2", "2.2", "2.5", "2.8", "3.2", "3.5", "4", "4.5", "5",
                            "5.6", "6.3", "7.1", "8", "9", "10", "11", "13", "14", "16", "18", "20", "22", "25", "29", "32",
                            "36", "40", "45", "51", "57", "64"]
    static let shutters = ["30\"", "25\"", "20\"", "15\"", "13\"", "10\"", "8\"", "6\"", "5\"", "4\"", "3.2\"", "2.5\"", "2\"",
                           "1.6\"", "1.3\"", "1\"", "0.8\"", "0.6\"", "0.5\"", "0.4\"", "0.3\"", "1/4", "1/5", "1/6", "1/8",
                           "1/10", "1/13", "1/15", "1/20", "1/25", "1/30", "1/40", "1/50", "1/60", "1/80", "1/100", "1/125",
                           "1/160", "1/200", "1/250", "1/320", "1/400", "1/500", "1/640", "1/800", "1/1000", "1/1250",
                           "1/1600", "1/2000", "1/2500", "1/3200", "1/4000", "1/5000", "1/6400", "1/8000"]
    static let isos = ["50", "64", "80", "100", "125", "160", "200", "250", "320", "400", "500", "640", "800", "1000", "1250",
                       "1600", "2000", "2500", "3200", "4000", "5000", "6400", "8000", "10000", "12800", "16000", "20000",
                       "25600", "32000", "40000", "51200", "64000", "80000", "102400"]
    static let thirds: [UInt32] = [0, 3, 5]

    /// Code of the n-th third-stop value in a list that starts at `base`.
    static func code(index i: Int, base: UInt32) -> UInt32 { base + 8 * UInt32(i / 3) + thirds[i % 3] }

    /// Index in a third-stop list, or nil for half stops / out of range.
    static func index(code c: UInt32, base: UInt32, count: Int) -> Int? {
        guard c >= base else { return nil }
        let stop = Int((c - base) / 8)
        guard let k = thirds.firstIndex(of: (c - base) % 8) else { return nil }
        let i = stop * 3 + k
        return i < count ? i : nil
    }

    static func format(_ s: CameraModel.Setting, _ c: UInt32) -> String? {
        switch s {
        case .aperture:
            return index(code: c, base: 0x08, count: apertures.count).map { "f/" + apertures[$0] }
        case .shutter:
            if c == 0x0C { return "Bulb" }
            return index(code: c, base: 0x10, count: shutters.count).map { shutters[$0] }
        case .iso:
            if c == 0 { return "Auto" }
            return index(code: c, base: 0x40, count: isos.count).map { isos[$0] }
        case .ev:
            let v = Int(Int8(truncatingIfNeeded: c))
            let sign = v < 0 ? -1 : 1
            let a = abs(v)
            guard let k = thirds.firstIndex(of: UInt32(a % 8)) else { return nil }
            let n = sign * ((a / 8) * 3 + k)
            return n == 0 ? "±0" : String(format: "%+.1f", Double(n) / 3)
        case .mode:
            switch c {
            case 0: return "P"
            case 1: return "S"
            case 2: return "A"
            case 3: return "M"
            default: return nil
            }
        case .wb:
            switch c {
            case 0: return "Auto"
            case 1: return "Daylight"
            case 2: return "Cloudy"
            case 3: return "Tungsten"
            case 4: return "Fluor."
            case 5: return "Flash"
            case 8: return "Shade"
            default: return nil
            }
        case .drive:
            return nil
        }
    }

    static func parse(_ s: CameraModel.Setting, _ value: String) -> UInt32? {
        switch s {
        case .aperture:
            let v = value.replacingOccurrences(of: "f/", with: "")
            return apertures.firstIndex(of: v).map { code(index: $0, base: 0x08) }
        case .shutter:
            if value == "Bulb" { return 0x0C }
            return shutters.firstIndex(of: value).map { code(index: $0, base: 0x10) }
        case .iso:
            if value == "Auto" { return 0 }
            return isos.firstIndex(of: value).map { code(index: $0, base: 0x40) }
        case .ev:
            guard let stops = value == "±0" ? 0 : Double(value) else { return nil }
            let n = Int((stops * 3).rounded())
            let a = abs(n)
            let raw = Int32(a / 3 * 8 + Int(thirds[a % 3]))
            return UInt32(bitPattern: n < 0 ? -raw : raw) & 0xFF
        case .wb:
            return ["Auto": 0, "Daylight": 1, "Cloudy": 2, "Tungsten": 3, "Fluor.": 4, "Flash": 5, "Shade": 8][value]
        case .mode, .drive:
            return nil   // set on the camera's dial
        }
    }
}
