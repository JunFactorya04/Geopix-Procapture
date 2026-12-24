import Foundation
import Network

// PTP over IP (ISO 15740 / CIPA DC-005): a command channel and an event channel, both TCP to port 15740.
// Brand-neutral; Sony's vendor commands live in SonyPTPTransport.

enum PTPError: LocalizedError {
    case timeout(String)
    case closed
    case initFailed(UInt32)
    case badPacket(String)
    case response(UInt16, String)

    var errorDescription: String? {
        switch self {
        case .timeout(let what): return "The camera did not answer (\(what))"
        case .closed: return "The camera closed the connection"
        case .initFailed(let reason):
            return reason == 1 ? "The camera refused this phone. Turn Access Authen. off and pair the phone on the camera"
                               : "The camera refused the connection (\(reason))"
        case .badPacket(let what): return "Unexpected data from the camera (\(what))"
        case .response(let code, let op): return String(format: "Camera answered 0x%04X to %@", code, op)
        }
    }
}

enum PTPIP {
    static let port: UInt16 = 15740

    enum PacketType: UInt32 {
        case initCommandRequest = 1, initCommandAck, initEventRequest, initEventAck, initFail
        case operationRequest, operationResponse, event, startData, data, cancel, endData
        case probeRequest, probeResponse
    }

    struct Packet: Equatable {
        let type: UInt32
        let payload: Data
    }

    enum Op {
        static let openSession: UInt16 = 0x1002
        static let closeSession: UInt16 = 0x1003
        static let getStorageIDs: UInt16 = 0x1004
        static let getObjectHandles: UInt16 = 0x1007
        static let getObjectInfo: UInt16 = 0x1008
        static let getObject: UInt16 = 0x1009
        static let getThumb: UInt16 = 0x100A
    }

    enum Event {
        static let propertyChanged: UInt16 = 0x4006
        static let sonyPropertyChanged: UInt16 = 0xC203
    }

    static let responseOK: UInt16 = 0x2001

    // MARK: Packets

    static func packet(_ type: PacketType, _ payload: Data = Data()) -> Data {
        var d = Data()
        d.appendLE(UInt32(8 + payload.count))
        d.appendLE(type.rawValue)
        d.append(payload)
        return d
    }

    static func initCommandRequest(guid: [UInt8], name: String) -> Data {
        var p = Data(guid.prefix(16))
        while p.count < 16 { p.append(0) }
        p.appendUTF16Z(name)
        p.appendLE(UInt32(0x0001_0000)) // protocol version 1.0
        return packet(.initCommandRequest, p)
    }

    static func initEventRequest(connection: UInt32) -> Data {
        var p = Data()
        p.appendLE(connection)
        return packet(.initEventRequest, p)
    }

    /// `dataPhase`: 1 = no data or data from the camera, 2 = data to the camera.
    static func operationRequest(_ code: UInt16, transaction: UInt32, params: [UInt32], dataOut: Bool) -> Data {
        var p = Data()
        p.appendLE(UInt32(dataOut ? 2 : 1))
        p.appendLE(code)
        p.appendLE(transaction)
        for v in params.prefix(5) { p.appendLE(v) }
        return packet(.operationRequest, p)
    }

    static func dataOut(_ payload: Data, transaction: UInt32) -> Data {
        var start = Data()
        start.appendLE(transaction)
        start.appendLE(UInt64(payload.count))
        var end = Data()
        end.appendLE(transaction)
        end.append(payload)
        return packet(.startData, start) + packet(.endData, end)
    }

    /// Name and connection number from an Init Command Ack.
    static func parseInitAck(_ payload: Data) -> (connection: UInt32, name: String)? {
        guard payload.count >= 20, let connection = payload.le32(at: 0) else { return nil }
        let name = payload.utf16Z(at: 20)
        return (connection, name)
    }

    /// The 16-byte GUID the camera sends in its Init Command Ack, as hex; nil when it leaves it blank.
    static func cameraID(_ payload: Data) -> String? {
        guard payload.count >= 20 else { return nil }
        let guid = payload.dropFirst(4).prefix(16)
        guard !guid.allSatisfy({ $0 == 0 }), !guid.allSatisfy({ $0 == 0xFF }) else { return nil }
        return guid.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - TCP stream with exact reads

/// One TCP connection; `read` is only ever called by one caller at a time (the client serialises).
final class PTPStream: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "geopix.ptpip")
    private var buffer = Data()

    init(host: String, port: UInt16) {
        let params = NWParameters.tcp
        // Never over cellular: when iOS sees the camera's WiFi has no internet it may route new
        // traffic to 4G/5G, which looks like a frozen picture. (Not .wifi only: Personal Hotspot
        // clients sit on a bridge interface.)
        params.prohibitedInterfaceTypes = [.cellular]
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.noDelay = true
            tcp.connectionTimeout = 6
            tcp.enableKeepalive = true
        }
        connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? 15740, using: params)
    }

    func open() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let once = OnceFlag()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.claim() { cont.resume() }
                case .failed(let error), .waiting(let error):
                    if once.claim() { cont.resume(throwing: error) }
                case .cancelled:
                    if once.claim() { cont.resume(throwing: PTPError.closed) }
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            })
        }
    }

    func read(_ count: Int) async throws -> Data {
        while buffer.count < count { buffer.append(try await receive()) }
        let out = buffer.prefix(count)
        buffer.removeFirst(count)
        return Data(out)
    }

    /// Whatever arrives next (live-view stream: its length is not known in advance).
    func receive() async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1024 * 1024) { data, _, isComplete, error in
                if let error { cont.resume(throwing: error); return }
                if let data, !data.isEmpty { cont.resume(returning: data); return }
                if isComplete { cont.resume(throwing: PTPError.closed); return }
                cont.resume(returning: Data())
            }
        }
    }

    func readPacket() async throws -> PTPIP.Packet {
        let header = try await read(8)
        guard let length = header.le32(at: 0), let type = header.le32(at: 4), length >= 8, length < 64 * 1024 * 1024 else {
            throw PTPError.badPacket("header")
        }
        let payload = length > 8 ? try await read(Int(length) - 8) : Data()
        return PTPIP.Packet(type: type, payload: payload)
    }

    func close() {
        connection.stateUpdateHandler = nil
        connection.cancel()
    }
}

// MARK: - Client

/// PTP/IP session: connect, open a session, run one transaction at a time.
actor PTPIPClient {
    struct Response {
        let code: UInt16
        let params: [UInt32]
        let data: Data
        var ok: Bool { code == PTPIP.responseOK }
    }

    private var command: PTPStream?
    private var event: PTPStream?
    private var eventTask: Task<Void, Never>?
    private var transactionID: UInt32 = 0
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var cameraName = ""
    private(set) var cameraID: String?
    /// The camera said a setting changed since `takeChange` last asked.
    private var changed = false
    /// This camera announces changes, so its settings need no constant polling.
    private var announces = false

    /// False once the session ended (closed, timed out, refused).
    var isOpen: Bool { command != nil }

    func takeChange() -> (changed: Bool, announces: Bool) {
        defer { changed = false }
        return (changed, announces)
    }

    /// How long the user has to choose OK on the camera when it asks to pair.
    static let pairingSeconds = 40.0

    /// A fixed per-install GUID, so the camera can remember this phone after the first pairing.
    static var guid: [UInt8] {
        let key = "ptpip.guid"
        if let s = UserDefaults.standard.string(forKey: key), let u = UUID(uuidString: s) { return u.bytes }
        let u = UUID()
        UserDefaults.standard.set(u.uuidString, forKey: key)
        return u.bytes
    }

    func connect(host: String, name: String, timeout: Double = 8) async throws {
        CameraLog.add("PTP/IP connect \(host):\(PTPIP.port)")
        let cmd = try await openCommand(host: host, timeout: timeout)
        try await cmd.send(PTPIP.initCommandRequest(guid: Self.guid, name: name))
        // The camera may wait for the user to accept the connection on its screen.
        let ack = try await withTimeout(Self.pairingSeconds, "pairing") { try await cmd.readPacket() }
        CameraLog.add("PTP init ack type \(ack.type), \(ack.payload.count) bytes")
        if ack.type == PTPIP.PacketType.initFail.rawValue { throw PTPError.initFailed(ack.payload.le32(at: 0) ?? 0) }
        guard ack.type == PTPIP.PacketType.initCommandAck.rawValue, let info = PTPIP.parseInitAck(ack.payload) else {
            throw PTPError.badPacket("init ack")
        }
        cameraName = info.name
        cameraID = PTPIP.cameraID(ack.payload)
        CameraLog.add("PTP camera \"\(info.name)\", connection \(info.connection)")

        let evt = PTPStream(host: host, port: PTPIP.port)
        event = evt
        try await withTimeout(timeout, "event channel") { try await evt.open() }
        try await evt.send(PTPIP.initEventRequest(connection: info.connection))
        let evAck = try await withTimeout(timeout, "event ack") { try await evt.readPacket() }
        guard evAck.type == PTPIP.PacketType.initEventAck.rawValue else { throw PTPError.badPacket("event ack") }
        startEventLoop(evt)

        // OpenSession uses transaction 0; numbering then starts at 1.
        let r = try await transaction(PTPIP.Op.openSession, params: [1], name: "OpenSession", fixedTransaction: 0)
        guard r.ok || r.code == 0x201E /* session already open */ else { throw PTPError.response(r.code, "OpenSession") }
    }

    /// Some bodies open the port about a second after the phone joined their WiFi: a quick refusal
    /// is asked again, a silent address is not.
    private func openCommand(host: String, timeout: Double) async throws -> PTPStream {
        var tries = 0
        while true {
            let stream = PTPStream(host: host, port: PTPIP.port)
            command = stream
            do {
                try await withTimeout(timeout, "connect") { try await stream.open() }
                return stream
            } catch let error as NWError where tries < 2 {
                tries += 1
                stream.close()
                CameraLog.add("PTP/IP refused (\(error.localizedDescription)), try \(tries + 1)")
                try await Task.sleep(for: .milliseconds(800))
                guard command === stream else { throw PTPError.closed } // closed by the user meanwhile
            }
        }
    }

    func close() {
        eventTask?.cancel()
        command?.close()
        event?.close()
        command = nil
        event = nil
    }

    /// Runs one operation. Transactions never overlap: callers queue here.
    func transaction(_ code: UInt16, params: [UInt32] = [], dataOut: Data? = nil, name: String = "",
                     timeout: Double = 6, fixedTransaction: UInt32? = nil) async throws -> Response {
        while busy { await withCheckedContinuation { waiters.append($0) } }
        busy = true
        defer {
            busy = false
            if !waiters.isEmpty { waiters.removeFirst().resume() }
        }
        guard let command else { throw PTPError.closed }
        let tid: UInt32
        if let fixedTransaction { tid = fixedTransaction } else { transactionID &+= 1; tid = transactionID }
        let label = name.isEmpty ? String(format: "0x%04X", code) : name

        var out = PTPIP.operationRequest(code, transaction: tid, params: params, dataOut: dataOut != nil)
        if let dataOut { out += PTPIP.dataOut(dataOut, transaction: tid) }
        try await command.send(out)

        do {
            let r = try await readResponse(command, timeout: timeout, label: label)
            let params = params.map { String(format: "0x%X", $0) }.joined(separator: ",")
            CameraLog.step("PTP \(label)(\(params))", r.ok ? "OK" : String(format: "0x%04X, %d bytes", r.code, r.data.count))
            return r
        } catch {
            CameraLog.add("PTP \(label) failed: \(error.localizedDescription)")
            close() // a half-read packet would corrupt every later transaction
            throw error
        }
    }

    private func readResponse(_ command: PTPStream, timeout: Double, label: String) async throws -> Response {
        try await withTimeout(timeout, label) {
            var incoming = Data()
            while true {
                let p = try await command.readPacket()
                switch PTPIP.PacketType(rawValue: p.type) {
                case .startData:
                    incoming.removeAll(keepingCapacity: true)
                case .data, .endData:
                    incoming.append(p.payload.dropFirst(4)) // transaction id
                case .operationResponse:
                    let rc = p.payload.le16(at: 0) ?? 0
                    var params: [UInt32] = []
                    var o = 6
                    while o + 4 <= p.payload.count { params.append(p.payload.le32(at: o) ?? 0); o += 4 }
                    return Response(code: rc, params: params, data: incoming)
                case .probeRequest:
                    try await command.send(PTPIP.packet(.probeResponse))
                default:
                    continue
                }
            }
        }
    }

    private func noteEvent(_ code: UInt16) {
        guard code == PTPIP.Event.sonyPropertyChanged || code == PTPIP.Event.propertyChanged else { return }
        if !announces { CameraLog.add(String(format: "Camera announces changes (event 0x%04X)", code)) }
        announces = true
        changed = true
    }

    private func startEventLoop(_ stream: PTPStream) {
        eventTask = Task {
            while !Task.isCancelled {
                guard let p = try? await stream.readPacket() else { return }
                if p.type == PTPIP.PacketType.probeRequest.rawValue {
                    try? await stream.send(PTPIP.packet(.probeResponse))
                }
                if p.type == PTPIP.PacketType.event.rawValue, let code = p.payload.le16(at: 0) {
                    noteEvent(code)
                }
            }
        }
    }
}

/// Runs `body`, failing with `PTPError.timeout` after `seconds`. A read that never returns is left
/// behind, so callers close the connection after a timeout.
func withTimeout<T: Sendable>(_ seconds: Double, _ what: String, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
    let once = OnceFlag()
    return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<T, Error>) in
        let work = Task {
            do {
                let v = try await body()
                if once.claim() { cont.resume(returning: v) }
            } catch {
                if once.claim() { cont.resume(throwing: error) }
            }
        }
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            if once.claim() {
                work.cancel()
                cont.resume(throwing: PTPError.timeout(what))
            }
        }
    }
}

final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

// MARK: - Little-endian helpers

extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ v: T) {
        Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) }
    }

    mutating func appendUTF16Z(_ s: String) {
        for u in s.utf16 { appendLE(u) }
        appendLE(UInt16(0))
    }

    func le<T: FixedWidthInteger>(_: T.Type, at offset: Int) -> T? {
        let size = MemoryLayout<T>.size
        guard offset >= 0, offset + size <= count else { return nil }
        var v: T = 0
        for i in 0..<size { v |= T(self[startIndex + offset + i]) << (8 * i) }
        return v
    }

    func le16(at o: Int) -> UInt16? { le(UInt16.self, at: o) }
    func le32(at o: Int) -> UInt32? { le(UInt32.self, at: o) }

    /// Null-terminated UTF-16LE string.
    func utf16Z(at offset: Int) -> String {
        var units: [UInt16] = []
        var o = offset
        while let u = le16(at: o), u != 0 { units.append(u); o += 2 }
        return String(decoding: units, as: UTF16.self)
    }
}

extension UUID {
    var bytes: [UInt8] { withUnsafeBytes(of: uuid) { Array($0) } }
}
