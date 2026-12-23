import XCTest
@testable import GeopixProCapture

/// Opening a card again: what was loaded stays, and the new listing brings it up to date.
@MainActor
final class CardSessionTests: XCTestCase {
    /// A camera whose listing and addresses change between visits, like a real one after a reconnect.
    private final class Camera {
        var stems: [Int]
        var locked: Set<Int> = []
        var visit = 0
        var busy = 0
        var asked = 0
        var thumbnails: [String] = []
        init(_ stems: [Int]) { self.stems = stems }

        func source(all: Bool = true, page: Int = 10) -> CardSource {
            var source = CardSource(id: "test", camera: "ILCE-7M4", detail: UUID().uuidString, list: { _ in [] },
                                    thumbnail: { [self] file in
                                        thumbnails.append(file.path)
                                        return UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).jpegData(withCompressionQuality: 1) { _ in }
                                    },
                                    original: { _ in throw URLError(.badURL) })
            source.listsAll = all
            source.pageFactory = { [self] in
                visit += 1
                let visit = visit, rows = stems, locked = locked
                var at = 0
                return CardPages { [self] in
                    asked += 1
                    if busy > 0 { busy -= 1; throw SonyCard.failure("923C", 0x2019) }
                    let part = rows[at..<min(at + page, rows.count)]
                    at += part.count
                    return CardPages.Batch(files: part.map {
                        CardFile(path: "v\(visit)/DSC\($0).JPG", protected: locked.contains($0), storage: "Slot 1",
                                 folder: "100", bytes: 10, stamp: "\($0)")
                    }, more: at < rows.count)
                }
            }
            return source
        }
    }

    private func settle(_ session: CardSession) async throws {
        for _ in 0..<300 where session.fetching { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(session.fetching)
    }

    func testWholeCardIsListedAndStaysWhenOpenedAgain() async throws {
        let camera = Camera(Array((1...45).reversed()))
        camera.locked = [3, 40]
        let source = camera.source()
        let session = CardSession(source)
        session.open(source, known: [])
        try await settle(session)
        XCTAssertEqual(session.shots.count, 45, "no scrolling needed for the whole list")
        XCTAssertEqual(session.shots.filter(\.protected).map(\.stem), ["DSC40", "DSC3"])
        session.close()

        // Between visits: a new shot, one deleted, one more locked.
        camera.stems = [46] + camera.stems.filter { $0 != 20 }
        camera.locked = [3, 40, 10]
        session.open(source, known: [])
        XCTAssertEqual(session.shots.count, 45, "the old list is there at once")
        XCTAssertEqual(session.shots.filter(\.protected).count, 2)
        XCTAssertFalse(session.shots.contains(where: \.confirmed), "old addresses are not used yet")
        XCTAssertTrue(session.checking)
        try await settle(session)
        XCTAssertFalse(session.checking)
        XCTAssertEqual(session.shots.map(\.stem), camera.stems.map { "DSC\($0)" })
        XCTAssertEqual(session.shots.filter(\.protected).map(\.stem), ["DSC40", "DSC10", "DSC3"])
        XCTAssertTrue(session.shots.allSatisfy { $0.confirmed && $0.preview.path.hasPrefix("v2/") })
        session.close()
    }

    func testSlowListingIsReadAgainOnlyAsDeepAsBefore() async throws {
        let camera = Camera(Array((1...100).reversed()))
        let source = camera.source(all: false)
        let session = CardSession(source)
        session.open(source, known: [])
        try await settle(session)
        XCTAssertEqual(session.shots.count, 10)
        session.loadMore()
        try await settle(session)
        XCTAssertEqual(session.shots.count, 20)
        session.open(source, known: [])
        try await settle(session)
        XCTAssertEqual(session.shots.count, 20)
        XCTAssertTrue(session.more)
        session.close()
    }

    func testBusyCameraIsAskedAgainOnce() async throws {
        let camera = Camera([2, 1])
        camera.busy = 1
        let source = camera.source(all: false)
        let session = CardSession(source)
        session.open(source, known: [])
        try await settle(session)
        XCTAssertEqual(session.shots.count, 2)
        XCTAssertNil(session.error)
        XCTAssertEqual(camera.asked, 2)
        session.close()
    }

    func testImportedMarksSurviveAReconnect() async throws {
        let camera = Camera([2, 1])
        let source = camera.source()
        let session = CardSession(source)
        session.open(source, known: [])
        try await settle(session)
        let key = source.key(session.shots[0].preview)
        session.open(source, known: [key])
        XCTAssertTrue(session.isImported(session.shots[0]))
        try await settle(session)
        XCTAssertTrue(session.isImported(session.shots[0]))
        XCTAssertFalse(session.isImported(session.shots[1]))
        session.close()
    }

    func testThumbnailComesFromTheCameraOnceAndNeverFromAnOldAddress() async throws {
        let camera = Camera([Int.random(in: 1_000_000...9_000_000)])
        let source = camera.source()
        let session = CardSession(source)
        let stem = camera.stems[0]
        let file = CardFile(path: "v0/DSC\(stem).JPG", storage: "Slot 1", folder: "100", bytes: 10, stamp: "\(stem)")
        let early = try await session.thumb(file, confirmed: false)
        XCTAssertNil(early)
        XCTAssertTrue(camera.thumbnails.isEmpty)
        let first = try await session.thumb(file, confirmed: true)
        XCTAssertNotNil(first)
        XCTAssertNotNil(session.cachedThumb(file))
        let again = try await session.thumb(file, confirmed: false)
        XCTAssertNotNil(again)
        XCTAssertEqual(camera.thumbnails.count, 1)
    }

    func testGateLetsTwoThroughAndDropsCancelled() async throws {
        let gate = ThumbGate(limit: 2)
        let one = await gate.enter(), two = await gate.enter()
        XCTAssertTrue(one && two)
        let gone = Task { await gate.enter() }
        let next = Task { await gate.enter() }
        try await Task.sleep(for: .milliseconds(50))
        gone.cancel()
        let left = await gone.value
        XCTAssertFalse(left, "a tile that scrolled away does not hold the queue")
        gate.leave()
        let through = await next.value
        XCTAssertTrue(through)
        gate.leave()
        gate.leave()
        XCTAssertTrue(gate.isIdle)
    }

    func testCacheKeyKeepsItsFormat() {
        // Import marks and pending files on the phone are stored under this text.
        XCTAssertEqual(CardCache.key("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}
