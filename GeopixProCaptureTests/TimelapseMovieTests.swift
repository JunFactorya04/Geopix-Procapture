import XCTest
import AVFoundation
import ImageIO
@testable import GeopixProCapture

/// A run of photos becomes a video: evening out the light, leaving out test photos, the log, 4K copies.
final class TimelapseMovieTests: XCTestCase {
    // MARK: Light

    /// A sunset the ramp followed in 1/3 stops: a sawtooth on a slope.
    private let teeth: [Double] = (0..<600).map { (i: Int) -> Double in
        let slope = Double(i) / 400, tooth = Double(i % 15) / 45
        return -2.33 - slope - tooth
    }

    private func jump(_ y: [Double]) -> Double { zip(y, y.dropFirst()).map { (a: Double, b: Double) -> Double in abs(b - a) }.max() ?? 0 }

    func testStepsOfTheRampDisappear() {
        XCTAssertGreaterThan(jump(teeth), 0.3)
        let strong = zip(teeth, Deflicker.strong.gains(teeth)).map { $0 + $1 }
        XCTAssertLessThan(jump(strong), 0.02)
        XCTAssertEqual(strong[0] - strong[599], 1.5, accuracy: 0.15, "the sunset itself stays")
        XCTAssertEqual(Deflicker.off.gains(teeth), teeth.map { _ in 0 })
    }

    func testOnePhotoWithHeadlightsDoesNotBrightenItsNeighbours() {
        var y = [Double](repeating: -3, count: 101)
        y[50] = -1.6
        let gains = Deflicker.strong.gains(y)
        XCTAssertLessThan((gains[..<50] + gains[51...]).map(abs).max() ?? 1, 0.02)
        XCTAssertEqual(gains[50], -Deflicker.limit, accuracy: 0.001)
    }

    func testStarFocusPhotosAreLeftOut() {
        let night = ExposureRamp.Exposure(shutter: 13, iso: 640), test = ExposureRamp.Exposure(shutter: 2, iso: 6400)
        let row: [ExposureRamp.Exposure?] = [night, night, test, test, test, night, .init(shutter: 13, iso: 800), nil, night]
        XCTAssertEqual(Deflicker.testShots(row), [2, 3, 4])
        XCTAssertEqual(Deflicker.testShots([night, test, test]), [], "the exposure never came back: not a pause")
        let dawn = (0..<40).map { (i: Int) -> ExposureRamp.Exposure? in .init(shutter: 13 / pow(2.0, Double(i) / 3), iso: 100) }
        XCTAssertEqual(Deflicker.testShots(dawn), [])
    }

    func testFillsFromFirstToLast() {
        XCTAssertEqual(PickRange.filled([2, 5], in: Array(1...9)), [2, 3, 4, 5])
        XCTAssertNil(PickRange.filled([2, 3], in: Array(1...9)))
        XCTAssertNil(PickRange.filled([2], in: Array(1...9)))
    }

    // END OF PURE TESTS

    // MARK: Files

    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("Movie-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func photo(_ grey: CGFloat, second: Int, width: Int = 600, height: Int = 400) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(srgbRed: grey, green: grey, blue: grey, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let target = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        let exif: [CFString: Any] = [kCGImagePropertyExifDateTimeOriginal: String(format: "2026:12:25 18:03:%02d", second),
                                     kCGImagePropertyExifOffsetTimeOriginal: "+08:00",
                                     kCGImagePropertyExifExposureTime: 0.5, kCGImagePropertyExifISOSpeedRatings: [400]]
        CGImageDestinationAddImage(target, try XCTUnwrap(context.makeImage()), [kCGImagePropertyExifDictionary: exif] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(target))
        return data as Data
    }

    func testCopyIsSmallAndKeepsTimeAndExposure() throws {
        let out = folder.appendingPathComponent("a.jpg")
        let facts = try XCTUnwrap(PhotoProxy.make(from: photo(0.5, second: 11, width: 4800, height: 3200), to: out, pixels: PhotoProxy.videoPixels))
        XCTAssertEqual(facts.width, 3840)
        XCTAssertEqual(facts.height, 2560)
        let again = try XCTUnwrap(PhotoProxy.facts(of: out))
        XCTAssertEqual(again.taken, "2026:12:25 18:03:11")
        XCTAssertEqual(again.exposure, .init(shutter: 0.5, iso: 400))
        XCTAssertEqual(again.level, facts.level, accuracy: 0.05)
        // 18:03:11 in Taipei is 10:03:11 UTC.
        XCTAssertEqual(again.date, ISO8601DateFormatter().date(from: "2026-12-25T10:03:11Z"))
    }

    /// Sorted by time, evened out, cut to 16:9, one picture per photo.
    @MainActor
    func testWritesTheVideo() async throws {
        var frames: [TimelapseMovie.Frame] = []
        for i in (0..<12).reversed() {
            let url = folder.appendingPathComponent("\(i).jpg")
            let facts = try XCTUnwrap(PhotoProxy.make(from: photo(i % 2 == 0 ? 0.5 : 0.42, second: i), to: url, pixels: 1280))
            frames.append(.init(proxy: url, url: url, name: "\(i).JPG", facts: facts))
        }
        let (row, tests) = TimelapseMovie.sorted(frames)
        XCTAssertEqual(row.map(\.name), (0..<12).map { "\($0).JPG" })
        XCTAssertEqual(tests, 0)
        let movie = TimelapseMovie()
        movie.size = .hd
        let out = folder.appendingPathComponent("out.mov")
        try await movie.write(row, gains: Deflicker.strong.gains(row.map(\.facts.level)), to: out)
        let info = await VideoTools.info(AVURLAsset(url: out))
        XCTAssertEqual(info.size, CGSize(width: 1920, height: 1080))
        XCTAssertEqual(info.duration, 12.0 / 25, accuracy: 0.01)
        let pictures = await VideoTools.frames(AVURLAsset(url: out), at: [0.18, 0.22], maxPixels: 400)
        let levels = try pictures.map { try XCTUnwrap(PhotoMeter.read(XCTUnwrap($0.cgImage))).level }
        XCTAssertEqual(levels.count, 2)
        XCTAssertEqual(levels[0], levels[1], accuracy: 0.12, "0.5 stops apart before")
    }

    // MARK: Log

    @MainActor
    func testLogKeepsAWholeTimelapseAndForgetsATest() async throws {
        let log = TimelapseLog(root: folder), camera = CameraModel()
        log.take(try photo(0.5, second: 0), name: "SHOT.JPG", from: camera)
        XCTAssertTrue(log.sessions.isEmpty, "no timelapse is running")
        func shoot(_ count: Int) async throws {
            log.boxRuns(true)
            for i in 0..<count {
                log.take(try photo(0.5, second: i), name: "SHOT_\(i).JPG", from: camera)
                for _ in 0..<200 where (log.sessions.first?.count ?? 0) <= i { try await Task.sleep(for: .milliseconds(10)) }
            }
            log.boxRuns(false)
        }
        try await shoot(3)
        for _ in 0..<200 where !log.sessions.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(log.sessions.isEmpty, "3 photos are a test")
        try await shoot(TimelapseLog.fewest)
        for _ in 0..<200 where log.last?.info.ended == nil { try await Task.sleep(for: .milliseconds(10)) }
        let kept = try XCTUnwrap(TimelapseLog(root: folder).last, "still there after a new start")
        XCTAssertEqual(kept.count, TimelapseLog.fewest)
        XCTAssertEqual(kept.photos().first?.data.taken, "2026:12:25 18:03:00")
    }

    @MainActor
    func testFindsTheOriginalsOnTheCard() async throws {
        let photos = try (0..<3).map { i in
            let url = folder.appendingPathComponent("\(i).jpg")
            return TimelapseSession.Photo(file: "\(i).jpg", name: "SHOT_\(i).JPG", data: try XCTUnwrap(PhotoProxy.make(from: photo(0.5, second: i * 10), to: url, pixels: 600)))
        }
        // 18:03:00 in Taipei, as Sony's card lists it.
        let start = 1_798_192_980_000
        func file(_ name: String, _ second: Int) -> CardFile {
            CardFile(path: "/x/\(name)", storage: "Slot 1", folder: "100MSDCF", bytes: 10, stamp: "\(start + second * 1000)-0")
        }
        let files = [file("DSC5.JPG", 3600), file("DSC4.JPG", 20), file("DSC4.ARW", 20), file("DSC3.ARW", 10), file("DSC2.JPG", 0), file("DSC1.JPG", -600)]
        let source = CardSource(id: "t", camera: "ILCE-7M4", detail: "", list: { _ in files }, thumbnail: { _ in Data() },
                                original: { _ in throw URLError(.unknown) })
        let (_, found) = try await TimelapseOriginals.find(photos, in: [source])
        XCTAssertEqual(found.map(\.name), ["DSC2.JPG", "DSC3.ARW", "DSC4.JPG"])
        do {
            _ = try await TimelapseOriginals.find(photos, in: [])
            XCTFail("no camera")
        } catch { XCTAssertEqual(error as? TimelapseOriginals.Problem, .noCamera) }
    }

    func testReadsEveryCardsTime() {
        func date(_ stamp: String) -> Date? { CardFile(path: "/a.JPG", stamp: stamp).taken(zone: 28800) }
        let noon = ISO8601DateFormatter().date(from: "2026-12-25T10:03:11Z")
        XCTAssertEqual(date("20261225T180311"), noon)
        XCTAssertEqual(date("\(Int(noon!.timeIntervalSince1970) * 1000)-0"), noon)
        XCTAssertEqual(date(String(noon!.timeIntervalSince1970)), noon)
        XCTAssertNil(date(""))
    }
}
