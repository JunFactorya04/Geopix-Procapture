import XCTest
import ImageIO
import CoreImage
import AVFoundation
import UniformTypeIdentifiers
@testable import GeopixProCapture

@MainActor
final class PhotoEditTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("EditTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private let identity = "LUT_3D_SIZE 2\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n"

    func testCubeParsesAndRejectsBadFiles() throws {
        let cube = try LUTCube(text: "TITLE \"x\"\n# note\n" + identity)
        XCTAssertEqual(cube.size, 2)
        XCTAssertEqual(cube.data.count, 8 * 16, "RGBA float32 per point")
        XCTAssertThrowsError(try LUTCube(text: "LUT_3D_SIZE 2\n0 0 0\n1 0 0\n"), "missing rows")
        XCTAssertThrowsError(try LUTCube(text: "LUT_3D_SIZE 66\n"), "too big")
        XCTAssertThrowsError(try LUTCube(text: identity.replacingOccurrences(of: "1 1 1", with: "1 1 7")), "value outside 0…1")
        XCTAssertThrowsError(try LUTCube(text: "DOMAIN_MAX 2 2 2\n" + identity), "other domains are refused")
    }

    func testBuiltInLooksAreBundled() async {
        for look in LookStore.builtIns {
            let cube = await LookStore.shared.cube(for: look.id)
            XCTAssertEqual(cube?.size, 33, "\(look.id).cube is in the app")
        }
        XCTAssertEqual(LookStore.builtIns.map(\.strength), [0.75, 0.65, 0.70, 0.60])
    }

    func testXMPReadsBasicSettingsAndCountsTheRest() throws {
        let soft = #"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" crs:Exposure2012="+0.35" crs:Contrast2012="-12" crs:Saturation="-8" crs:HueAdjustmentGreen="9" crs:Version="15.0"/></rdf:RDF></x:xmpmeta>"#
        let (r, ignored, _) = try XMPPreset.read(Data(soft.utf8))
        XCTAssertEqual(r.exposure, 0.35, accuracy: 0.001)
        XCTAssertEqual(r.contrast, -12)
        XCTAssertEqual(r.saturation, -8)
        XCTAssertEqual(ignored, 1, "HSL is not followed; the version tag is not a setting")
        XCTAssertThrowsError(try XMPPreset.read(Data("<!DOCTYPE x [<!ENTITY a 'b'>]><x/>".utf8)))
        XCTAssertThrowsError(try XMPPreset.read(Data("<x/>".utf8)))
    }

    private func gray(_ r: PhotoRecipe, cube: LUTCube? = nil) -> (Double, Double, Double) {
        let input = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
        let out = PhotoRenderer.apply(r, to: input, cube: cube)
        var px = [UInt8](repeating: 0, count: 4)
        PhotoRenderer.context.render(out, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 1, y: 1, width: 1, height: 1),
                                     format: .RGBA8, colorSpace: PhotoRenderer.sRGB)
        return (Double(px[0]), Double(px[1]), Double(px[2]))
    }

    func testRendererDirections() throws {
        let plain = gray(PhotoRecipe())
        var warm = PhotoRecipe(); warm.temperature = 60
        let w = gray(warm)
        XCTAssertGreaterThan(w.0, w.2 + 4, "Temp + makes the picture warmer (more red than blue)")
        var bright = PhotoRecipe(); bright.exposure = 1
        XCTAssertGreaterThan(gray(bright).1, plain.1 + 20, "Exposure + brightens")
        var look = PhotoRecipe(); look.look = "x"; look.strength = 1
        let id = gray(look, cube: try LUTCube(text: identity))
        XCTAssertEqual(id.1, plain.1, accuracy: 2, "an identity LUT changes nothing")
    }

    func testEditIsStoredWithoutTouchingTheFileAndNeutralClearsIt() async throws {
        let lib = MediaLibrary(folder: folder)
        let added = try await lib.add(data: try jpeg(gps: false), name: "DSC00001.JPG", camera: "ILCE-7M4", source: .card)
        let shot = try XCTUnwrap(added)
        let before = try MediaLibrary.digest(lib.url(of: shot.files[0]))
        var r = PhotoRecipe(); r.look = "Japan_Daylight"; r.strength = 0.75
        lib.setEdit(r, for: shot.id)
        let reopened = MediaLibrary(folder: folder)
        XCTAssertEqual(reopened.shots.first?.edit?.look, "Japan_Daylight", "the recipe survives a restart")
        XCTAssertEqual(try MediaLibrary.digest(lib.url(of: shot.files[0])).1, before.1, "the camera file is unchanged")
        reopened.setEdit(PhotoRecipe(), for: shot.id)
        XCTAssertNil(reopened.shots.first?.edit)
    }

    func testExportMakesALinkedCopyResizedWithoutLocation() async throws {
        let lib = MediaLibrary(folder: folder)
        let added = try await lib.add(data: try jpeg(gps: true), name: "DSC00002.JPG", camera: "ILCE-7M4", source: .card)
        let shot = try XCTUnwrap(added)
        var r = PhotoRecipe(); r.exposure = 0.5
        var options = ExportOptions(); options.size = .square; options.fill = true
        let copy = try await lib.exportEdit(of: shot, recipe: r, options: options)
        XCTAssertEqual(copy.parentID, shot.id)
        XCTAssertEqual(copy.source, .edited)
        XCTAssertEqual(lib.shots.count, 2)
        let url = lib.url(of: copy.files[0])
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
        XCTAssertNil(props[kCGImagePropertyGPSDictionary], "location removed by default")
        XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, 1080)
        XCTAssertEqual(props[kCGImagePropertyPixelHeight] as? Int, 1080)
    }

    func testColorMixKeepsGreysAndMovesItsBand() {
        var mix = ColorMix()
        XCTAssertTrue(mix.isNeutral)
        mix[.red, .saturation] = -100
        let grey = mix.adjust(0.5, 0.5, 0.5)
        XCTAssertEqual(grey.0, 0.5, accuracy: 0.0001)
        XCTAssertEqual(grey.2, 0.5, accuracy: 0.0001)
        let red = mix.adjust(0.9, 0.1, 0.1)
        XCTAssertLessThan(red.0 - red.2, 0.05, "red fully desaturated")
        let blue = mix.adjust(0.1, 0.1, 0.9)
        XCTAssertEqual(blue.2, 0.9, accuracy: 0.001, "other bands untouched")
        XCTAssertEqual(mix.makeCube(size: 9).size, 9)
    }

    func testOlderRecipesStillOpen() throws {
        let old = #"{"look":"Euro_Film","strength":0.7,"exposure":0.2,"contrast":0,"highlights":0,"shadows":0,"saturation":0,"temperature":0,"tint":0,"useRaw":false}"#
        let r = try JSONDecoder().decode(PhotoRecipe.self, from: Data(old.utf8))
        XCTAssertEqual(r.look, "Euro_Film")
        XCTAssertEqual(r.vibrance, 0)
        XCTAssertNil(r.mix)
        let again = try JSONDecoder().decode(PhotoRecipe.self, from: JSONEncoder().encode(r))
        XCTAssertEqual(again, r)
    }

    func testVideoExportTrimsAndKeepsALinkedCopy() async throws {
        let clip = folder.appendingPathComponent("clip.mp4")
        let made = await DemoVideo.make(at: clip)
        XCTAssertTrue(made)
        let lib = MediaLibrary(folder: folder.appendingPathComponent("lib"))
        let added = try await lib.add(fileAt: clip, name: "C0001.MP4", camera: "ILCE-7M4", source: .card)
        let shot = try XCTUnwrap(added)
        XCTAssertTrue(shot.isVideo)
        var r = PhotoRecipe(); r.look = "Euro_Film"; r.strength = 0.7; r.trimStart = 0.5; r.trimEnd = 2
        let copy = try await lib.exportVideo(of: shot, recipe: r, options: VideoExportOptions()) { _ in }
        XCTAssertEqual(copy.parentID, shot.id)
        XCTAssertTrue(copy.isVideo)
        let info = await VideoTools.info(AVURLAsset(url: lib.url(of: copy.files[0])))
        XCTAssertEqual(info.duration, 1.5, accuracy: 0.2, "only the kept part")
        XCTAssertEqual(info.size, CGSize(width: 1280, height: 720))
    }

    func testProtectedFlagFromPTPObjectInfo() {
        var d = Data(count: 52)
        d[4] = 0x01; d[5] = 0x38
        d[6] = 0x01
        XCTAssertEqual(EOS.objectInfo(d)?.protected, true)
        d[6] = 0x00
        XCTAssertEqual(EOS.objectInfo(d)?.protected, false)
    }

    /// A 2000×1500 JPEG, optionally with a GPS block.
    private func jpeg(gps: Bool) throws -> Data {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 2000, height: 1500), format: {
            let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f
        }()).image { ctx in
            UIColor.systemTeal.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 2000, height: 1500))
            UIColor.orange.setFill(); ctx.fill(CGRect(x: 500, y: 400, width: 800, height: 600))
        }
        let data = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        var props: [CFString: Any] = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "ILCE-7M4"]]
        if gps { props[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: 25.03, kCGImagePropertyGPSLatitudeRef: "N"] }
        CGImageDestinationAddImage(dest, try XCTUnwrap(image.cgImage), props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return data as Data
    }
}
