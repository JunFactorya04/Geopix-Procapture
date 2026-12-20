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

    /// Bluetooth is only switched on after the user pairs a box, so the first launch shows no prompt.
    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }

    @ObservationIgnored var onEvent: ((Event) -> Void)?
    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripheral: CBPeripheral?
    @ObservationIgnored private var rx: CBCharacteristic?
    @ObservationIgnored private var tx: CBCharacteristic?
    @ObservationIgnored private var info: CBCharacteristic?
    @ObservationIgnored private var verifyRetries = 0
    @ObservationIgnored private var incoming = Data()
    @ObservationIgnored private var notifyRetries = 0
    @ObservationIgnored private var returnPending = false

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

    func scan() {
        start()
        found = []
        pairError = nil
        isScanning = true
        if radio == .on { beginScan() }
    }

    func stopScan() {
        isScanning = false
        central?.stopScan()
        // The pair sheet closed: now go back to the box this phone was paired with, if a
        // pairing with another box failed while the sheet was open.
        if returnPending {
            returnPending = false
            if !isOpen { reconnectRemembered() }
        }
    }

    func connect(_ id: UUID) {
        guard let central, let p = central.retrievePeripherals(withIdentifiers: [id]).first else { return }
        stopScan()
        if let old = peripheral, old.identifier != id { central.cancelPeripheralConnection(old) }
        // Remembered only once the box accepted the pairing code (linkReady), so a half-done
        // pairing never shows up as "paired" in the Device tab.
        attach(p)
        connectingID = id
        pairError = nil
        returnPending = false
        central.connect(p, options: nil)
        // A pending connect never times out; when pairing from the sheet, give up and say why.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.pairTimeout))
            guard let self, self.connectingID == id, !self.isOpen else { return }
            self.connectingID = nil
            central.cancelPeripheralConnection(p)
            self.pairError = Self.pairHelp
            self.backToRemembered()
        }
    }

    static let pairTimeout: Double = 25
    static let pairHelp = "The box did not answer. Keep CONNECT › Connect to App open on the box and try again. "
        + "If the box was paired before (for example as a phone remote), open Settings › Bluetooth, "
        + "tap ⓘ next to GEOPIX, choose Forget This Device, then pair again here."

    /// Forgets the box; the bond stays in iOS Settings › Bluetooth until the user removes it.
    func forget() {
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        peripheral = nil
        rx = nil
        tx = nil
        connectingID = nil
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

    /// A pairing with another box failed: go back to the box this phone was paired with.
    /// While the pair sheet is open this waits until it closes, so a failed pairing with box A does
    /// not quietly link box B again (and close the sheet as if A had paired).
    private func backToRemembered() {
        guard let id = rememberedID, peripheral?.identifier != id else { return }
        if isScanning { returnPending = true; return }
        reconnectRemembered()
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
            found.append(Found(id: p.identifier, name: p.name ?? "Geopix box", rssi: -50))
        }
    }

    private static let hidUUID = CBUUID(string: "1812")

    private func reconnectRemembered() {
        guard let central, radio == .on, let id = rememberedID else { return }
        if let p = peripheral, p.identifier == id {
            if p.state == .disconnected { central.connect(p, options: nil) }
            if p.state == .connected { p.discoverServices([Self.serviceUUID]) }
            return
        }
        if let p = central.retrievePeripherals(withIdentifiers: [id]).first {
            attach(p)
            connectingID = id
            central.connect(p, options: nil)
        }
    }

    private func linkReady() {
        guard !isOpen else { return }
        isOpen = true
        connectingID = nil
        pairError = nil
        if let p = peripheral, p.identifier != rememberedID { remember(p.identifier) }
        notifyRetries = 0
        verifyRetries = 0
        incoming.removeAll()
        onEvent?(.open)
    }

    private func linkLost(_ reason: String?) {
        rx = nil
        tx = nil
        info = nil
        verifyRetries = 0
        incoming.removeAll()
        let wasOpen = isOpen
        isOpen = false
        if wasOpen { onEvent?(.closed(reason: reason)) }
        // A new box dropped the link before pairing finished: usually it is not showing a code
        // (Connect to App not open) or the code was wrong. Say so now instead of after the timeout.
        if !wasOpen, connectingID != nil, let p = peripheral, p.identifier != rememberedID {
            connectingID = nil
            if pairError == nil { pairError = Self.boxEndedHelp }
            backToRemembered()
            return
        }
        // Pending connect: iOS completes it whenever the box comes back in range.
        if let p = peripheral, p.identifier == rememberedID, radio == .on { central?.connect(p, options: nil) }
    }

    static let boxEndedHelp = "The box ended the pairing. On the box open CONNECT › Connect to App so it shows "
        + "a 6-digit code, then tap the box here again and type that code."

    /// Result of the encrypted read after subscribing. A cancelled or wrong passkey fails it:
    /// then the link is dropped instead of showing a box that sends nothing.
    private func pairingChecked(_ peripheral: CBPeripheral, ok: Bool, reason: String?) {
        if ok {
            linkReady()
        } else if verifyRetries < 1, let info, peripheral.state == .connected {
            // iOS can report the first read before its pairing finishes: ask once more.
            verifyRetries += 1
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard let self, peripheral.state == .connected else { return }
                peripheral.readValue(for: info)
            }
        } else {
            pairError = Self.wrongCodeHelp
            CameraLog.add("Box pairing not completed: \(reason ?? "no reason")")
            // Do not keep reconnecting (and prompting) on its own: a box that lost this phone's
            // bond is forgotten here; a new box was never remembered.
            connectingID = nil
            if peripheral.identifier == rememberedID { remember(nil) }
            central?.cancelPeripheralConnection(peripheral)
            linkLost(reason ?? "Pairing failed")
            backToRemembered()
        }
    }

    static let wrongCodeHelp = "Pairing was not completed. Enter the 6-digit code shown on the box. "
        + "If it keeps failing, open Settings › Bluetooth, tap ⓘ next to GEOPIX, choose Forget This Device, "
        + "then pair again here."

    /// TX notifications: 1 header byte (0x01 more, 0x00 last) + payload.
    private func receive(_ data: Data) {
        guard let header = data.first else { return }
        incoming.append(data.dropFirst())
        if incoming.count > 64 * 1024 { incoming.removeAll(); return }
        guard header == 0x00 else { return }
        let text = String(decoding: incoming, as: UTF8.self)
        incoming.removeAll()
        onEvent?(.text(text))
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
            } else if isOpen {
                linkLost("Bluetooth is off")
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let restored = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral]) ?? []
        MainActor.assumeIsolated {
            if let p = restored.first(where: { $0.identifier == rememberedID }) ?? restored.first {
                attach(p)
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? "Geopix box"
        let id = peripheral.identifier
        let rssi = RSSI.intValue
        MainActor.assumeIsolated {
            guard rssi < 0 else { return } // 127 = unavailable
            if let i = found.firstIndex(where: { $0.id == id }) {
                found[i].rssi = rssi
                found[i].name = name
            } else {
                found.append(Found(id: id, name: name, rssi: rssi))
            }
            found.sort { $0.rssi > $1.rssi }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            peripheral.discoverServices([Self.serviceUUID])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let reason = error?.localizedDescription
        MainActor.assumeIsolated {
            connectingID = nil
            linkLost(reason)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                                    timestamp: CFAbsoluteTime, isReconnecting: Bool, error: Error?) {
        let reason = error?.localizedDescription
        MainActor.assumeIsolated {
            if isReconnecting {
                rx = nil
                tx = nil
                if isOpen { isOpen = false; onEvent?(.closed(reason: reason)) }
            } else {
                linkLost(reason)
            }
        }
    }
}

// MARK: - CBPeripheralDelegate

extension BLELink: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
                linkLost(error?.localizedDescription ?? "This box has no Geopix Bluetooth service (update its firmware)")
                return
            }
            peripheral.discoverCharacteristics([Self.rxUUID, Self.txUUID, Self.infoUUID], for: service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            rx = service.characteristics?.first { $0.uuid == Self.rxUUID }
            tx = service.characteristics?.first { $0.uuid == Self.txUUID }
            info = service.characteristics?.first { $0.uuid == Self.infoUUID }
            guard let tx, rx != nil else {
                linkLost("Bluetooth service incomplete")
                return
            }
            // Encrypted characteristic: iOS runs pairing (passkey shown on the box) on first use.
            peripheral.setNotifyValue(true, for: tx)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        let failed = error != nil
        let isNotifying = characteristic.isNotifying
        MainActor.assumeIsolated {
            if !failed, isNotifying {
                // Subscribing alone does not need pairing on the box, so it proves nothing.
                // Read the encrypted info characteristic: it succeeds only once the passkey was
                // accepted (or a bonded phone restored encryption).
                if let info { peripheral.readValue(for: info) } else { linkReady() }
            } else if notifyRetries < 3, let tx {
                // Usually "insufficient authentication" while the pairing dialog is up: try again.
                notifyRetries += 1
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    guard let self, let p = self.peripheral, p.state == .connected else { return }
                    p.setNotifyValue(true, for: tx)
                }
            } else {
                pairError = Self.pairHelp
                linkLost(error?.localizedDescription ?? "Pairing failed")
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let uuid = characteristic.uuid
        let data = characteristic.value
        let reason = error?.localizedDescription
        MainActor.assumeIsolated {
            if uuid == Self.infoUUID {
                pairingChecked(peripheral, ok: reason == nil, reason: reason)
                return
            }
            guard reason == nil, let data, uuid == Self.txUUID, isOpen else { return }
            receive(data)
        }
    }
}
