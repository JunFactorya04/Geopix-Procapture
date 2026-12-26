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

    // MARK: Star Trail

    private func frame(_ shutter: Double?, _ second: Int, iso: Double = 1600) -> TimelapseMovie.Frame {
        let none = URL(fileURLWithPath: "/dev/null")
        return .init(proxy: none, url: none, name: "\(second)", facts: PhotoFacts(
            shutter: shutter, iso: shutter == nil ? nil : iso,
            taken: String(format: "2026:12:25 18:%02d:%02d", second / 60, second % 60), zone: "+08:00", width: 600, height: 400))
    }

    func testStarTrailTakesTheNightOnly() {
        // The evening: two stops darker settings and more, then the night, then dawn.
        let shutters = [0.5, 1, 2, 3.2, 13, 13, 13, 10, 13, 13, 3.2, 1]
        let all = shutters.enumerated().map { frame($1, $0 * 16) }
        XCTAssertEqual(TimelapseMovie.night(all).map(\.name), all[4...9].map(\.name))
        XCTAssertEqual(TimelapseMovie.night([frame(nil, 0), frame(nil, 16)]).count, 2, "nothing known: all photos")
    }

    func testTheGapLeavesOutPauses() {
        var seconds = (0..<20).map { $0 * 16 }
        XCTAssertEqual(TimelapseMovie.gap(seconds.map { frame(13, $0) }), 3.0 / 16, accuracy: 0.01)
        seconds = seconds.enumerated().map { $0 < 10 ? $1 : $1 + 300 }
        XCTAssertEqual(TimelapseMovie.gap(seconds.map { frame(13, $0) }), 3.0 / 16, accuracy: 0.01)
        XCTAssertEqual(TimelapseMovie.gap(seconds.map { frame(20, $0) }), 0, "the clock says less than the shutter")
    }

    @MainActor func testStarTrailFromFiles() async throws {
        let frames = try (0..<6).map { (i: Int) -> TimelapseMovie.Frame in
            let url = folder.appendingPathComponent("\(i).jpg")
            try photo(0.2, second: i).write(to: url)
            return .init(proxy: url, url: url, name: "\(i)", facts: PhotoFacts(taken: "\(i)", width: 600, height: 400))
        }
        let image = try await TimelapseMovie.starTrail(frames, style: .line, pixels: 300)
        XCTAssertEqual([image.width, image.height], [300, 200])
        let read = try XCTUnwrap(Bitmap(image))
        XCTAssertEqual(Double(read.data[(100 * 300 + 150) * 4]), 51, accuracy: 3)
        do {
            _ = try await TimelapseMovie.starTrail(Array(frames.prefix(3)), style: .line, pixels: 300)
            XCTFail("three photos are too few")
        } catch { XCTAssertTrue(error is StarTrail.Problem) }
        let url = folder.appendingPathComponent("trail.mov")
        let size = try await TimelapseMovie.trailVideo(frames, style: .comet, pixels: 301, fps: 6, to: url)
        XCTAssertEqual(size, CGSize(width: 300, height: 200))
        let asset = AVURLAsset(url: url), seconds = try await asset.load(.duration).seconds
        XCTAssertEqual(seconds, 1, accuracy: 0.05, "one picture a photo")
        let tracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(tracks.count, 1)
    }

    func testSixteenBitsForATIFF() throws {
        let picture = MilkyWay.Picture(width: 2, height: 1)
        for (i, value) in [0, 256, 65280, 300, 32768, 1].enumerated() { picture.data[i] = UInt16(value) }
        let image = try XCTUnwrap(picture.deep())
        XCTAssertEqual(image.bitsPerComponent, 16)
        let bytes = try XCTUnwrap(image.dataProvider?.data as Data?)
        let values = bytes.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }
        XCTAssertEqual(values, [0, 257, 65535, 301, 32896, 1])
    }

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
        let gains = Deflicker.strong.gains(row.map(\.facts.level))
        try await movie.write(row, gains: gains, to: out)
        let info = await VideoTools.info(AVURLAsset(url: out))
        XCTAssertEqual(info.size, CGSize(width: 1920, height: 1080))
        XCTAssertEqual(info.duration, 12.0 / 25, accuracy: 0.01)
        let pictures = await VideoTools.frames(AVURLAsset(url: out), at: [0.18, 0.22], maxPixels: 400)
        let levels = try pictures.map { try XCTUnwrap(PhotoMeter.read(XCTUnwrap($0.cgImage))).level }
        XCTAssertEqual(levels.count, 2)
        XCTAssertEqual(levels[0], levels[1], accuracy: 0.12, "0.5 stops apart before")
        let shown = TimelapseMovie.draw(row[4].url, raw: false, facts: row[4].facts, gain: gains[4], recipe: nil, cube: nil, canvas: CGSize(width: 384, height: 216))
        let preview = try XCTUnwrap(PhotoMeter.read(XCTUnwrap(shown.flatMap(PhotoRenderer.cgImage)))).level
        XCTAssertEqual(levels[0], preview, accuracy: 0.12, "the video is as bright as its preview")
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
        let raw = try await TimelapseOriginals.find(photos,in:[source],format:"RAW").1
        XCTAssertEqual(raw.map(\.name), ["DSC3.ARW","DSC4.ARW"])
        let jpeg = try await TimelapseOriginals.find(photos,in:[source],format:"JPEG").1
        XCTAssertEqual(jpeg.map(\.name), ["DSC2.JPG","DSC4.JPG"])
        let skip = try await TimelapseOriginals.find(photos,in:[source],format:"RAW",focusTimes:[Date(timeIntervalSince1970:Double(start)/1000+10)]).1
        XCTAssertEqual(skip.map(\.name), ["DSC4.ARW"])
        do {
            _ = try await TimelapseOriginals.find(photos, in: [])
            XCTFail("no camera")
        } catch { XCTAssertEqual(error as? TimelapseOriginals.Problem, .noCamera) }
    }

    /// The WiFi was gone for the first two photos and from the sixth on: the card has the rest.
    @MainActor
    func testFindsWhatTheAppMissed() async throws {
        func photo(_ i: Int, n: Int?) -> TimelapseSession.Photo {
            var facts = PhotoFacts()
            facts.taken = String(format: "2026:12:25 18:%02d:%02d", 3 + i * 16 / 60, i * 16 % 60)
            (facts.zone, facts.shutter) = ("+08:00", 13)
            return .init(file: "\(i).jpg", name: "SHOT_\(i).JPG", data: facts, n: n)
        }
        // Two test photos long before, 20 photos every 16 s, three more after a break. Newest first, in pages.
        let start = 1_798_192_980_000
        let times = [-900, -600] + (0..<20).map { $0 * 16 } + [900, 905, 910]
        let files = times.enumerated().map { i, t in
            CardFile(path: "/x/DSC\(100 + i).JPG", storage: "Slot 1", folder: "100MSDCF", bytes: 10, stamp: "\(start + t * 1000 + 14000)-0")
        }
        let source = CardSource(id: "t", camera: "ILCE-7M4", detail: "", list: { _ in files.reversed() }, thumbnail: { _ in Data() },
                                original: { _ in throw URLError(.unknown) })
        let got = (2..<6).map { photo($0, n: $0 + 1) }
        func names(_ missed: TimelapseOriginals.Missed) async throws -> [String] {
            try await TimelapseOriginals.find(got, missed: missed, in: [source]).1.map(\.name)
        }
        func all(_ range: ClosedRange<Int>) -> [String] { range.map { "DSC\(102 + $0).JPG" } }
        var found = try await names(.init(before: 2, after: nil))
        XCTAssertEqual(found, all(0...19), "up to the break")
        found = try await names(.init(before: 2, after: 5))
        XCTAssertEqual(found, all(0...10), "the box counted 5 more")
        found = try await names(.init(before: 50, after: nil))
        XCTAssertEqual(found, all(0...19), "never over a break")
        XCTAssertTrue(TimelapseLog.isSame(got, away: 7200, shots: 6 + 450), "the box went on for two hours")
        XCTAssertFalse(TimelapseLog.isSame(got, away: 7200, shots: 20), "another timelapse")
        XCTAssertFalse(TimelapseLog.isSame(got, away: 60, shots: 2), "the box counts anew")
    }

    /// The box ran on while the app heard nothing: its count tells how many photos are only on the card.
    @MainActor
    func testLogKeepsTheBoxsCount() async throws {
        let log = TimelapseLog(root: folder), camera = CameraModel()
        func shoot(_ range: Range<Int>) async throws {
            for i in range {
                log.boxRuns(true, shots: i + 1)
                log.take(try photo(0.5, second: i), name: "SHOT_\(i).JPG", from: camera)
                let before = log.sessions.first?.count ?? 0
                for _ in 0..<200 where (log.sessions.first?.count ?? 0) <= before { try await Task.sleep(for: .milliseconds(10)) }
            }
        }
        log.boxRuns(false, shots: 480)
        try await shoot(4..<8)
        XCTAssertEqual(log.last?.missed, nil, "4 photos of 8")
        log.boxRuns(false, shots: 300)
        for _ in 0..<200 where log.last?.info.ended == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(log.sessions.count, 1)
        XCTAssertEqual(log.last?.missed, .init(before: 4, after: 292))
        // A new start counts from one again.
        try await shoot(0..<1)
        XCTAssertEqual(log.sessions.count, 2)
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
