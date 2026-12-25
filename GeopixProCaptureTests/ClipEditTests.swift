import XCTest
import AVFoundation
import CoreImage
@testable import GeopixProCapture

@MainActor
final class ClipEditTests: XCTestCase {
    private var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func testSpeedMapGoesBothWays() {
        var clip = ClipEdit()
        clip.speed = 2
        XCTAssertEqual(SpeedMap(start: 1, length: 10, clip: clip).duration, 5, accuracy: 1e-9)
        clip.setRamp(true)
        XCTAssertEqual(clip.speed(at: 0.5), 4, accuracy: 1e-9)
        let map = SpeedMap(start: 1, length: 12, clip: clip)
        XCTAssertGreaterThan(map.duration, 3)
        XCTAssertLessThan(map.duration, 6)
        for s in stride(from: 1.0, to: 13, by: 0.37) { XCTAssertEqual(map.source(at: map.output(at: s)), s, accuracy: 1e-6) }
        clip.movePoint(1, at: 0.99, speed: 40)
        XCTAssertEqual(clip.ramp?[1], .init(at: 0.95, speed: 8), "stays inside the graph and before the last point")
    }

    func testCropKeepsItsShape() {
        var clip = ClipEdit()
        clip.setShape(.tall, width: 3840, height: 2160)
        XCTAssertEqual(clip.outputSize(3840, 2160).height, 2160)
        XCTAssertEqual(clip.outputSize(3840, 2160, long: 1920, short: 1080).width, 1080)
        XCTAssertEqual(clip.outputSize(3840, 2160, long: 1920, short: 1080).height, 1920)
        let aspect = clip.boxAspect(3840, 2160)!
        for right in [true, false] {
            for bottom in [true, false] {
                for d in stride(from: -1.5, through: 1.5, by: 0.25) {
                    let n = clip.crop.resized(right: right, bottom: bottom, d, d / 2, aspect: aspect)
                    XCTAssertEqual(n.w / n.h, aspect, accuracy: 1e-6)
                    XCTAssertTrue(n.x > -1e-9 && n.y > -1e-9 && n.x + n.w < 1 + 1e-9 && n.y + n.h < 1 + 1e-9)
                }
            }
        }
    }

    /// Red, green / blue, white quarters: where they go when the picture is turned, mirrored and cropped.
    func testFramingPutsTheRightCornerWhereItBelongs() {
        let red = CIColor(red: 1, green: 0, blue: 0), green = CIColor(red: 0, green: 1, blue: 0)
        let blue = CIColor(red: 0, green: 0, blue: 1)
        func quarter(_ c: CIColor, _ x: CGFloat, _ y: CGFloat) -> CIImage { CIImage(color: c).cropped(to: CGRect(x: x, y: y, width: 40, height: 20)) }
        // Top left red, top right green, bottom left blue, bottom right white.
        let picture = quarter(red, 0, 20).composited(over: quarter(green, 40, 20)).composited(over: quarter(blue, 0, 0))
            .composited(over: quarter(.white, 40, 0))
        func corner(_ clip: ClipEdit, right: Bool, bottom: Bool) -> [Bool] {
            let out = clip.outputSize(80, 40)
            let placed = ClipFraming.place(picture, clip: clip, into: CGSize(width: out.width, height: out.height)).image
            XCTAssertEqual(placed.extent, CGRect(x: 0, y: 0, width: out.width, height: out.height))
            var px = [UInt8](repeating: 0, count: 4)
            let x = right ? out.width - 4 : 3, y = bottom ? 3 : out.height - 4
            PhotoRenderer.context.render(placed, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                                         format: .RGBA8, colorSpace: PhotoRenderer.sRGB)
            return px.prefix(3).map { $0 > 128 }
        }
        let isRed = [true, false, false], isGreen = [false, true, false], isBlue = [false, false, true]
        var clip = ClipEdit()
        XCTAssertEqual(corner(clip, right: false, bottom: false), isRed)
        clip.turn(width: 80, height: 40)
        XCTAssertEqual(corner(clip, right: true, bottom: false), isRed, "clockwise: top left goes to the top right")
        XCTAssertEqual(corner(clip, right: false, bottom: false), isBlue)
        clip.mirror()
        XCTAssertEqual(corner(clip, right: false, bottom: false), isRed)
        clip.turn(width: 80, height: 40)
        XCTAssertEqual(corner(clip, right: true, bottom: false), isRed, "Rotate goes clockwise on a mirrored picture too")
        clip = ClipEdit()
        clip.crop = CropBox(x: 0.5, y: 0, w: 0.5, h: 0.5)
        XCTAssertEqual(corner(clip, right: false, bottom: true), isGreen, "the crop counts from the top left")
        clip.crop = CropBox()
        clip.straighten = 10
        XCTAssertEqual(corner(clip, right: false, bottom: false), isRed, "no empty corner")
    }

    func testExportWithSpeedCropAndTrim() async throws {
        let (lib, shot) = try await demoClip()
        var r = PhotoRecipe(); r.trimStart = 0.4; r.trimEnd = 2
        var clip = ClipEdit()
        clip.speed = 2
        clip.setShape(.tall, width: 960, height: 540)
        r.clip = clip
        let info = await VideoTools.info(AVURLAsset(url: try await lib.exportVideo(of: shot, recipe: r, options: VideoExportOptions()) { _ in }))
        XCTAssertEqual(info.duration, 0.8, accuracy: 0.1)
        XCTAssertEqual(info.size, CGSize(width: 304, height: 540))
        XCTAssertEqual(info.fps, 30, accuracy: 2, "twice the speed, not twice the frames")
        clip = ClipEdit()
        clip.setRamp(true)
        clip.turn(width: 960, height: 540)
        r = PhotoRecipe(); r.clip = clip
        var small = VideoExportOptions(); small.size = .p720
        let ramped = await VideoTools.info(AVURLAsset(url: try await lib.exportVideo(of: shot, recipe: r, options: small) { _ in }))
        XCTAssertEqual(ramped.duration, SpeedMap(start: 0, length: 2, clip: clip).duration, accuracy: 0.15)
        XCTAssertEqual(ramped.size, CGSize(width: 540, height: 960))
    }

    func testMusicFillsTheClipAndFades() async throws {
        let song = folder.appendingPathComponent("song \(UUID().uuidString).caf")
        try tone(song, seconds: 0.9)
        let name = try await ClipMusic.add(song)
        defer { if let url = ClipMusic.url(name) { try? FileManager.default.removeItem(at: url) } }
        let again = try await ClipMusic.add(song)
        XCTAssertEqual(again, name, "the same song is kept once")
        let (lib, shot) = try await demoClip()
        var r = PhotoRecipe(); var clip = ClipEdit()
        clip.music = name
        clip.musicVolume = 1
        clip.fadeOut = true
        r.clip = clip
        let out = try await lib.exportVideo(of: shot, recipe: r, options: VideoExportOptions()) { _ in }
        let info = await VideoTools.info(AVURLAsset(url: out))
        XCTAssertTrue(info.hasAudio)
        XCTAssertEqual(info.duration, 2, accuracy: 0.1, "the music does not make the clip longer")
        let levels = await VideoTools.levels(out, count: 20)
        XCTAssertGreaterThan(levels[11], 0.5, "the song starts again when it is over")
        XCTAssertLessThan(levels[19], 0.35, "and fades away at the end")
    }

    func testEditIsKeptAndPhotosNeverGetIt() throws {
        var r = PhotoRecipe(); var clip = ClipEdit()
        clip.speed = 0.5
        clip.mirror()
        r.clip = clip
        XCTAssertFalse(r.isNeutral)
        XCTAssertEqual(try JSONDecoder().decode(PhotoRecipe.self, from: JSONEncoder().encode(r)), r)
        XCTAssertNil(r.forPaste(raw: false).clip)
        XCTAssertEqual(try JSONDecoder().decode(ClipEdit.self, from: Data(#"{"speed":4}"#.utf8)).volume, 1)
    }

    private func demoClip() async throws -> (MediaLibrary, MediaShot) {
        let file = folder.appendingPathComponent("clip.mp4")
        let made = await DemoVideo.make(at: file)
        XCTAssertTrue(made)
        let lib = MediaLibrary(folder: folder.appendingPathComponent("lib"))
        let added = try await lib.add(fileAt: file, name: "C0001.MP4", camera: "ILCE-7M4", source: .card)
        return (lib, try XCTUnwrap(added))
    }

    private func tone(_ url: URL, seconds: Double) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let count = AVAudioFrameCount(seconds * 44100)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count))
        buffer.frameLength = count
        for i in 0..<Int(count) { buffer.floatChannelData?[0][i] = 0.5 * sin(Float(i) * 2 * .pi * 440 / 44100) }
        try file.write(from: buffer)
    }
}
