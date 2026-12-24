import Network
import XCTest
@testable import GeopixProCapture

final class SonyLiveStreamTests: XCTestCase {
    private func jpeg(_ n: Int) -> Data {
        Data([0xFF, 0xD8, 0xFF, 0xE0]) + Data(repeating: UInt8(n % 200), count: n) + Data([0xFF, 0xD9])
    }

    /// One picture as the a6700 sends it: four u32, the JPEG, then the camera's own info block.
    private func frame(_ jpeg: Data, info: Int = 136) -> Data {
        var d = Data()
        for v in [16, jpeg.count, 16 + jpeg.count, info] { d.appendLE(UInt32(v)) }
        return d + jpeg + Data(count: info)
    }

    private func reply(_ parts: [Data]) -> Data {
        var d = Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nContent-Type: image/jpeg\r\n\r\n".utf8)
        for part in parts {
            d.append(Data((String(part.count, radix: 16) + "\r\n").utf8))
            d.append(part)
            d.append(Data("\r\n".utf8))
        }
        return d
    }

    func testPicturesSurviveAnyPacketSize() throws {
        let pictures = [jpeg(100), jpeg(5_000), jpeg(40_000), jpeg(7)]
        let wire = reply(pictures.map { frame($0) })
        for step in [7, 1_000, 1 << 20] {
            var parser = SonyLiveStreamParser()
            var got: [Data] = []
            for i in stride(from: 0, to: wire.count, by: step) {
                got += try parser.feed(wire.subdata(in: i..<min(i + step, wire.count)))
            }
            XCTAssertEqual(got, pictures, "\(step) bytes at a time")
        }
    }

    func testUnknownHeaderStillShowsThePicture() throws {
        var parser = SonyLiveStreamParser()
        let wire = reply([Data(count: 88) + jpeg(500), Data(repeating: 9, count: 88) + jpeg(600)])
        XCTAssertEqual(try parser.feed(wire), [jpeg(500), jpeg(600)])
    }

    func testRefusals() {
        for bad in ["HTTP/1.1 404 Not Found\r\n\r\n", "SSH-2.0\r\n\r\n"] {
            var parser = SonyLiveStreamParser()
            XCTAssertThrowsError(try parser.feed(Data(bad.utf8)))
        }
    }

    func testAddress() {
        XCTAssertEqual(SonyLiveStream.address("http://localhost:60152/liveviewstream?!N!*:*:image/jpeg:*!!!!!!!!"), SonyLiveStream.usual)
        for bad in ["", "http://localhost/x", "ftp://a:1/", "http://a:99999/x", "http://a:1/x y"] {
            XCTAssertNil(SonyLiveStream.address(bad), bad)
        }
    }

    @MainActor
    func testAStreamThatIsRefusedIsGivenUp() async throws {
        let feed = SonyLiveFeed(open: { _ in throw PTPError.closed }, show: { _ in })
        var now = Date()
        for _ in 0..<10 {
            XCTAssertFalse(feed.tick(wanted: true, now: now), "pictures are asked for one by one")
            try await Task.sleep(for: .milliseconds(30))
            now += 11
        }
        XCTAssertEqual(feed.failures, SonyLiveFeed.maxFailures)
    }

    /// Through a real socket: a small camera on this device sends pictures, then goes silent.
    @MainActor
    func testStreamOverASocket() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        defer { listener.cancel() }
        let pictures = (1...5).map { jpeg($0 * 1_000) }
        let wire = reply(pictures.map { frame($0) })
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                guard let data, String(decoding: data, as: UTF8.self).hasPrefix("GET /live?a HTTP/1.1\r\n") else { return connection.cancel() }
                connection.send(content: wire, completion: .contentProcessed { _ in })
            }
        }
        listener.start(queue: .global())
        for _ in 0..<100 where (listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
        let port = try XCTUnwrap(listener.port?.rawValue)

        var shown: [Data] = []
        let feed = SonyLiveFeed(open: { show in
            try await SonyLiveStream.run(host: "127.0.0.1", address: .init(port: port, path: "/live?a"), show: show)
        }, show: { shown.append($0) })
        XCTAssertFalse(feed.tick(wanted: true))
        for _ in 0..<200 where shown.last != pictures.last { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(shown.last, pictures.last)
        XCTAssertTrue(feed.tick(wanted: true))
        XCTAssertFalse(feed.tick(wanted: true, now: Date().addingTimeInterval(SonyLiveFeed.silence + 1)), "a silent stream is dropped")
        feed.stop()
    }
}
