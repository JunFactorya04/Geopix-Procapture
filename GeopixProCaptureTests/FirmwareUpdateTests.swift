import CryptoKit
import Network
import XCTest
@testable import GeopixProCapture

final class FirmwareUpdateTests: XCTestCase {
    /// Same layout as a released `_firmware.bin`: S3 image header, app description, own SHA-256 at the end.
    private func image() -> Data {
        var bytes = [UInt8](repeating: 0x5A, count: 100 * 1024)
        bytes[0] = 0xE9
        bytes[12] = 9
        bytes[13] = 0
        bytes[23] = 1
        bytes.replaceSubrange(32..<36, with: [0x32, 0x54, 0xCD, 0xAB])
        let body = Data(bytes)
        return body + Data(SHA256.hash(data: body))
    }

    private func hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func testCompleteImagePasses() throws {
        let data = image()
        try FirmwareService.validate(data)
        try FirmwareService.validate(data, sha256: hex(data))
    }

    func testDamagedOrForeignFilesAreRefused() {
        let good = image()
        XCTAssertThrowsError(try FirmwareService.validate(good.dropLast(4096)), "cut short")
        var flipped = good
        flipped[50_000] ^= 1
        XCTAssertThrowsError(try FirmwareService.validate(flipped), "one wrong bit")
        XCTAssertThrowsError(try FirmwareService.validate(good, sha256: hex(flipped)), "not the published file")
        var merged = good
        merged[32] = 0
        XCTAssertThrowsError(try FirmwareService.validate(merged), "bootloader or merged full-flash file")
        var otherChip = good
        otherChip[12] = 0
        XCTAssertThrowsError(try FirmwareService.validate(otherChip), "ESP32, not S3")
        XCTAssertThrowsError(try FirmwareService.validate(Data()))
        XCTAssertThrowsError(try FirmwareService.validate(Data("404: Not Found".utf8)))
    }

    func testGitHubDigest() {
        let hash = String(repeating: "aB", count: 32)
        XCTAssertEqual(FirmwareService.sha256(digest: "sha256:" + hash), hash.lowercased())
        XCTAssertNil(FirmwareService.sha256(digest: "sha512:" + hash))
        XCTAssertNil(FirmwareService.sha256(digest: "sha256:12"))
    }

    @MainActor
    func testUploadOnlyToTheLinkedBoxInItsMenu() {
        XCTAssertEqual(BoxWiFiProbe.nextStep(nil, expected: "B"), .joinWiFi)
        XCTAssertEqual(BoxWiFiProbe.nextStep(.init(label: "A", mode: "MENU"), expected: "B"), .wrongBox("A"))
        XCTAssertEqual(BoxWiFiProbe.nextStep(.init(label: "B", mode: "CONNECT"), expected: "B"), .leaveMode)
        XCTAssertEqual(BoxWiFiProbe.nextStep(.init(label: "B", mode: "MENU"), expected: "B"), .upload)
        XCTAssertEqual(BoxWiFiProbe.nextStep(.init(label: "B", mode: "MENU"), expected: ""), .upload)
    }

    @MainActor
    func testProbeReadsTheBoxAndGivesUpQuickly() async throws {
        let box = try MockBox(reply: #"{"t":"snap","dev":{"fw":"v2.5"},"st":{"me":"B","mode":"CONNECT"}}"#)
        let port = try await box.start()
        let url = try XCTUnwrap(URL(string: "ws://127.0.0.1:\(port)/ws"))
        let answer = await BoxWiFiProbe.ask(url: url)
        XCTAssertEqual(answer, .init(label: "B", mode: "CONNECT"))
        box.stop()

        let silent = try MockBox(reply: nil)
        let silentPort = try await silent.start()
        let silentURL = try XCTUnwrap(URL(string: "ws://127.0.0.1:\(silentPort)/ws"))
        let start = Date()
        let nothing = await BoxWiFiProbe.ask(url: silentURL, timeout: .seconds(1))
        XCTAssertNil(nothing)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        silent.stop()
    }
}

/// A WebSocket server that answers the first message with `reply`, or never.
private final class MockBox {
    private let listener: NWListener
    private let reply: String?
    private var connections: [NWConnection] = []

    init(reply: String?) throws {
        self.reply = reply
        let params = NWParameters.tcp
        params.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0)
        listener = try NWListener(using: params, on: .any)
    }

    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            self.connections.append(connection)
            connection.start(queue: .main)
            connection.receiveMessage { _, _, _, _ in
                guard let reply = self.reply else { return }
                let context = NWConnection.ContentContext(identifier: "text", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
                connection.send(content: Data(reply.utf8), contentContext: context, isComplete: true, completion: .idempotent)
            }
        }
        listener.start(queue: .main)
        for _ in 0..<100 where (listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
        return try XCTUnwrap(listener.port?.rawValue)
    }

    func stop() {
        connections.forEach { $0.cancel() }
        listener.cancel()
    }
}
