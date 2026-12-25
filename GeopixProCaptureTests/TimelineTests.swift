import XCTest
import AVFoundation
import CoreImage
@testable import GeopixProCapture

@MainActor
final class TimelineTests: XCTestCase {
    private var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func piece(_ length: Double, sound: Bool = true) -> TimelineProject.Segment { .init(shot: UUID(), length: length, hasSound: sound) }
    private func project(_ lengths: Double...) -> TimelineProject {
        var p = TimelineProject()
        p.insert(lengths.map { piece($0) }, after: nil)
        return p
    }
    private func pop(_ at: Double, in p: inout TimelineProject) {
        p.addSound(.init(source: .effect("sfx_pop_01"), name: "Pop", length: 0.4, to: 0.4, anchor: UUID(), offset: 0), at: at)
    }

    func testTransitionsOverlapAndSoundsMoveAlong() {
        var p = project(4, 6, 2)
        XCTAssertEqual(p.duration, 12, accuracy: 0.001)
        p.segments[1].into = .init(kind: .dissolve, length: 1)
        XCTAssertEqual(p.duration, 11, accuracy: 0.001)
        XCTAssertEqual(p.slices.map(\.main), [[0], [0, 1], [1], [2]])
        pop(5, in: &p)
        p.trim(p.segments[0].id, leading: false, by: -1)
        XCTAssertEqual(p.start(of: p.sounds[0]), 4, accuracy: 0.001, "closer by what was cut in front of it")
        p.remove(p.segments[1].id)
        XCTAssertEqual(p.start(of: p.sounds[0]), 4, accuracy: 0.11, "its clip is gone, its time stays")
    }

    func testSplitKeepsTheLengthAndTheRamp() throws {
        var p = project(8)
        var clip = ClipEdit(); clip.setRamp(true)
        p.segments[0].recipe.clip = clip
        let before = p.duration
        XCTAssertNil(p.split(nil, at: 0.02), "too close to the end")
        let second = try XCTUnwrap(p.split(nil, at: 1.7))
        XCTAssertEqual(p.segments.map(\.id).last, second)
        XCTAssertEqual(p.duration, before, accuracy: 0.12)
        let sound = try XCTUnwrap(p.detach(second, name: "Voice"))
        XCTAssertEqual(p.sounds[0].duration, p.segments[1].duration, accuracy: 0.001, "in step with the picture")
        XCTAssertEqual(p.segments[1].volume, 0)
        XCTAssertNil(p.detach(second, name: "Voice"), "only once")
        XCTAssertNotNil(p.split(sound, at: p.places[1].start + 1))
        XCTAssertEqual(p.sounds.count, 2)
        XCTAssertEqual(try JSONDecoder().decode(TimelineProject.self, from: JSONEncoder().encode(p)), p)
    }

    func testMoveSnapAndCuts() {
        var p = project(1, 2, 3)
        let first = p.segments[0].id
        XCTAssertEqual(p.slot(for: first, middle: 5.9), 2)
        p.move(first, to: 2)
        XCTAssertEqual(p.segments[2].id, first)
        p.addAtCuts("sfx_whoosh_01", title: "Whoosh 1", length: 0.4, peak: 0.5)
        p.addAtCuts("sfx_whoosh_01", title: "Whoosh 1", length: 0.4, peak: 0.5)
        XCTAssertEqual(p.sounds.count, 2, "one for each cut, not twice")
        XCTAssertEqual(p.start(of: p.sounds[0]), 1.8, accuracy: 0.001)
        XCTAssertEqual(TimelineProject.snap(3.96, long: 1, to: [0, 2, 5], reach: 0.1).time, 4, accuracy: 0.001, "its end holds too")
        XCTAssertNil(TimelineProject.snap(3, long: 1, to: [0, 2, 5], reach: 0.1).edge)
    }

    func testMusicStepsBackForTalk() {
        var loud = [Double](repeating: -60, count: 100)
        for i in 30..<50 { loud[i] = -20 }
        let talk = TimelineProject.active(loud)
        XCTAssertEqual(talk.count, 1)
        XCTAssertEqual(talk[0].lowerBound, 3, accuracy: 0.001)
        XCTAssertTrue(TimelineProject.active([Double](repeating: -70, count: 50)).isEmpty, "silence is not talk")
        let line = TimelineProject.ducked(talk, duration: 10, fade: true)
        XCTAssertEqual(line.first?.gain, 1)
        XCTAssertEqual(line.first { $0.time == 3 }?.gain, 0.25)
        XCTAssertEqual(line.last?.gain, 0)
        for (a, b) in zip(line, line.dropFirst()) { XCTAssertLessThan(a.time, b.time) }
    }

    func testTemplatesReplaceEachOther() {
        for t in VideoTemplate.all {
            var p = project(20)
            t.apply(to: &p)
            XCTAssertGreaterThan(p.segments.count, 1, t.name)
            let sounds = p.sounds.count
            if let id = t.sound?.id { XCTAssertNotNil(SoundEffect.url(id), "\(t.name) names a sound that is in the app") }
            if let look = t.look { XCTAssertNotNil(CameraLooks.look(look), "\(t.name) names a look that is in the app") }
            t.apply(to: &p)
            XCTAssertEqual(p.sounds.count, sounds, t.name)
            VideoTemplate.clear(&p)
            XCTAssertTrue(p.sounds.isEmpty)
            XCTAssertTrue(p.segments.allSatisfy { $0.recipe.look == nil && $0.recipe.lights.isEmpty })
        }
        for kind in SoundEffect.Kind.allCases { for e in SoundEffect.all(kind) { XCTAssertNotNil(e.url, e.id) } }
    }

    // MARK: Pictures and sound

    func testExportOfTwoClipsWithOverlayAndSound() async throws {
        let file = folder.appendingPathComponent("clip.mp4")
        let made = await DemoVideo.make(at: file)
        XCTAssertTrue(made)
        let lib = MediaLibrary(folder: folder.appendingPathComponent("lib"))
        let added = try await lib.add(fileAt: file, name: "C0001.MP4", camera: "ILCE-7M4", source: .card)
        let shot = try XCTUnwrap(added)
        let pieces = await TimelineStore.segments(of: [shot, shot, shot], in: lib)
        XCTAssertEqual(pieces.count, 3)
        var p = TimelineProject()
        p.canvas = .tall
        p.insert(Array(pieces[..<2]), after: nil)
        p.segments[1].into = .init(kind: .whip, length: 0.4)
        p.segments[1].motion = .closer
        p.addOverlay(pieces[2], at: 1)
        p.addAtCuts("sfx_whoosh_01", title: "Whoosh 1", length: 0.45, peak: 0.4)
        var options = VideoExportOptions(); options.size = .p720
        let out = try await TimelineStore.export(p, library: lib, loud: [:], options: options) { _ in }
        let info = await VideoTools.info(AVURLAsset(url: out))
        XCTAssertEqual(info.duration, 3.6, accuracy: 0.1)
        XCTAssertEqual(info.size, CGSize(width: 720, height: 1280))
        XCTAssertTrue(info.hasAudio, "the whoosh alone makes a sound")
        let levels = await VideoTools.levels(out, count: 36)
        XCTAssertGreaterThan(levels[15...20].max() ?? 0, 0.5, "it is heard at the cut")
        XCTAssertLessThan(levels[5], 0.1)
    }

    /// A clip filmed upright is stored lying down: the timeline must turn it like the player does, in the same colours.
    func testUprightClipAndColours() async throws {
        let size = CGSize(width: 320, height: 180)
        // Four corners in four colours, stored with a quarter turn.
        func field(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ x: CGFloat, _ y: CGFloat) -> CIImage {
            CIImage(color: CIColor(red: r, green: g, blue: b)).cropped(to: CGRect(x: x, y: y, width: 160, height: 90))
        }
        let picture = field(0.8, 0.2, 0.2, 0, 0).composited(over: field(0.2, 0.7, 0.3, 160, 0))
            .composited(over: field(0.2, 0.3, 0.8, 0, 90)).composited(over: field(0.5, 0.5, 0.5, 160, 90))
        let url = folder.appendingPathComponent("turned.mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
        ])
        input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 180, ty: 0)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height,
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for i in 0..<30 {
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &buffer)
            PhotoRenderer.context.render(picture, to: try XCTUnwrap(buffer))
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            adaptor.append(try XCTUnwrap(buffer), withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()

        let shot = UUID()
        var p = TimelineProject()
        p.canvas = .tall
        p.insert([.init(shot: shot, length: 1, hasSound: false)], after: nil)
        let play = try await TimelineBuilder.make(p, files: [shot: url], cubes: [:], loud: [:])
        let ours = AVAssetImageGenerator(asset: play.composition)
        ours.videoComposition = TimelineBuilder.picture(p, play, short: 180)
        let theirs = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        theirs.appliesPreferredTrackTransform = true
        let at = CMTime(value: 1, timescale: 2)
        let a = try await ours.image(at: at).image, b = try await theirs.image(at: at).image
        XCTAssertEqual([a.width, a.height], [180, 320])
        XCTAssertEqual([b.width, b.height], [180, 320])
        func colour(_ cg: CGImage, _ x: Int, _ y: Int) -> [Int] {
            var px = [UInt8](repeating: 0, count: 4)
            let image = CIImage(cgImage: cg)
            PhotoRenderer.context.render(image, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: x, y: cg.height - 1 - y, width: 1, height: 1),
                                         format: .RGBA8, colorSpace: PhotoRenderer.sRGB)
            return px.prefix(3).map(Int.init)
        }
        for (x, y) in [(45, 80), (135, 80), (45, 240), (135, 240)] {
            let mine = colour(a, x, y), right = colour(b, x, y)
            for c in 0..<3 { XCTAssertEqual(mine[c], right[c], accuracy: 10, "\(mine) for \(right) at \(x), \(y)") }
        }
    }

    /// Looks for the export that stood still at 96 %: the video of the UI test, again and again.
    func testRepeatedExports() async throws {
        let clip = folder.appendingPathComponent("demo.mp4")
        let made = await DemoVideo.make(at: clip)
        XCTAssertTrue(made)
        let shot = UUID()
        var p = TimelineProject()
        let one = TimelineProject.Segment(shot: shot, length: 2, hasSound: false)
        p.insert([one], after: nil)
        p.split(nil, at: 0.7)
        p.split(nil, at: 1.3)
        p.segments[1].into = .init(kind: .dissolve, length: 0.3)
        var over = one
        over.id = UUID(); over.recipe.trimEnd = 0.6
        p.addOverlay(over, at: 0.2)
        p.addAtCuts("sfx_whoosh_01", title: "Whoosh 1", length: 0.45, peak: 0.4)
        try XCTUnwrap(VideoTemplate.all.first { $0.name == "Night Drive" }).apply(to: &p)
        let riser = try XCTUnwrap(SoundEffect.url("sfx_riser_02"))
        let long = try await AVURLAsset(url: riser).load(.duration).seconds
        p.addAtCuts("sfx_riser_02", title: "Riser 2", length: long, peak: 0.96)
        let cubes = await TimelineStore.cubes(for: p)
        var stalls = 0
        for round in 1...12 {
            let play = try await TimelineBuilder.make(p, files: [shot: clip], cubes: cubes, loud: [:])
            // The page behind the export holds the same video, paused.
            let item = AVPlayerItem(asset: play.composition)
            item.videoComposition = TimelineBuilder.picture(p, play)
            item.audioMix = play.audioMix
            let player = AVPlayer(playerItem: item)
            let session = try XCTUnwrap(AVAssetExportSession(asset: play.composition, presetName: AVAssetExportPresetHighestQuality))
            let out = folder.appendingPathComponent("\(round).mov")
            session.outputURL = out
            session.outputFileType = .mov
            session.videoComposition = TimelineBuilder.picture(p, play, short: 2160)
            session.audioMix = play.audioMix
            session.audioTimePitchAlgorithm = .spectral
            session.shouldOptimizeForNetworkUse = true
            let begin = Date()
            var last = (at: Date(), value: Float(-1)), stalled = false
            let watch = Task { @MainActor in
                while !Task.isCancelled {
                    if session.progress != last.value { last = (Date(), session.progress) }
                    if Date().timeIntervalSince(last.at) > 40, !stalled {
                        stalled = true
                        print("EXPORT \(round) STANDS STILL at \(session.progress)")
                        try? "x".write(toFile: "/tmp/geopix-stall", atomically: true, encoding: .utf8)
                        try? await Task.sleep(for: .seconds(40))
                        session.cancelExport()
                    }
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
            await session.export()
            watch.cancel()
            if stalled { stalls += 1 }
            let written = (try? await AVURLAsset(url: out).load(.duration).seconds) ?? -1
            print("EXPORT \(round) status \(session.status.rawValue) \(String(format: "%.1f", Date().timeIntervalSince(begin))) s, pictures \(play.duration), all \(play.composition.duration.seconds), written \(written), error \(String(describing: session.error))")
            player.replaceCurrentItem(with: nil)
        }
        XCTAssertEqual(stalls, 0)
    }
}
