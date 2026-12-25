import XCTest
import AVFoundation
import CoreImage
@testable import GeopixProCapture

final class LightEffectTests: XCTestCase {
    /// Values 0…255 of a picture drawn at `size`; y counts from the top.
    private struct Pixels {
        let w: Int, bytes: [UInt8]
        subscript(x: Int, y: Int) -> [Int] { (0..<3).map { Int(bytes[(y * w + x) * 4 + $0]) } }
        func light(_ x: Int, _ y: Int) -> Int { self[x, y].reduce(0, +) }
    }

    private func draw(_ image: CIImage) -> Pixels {
        let w = Int(image.extent.width), h = Int(image.extent.height)
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        PhotoRenderer.context.render(image, toBitmap: &bytes, rowBytes: w * 4, bounds: image.extent, format: .RGBA8, colorSpace: PhotoRenderer.sRGB)
        return Pixels(w: w, bytes: bytes)
    }

    /// A dark picture with one lamp in the middle.
    private var night: CIImage {
        let rect = CGRect(x: 0, y: 0, width: 640, height: 360)
        return CIImage(color: .white).cropped(to: CGRect(x: 316, y: 176, width: 8, height: 8))
            .composited(over: CIImage(color: CIColor(red: 0.08, green: 0.08, blue: 0.08)).cropped(to: rect))
    }

    private func effect(_ kind: LightEffect.Kind, _ change: (inout LightEffect) -> Void = { _ in }) -> LightEffect {
        var e = LightEffect(kind)
        e.amount = 80
        change(&e)
        return e
    }

    func testLightsAreKeptInOneOrder() throws {
        var a: [LightEffect] = [], b: [LightEffect] = []
        a[.rays] = LightEffect(.rays); a[.blackMist] = LightEffect(.blackMist)
        b[.blackMist] = LightEffect(.blackMist); b[.rays] = LightEffect(.rays)
        XCTAssertEqual(a, b)
        a[.blackMist]?.amount = 20
        XCTAssertEqual(a.map(\.amount), [20, 50])
        var r = PhotoRecipe()
        a[.rays]?.track = [.init(t: 0, x: 0.1, y: 0.2), .init(t: 1, x: 0.3, y: 0.4)]
        r.lights = a
        XCTAssertFalse(r.isNeutral)
        XCTAssertEqual(try JSONDecoder().decode(PhotoRecipe.self, from: JSONEncoder().encode(r)), r)
        XCTAssertEqual(r.forPaste(raw: false).lights.count, 2)
        XCTAssertNil(r.forPaste(raw: false).lights[.rays]?.track, "another photo has other things in it")
        XCTAssertTrue(try JSONDecoder().decode(PhotoRecipe.self, from: Data("{}".utf8)).lights.isEmpty)
    }

    func testLightRunsAlongItsTrackAndGoesOut() throws {
        var e = LightEffect(.star)
        XCTAssertNil(e.light(at: 0), "only the lamps of the picture")
        e.track = [.init(t: 1, x: 0, y: 0.5), .init(t: 2, x: 1, y: 0.5), .init(t: 3, x: 1, y: 1)]
        XCTAssertEqual(try XCTUnwrap(e.light(at: 1.25)).spot.x, 0.25, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(e.light(at: 2.5)).spot.y, 0.75, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(e.light(at: 3.2)).strength, 0.5, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(e.light(at: 0)).strength, 0)
        let line = (0...10).map { LightEffect.Key(t: Double($0), x: Double($0) / 10, y: 0.5) }
        XCTAssertEqual(LightEffect.smooth(line), line, "a steady run is not changed")
    }

    func testMistBloomsAroundTheLamp() {
        let before = draw(night)
        let black = draw(LightRenderer.apply([effect(.blackMist)], to: night)), light = draw(LightRenderer.apply([effect(.lightMist)], to: night))
        XCTAssertGreaterThan(black.light(332, 180), before.light(332, 180) + 20, "the lamp glows")
        XCTAssertLessThan(abs(black.light(20, 20) - before.light(20, 20)), 30, "Black Mist keeps the blacks")
        XCTAssertGreaterThan(light.light(20, 20), black.light(20, 20), "Light Mist opens the shadows more")
    }

    func testStreakIsLevelAndBlue() {
        let p = draw(LightRenderer.apply([effect(.anamorphic)], to: night))
        XCTAssertGreaterThan(p.light(400, 180), p.light(320, 100) + 30, "sideways, not upwards")
        XCTAssertGreaterThan(p[400, 180][2], p[400, 180][0] + 10)
        let sky = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 180, width: 640, height: 180))
            .composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 640, height: 360)))
        XCTAssertLessThan(draw(LightRenderer.apply([effect(.anamorphic)], to: sky)).light(320, 300), 60, "a white sky is not a lamp")
    }

    func testLightSitsWhereItWasPut() {
        let dark = CIImage(color: CIColor(red: 0.1, green: 0.1, blue: 0.1)).cropped(to: CGRect(x: 0, y: 0, width: 640, height: 360))
        for kind in [LightEffect.Kind.anamorphic, .star, .rays] {
            let p = draw(LightRenderer.apply([effect(kind) { $0.spot = .init(x: 0.25, y: 0.25) }], to: dark))
            XCTAssertGreaterThan(p.light(160, 90), 500, "\(kind.rawValue): top left")
            XCTAssertLessThan(p.light(480, 270), 200, "\(kind.rawValue): dark in the other corner")
        }
        // The clip is mirrored and cropped to its right half: the light moves with the picture.
        var clip = ClipEdit()
        clip.mirrored = true
        clip.crop = CropBox(x: 0.5, y: 0, w: 0.5, h: 1)
        let out = CGSize(width: 320, height: 360)
        let framed = ClipFraming.place(dark, clip: clip, into: out).image
        let moment = LightMoment(time: 0, from: dark.extent, clip: clip, into: out)
        let p = draw(LightRenderer.apply([effect(.star) { $0.spot = .init(x: 0.25, y: 0.25) }], to: framed, moment: moment))
        XCTAssertGreaterThan(p.light(160, 90), 500)
    }

    func testPreviewAndExportLookTheSame() {
        // Grain is as fine as the pixels allow, so only lights and particles match pixel by pixel.
        for kind in LightEffect.Kind.allCases where kind.page != .retro {
            let e = effect(kind) { if kind.takesPoint { $0.spot = .init(x: 0.4, y: 0.4) } }
            let big = night.transformed(by: CGAffineTransform(scaleX: 3, y: 3))
            let small = draw(LightRenderer.apply([e], to: night)), large = draw(LightRenderer.apply([e], to: big))
            for (x, y) in [(256, 100), (400, 180), (100, 300)] {
                XCTAssertLessThan(abs(small.light(x, y) - large.light(x * 3 + 1, y * 3 + 1)), 45, "\(kind.rawValue) at \(x), \(y)")
            }
        }
    }

    func testRetroAndParticlesMoveAndRepeat() {
        let grey = CIImage(color: CIColor(red: 0.4, green: 0.4, blue: 0.4)).cropped(to: CGRect(x: 0, y: 0, width: 640, height: 360))
        let field = CIImage(color: .white).cropped(to: CGRect(x: 200, y: 0, width: 40, height: 360)).composited(over: grey)
        for kind in LightEffect.Kind.allCases where kind.page != .light {
            func at(_ t: Double) -> [UInt8] {
                var moment = LightMoment(); moment.time = t
                return draw(LightRenderer.apply([effect(kind)], to: field, moment: moment)).bytes
            }
            let first = at(0)
            XCTAssertEqual(first, at(0), "\(kind.rawValue): the same second looks the same")
            XCTAssertNotEqual(first, draw(field).bytes, "\(kind.rawValue) shows")
            XCTAssertTrue([0.4, 0.9, 1.4].contains { at($0) != first }, "\(kind.rawValue) moves")
        }
    }

    /// Grain goes as far up as down: no white sparks on an even grey.
    func testGrainIsEven() {
        let grey = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: CGRect(x: 0, y: 0, width: 640, height: 360))
        let p = draw(LightRenderer.apply([effect(.film)], to: grey))
        let all = (0..<360).flatMap { y in (0..<640).map { x in p[x, y][1] } }.sorted()
        let middle = all[all.count / 2], low = all[all.count / 1000], high = all[all.count - 1 - all.count / 1000]
        XCTAssertGreaterThan(middle - low, 6, "grain shows")
        XCTAssertLessThan(middle - low, 60, "and stays fine")
        XCTAssertLessThan(abs((high - middle) - (middle - low)), 12, "\(low) \(middle) \(high)")
    }

    /// Left near, right far: only the right half blurs, its lamp becomes a disc, and the focus can be moved.
    func testLensBlurFollowsTheDepth() throws {
        let rect = CGRect(x: 0, y: 0, width: 640, height: 360)
        func lamp(_ x: CGFloat) -> CIImage { CIImage(color: .white).cropped(to: CGRect(x: x - 3, y: 177, width: 6, height: 6)) }
        let photo = lamp(160).composited(over: lamp(480)).composited(over: CIImage(color: CIColor(red: 0.1, green: 0.1, blue: 0.1)).cropped(to: rect))
        let raw = (0..<(64 * 36)).map { Float($0 % 64 < 32 ? 9 : 2) }
        DepthFinder.remember(try XCTUnwrap(DepthMap(raw: raw, width: 64, height: 36)), of: photo)
        var r = PhotoRecipe()
        r.blur = LensBlur()
        r.blur?.amount = 100
        r.blur?.focus = .init(x: 0.25, y: 0.5)
        XCTAssertFalse(r.isNeutral)
        XCTAssertEqual(try JSONDecoder().decode(PhotoRecipe.self, from: JSONEncoder().encode(r)), r)
        let before = draw(photo), left = draw(PhotoRenderer.apply(r, to: photo, cube: nil))
        XCTAssertEqual(left.light(160, 180), before.light(160, 180), accuracy: 12, "in focus")
        XCTAssertGreaterThan(left.light(490, 180), before.light(490, 180) + 40, "the lamp behind is a disc")
        r.blur?.focus = .init(x: 0.75, y: 0.5)
        let right = draw(PhotoRenderer.apply(r, to: photo, cube: nil))
        XCTAssertEqual(right.light(480, 180), before.light(480, 180), accuracy: 12)
        XCTAssertGreaterThan(right.light(170, 180), before.light(170, 180) + 40)
    }

    func testDepthModelIsInTheAppAndSteadyMapsStay() throws {
        XCTAssertTrue(DepthFinder.isAvailable)
        // A floor that comes towards the viewer: the model must find the bottom nearer than the top.
        let size = CGSize(width: 518, height: 392), format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let floor = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor(red: 0.6, green: 0.75, blue: 0.9, alpha: 1).setFill(); ctx.fill(CGRect(origin: .zero, size: size))
            for i in 0..<14 {
                let y = 150 + 242 * pow(Double(i) / 14, 2), below = 150 + 242 * pow(Double(i + 1) / 14, 2)
                (i % 2 == 0 ? UIColor.darkGray : .lightGray).setFill(); ctx.fill(CGRect(x: 0, y: y, width: 518, height: below - y))
            }
        }
        let map = try XCTUnwrap(DepthFinder.find(in: CIImage(cgImage: try XCTUnwrap(floor.cgImage))), "the model runs")
        XCTAssertGreaterThan(map.near(0.5, 0.95), map.near(0.5, 0.2) + 0.3)
        let a = try XCTUnwrap(DepthMap(raw: (0..<100).map(Float.init), width: 10, height: 10))
        XCTAssertGreaterThan(a.near(0.5, 0.95), a.near(0.5, 0.05))
        let b = try XCTUnwrap(DepthMap(raw: (0..<100).map { Float($0) + ($0 % 2 == 0 ? 1 : -1) }, width: 10, height: 10))
        XCTAssertLessThan(abs(b.calmed(by: a).values[50] - a.values[50]), abs(b.values[50] - a.values[50]) + 0.0001)
        let other = try XCTUnwrap(DepthMap(raw: (0..<100).map { Float(100 - $0) }, width: 10, height: 10))
        XCTAssertEqual(other.calmed(by: a).values, other.values, "a new scene starts anew")
    }

    /// A patterned square crosses the picture; the track found from the middle goes with it both ways.
    func testFollowsAMovingThing() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let size = CGSize(width: 640, height: 360), count = 60
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height,
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        func x(_ i: Double) -> Double { 120 + 400 * i / Double(count - 1) }
        let field = CIImage(color: CIColor(red: 0.35, green: 0.4, blue: 0.35)).cropped(to: CGRect(origin: .zero, size: size))
        for i in 0..<count {
            let checks = CIFilter(name: "CICheckerboardGenerator", parameters: [
                "inputCenter": CIVector(x: 0, y: 0), "inputColor0": CIColor.white, "inputColor1": CIColor(red: 0.8, green: 0.1, blue: 0.1), "inputWidth": 14,
            ])?.outputImage?.cropped(to: CGRect(x: -35, y: -35, width: 70, height: 70))
            let frame = try XCTUnwrap(checks).transformed(by: CGAffineTransform(translationX: x(Double(i)), y: 180)).composited(over: field)
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &buffer)
            PhotoRenderer.context.render(frame, to: try XCTUnwrap(buffer))
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertTrue(adaptor.append(try XCTUnwrap(buffer), withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        let asset = AVURLAsset(url: url)
        let info = await VideoTools.info(asset)
        let keys = try await ObjectTracker.follow(asset, info: info, spot: .init(x: x(30) / 640, y: 0.5), at: 1, in: 0...info.duration) { _ in }
        XCTAssertEqual(keys.map(\.t), keys.map(\.t).sorted())
        XCTAssertLessThan(try XCTUnwrap(keys.first).t, 0.1, "back to the start")
        XCTAssertGreaterThan(try XCTUnwrap(keys.last).t, 1.8, "and on to the end")
        for key in keys { XCTAssertEqual(key.x, x(key.t * 30) / 640, accuracy: 0.05, "at \(key.t) s") }
    }
}
