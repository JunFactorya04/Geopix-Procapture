import XCTest
@testable import GeopixProCapture

@MainActor
final class MediaLibraryTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("MediaTest-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func bytes(_ n: Int, seed: UInt8 = 1) -> Data { Data((0..<n).map { UInt8(truncatingIfNeeded: $0) &+ seed }) }

    func testRawAndJPEGOfOneShotBecomeOneTile() async throws {
        let lib = MediaLibrary(folder: folder)
        try await lib.add(data: bytes(1000), name: "DSC01284.JPG", camera: "ILCE-7M4", source: .card)
        try await lib.add(data: bytes(4000), name: "DSC01284.ARW", camera: "ILCE-7M4", source: .card)
        XCTAssertEqual(lib.shots.count, 1)
        let shot = try XCTUnwrap(lib.shots.first)
        XCTAssertEqual(shot.badge, "ARW+JPG")
        XCTAssertEqual(shot.previewFile?.name, "DSC01284.JPG", "the JPEG is shown, not the RAW")
        XCTAssertEqual(shot.bytes, 5000)
    }

    func testSameFileTwiceIsSkippedButSameNameOnAnotherCameraIsKept() async throws {
        let lib = MediaLibrary(folder: folder)
        try await lib.add(data: bytes(500), name: "IMG_0001.JPG", camera: "EOS R6", source: .card)
        let again = try await lib.add(data: bytes(500), name: "IMG_0001.JPG", camera: "EOS R6", source: .card)
        XCTAssertNil(again)
        try await lib.add(data: bytes(500, seed: 9), name: "IMG_0001.JPG", camera: "EOS R5", source: .card)
        XCTAssertEqual(lib.shots.count, 2)
    }

    func testWrongSizeIsRejectedAndNothingIsStored() async throws {
        let lib = MediaLibrary(folder: folder)
        let tmp = folder.appendingPathComponent("x.partial")
        try bytes(800).write(to: tmp)
        do {
            try await lib.add(fileAt: tmp, name: "DSC00001.ARW", camera: "ILCE-7M4", source: .card, expectedBytes: 1000)
            XCTFail("a short file must not be accepted")
        } catch {}
        XCTAssertTrue(lib.shots.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tmp.path), "the partial file is cleaned up")
    }

    private func addCard(_ lib: MediaLibrary, _ data: Data, _ name: String, key: String, group: String) async throws -> MediaShot? {
        let tmp = folder.appendingPathComponent(UUID().uuidString + ".partial")
        try data.write(to: tmp)
        return try await lib.add(fileAt: tmp, name: name, camera: "ILCE-7M4", source: .card, cardKey: key, cardGroup: group)
    }

    func testSameNameInAnotherSlotIsKeptAndIdenticalBytesAreNot() async throws {
        let lib = MediaLibrary(folder: folder)
        _ = try await addCard(lib, bytes(500), "DSC00001.JPG", key: "slot1", group: "DSC00001#1")
        _ = try await addCard(lib, bytes(500, seed: 7), "DSC00001.JPG", key: "slot2", group: "DSC00001#2")
        XCTAssertEqual(lib.shots.count, 2, "two different photos that share a name")
        // The same photo again over another link.
        _ = try await addCard(lib, bytes(500), "DSC00001.JPG", key: "usb", group: "DSC00001#3")
        XCTAssertEqual(lib.shots.count, 2)
    }

    func testFileImportedBeforeCardKeysGetsItsKey() async throws {
        let lib = MediaLibrary(folder: folder)
        try await lib.add(data: bytes(500), name: "DSC00001.JPG", camera: "ILCE-7M4", source: .card)
        _ = try await addCard(lib, bytes(500), "DSC00001.JPG", key: "slot1", group: "DSC00001#1")
        XCTAssertEqual(lib.shots.count, 1)
        XCTAssertEqual(lib.shots.first?.files.first?.cardKey, "slot1")
    }

    func testDigestMatchesKnownSHA256() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("abc".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let (count, hex) = try MediaLibrary.digest(url)
        XCTAssertEqual(count, 3)
        XCTAssertEqual(hex, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testReopenKeepsShotsDropsMissingFilesAndCleansPartials() async throws {
        let lib = MediaLibrary(folder: folder)
        try await lib.add(data: bytes(300), name: "A.JPG", camera: "Cam", source: .card)
        try await lib.add(data: bytes(300, seed: 3), name: "B.JPG", camera: "Cam", source: .card)
        // B deleted in the Files app, a half-written file and an unknown file left behind.
        let b = try XCTUnwrap(lib.shots.first { $0.stem == "B" }?.files.first)
        try FileManager.default.removeItem(at: lib.url(of: b))
        try Data([1]).write(to: folder.appendingPathComponent("junk.partial"))
        try Data([2]).write(to: folder.appendingPathComponent("stray.JPG"))

        let reopened = MediaLibrary(folder: folder)
        XCTAssertEqual(reopened.shots.map(\.stem), ["A"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("junk.partial").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Unlisted/stray.JPG").path),
                      "unknown files are set aside, never deleted")
    }

    func testPhotosPicksAreMatchedByContentNotName() async throws {
        let lib = MediaLibrary(folder: folder)
        try await lib.add(fileAt: try temp(bytes(200)), name: "image.jpeg", camera: "iPhone Photos", source: .photos, byContent: true)
        try await lib.add(fileAt: try temp(bytes(200, seed: 5)), name: "image.jpeg", camera: "iPhone Photos", source: .photos, byContent: true)
        let dup = try await lib.add(fileAt: try temp(bytes(200)), name: "other.jpeg", camera: "iPhone Photos", source: .photos, byContent: true)
        XCTAssertNil(dup, "same bytes are not imported twice")
        XCTAssertEqual(lib.shots.count, 2, "same name, different photo: both kept")
        XCTAssertEqual(lib.shots.first?.title, "IMAGE")
    }

    func testRemoveDeletesOnlyTheAppCopy() async throws {
        let lib = MediaLibrary(folder: folder)
        let added = try await lib.add(data: bytes(100), name: "C.JPG", camera: "Cam", source: .card)
        let shot = try XCTUnwrap(added)
        let url = lib.url(of: try XCTUnwrap(shot.files.first))
        lib.remove([shot.id])
        XCTAssertTrue(lib.shots.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testStemAndShotName() {
        XCTAssertEqual(MediaLibrary.stem(of: "/ccapi/ver100/contents/sd/100CANON/img_0042.cr3"), "IMG_0042")
        XCTAssertTrue(CameraModel.shotFileName().hasPrefix("SHOT_"))
        XCTAssertTrue(CameraModel.shotFileName().hasSuffix(".JPG"))
    }

    private func temp(_ data: Data) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(UUID().uuidString + ".partial")
        try data.write(to: url)
        return url
    }
}
