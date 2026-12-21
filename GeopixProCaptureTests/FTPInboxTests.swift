import XCTest
import Network
import ImageIO
import UniformTypeIdentifiers
@testable import GeopixProCapture

/// A minimal FTP client over loopback, enough to act like a camera's FTP Transfer.
private final class TestFTPClient: @unchecked Sendable {
    let connection: NWConnection
    private var buffer = Data()
    private let queue = DispatchQueue(label: "test.ftp.client")

    init(port: UInt16) {
        connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
    }

    static func open(_ connection: NWConnection, queue: DispatchQueue) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            var done = false
            connection.stateUpdateHandler = { state in
                guard !done else { return }
                switch state {
                case .ready: done = true; c.resume()
                case .failed(let e): done = true; c.resume(throwing: e)
                default: break
                }
            }
            connection.start(queue: queue)
        }
    }

    func start() async throws { try await Self.open(connection, queue: queue) }

    func send(_ line: String) async throws {
        try await Self.send(connection, Data((line + "\r\n").utf8), final: false)
    }

    static func send(_ c: NWConnection, _ data: Data, final: Bool) async throws {
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            c.send(content: data, contentContext: final ? .finalMessage : .defaultMessage, isComplete: final, completion: .contentProcessed { e in
                if let e { k.resume(throwing: e) } else { k.resume() }
            })
        }
    }

    private func chunk() async throws -> Data? {
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Data?, Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, complete, error in
                if let error { k.resume(throwing: error) } else if let data, !data.isEmpty { k.resume(returning: data) } else { k.resume(returning: complete ? nil : Data()) }
            }
        }
    }

    /// One whole reply (multi-line replies end with "ddd ").
    func reply() async throws -> String {
        var lines: [String] = []
        while true {
            while let nl = buffer.firstIndex(of: 0x0A) {
                var line = buffer[buffer.startIndex..<nl]
                if line.last == 0x0D { line = line.dropLast() }
                buffer.removeSubrange(buffer.startIndex...nl)
                let text = String(decoding: line, as: UTF8.self)
                lines.append(text)
                let chars = Array(text)
                if chars.count >= 4, chars[0...2].allSatisfy(\.isNumber), chars[3] == " " { return lines.joined(separator: "\n") }
            }
            guard let more = try await chunk() else { return lines.joined(separator: "\n") }
            buffer.append(more)
        }
    }

    func command(_ line: String) async throws -> String {
        try await send(line)
        return try await reply()
    }

    /// Reads a data connection to its end.
    static func readAll(_ c: NWConnection) async throws -> Data {
        var out = Data()
        while true {
            let (data, complete): (Data?, Bool) = try await withCheckedThrowingContinuation { k in
                c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, complete, error in
                    if let error { k.resume(throwing: error) } else { k.resume(returning: (data, complete)) }
                }
            }
            if let data { out.append(data) }
            if complete { return out }
        }
    }
}

final class FTPInboxTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("FTPTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testPathsAndReplies() {
        XCTAssertEqual(FTPServer.resolve("DCIM/100MSDCF", from: "/"), "/DCIM/100MSDCF")
        XCTAssertEqual(FTPServer.resolve("../X/./y.ARW", from: "/DCIM/100MSDCF"), "/DCIM/X/y.ARW")
        XCTAssertEqual(FTPServer.resolve("../../..", from: "/A"), "/", "never above the root")
        XCTAssertEqual(FTPServer.resolve("/B//C/", from: "/A"), "/B/C")
        XCTAssertEqual(FTPServer.pasvReply(ip: "172.20.10.1", port: 2123), "227 Entering Passive Mode (172,20,10,1,8,75)")
        XCTAssertEqual(FTPServer.parsePort("172,20,10,3,195,80")?.0, "172.20.10.3")
        XCTAssertEqual(FTPServer.parsePort("172,20,10,3,195,80")?.1, 50000)
        XCTAssertNil(FTPServer.parsePort("1,2,3"))
        XCTAssertEqual(FTPInbox.displayName(make: "SONY", model: "ILCE-7M4"), "Sony ILCE-7M4")
        XCTAssertEqual(FTPInbox.displayName(make: "Canon", model: "Canon EOS R6m2"), "Canon EOS R6m2")
        XCTAssertEqual(FTPInbox.displayName(make: "NIKON CORPORATION", model: "NIKON Z 6_2"), "NIKON Z 6_2")
        XCTAssertEqual(FTPInbox.displayName(make: "FUJIFILM", model: "X-T5"), "Fujifilm X-T5")
        XCTAssertEqual(FTPInbox.displayName(make: nil, model: "X"), "X")
        XCTAssertNil(FTPServer.parsePort("300,2,3,4,5,6"))
        XCTAssertEqual(FTPServer.parseEPRT("|1|172.20.10.3|50123|")?.1, 50123)
    }

    /// A camera-like session: wrong password refused, then login, folders, passive upload, SIZE,
    /// extended passive listing, quit. The upload arrives whole and only after the camera closed it.
    func testCameraUploadsOverPassiveMode() async throws {
        let server = FTPServer(port: 0, user: "geopix", password: "123456", folder: folder)
        let (events, sink) = AsyncStream<FTPServer.Event>.makeStream()
        server.onEvent = { sink.yield($0) }
        server.start()
        defer { server.stop() }

        var it = events.makeAsyncIterator()
        var port: UInt16 = 0
        while let event = await it.next() {
            if case .ready(let p) = event { port = p; break }
            if case .failed(let m) = event { return XCTFail(m) }
        }
        XCTAssertGreaterThan(port, 0)

        let client = TestFTPClient(port: port)
        try await client.start()
        let hello = try await client.reply()
        XCTAssertTrue(hello.hasPrefix("220"), hello)
        let r1 = try await client.command("USER geopix")
        XCTAssertTrue(r1.hasPrefix("331"))
        let r2 = try await client.command("PASS 000000")
        XCTAssertTrue(r2.hasPrefix("530"), "wrong password refused")
        let r2b = try await client.command("PWD")
        XCTAssertTrue(r2b.hasPrefix("530"), "nothing before login")
        _ = try await client.command("USER geopix")
        let r3 = try await client.command("PASS 123456")
        XCTAssertTrue(r3.hasPrefix("230"), r3)
        let feat = try await client.command("FEAT")
        XCTAssertTrue(feat.contains("EPSV") && feat.hasSuffix("211 End"), feat)
        let r4 = try await client.command("TYPE I")
        XCTAssertTrue(r4.hasPrefix("200"))
        let mkd = try await client.command("MKD DCIM")
        XCTAssertTrue(mkd.hasPrefix("257"))
        _ = try await client.command("CWD DCIM")
        _ = try await client.command("CWD 100MSDCF")
        let pwd = try await client.command("PWD")
        XCTAssertTrue(pwd.contains("\"/DCIM/100MSDCF\""), pwd)
        let auth = try await client.command("AUTH TLS")
        XCTAssertTrue(auth.hasPrefix("534"), "secure FTP is refused with a hint")

        // Passive upload.
        let pasv = try await client.command("PASV")
        XCTAssertTrue(pasv.hasPrefix("227"), pasv)
        let nums = pasv.split(whereSeparator: { "(),".contains($0) }).compactMap { UInt16($0) }
        let dataPort = nums[nums.count - 2] << 8 | nums[nums.count - 1]
        XCTAssertTrue(pasv.contains("127,0,0,1"), "PASV names the address the camera used")
        let dataConn = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: dataPort)!, using: .tcp)
        try await TestFTPClient.open(dataConn, queue: DispatchQueue(label: "test.data"))
        let stor = try await client.command("STOR DSC01290.ARW")
        XCTAssertTrue(stor.hasPrefix("150"), stor)
        var payload = Data(count: 300_000)
        for i in payload.indices { payload[i] = UInt8(truncatingIfNeeded: i &* 31) }
        try await TestFTPClient.send(dataConn, payload, final: true)
        let done = try await client.reply()
        XCTAssertTrue(done.hasPrefix("226"), done)

        var receivedURL: URL?
        while let event = await it.next() {
            if case let .received(url, name, bytes) = event {
                XCTAssertEqual(name, "DSC01290.ARW")
                XCTAssertEqual(bytes, 300_000)
                receivedURL = url
                break
            }
        }
        let url = try XCTUnwrap(receivedURL)
        XCTAssertEqual(try Data(contentsOf: url), payload, "file arrives byte for byte")

        let size = try await client.command("SIZE DSC01290.ARW")
        XCTAssertEqual(size, "213 300000")
        let rest = try await client.command("REST 1000")
        XCTAssertTrue(rest.hasPrefix("502"), "resume is refused so the camera resends the whole file")

        // Extended passive listing of the folder.
        let epsv = try await client.command("EPSV")
        XCTAssertTrue(epsv.hasPrefix("229"), epsv)
        let ePort = UInt16(epsv.split(separator: "|").compactMap { UInt16($0) }.first ?? 0)
        let listConn = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: ePort)!, using: .tcp)
        try await TestFTPClient.open(listConn, queue: DispatchQueue(label: "test.list"))
        let list = try await client.command("LIST")
        XCTAssertTrue(list.hasPrefix("150"), list)
        let listing = String(decoding: try await TestFTPClient.readAll(listConn), as: UTF8.self)
        XCTAssertTrue(listing.contains("DSC01290.ARW") && listing.contains("300000"), listing)
        let listDone = try await client.reply()
        XCTAssertTrue(listDone.hasPrefix("226"), listDone)

        let retr = try await client.command("RETR DSC01290.ARW")
        XCTAssertTrue(retr.hasPrefix("550"), "nothing is served back")
        let bye = try await client.command("QUIT")
        XCTAssertTrue(bye.hasPrefix("221"))
    }

    /// An upload cut off before the camera finished is thrown away, never added.
    func testCutUploadIsDropped() async throws {
        let server = FTPServer(port: 0, user: "u", password: "p", folder: folder)
        let (events, sink) = AsyncStream<FTPServer.Event>.makeStream()
        server.onEvent = { sink.yield($0) }
        server.start()
        defer { server.stop() }
        var it = events.makeAsyncIterator()
        var port: UInt16 = 0
        while let event = await it.next() { if case .ready(let p) = event { port = p; break } }

        let client = TestFTPClient(port: port)
        try await client.start()
        _ = try await client.reply()
        _ = try await client.command("USER u")
        _ = try await client.command("PASS p")
        let epsv = try await client.command("EPSV")
        let ePort = UInt16(epsv.split(separator: "|").compactMap { UInt16($0) }.first ?? 0)
        let dataConn = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: ePort)!, using: .tcp)
        try await TestFTPClient.open(dataConn, queue: DispatchQueue(label: "test.cut"))
        _ = try await client.command("STOR DSC00001.JPG")
        try await TestFTPClient.send(dataConn, Data(repeating: 7, count: 50_000), final: false)
        try await Task.sleep(for: .milliseconds(300))
        client.connection.cancel()   // the camera lost the network

        var failed = false
        while let event = await it.next() {
            if case .received = event { XCTFail("a cut file must not be handed over") }
            if case .receiveFailed(let name) = event { XCTAssertEqual(name, "DSC00001.JPG"); failed = true; break }
        }
        XCTAssertTrue(failed)
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".partial") }
        XCTAssertTrue(left.isEmpty, "the half file is deleted")
    }

    /// A received JPEG + RAW pair lands in Media as one shot under the camera model from EXIF.
    @MainActor
    func testReceivedFilesBecomeOneShot() async throws {
        let library = MediaLibrary(folder: folder.appendingPathComponent("lib", isDirectory: true))
        let inbox = FTPInbox(library: library)

        func tagged(_ name: String) throws -> URL {
            let url = folder.appendingPathComponent(UUID().uuidString + ".partial")
            let ctx = CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.setFillColor(CGColor(red: 0.8, green: 0.5, blue: 0.2, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
            let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "SONY", kCGImagePropertyTIFFModel: "ILCE-7M4"]] as CFDictionary)
            XCTAssertTrue(CGImageDestinationFinalize(dest))
            return url
        }

        let jpg = try tagged("DSC01296.JPG")
        let jpgBytes = (try FileManager.default.attributesOfItem(atPath: jpg.path)[.size] as? Int64) ?? 0
        await inbox.accept(fileAt: jpg, name: "DSC01296.JPG", bytes: jpgBytes)
        // A RAW stand-in (no EXIF readable): still paired by name? Only with the same camera, so
        // give it the same EXIF.
        let raw = try tagged("DSC01296.ARW")
        let rawBytes = (try FileManager.default.attributesOfItem(atPath: raw.path)[.size] as? Int64) ?? 0
        await inbox.accept(fileAt: raw, name: "DSC01296.ARW", bytes: rawBytes)

        XCTAssertEqual(library.shots.count, 1, "JPEG and RAW of one press are one shot")
        let shot = try XCTUnwrap(library.shots.first)
        XCTAssertEqual(shot.camera, "Sony ILCE-7M4", "named like Live View names it")
        XCTAssertEqual(shot.source, .ftp)
        XCTAssertEqual(shot.badge, "ARW+JPG")
        XCTAssertEqual(inbox.received.map(\.status), [.added, .added])

        // The camera sends it again: kept once.
        let again = try tagged("DSC01296.JPG")
        await inbox.accept(fileAt: again, name: "DSC01296.JPG", bytes: jpgBytes)
        XCTAssertEqual(inbox.received.first?.status, .duplicate)
        XCTAssertEqual(library.shots.first?.files.count, 2)
        // Wrong size (cut by the network after a 226 lie): refused.
        let short = try tagged("DSC01297.JPG")
        await inbox.accept(fileAt: short, name: "DSC01297.JPG", bytes: 5)
        XCTAssertEqual(inbox.received.first?.status, .failed)
    }
}
