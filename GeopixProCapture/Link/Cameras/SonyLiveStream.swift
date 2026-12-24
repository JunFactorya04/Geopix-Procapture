import Foundation

// Sony's own live-view connection: the camera pushes pictures over one long HTTP reply (port 60152 on
// the a7 IV and a6700), so nobody has to ask for each of them on the command channel. The address comes
// from property 0xD278. Written from public protocol notes (alpha2go, iphone-protocol-sniffer); a camera
// without it keeps the picture-by-picture way.

/// Splits the HTTP reply into JPEG pictures. Pure, fed with whatever the socket delivers.
struct SonyLiveStreamParser {
    struct Refused: LocalizedError {
        let status: String
        var errorDescription: String? { "Live stream refused: \(status)" }
    }

    static let largestFrame = 8 << 20

    private var raw = Data()
    private var body = Data()
    private var chunked: Bool?   // nil until the reply's header has arrived
    private var chunkLeft = 0

    mutating func feed(_ data: Data) throws -> [Data] {
        raw.append(data)
        if chunked == nil {
            guard let end = raw.firstRange(of: Data("\r\n\r\n".utf8)) else {
                if raw.count > 16_384 { throw Refused(status: "no HTTP header") }
                return []
            }
            let header = String(decoding: raw[raw.startIndex..<end.lowerBound], as: UTF8.self)
            let status = header.components(separatedBy: "\r\n").first ?? ""
            guard status.hasPrefix("HTTP/"), status.split(separator: " ").dropFirst().first == "200" else {
                throw Refused(status: String(status.prefix(60)))
            }
            chunked = header.lowercased().contains("transfer-encoding: chunked")
            raw = Data(raw[end.upperBound...])
        }
        if chunked == true {
            try unchunk()
        } else {
            body.append(raw)
            raw = Data()
        }
        return try frames()
    }

    /// Chunked transfer: "<hex length>\r\n<bytes>\r\n", over and over.
    private mutating func unchunk() throws {
        var at = raw.startIndex
        let newline = Data("\r\n".utf8)
        while at < raw.endIndex {
            if chunkLeft > 0 {
                let n = min(chunkLeft, raw.endIndex - at)
                body.append(raw[at..<(at + n)])
                at += n
                chunkLeft -= n
                continue
            }
            guard let end = raw[at...].firstRange(of: newline) else {
                if raw.endIndex - at > 256 { throw PTPError.badPacket("live stream chunk") }
                break
            }
            let line = String(decoding: raw[at..<end.lowerBound], as: UTF8.self)
            at = end.upperBound
            if line.isEmpty { continue } // the line end after a chunk
            let digits = line.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            guard let n = Int(digits, radix: 16), n >= 0, n <= Self.largestFrame * 4 else {
                throw PTPError.badPacket("live stream chunk")
            }
            if n == 0 { throw PTPError.closed } // the camera ended the stream
            chunkLeft = n
        }
        raw = Data(raw[at...])
    }

    /// A picture = u32 image offset, image size, info offset, info size, then both parts. Anything else
    /// is skipped up to the next JPEG.
    private mutating func frames() throws -> [Data] {
        var out: [Data] = []
        while body.count >= 16 {
            let start = body.startIndex
            let part = (0..<4).map { Int(body.le32(at: 4 * $0) ?? 0) }
            let total = max(part[0] + part[1], part[2] + part[3])
            let plausible = part[0] >= 16 && part[0] < 1 << 20 && part[1] > 0 && total <= Self.largestFrame
            if plausible {
                guard body.count >= part[0] + 2 else { break }
                if body.le16(at: part[0]) == 0xD8FF {
                    guard body.count >= total else { break }
                    out.append(Data(body[(start + part[0])..<(start + part[0] + part[1])]))
                    body = Data(body[(start + total)...])
                    continue
                }
            }
            guard let soi = body.firstRange(of: Data([0xFF, 0xD8, 0xFF])) else {
                body = Data(body.suffix(2))
                break
            }
            guard let eoi = body[soi.upperBound...].firstRange(of: Data([0xFF, 0xD9])) else {
                if body.count > Self.largestFrame { throw PTPError.badPacket("live stream picture") }
                break
            }
            out.append(Data(body[soi.lowerBound..<eoi.upperBound]))
            body = Data(body[eoi.upperBound...])
        }
        return out
    }
}

enum SonyLiveStream {
    struct Address: Equatable {
        let port: UInt16
        let path: String
    }

    /// What an a7 IV (firmware 6.01) was seen to use; tried when the camera does not name an address.
    static let usual = Address(port: 60152, path: "/liveviewstream?!N!*:*:image/jpeg:*!!!!!!!!")

    /// "http://localhost:60152/liveviewstream?…" (the camera calls itself localhost). Taken apart by
    /// hand: the path must go back to the camera exactly as it was written.
    static func address(_ text: String) -> Address? {
        guard text.hasPrefix("http://") else { return nil }
        let rest = text.dropFirst(7)
        guard let slash = rest.firstIndex(of: "/"), let colon = rest[..<slash].lastIndex(of: ":"),
              let port = UInt16(rest[rest.index(after: colon)..<slash]), port > 0 else { return nil }
        let path = String(rest[slash...])
        guard path.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7F }) else { return nil }
        return Address(port: port, path: path)
    }

    static func request(host: String, _ a: Address) -> Data {
        Data("GET \(a.path) HTTP/1.1\r\nHost: \(host):\(a.port)\r\nAccept: */*\r\n\r\n".utf8)
    }

    /// Runs until cancelled or the camera stops. Only the newest picture of each delivery is shown;
    /// `arrived` counts all of them.
    static func run(host: String, address: Address,
                    show: @escaping @MainActor @Sendable (_ jpeg: Data, _ arrived: Int) -> Void) async throws {
        let stream = PTPStream(host: host, port: address.port)
        try await withTaskCancellationHandler {
            defer { stream.close() }
            try await withTimeout(5, "live stream") { try await stream.open() }
            try await stream.send(request(host: host, address))
            var parser = SonyLiveStreamParser()
            while true {
                let data = try await stream.receive()
                try Task.checkCancellation()
                let pictures = try parser.feed(data)
                if let newest = pictures.last { await show(newest, pictures.count) }
            }
        } onCancel: {
            stream.close()
        }
    }
}

/// Keeps the stream open while it is wanted. A stream that stays silent, ends or is refused is given up
/// and tried again a few times; `tick` says whether pictures are coming, so the caller can ask for them
/// one by one meanwhile.
@MainActor
final class SonyLiveFeed {
    typealias Show = @MainActor @Sendable (_ jpeg: Data, _ arrived: Int) -> Void
    typealias Open = @Sendable (@escaping Show) async throws -> Void

    static let maxFailures = 3
    static let silence = 2.5
    static let firstPicture = 7.0

    private let open: Open
    private let show: (Data) -> Void
    private var task: Task<Void, Never>?
    private var run = 0
    private var openedAt = Date.distantPast
    private var lastPicture: Date?
    private(set) var failures = 0
    private var retryAt = Date.distantPast
    private var counted = 0
    private var countedFrom = Date()
    private var window = 5.0

    init(open: @escaping Open, show: @escaping (Data) -> Void) {
        self.open = open
        self.show = show
    }

    /// Called every round of the camera loop. True = live pictures arrive by themselves.
    func tick(wanted: Bool, now: Date = Date()) -> Bool {
        guard wanted else {
            stop()
            return false
        }
        if task != nil {
            let quiet = now.timeIntervalSince(lastPicture ?? openedAt)
            if quiet > (lastPicture == nil ? Self.firstPicture : Self.silence) {
                failed("no picture for \(Int(quiet)) s", now: now)
                return false
            }
            return lastPicture != nil
        }
        if failures < Self.maxFailures, now >= retryAt { start(now) }
        return false
    }

    func stop() {
        run += 1
        task?.cancel()
        task = nil
        lastPicture = nil
    }

    private func start(_ now: Date) {
        run += 1
        let mine = run
        openedAt = now
        lastPicture = nil
        let open = open
        task = Task { [weak self] in
            var reason = "ended"
            do {
                try await open { [weak self] jpeg, arrived in self?.received(jpeg, arrived, run: mine) }
            } catch {
                reason = error.localizedDescription
            }
            guard let self, self.run == mine else { return }
            self.failed(reason, now: Date())
        }
    }

    private func received(_ jpeg: Data, _ arrived: Int, run mine: Int) {
        guard run == mine else { return }
        let now = Date()
        if lastPicture == nil {
            CameraLog.add("Live stream running")
            (counted, countedFrom, window) = (0, now, 5)
        }
        lastPicture = now
        counted += arrived
        let elapsed = now.timeIntervalSince(countedFrom)
        if elapsed >= window {
            CameraLog.add(String(format: "Live stream: %.1f pictures/s, %d KB each", Double(counted) / elapsed, jpeg.count / 1024))
            (counted, countedFrom, window) = (0, now, 60)
        }
        show(jpeg)
    }

    private func failed(_ reason: String, now: Date) {
        // A stream that ran well for a while starts counting from zero again.
        if lastPicture != nil, now.timeIntervalSince(openedAt) > 30 { failures = 0 }
        stop()
        failures += 1
        retryAt = now.addingTimeInterval(failures == 1 ? 2 : 10)
        CameraLog.add("Live stream off (\(reason))" + (failures >= Self.maxFailures ? "; asking for each picture instead" : ""))
    }
}
