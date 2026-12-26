import Foundation
import ImageCaptureCore

/// Cameras on the iPhone's USB-C port, found through ImageCaptureCore (public API, iOS 13+).
/// PTP commands go to the camera with `requestSendPTPCommand`, so the same Sony vendor operations
/// used over WiFi (PTP/IP) work over the cable.
///
/// Camera setup (Sony a7 IV): Menu › Setup › USB › USB Connection Mode › Remote Shooting
/// (or "PC Remote"), then plug the cable into the iPhone. Charge-only cables do not carry data.
@MainActor
@Observable
final class USBCameraBrowser {
    static let shared = USBCameraBrowser()
    /// Not in the demo / UI tests / screenshots: the permission prompt would cover the screen.
    static var isAllowed: Bool { !DemoMode.launched }

    struct Found: Identifiable, Equatable {
        let id: String
        let name: String
        let vendorID: Int32
        var brand: CameraBrand? {
            switch vendorID {
            case 0x054C: return .sony
            case 0x04A9: return .canon
            case 0x04B0: return .nikon
            case 0x04CB: return .fujifilm
            default:
                let n = name.lowercased()
                if n.contains("ilce") || n.contains("sony") { return .sony }
                if n.contains("canon") || n.contains("eos") { return .canon }
                return nil
            }
        }
        /// The entry the camera list and Live View use: host "usb" means "over the cable".
        var entry: CameraEntry? {
            guard let brand else { return nil }
            return CameraEntry(brand: brand.rawValue, host: "usb:" + id, name: name)
        }
    }

    private(set) var found: [Found] = []
    private(set) var status = "Not started"
    private(set) var running = false
    @ObservationIgnored private let browser = ICDeviceBrowser()
    @ObservationIgnored private let relay = BrowserRelay()
    @ObservationIgnored private var devices: [String: ICCameraDevice] = [:]

    private init() {
        relay.onAdd = { [weak self] device in
            Task { @MainActor in self?.add(device) }
        }
        relay.onRemove = { [weak self] device in
            Task { @MainActor in self?.remove(device) }
        }
        browser.delegate = relay
    }

    /// Asks for permission once, then watches the USB port for cameras.
    func start() {
        guard !running else { return }
        // The Simulator has no USB port and lacks the call below: the app would stop there.
        #if targetEnvironment(simulator)
        status = "No USB port in the Simulator"
        #else
        running = true
        status = "Asking for permission…"
        browser.requestContentsAuthorization { [weak self] contents in
            self?.browser.requestControlAuthorization { control in
                Task { @MainActor in
                    guard let self else { return }
                    CameraLog.add("USB authorization contents \(contents.rawValue) control \(control.rawValue)")
                    if contents != .authorized { self.status = "Allow camera content access in Settings › Geopix" }
                    else if control != .authorized { self.status = "Control unavailable. Try USB photo transfer." }
                    else { self.status = "Plug in a camera" }
                    self.browser.start()
                }
            }
        }
        #endif
    }

    func device(id: String) -> ICCameraDevice? { devices[id] }

    func device(host: String, brand: CameraBrand) -> ICCameraDevice? {
        let matches = found.filter { $0.brand == brand && (host == "usb" || host == "usb:" + $0.id) }
        guard matches.count == 1, let id = matches.first?.id else { return nil }
        return devices[id]
    }

    private func identity(_ device: ICDevice) -> String {
        device.uuidString ?? "attached-\(ObjectIdentifier(device))"
    }

    private func add(_ device: ICDevice) {
        guard let camera = device as? ICCameraDevice else { return }
        let id = identity(camera)
        devices[id] = camera
        let item = Found(id: id, name: camera.name ?? "USB camera", vendorID: camera.usbVendorID)
        found.removeAll { $0.id == id }
        found.append(item)
        status = "\(item.name) on USB"
        CameraLog.add(String(format: "USB camera \"%@\" vendor 0x%04X product 0x%04X", item.name, item.vendorID, camera.usbProductID))
    }

    private func remove(_ device: ICDevice) {
        let id = identity(device)
        guard devices[id] === device else { return }
        CardSource.detachUSB(id)
        devices[id] = nil
        found.removeAll { $0.id == id }
        status = found.isEmpty ? "Plug in a camera" : status
        CameraLog.add("USB camera removed")
    }
}

/// ImageCaptureCore delegate callbacks, passed on to the main actor.
private final class BrowserRelay: NSObject, ICDeviceBrowserDelegate, @unchecked Sendable {
    var onAdd: ((ICDevice) -> Void)?
    var onRemove: ((ICDevice) -> Void)?

    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) { onAdd?(device) }
    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) { onRemove?(device) }
}

/// One PTP session on a USB camera. Transactions never overlap, like `PTPIPClient`.
actor PTPUSBClient {
    private let camera: CameraBox
    private let events = CameraEvents()
    private var valid = false
    private var transactionID: UInt32 = 0
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var cameraName = ""

    /// ICCameraDevice is not Sendable; it is only touched through its own thread-safe requests.
    private struct CameraBox: @unchecked Sendable { let device: ICCameraDevice }

    init(device: ICCameraDevice) {
        camera = CameraBox(device: device)
        cameraName = device.name ?? ""
    }

    func open() async throws {
        let device = camera.device
        if device.hasOpenSession && device.delegate !== events {
            throw PTPError.badPacket("USB in use. Close Media and reconnect the camera.")
        }
        device.delegate = events
        if !device.hasOpenSession {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                device.requestOpenSession(options: nil) { error in
                    if let error { c.resume(throwing: error) } else { c.resume() }
                }
            }
        }
        // The camera lists its card first; PTP commands are accepted once it is ready (or after 6 s).
        await events.waitReady(seconds: 6)
        guard device.hasOpenSession, device.delegate === events else { throw PTPError.closed }
        valid = true
        CameraLog.add("USB session open: \(cameraName), PTP \(device.capabilities.contains(ICDeviceCapability.cameraDeviceCanAcceptPTPCommands.rawValue) ? "yes" : "not reported")")
    }

    func close() {
        valid = false
        let device = camera.device
        guard device.hasOpenSession, device.delegate === events else { return }
        device.requestCloseSession(options: nil) { _ in }
    }

    func transaction(_ code: UInt16, params: [UInt32] = [], dataOut: Data? = nil, name: String = "",
                     timeout: Double = 6) async throws -> PTPIPClient.Response {
        while busy { await withCheckedContinuation { waiters.append($0) } }
        busy = true
        defer {
            busy = false
            if !waiters.isEmpty { waiters.removeFirst().resume() }
        }
        try Task.checkCancellation()
        guard valid, camera.device.hasOpenSession, camera.device.delegate === events else { throw PTPError.closed }
        transactionID &+= 1
        let command = Self.commandContainer(code, transaction: transactionID, params: params)
        let label = name.isEmpty ? String(format: "0x%04X", code) : name
        let box = camera
        let result: (Data, Data)
        do {
            result = try await withTimeout(timeout, label) {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<(Data, Data), Error>) in
                    box.device.requestSendPTPCommand(command, outData: dataOut) { data, response, error in
                        if let error { c.resume(throwing: error) } else { c.resume(returning: (data, response)) }
                    }
                }
            }
        } catch {
            if case PTPError.timeout = error { close() }
            throw error
        }
        let r = Self.response(result.0, result.1)
        guard r.code != 0 else { close(); throw PTPError.badPacket("Missing or invalid USB response") }
        CameraLog.step("USB \(label)", r.ok ? "OK" : String(format: "0x%04X, %d bytes", r.code, r.data.count))
        return r
    }

    /// PTP command container: length, type 1, operation code, transaction id, parameters.
    static func commandContainer(_ code: UInt16, transaction: UInt32, params: [UInt32]) -> Data {
        var d = Data()
        d.appendLE(UInt32(12 + 4 * params.count))
        d.appendLE(UInt16(1))
        d.appendLE(code)
        d.appendLE(transaction)
        for p in params { d.appendLE(p) }
        return d
    }

    /// ImageCaptureCore hands back the data phase and the response container; either order and a
    /// data phase with or without its own 12-byte header are accepted.
    static func response(_ a: Data, _ b: Data) -> PTPIPClient.Response {
        func isResponse(_ d: Data) -> Bool {
            d.count >= 12 && d.count <= 32 && d.count % 4 == 0 &&
            d.le32(at: 0) == UInt32(d.count) && d.le16(at: 4) == 3
        }
        let (resp, data) = isResponse(b) || !isResponse(a) ? (b, a) : (a, b)
        let code = isResponse(resp) ? (resp.le16(at: 6) ?? 0) : 0
        var params: [UInt32] = []
        var o = 12
        while o + 4 <= resp.count { params.append(resp.le32(at: o) ?? 0); o += 4 }
        var payload = data
        if payload.count >= 12, payload.le16(at: 4) == 2, Int(payload.le32(at: 0) ?? 0) == payload.count {
            payload = payload.dropFirst(12)
        }
        return PTPIPClient.Response(code: code, params: params, data: Data(payload))
    }
}

/// Session callbacks; only "ready" matters here.
private final class CameraEvents: NSObject, ICCameraDeviceDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var ready = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func waitReady(seconds: Double) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            lock.lock()
            if ready { lock.unlock(); c.resume(); return }
            waiting.append(c)
            lock.unlock()
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [weak self] in self?.markReady() }
        }
    }

    private func markReady() {
        lock.lock()
        ready = true
        let list = waiting
        waiting.removeAll()
        lock.unlock()
        list.forEach { $0.resume() }
    }

    // ICDeviceDelegate
    func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {
        if let error { CameraLog.add("USB open session error: \(error.localizedDescription)") }
    }
    func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) {}
    func didRemove(_ device: ICDevice) {}
    func deviceDidBecomeReady(_ device: ICDevice) { markReady() }

    // ICCameraDeviceDelegate
    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) { markReady() }
    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: (any Error)?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: (any Error)?) {}
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
}

/// The PTP link Sony uses: WiFi (PTP/IP) or the USB-C cable.
enum PTPChannel: Sendable {
    case ip(PTPIPClient)
    case usb(PTPUSBClient)

    func transaction(_ code: UInt16, params: [UInt32] = [], dataOut: Data? = nil, name: String = "",
                     timeout: Double = 6) async throws -> PTPIPClient.Response {
        switch self {
        case .ip(let c): return try await c.transaction(code, params: params, dataOut: dataOut, name: name, timeout: timeout)
        case .usb(let c): return try await c.transaction(code, params: params, dataOut: dataOut, name: name, timeout: timeout)
        }
    }

    func close() async {
        switch self {
        case .ip(let c): await c.close()
        case .usb(let c): await c.close()
        }
    }
}

/// `-demo` launch argument: automated tests, CI screenshots and App Review. The normal app has no demo.
enum DemoMode {
    static let launched = ProcessInfo.processInfo.arguments.contains("-demo")
    /// `-demoNetwork home`: pretend to be on a home router instead of the iPhone hotspot.
    static var homeNetwork: Bool { launched && UserDefaults.standard.string(forKey: "demoNetwork") == "home" }
    /// Screenshots: the Device tab scrolled to its Network card.
    static var networkCard: Bool { launched && UserDefaults.standard.bool(forKey: "demoNetworkCard") }
    /// `-demoTeam owner|session|invite`: Network opens on Team with a simulated router.
    static var team: String? { launched ? UserDefaults.standard.string(forKey: "demoTeam") : nil }
    static func cameraHost(_ n: Int) -> String { (homeNetwork ? "192.168.31." : "172.20.10.") + "\(n)" }
}
