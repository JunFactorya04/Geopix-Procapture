import CoreBluetooth
import Foundation
import Observation

/// Bluetooth LE link to the box (NimBLE peripheral, docs/BLE_HANDOFF.md §3).
///
/// Kept connected whenever the box is in range, also in the background: iOS wakes the app for every
/// notification, so the Live Activity keeps updating with the screen locked. A remembered box is
/// reconnected with a pending `connect`, which never times out, so it comes back on its own.
@MainActor
@Observable
final class BLELink: NSObject {
    enum Event {
        case open
        case text(String)
        case closed(reason: String?)
    }

    enum Radio: Equatable { case unknown, on, off, unauthorized, unsupported }

    struct Found: Identifiable, Equatable {
        let id: UUID
        var name: String
        var rssi: Int
    }

    static let serviceUUID = CBUUID(string: "6E7A0001-6765-6F70-6978-000000000000")
    static let rxUUID = CBUUID(string: "6E7A0002-6765-6F70-6978-000000000000")
    static let txUUID = CBUUID(string: "6E7A0003-6765-6F70-6978-000000000000")
    static let infoUUID = CBUUID(string: "6E7A0004-6765-6F70-6978-000000000000")
    /// App → box frames must fit one write (BLE_HANDOFF.md §2).
    static let maxFrameBytes = 180

    private static let enabledKey = "ble.enabled"
    private static let peripheralKey = "ble.peripheral"
    private static let restoreID = "tw.geopix.procapture.central"

    private(set) var radio: Radio = .unknown
    private(set) var isOpen = false
    private(set) var isScanning = false
    private(set) var found: [Found] = []
    private(set) var connectingID: UUID?
    /// Why the last pairing attempt from the pair sheet failed, shown there.
    private(set) var pairError: String?
    private(set) var rememberedID: UUID? = UserDefaults.standard.string(forKey: "ble.peripheral").flatMap(UUID.init)

    /// Records whether a Bluetooth central has been started.
    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }

    @ObservationIgnored var onEvent: ((Event) -> Void)?
    /// Failed attempts, for the copyable connection log.
    @ObservationIgnored var onLog: ((String) -> Void)?
    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripheral: CBPeripheral?
    @ObservationIgnored private var rx: CBCharacteristic?
    @ObservationIgnored private var tx: CBCharacteristic?
    @ObservationIgnored private var info: CBCharacteristic?
    @ObservationIgnored private var verifyRetries = 0
    @ObservationIgnored private var incoming = Data()
    @ObservationIgnored private var discardingFrame = false
    @ObservationIgnored private var notifyRetries = 0
    /// The pair sheet is showing (scanning stops while a box is being paired, the sheet stays).
    @ObservationIgnored private var sheetOpen = false
    /// Bumped by every pairing timer, so an older timer that fires late does nothing.
    @ObservationIgnored private var pairTimerID = 0

    struct Saved: Identifiable, Codable, Equatable {
        let id: UUID
        var name: String
    }
    /// Every box this phone has linked with. `rememberedID` is the one that reconnects by itself.
    private(set) var saved: [Saved] = {
        let defaults = UserDefaults.standard
        var list = defaults.data(forKey: "ble.boxes.v1").flatMap {
            try? JSONDecoder().decode([Saved].self, from: $0)
        } ?? []
        if let value = defaults.string(forKey: "ble.peripheral"), let id = UUID(uuidString: value),
           !list.contains(where: { $0.id == id }) {
            list.append(Saved(id: id, name: "Geopix"))
        }
        return list
    }()
    var preferredName: String? {
        saved.first(where: { $0.id == rememberedID }).map { shownName($0.name, id: $0.id) }
    }
    /// The box's name; two boxes with the same name get the end of their Bluetooth ID to tell them apart.
    func shownName(_ name: String, id: UUID) -> String {
        let twin = saved.contains { $0.id != id && $0.name == name } || found.contains { $0.id != id && $0.name == name }
        return twin ? name + " · " + String(id.uuidString.suffix(6)) : name
    }
    /// The linked box was renamed.
    func renamed(to name: String) {
        guard isOpen, let i = saved.firstIndex(where: { $0.id == peripheral?.identifier }), saved[i].name != name else { return }
        saved[i].name = name
        persistSaved()
    }
    /// A saved box is on the air under another name: it was renamed since this phone last linked with it.
    private func heard(_ name: String, from id: UUID) {
        guard let i = saved.firstIndex(where: { $0.id == id }), saved[i].name != name else { return }
        saved[i].name = name
        persistSaved()
    }
    /// Name read from the box's Info; set while waiting for its first snapshot.
    @ObservationIgnored private var pendingName: String?
    /// The box tapped in the pair sheet, until it is linked or the attempt ends.
    @ObservationIgnored private var manualID: UUID?
    /// The remembered box iOS has no cached peripheral for: scanning for exactly this one.
    @ObservationIgnored private var searchID: UUID?
    /// Bumped whenever an attempt ends, so late timers and callbacks of an older one do nothing.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var autoRetries = 0
    /// Refused reads in a row while reconnecting by itself; the edge of range can cause one.
    @ObservationIgnored private var authFailures = 0
    /// The remembered box refused this phone: wait for the user instead of prompting for codes again and again.
    private(set) var needsAttention = false
    /// First request after Info. BoxStore adds the cached schema id so the box can skip the sections.
    @ObservationIgnored var helloFrame: () -> String = { BLELink.plainHello }
    static let plainHello = #"{"t":"hi"}"#

    private func persistSaved() {
        if let d = try? JSONEncoder().encode(saved) { UserDefaults.standard.set(d, forKey: "ble.boxes.v1") }
    }

    /// The user asked to try again.
    func retrySaved() {
        start()
        guard !sheetOpen, !isOpen, manualID == nil, pendingName == nil else { return }
        needsAttention = false
        autoRetries = 0
        authFailures = 0
        pairError = nil
        // A connect still pending in iOS, or a link that hangs half-way, would make the button do nothing.
        if let p = peripheral, p.state != .disconnected { abandonAttempt() }
        reconnectRemembered()
    }

    /// Back in the foreground: timers do not run while suspended, so pick up a waiting retry now.
    func resumeIfIdle() {
        inBackground = false
        startIfPaired()
        reconnectIfIdle()
    }

    /// Leaving the foreground: a waiting retry would sleep until the app is opened again, so hand the
    /// connect to iOS now; it completes when the box is in range, also with the screen locked.
    func enteredBackground() {
        inBackground = true
        reconnectIfIdle()
    }
    @ObservationIgnored private var inBackground = false

    private func reconnectIfIdle() {
        guard peripheral == nil || peripheral?.state == .disconnected else { return }
        reconnectRemembered()
    }

    /// Ends the current attempt and forgets its peripheral, so nothing it still sends is used.
    private func abandonAttempt() {
        generation += 1
        pendingName = nil
        pairTimerID += 1
        let old = peripheral
        peripheral = nil
        old?.delegate = nil
        connectingID = nil
        manualID = nil
        rx = nil
        tx = nil
        info = nil
        verifyRetries = 0
        notifyRetries = 0
        resetAssembly()
        if let old, old.state != .disconnected, radio == .on { central?.cancelPeripheralConnection(old) }
    }

    /// `needsUser`: trying again on its own cannot help (code or bond problem).
    private func failAttempt(_ message: String, needsUser: Bool = false) {
        let target = peripheral?.identifier
        let wasOpen = isOpen
        isOpen = false
        if needsUser && target == rememberedID { needsAttention = true }
        abandonAttempt()
        onLog?("Box link failed: \(message)")
        if wasOpen { onEvent?(.closed(reason: message)) }
        pairError = message
        if sheetOpen {
            resumeScan()
        } else if target == rememberedID {
            retryLater()
        } else {
            reconnectRemembered()
        }
    }

    /// An encrypted request was refused. From the sheet the user has to act at once; a link coming back
    /// by itself gets one more try, because a refusal at the edge of range is often temporary.
    private func failAuth() {
        authFailures += 1
        failAttempt(Self.wrongCodeHelp, needsUser: manualID != nil || authFailures > 1)
    }

    /// Tries the remembered box again after 2, 4, 8, then every 15 s; at once in the background.
    private func retryLater() {
        guard !needsAttention else { return }
        if inBackground, let p = peripheral, p.state == .disconnected {
            reconnectRemembered()
            return
        }
        let delay = min(15, pow(2, Double(min(autoRetries, 5) + 1)))
        autoRetries += 1
        let epoch = generation
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, self.generation == epoch else { return }
            self.reconnectIfIdle()
        }
    }

    // MARK: Control

    /// Creates the central (Bluetooth permission prompt on first use) and reconnects the remembered box.
    func start() {
        UserDefaults.standard.set(true, forKey: Self.enabledKey)
        guard central == nil else { return }
        central = CBCentralManager(delegate: self, queue: .main, options: [
            CBCentralManagerOptionRestoreIdentifierKey: Self.restoreID,
            CBCentralManagerOptionShowPowerAlertKey: true,
        ])
    }

    /// At launch: a phone that never had a box is asked for Bluetooth only once it taps Pair.
    func startIfPaired() {
        if !saved.isEmpty { start() }
    }

    func scan() {
        start()
        if searchID != nil { central?.stopScan() }
        searchID = nil
        if !isOpen && peripheral != nil { abandonAttempt() }
        found = []
        pairError = nil
        isScanning = true
        sheetOpen = true
        if radio == .on { beginScan() }
    }

    /// Pairing from the sheet ended without a link: keep listing boxes (and the error) for another try.
    func resumeScan() {
        guard sheetOpen, !isScanning, !isOpen, connectingID == nil else { return }
        isScanning = true
        if radio == .on { beginScan() }
    }

    private func stopScanning() {
        isScanning = false
        central?.stopScan()
    }

    /// The pair sheet closed.
    func stopScan() {
        sheetOpen = false
        stopScanning()
        if !isOpen {
            if manualID != nil { abandonAttempt() }
            reconnectRemembered()
        }
    }

    func connect(_ id: UUID) {
        guard radio == .on, let central, let p = central.retrievePeripherals(withIdentifiers: [id]).first else {
            pairError = "Box unavailable. Turn it on and select its exact ID when it appears."
            return
        }
        guard manualID == nil, p.state != .disconnecting else {
            pairError = "Please wait for the previous connection to close."
            return
        }
        if isOpen && peripheral?.identifier == id { return }
        manualID = id
        authFailures = 0
        generation += 1
        searchID = nil
        stopScanning()
        if let old = peripheral, old.identifier != id {
            // Leave the old box first. Its own disconnect callback is ignored from now on
            // (events only count for the box being used), so close the link here.
            central.cancelPeripheralConnection(old)
            rx = nil
            tx = nil
            info = nil
            resetAssembly()
            if isOpen { isOpen = false; onEvent?(.closed(reason: nil)) }
        }
        // Remembered only once the box accepted the pairing code (linkReady), so a half-done
        // pairing never shows up as "paired" in the Device tab.
        attach(p)
        connectingID = id
        pairError = nil
        notifyRetries = 0
        verifyRetries = 0
        if p.state == .connected {
            startPairTimer(id, seconds: Self.codeTimeout)
            p.discoverServices([Self.serviceUUID])
            return
        }
        central.connect(p, options: nil)
        // A pending connect never times out; when pairing from the sheet, give up and say why.
        startPairTimer(id, seconds: Self.connectTimeout)
    }

    /// Reaching the box. Typing the code gets its own, longer window once the link is up.
    static let connectTimeout: Double = 25
    /// Time to read the code on the box and type it (the box keeps a code about 30 s per try).
    static let codeTimeout: Double = 60
    /// While pairing, encrypted reads fail until the code is typed: retry every 2 s this often.
    static let pairingRetries = Int(codeTimeout / 2)

    private func startPairTimer(_ id: UUID, seconds: Double) {
        pairTimerID += 1
        let timer = pairTimerID
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, self.pairTimerID == timer, self.connectingID == id, !self.isOpen else { return }
            self.failAttempt(Self.pairHelp, needsUser: true)
        }
    }

    /// A link that came back by itself but never got as far as its first snapshot is dropped and tried
    /// again; without this it would hang until the app restarts.
    private func startLinkTimer() {
        let epoch = generation
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.linkTimeout))
            // Once Info was read, the wait for the snapshot has its own limit.
            guard let self, self.generation == epoch, !self.isOpen, self.manualID == nil, self.pendingName == nil,
                  self.peripheral?.state == .connected else { return }
            self.failAttempt("The box did not answer. Trying again.")
        }
    }

    static let linkTimeout: Double = 20

    /// Callbacks from a box other than the one in use (an old box leaving, or one iOS keeps
    /// connected as a phone remote) must not touch this link.
    private func isCurrent(_ p: CBPeripheral) -> Bool { p === peripheral }
    static let pairHelp = "The box did not answer. Keep CONNECT › Connect to App open on the box and try again. "
        + "If the box was paired before (for example as a phone remote), open Settings › Bluetooth, "
        + "tap ⓘ next to GEOPIX, choose Forget This Device, then pair again here."

    /// Forgets the box; the bond stays in iOS Settings › Bluetooth until the user removes it.
    func forget() {
        if let id = rememberedID { saved.removeAll { $0.id == id } }
        persistSaved()
        needsAttention = false
        searchID = nil
        stopScanning()
        abandonAttempt()
        remember(nil)
        if isOpen { isOpen = false; onEvent?(.closed(reason: nil)) }
    }

    @discardableResult
    func send(_ text: String) -> Bool {
        guard isOpen, let p = peripheral, let rx, let data = text.data(using: .utf8) else { return false }
        let fast = rx.properties.contains(.writeWithoutResponse) && p.canSendWriteWithoutResponse
        let limit = p.maximumWriteValueLength(for: fast ? .withoutResponse : .withResponse)
        guard data.count <= min(limit, Self.maxFrameBytes) else { return false }
        p.writeValue(data, for: rx, type: fast ? .withoutResponse : .withResponse)
        return true
    }

    // MARK: Private

    private func remember(_ id: UUID?) {
        rememberedID = id
        UserDefaults.standard.set(id?.uuidString, forKey: Self.peripheralKey)
    }

    private func attach(_ p: CBPeripheral) {
        peripheral = p
        p.delegate = self
    }

    private func beginScan() {
        guard let central else { return }
        central.scanForPeripherals(withServices: [Self.serviceUUID],
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        // A box iOS already holds (paired as a phone remote, HID 0x1812) stops advertising to us: list it too.
        let held = central.retrieveConnectedPeripherals(withServices: [Self.serviceUUID, Self.hidUUID])
        for p in held where (p.name ?? "").uppercased().hasPrefix("GEOPIX") && !found.contains(where: { $0.id == p.identifier }) {
            let name = BoxName.advertised(p.name) ?? p.name ?? "Geopix box"
            found.append(Found(id: p.identifier, name: name, rssi: -50))
            // iOS may hold an outdated name, so it only replaces a letter name ("GEOPIX-B").
            if BoxName.isFull(name), let old = saved.first(where: { $0.id == p.identifier }), !BoxName.isFull(old.name) {
                heard(name, from: p.identifier)
            }
        }
    }

    private static let hidUUID = CBUUID(string: "1812")

    private func reconnectRemembered() {
        guard !sheetOpen, !isOpen, manualID == nil, !needsAttention,
              let central, radio == .on, let id = rememberedID else { return }
        if let p = peripheral, p.identifier == id {
            if p.state == .disconnected { central.connect(p, options: nil) }
            if p.state == .connected {
                startLinkTimer()
                p.discoverServices([Self.serviceUUID])
            }
            return
        }
        if let p = central.retrievePeripherals(withIdentifiers: [id]).first {
            searchID = nil
            central.stopScan()
            attach(p)
            connectingID = id
            if p.state == .connected {
                startLinkTimer()
                p.discoverServices([Self.serviceUUID])
            } else if p.state == .disconnected {
                central.connect(p, options: nil)
            } else if p.state == .disconnecting {
                retryLater()
            }
        } else {
            searchID = id
            central.scanForPeripherals(withServices: [Self.serviceUUID])
        }
    }

    private func requestFirstSnapshot(_ text: String) {
        guard let p = peripheral, p.state == .connected, let rx else { return }
        let hello = Data(text.utf8)
        if rx.properties.contains(.write) {
            p.writeValue(hello, for: rx, type: .withResponse)
        } else if rx.properties.contains(.writeWithoutResponse), p.canSendWriteWithoutResponse {
            p.writeValue(hello, for: rx, type: .withoutResponse)
        }
    }

    private func linkReady(name: String) {
        guard !isOpen, let p = peripheral, p.identifier == (manualID ?? rememberedID),
              p.state == .connected, tx?.isNotifying == true else { return }
        pendingName = nil
        manualID = nil
        needsAttention = false
        autoRetries = 0
        authFailures = 0
        if let i = saved.firstIndex(where: { $0.id == p.identifier }) {
            if saved[i].name != name {
                saved[i].name = name
                persistSaved()
            }
        } else {
            saved.append(Saved(id: p.identifier, name: name))
            persistSaved()
        }
        isOpen = true
        connectingID = nil
        pairError = nil
        if rememberedID != p.identifier { remember(p.identifier) }
        notifyRetries = 0
        verifyRetries = 0
        resetAssembly()
        onEvent?(.open)
    }

    private func linkLost(_ reason: String?, bondRemoved: Bool = false) {
        if bondRemoved {
            failAttempt(Self.bondLostHelp, needsUser: true)
            return
        }
        generation += 1
        pendingName = nil
        pairTimerID += 1
        if manualID != nil {
            failAttempt(Self.boxEndedHelp)
            return
        }
        connectingID = nil
        rx = nil
        tx = nil
        info = nil
        verifyRetries = 0
        notifyRetries = 0
        resetAssembly()
        let wasOpen = isOpen
        isOpen = false
        if wasOpen { onEvent?(.closed(reason: reason)) }
        guard !sheetOpen, !needsAttention, let p = peripheral, p.identifier == rememberedID,
              radio == .on, p.state == .disconnected else { return }
        if wasOpen {
            // Pending connect: iOS completes it whenever the box comes back in range.
            central?.connect(p, options: nil)
        } else {
            // Dropped before it was verified: do not loop connect and drop at full speed.
            retryLater()
        }
    }

    static let bondLostHelp = "This box no longer knows this iPhone. Open Settings › Bluetooth, tap ⓘ next to GEOPIX, "
        + "choose Forget This Device, then choose the box here again and type its code."

    static let boxEndedHelp = "The box ended the pairing. On the box open CONNECT › Connect to App so it shows "
        + "a 6-digit code, then tap the box here again and type that code. No code shown? Open Settings › Bluetooth, "
        + "tap ⓘ next to the box, choose Forget This Device, then try again."

    /// Result of the encrypted read after subscribing. A cancelled or wrong passkey fails it:
    /// then the link is dropped instead of showing a box that sends nothing.
    private func pairingChecked(_ peripheral: CBPeripheral, name: String?, reason: String?, authFailed: Bool) {
        let limit = manualID != nil ? Self.pairingRetries : 2
        if let name {
            // A HID bond can encrypt Info without granting app control.
            guard pendingName == nil else { return }
            pendingName = name
            pairTimerID += 1
            let epoch = generation
            resetAssembly()
            requestFirstSnapshot(helloFrame())
            Task { @MainActor [weak self] in
                // The first "hi" can be lost while the box finishes the pairing: ask again every 4 s.
                for _ in 0..<7 {
                    try? await Task.sleep(for: .seconds(4))
                    guard let self, self.generation == epoch, self.pendingName != nil else { return }
                    if self.incoming.isEmpty { self.requestFirstSnapshot(Self.plainHello) }
                }
                try? await Task.sleep(for: .seconds(4))
                guard let self, self.generation == epoch, self.pendingName != nil else { return }
                self.failAttempt("The box sends no status. Open CONNECT › Connect to App on the box and check its firmware.")
            }
        } else if verifyRetries < limit, let info, peripheral.state == .connected {
            // iOS can report the first read before its pairing finishes: ask once more.
            verifyRetries += 1
            let attempt = generation
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard let self, self.generation == attempt, self.isCurrent(peripheral), self.info === info, peripheral.state == .connected else { return }
                peripheral.readValue(for: info)
            }
        } else {
            if authFailed { failAuth() } else { failAttempt(reason ?? "The box did not identify itself. Check its firmware.") }
        }
    }

    static let wrongCodeHelp = "Pairing was not completed. Enter the 6-digit code shown on the box. "
        + "If it keeps failing, open Settings › Bluetooth, tap ⓘ next to GEOPIX, choose Forget This Device, "
        + "then pair again here."

    private func resetAssembly() {
        incoming.removeAll()
        discardingFrame = false
    }

    static let maxIncomingBytes = 64 * 1024

    /// TX notifications: 1 header byte (0x01 more, 0x00 last) + payload. A frame with a bad header or
    /// over 64 KiB is dropped up to its last piece; the next frame is read normally.
    private func receive(_ data: Data) {
        guard let header = data.first, header <= 1 else {
            incoming.removeAll()
            discardingFrame = true
            return
        }
        if discardingFrame || data.count - 1 > Self.maxIncomingBytes - incoming.count {
            incoming.removeAll()
            discardingFrame = header != 0
            return
        }
        incoming.append(data.dropFirst())
        guard header == 0x00 else { return }
        let text = String(decoding: incoming, as: UTF8.self)
        incoming.removeAll()
        if !isOpen {
            guard let name = pendingName,
                  let msg = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
                  msg["t"] as? String == "snap", msg["st"] is [String: Any],
                  (msg["b"] as? Int ?? 0) == 0 else { return } // the hub's own snapshot, not a member's
            linkReady(name: name)
        }
        if isOpen { onEvent?(.text(text)) }
    }
}

// MARK: - CBCentralManagerDelegate

extension BLELink: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        MainActor.assumeIsolated {
            switch state {
            case .poweredOn: radio = .on
            case .poweredOff: radio = .off
            case .unauthorized: radio = .unauthorized
            case .unsupported: radio = .unsupported
            default: radio = .unknown
            }
            if radio == .on {
                if isScanning { beginScan() }
                reconnectRemembered()
            } else {
                searchID = nil
                if isOpen { isOpen = false; onEvent?(.closed(reason: "Bluetooth is off")) }
                abandonAttempt()
                if sheetOpen { isScanning = true }
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let restored = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral]) ?? []
        MainActor.assumeIsolated {
            // Only the remembered box: another restored box (for example one iOS keeps as a
            // phone remote) is not ours to drive.
            if let p = restored.first(where: { $0.identifier == rememberedID }) {
                attach(p)
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let onAir = BoxName.advertised(advertisementData[CBAdvertisementDataLocalNameKey] as? String)
        let name = onAir ?? BoxName.advertised(peripheral.name) ?? peripheral.name ?? "Geopix box"
        let id = peripheral.identifier
        let rssi = RSSI.intValue
        MainActor.assumeIsolated {
            if let onAir { heard(onAir, from: id) }
            if let preferred = searchID, !sheetOpen {
                guard id == preferred, id == rememberedID, !needsAttention, !isOpen, manualID == nil else { return }
                self.searchID = nil
                self.central?.stopScan()
                attach(peripheral)
                connectingID = id
                self.central?.connect(peripheral, options: nil)
                return
            }
            guard sheetOpen, isScanning else { return }
            if let i = found.firstIndex(where: { $0.id == id }) {
                if rssi < 0 { found[i].rssi = rssi }
                if onAir != nil || found[i].name == "Geopix box" { found[i].name = name }
            } else {
                found.append(Found(id: id, name: name, rssi: rssi < 0 ? rssi : -100))
            }
            // First-seen order: sorting by signal would move rows under the user's finger.
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            guard isCurrent(peripheral) else { return }
            if manualID == peripheral.identifier {
                startPairTimer(peripheral.identifier, seconds: Self.codeTimeout)
            } else {
                startLinkTimer()
            }
            peripheral.discoverServices([Self.serviceUUID])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let reason = error?.localizedDescription
        let bondRemoved = Self.isBondRemoved(error)
        MainActor.assumeIsolated {
            guard isCurrent(peripheral) else { return }
            linkLost(reason, bondRemoved: bondRemoved)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                                    timestamp: CFAbsoluteTime, isReconnecting: Bool, error: Error?) {
        let reason = error?.localizedDescription
        let bondRemoved = Self.isBondRemoved(error)
        MainActor.assumeIsolated {
            guard isCurrent(peripheral) else { return }
            if isReconnecting {
                generation += 1
                pendingName = nil
                resetAssembly()
                info = nil
                rx = nil
                tx = nil
                if isOpen { isOpen = false; onEvent?(.closed(reason: reason)) }
            } else {
                linkLost(reason, bondRemoved: bondRemoved)
            }
        }
    }
}

// MARK: - CBPeripheralDelegate

extension BLELink: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard isCurrent(peripheral) else { return }
            guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
                failAttempt(error?.localizedDescription ?? "This box has no Geopix Bluetooth service (update its firmware)")
                return
            }
            peripheral.discoverCharacteristics([Self.rxUUID, Self.txUUID, Self.infoUUID], for: service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            guard isCurrent(peripheral) else { return }
            rx = service.characteristics?.first { $0.uuid == Self.rxUUID }
            tx = service.characteristics?.first { $0.uuid == Self.txUUID }
            info = service.characteristics?.first { $0.uuid == Self.infoUUID }
            guard let tx, rx != nil, info != nil else {
                failAttempt("Bluetooth service incomplete (update the box firmware)")
                return
            }
            // Encrypted characteristic: iOS runs pairing (passkey shown on the box) on first use.
            peripheral.setNotifyValue(true, for: tx)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        let failed = error != nil
        let authFailed = Self.isAuthError(error)
        let isNotifying = characteristic.isNotifying
        MainActor.assumeIsolated {
            guard isCurrent(peripheral) else { return }
            guard characteristic === tx else { return }
            if !failed, isNotifying {
                // Subscribing alone does not need pairing on the box, so it proves nothing.
                // Read the encrypted info characteristic: it succeeds only once the passkey was
                // accepted (or a bonded phone restored encryption).
                if let info { peripheral.readValue(for: info) }
            } else if notifyRetries < (manualID != nil ? Self.pairingRetries : 3), let tx {
                // Usually "insufficient authentication" while the pairing dialog is up: try again.
                notifyRetries += 1
                let attempt = generation
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    guard let self, self.generation == attempt, self.tx === tx, let p = self.peripheral, p.state == .connected else { return }
                    p.setNotifyValue(true, for: tx)
                }
            } else {
                if authFailed { failAuth() } else { failAttempt(error?.localizedDescription ?? Self.pairHelp) }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let uuid = characteristic.uuid
        let data = characteristic.value
        let reason = error?.localizedDescription
        let authFailed = Self.isAuthError(error)
        MainActor.assumeIsolated {
            guard isCurrent(peripheral) else { return }
            if uuid == Self.infoUUID {
                guard characteristic === info, !isOpen else { return }
                var name: String?
                if reason == nil, let data,
                   let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                   let label = json["label"] as? String, !label.isEmpty,
                   let version = json["proto"] as? Int, version > 0 {
                    name = BoxName.shown(code: json["nm"] as? String, label: label)
                }
                pairingChecked(peripheral, name: name, reason: reason, authFailed: authFailed)
                return
            }
            guard reason == nil, let data, uuid == Self.txUUID, characteristic === tx, isOpen || pendingName != nil else { return }
            receive(data)
        }
    }
}

extension BLELink {
    /// The box deleted its half of the pairing (CBError.peerRemovedPairingInformation): only a new pairing helps.
    nonisolated static func isBondRemoved(_ error: Error?) -> Bool {
        guard let error = error as NSError? else { return false }
        return error.domain == "CBErrorDomain" && error.code == 14
    }

    /// Insufficient authentication or encryption: the box does not hold this phone's bond.
    nonisolated static func isAuthError(_ error: Error?) -> Bool {
        guard let error = error as? CBATTError else { return false }
        return [.insufficientAuthentication, .insufficientEncryption, .insufficientEncryptionKeySize]
            .contains(error.code)
    }
}
