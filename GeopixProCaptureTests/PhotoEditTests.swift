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

    /// Media and the full screen show what Export makes, also for a photo smaller than they ask for and
    /// for every kind of PNG.
    func testScreenShowsTheSameAsExportWithAnEffect() throws {
        let w = 2000, h = 1333, rect = CGRect(x: 0, y: 0, width: w, height: h)
        let alphas: [(String, Int, CGImageAlphaInfo)] = [("8 bit", 8, .noneSkipLast), ("8 bit alpha", 8, .premultipliedLast),
                                                         ("16 bit", 16, .noneSkipLast), ("16 bit alpha", 16, .premultipliedLast)]
        for space in [CGColorSpace.sRGB, CGColorSpace.displayP3] {
            for (name, bits, alpha) in alphas {
                let order: UInt32 = bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0
                let ctx = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: bits, bytesPerRow: 0,
                                                  space: try XCTUnwrap(CGColorSpace(name: space)), bitmapInfo: alpha.rawValue | order))
                for i in 0..<20 {
                    ctx.setFillColor(red: 0.2 + 0.03 * Double(i), green: 0.5, blue: 0.9 - 0.03 * Double(i), alpha: 1)
                    ctx.fill(CGRect(x: i * 100, y: 0, width: 100, height: h))
                }
                let url = folder.appendingPathComponent("\(UUID().uuidString).png")
                let out = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
                CGImageDestinationAddImage(out, try XCTUnwrap(ctx.makeImage()), nil)
                XCTAssertTrue(CGImageDestinationFinalize(out))
                var recipe = PhotoRecipe()
                recipe.lights = [LightEffect(.rays)]
                let export = PhotoRenderer.apply(recipe, to: try XCTUnwrap(PhotoRenderer.source(url, raw: false, maxPixels: nil)), cube: nil)
                let wanted = PhotoRenderer.sample(export, limit: 40).3
                for size in [360, 1600, 2400, 4096] {
                    let photo = try XCTUnwrap(PhotoRenderer.source(url, raw: false, maxPixels: size))
                    let shown = PhotoRenderer.sample(PhotoRenderer.apply(recipe, to: photo, cube: nil), limit: 40).3
                    XCTAssertEqual(shown.count, wanted.count)
                    let away = zip(shown, wanted).map { abs(Int($0) - Int($1)) }.reduce(0, +) / max(1, wanted.count)
                    XCTAssertLessThan(away, 6, "\(name), \(space), \(size) pixels")
                }
                XCTAssertEqual(PhotoRenderer.source(url, raw: false, maxPixels: 2400)?.extent, rect)
            }
        }
    }

    func testLibraryThumbnailFollowsTheEdit() async throws {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 600, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: PhotoRenderer.sRGB,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(red: 0.4, green: 0.4, blue: 0.4, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
        let data = try XCTUnwrap(UIImage(cgImage: try XCTUnwrap(ctx.makeImage())).pngData())
        let library = MediaLibrary(folder: folder.appendingPathComponent("Library", isDirectory: true))
        let added = try await library.add(data: data, name: "GREY.png", camera: "Test", source: .photos)
        var shot = try XCTUnwrap(added)
        func light(_ image: UIImage?) throws -> Int {
            Int(PhotoRenderer.sample(CIImage(cgImage: try XCTUnwrap(image?.cgImage)), limit: 4).3[0])
        }
        let before = await library.edited(shot, maxPixels: 360)
        let plain = try light(before)
        var recipe = PhotoRecipe()
        recipe.exposure = 1
        shot.edit = recipe
        let brighter = await library.edited(shot, maxPixels: 360)
        XCTAssertGreaterThan(try light(brighter), plain + 25)
        shot.edit = nil
        let reverted = await library.edited(shot, maxPixels: 360)
        XCTAssertEqual(try light(reverted), plain)
    }

    func testNormalizedCubeAndSDRContract() throws {
        XCTAssertNoThrow(try LUTCube(text: "LUT_3D_INPUT_RANGE 0 1\n" + identity))
        XCTAssertThrowsError(try LUTCube(text: "LUT_3D_INPUT_RANGE -1 2\n" + identity))
        XCTAssertThrowsError(try LUTCube(text: "LUT_1D_INPUT_RANGE 0 1\n" + identity))
        let comp = AVMutableVideoComposition()
        VideoTools.configureSDR(comp)
        XCTAssertEqual(comp.colorPrimaries, AVVideoColorPrimaries_ITU_R_709_2)
        XCTAssertEqual(comp.colorTransferFunction, AVVideoTransferFunction_ITU_R_709_2)
        XCTAssertEqual(comp.colorYCbCrMatrix, AVVideoYCbCrMatrix_ITU_R_709_2)
    }

    func testIdentityCubePreservesSDRChannels() throws {
        let cube = try LUTCube(text: identity)
        var recipe = PhotoRecipe()
        recipe.strength = 1
        let bytes: [UInt8] = [16,16,16,255, 128,128,128,255, 235,235,235,255, 213,124,72,255]
        let source = CIImage(bitmapData: Data(bytes), bytesPerRow: 16, size: CGSize(width: 4, height: 1),
                             format: .RGBA8, colorSpace: PhotoRenderer.sRGB)
        for photo in [true, false] {
            let image = PhotoRenderer.apply(recipe, to: source, cube: cube, photo: photo)
            var result = [UInt8](repeating: 0, count: bytes.count)
            result.withUnsafeMutableBytes { data in
                PhotoRenderer.context.render(image, toBitmap: data.baseAddress!, rowBytes: 16, bounds: source.extent,
                                             format: .RGBA8, colorSpace: PhotoRenderer.sRGB)
            }
            for (a,b) in zip(result, bytes) { XCTAssertLessThanOrEqual(abs(Int(a)-Int(b)), 2) }
        }
    }

    func testBuiltInLooksAreBundled() async {
        for look in LookStore.builtIns {
            let cube = await LookStore.shared.cube(for: look.id)
            XCTAssertEqual(cube?.size, 33, "\(look.id).cube is in the app")
        }
        XCTAssertEqual(LookStore.builtIns.map(\.strength), [1, 0.75, 0.65, 0.70, 0.60])
    }

    func testCameraLooksAreAllBundled() throws {
        XCTAssertEqual(CameraLooks.all.count, 166)
        XCTAssertEqual(CameraLooks.groups, ["Portrait", "Landscape", "Everyday", "Street", "Cinema", "Vintage", "Soft", "B&W", "Creative"])
        XCTAssertEqual(Set(CameraLooks.all.map(\.name)).count, 166, "every look has its own name")
        for look in CameraLooks.all {
            XCTAssertEqual(Set(CameraLooks.variants(look).map(\.group)).count, 1, "\(look.name) sits with its variants")
            XCTAssertEqual(Set(CameraLooks.variants(look).map(\.variant)).count, CameraLooks.variants(look).count)
            XCTAssertTrue(look.mean > 0 && look.mean < look.p95, "\(look.name) has its ΔE00")
            let cube = try XCTUnwrap(CameraLooks.cube(look), look.name)
            XCTAssertEqual(cube.size, 25)
            let v = cube.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            func green(_ i: Int) -> Float { v[i * (1 + 25 + 625) * 4 + 1] }
            XCTAssertLessThan(green(0), 0.12, "\(look.name) keeps black dark")
            XCTAssertGreaterThan(green(24), 0.8, "\(look.name) keeps white bright")
            XCTAssertTrue((1..<25).allSatisfy { green($0) >= green($0 - 1) - 0.01 }, "\(look.name): brighter in, brighter out")
        }
    }

    func testCameraLookIsMonochromeAndInOrder() throws {
        let mono = try XCTUnwrap(CameraLooks.look("cam:NCHA").flatMap(CameraLooks.cube))
        let v = mono.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        for i in stride(from: 0, to: v.count, by: 4) { XCTAssertEqual(v[i], v[i + 2], accuracy: 0.06) }
        // Red runs fastest, as Core Image wants it: a red input stays red.
        let color = try XCTUnwrap(CameraLooks.look("cam:NSTD").flatMap(CameraLooks.cube))
        let c = color.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        XCTAssertGreaterThan(c[20 * 4], c[20 * 4 + 2] + 0.4)
        XCTAssertNil(CameraLooks.unpack(Data([1, 2, 3])), "damaged data is refused")
    }

    func testCameraLookNameCubeAndFavorites() async throws {
        let suite = "looks-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LookStore(folder: folder, defaults: defaults)
        XCTAssertEqual(store.name(of: "cam:NC-XE5"), "Classic Neg. · X-E5")
        let cube = await store.cube(for: "cam:NC-XE5")
        XCTAssertEqual(cube?.size, 25)
        store.toggleFavorite("cam:NC-XE5")
        XCTAssertEqual(LookStore(folder: folder, defaults: defaults).favorites, ["cam:NC-XE5"])
        store.toggleFavorite("cam:NC-XE5")
        XCTAssertTrue(store.favorites.isEmpty)
    }

    func testFindCameraVariantsAndPreserveAliases() throws {
        XCTAssertEqual(Set(CameraLooks.matches("classic chrome").map(\.id)), ["cam:CC", "cam:CC-XE5"])
        XCTAssertEqual(CameraLooks.matches("chrome xe5").map(\.id), ["cam:CC-XE5"])
        XCTAssertTrue(CameraLooks.matches("  ").isEmpty)
        let neg = try XCTUnwrap(CameraLooks.look("cam:GR3X_NEG"))
        let pos = try XCTUnwrap(CameraLooks.look("cam:GR3X_POSI"))
        XCTAssertNotEqual(neg.id, pos.id)
        XCTAssertEqual(CameraLooks.cube(neg), CameraLooks.cube(pos))
    }

    func testExportRequiresActiveCameraLook() async throws {
        let store = LookStore(folder: folder)
        var r = PhotoRecipe()
        r.look = "cam:unknown"
        do {
            _ = try await store.exportCube(r)
            XCTFail("Missing camera look was ignored")
        } catch EditError.missingCameraLook {}
        r.strength = 0
        let skipped = try await store.exportCube(r)
        XCTAssertNil(skipped)
        r.look = "cam:CC"
        r.strength = 0.75
        let saved = try JSONDecoder().decode(PhotoRecipe.self, from: JSONEncoder().encode(r))
        XCTAssertEqual(saved.look, r.look)
        XCTAssertEqual(saved.strength, r.strength)
        let resolved = try await store.exportCube(saved)
        XCTAssertEqual(resolved?.size, 25)
    }

    func testGradientLocalColorAndPersistence() throws {
        var g = GPGradient(shape:.linear)
        g.angle = 0
        var r = PhotoRecipe()
        r.gradients = [g,GPGradient(shape:.radial)]
        r.changeTarget(g.id) { a in
            var mix = ColorMix()
            mix.gray = Array(repeating:0,count:8)
            a.mix = mix
            a.highlights = -12
            a.updateColor { $0.curves["ToneCurvePV2012"] = [.init(x:0,y:5),.init(x:255,y:250)] }
        }
        let restored = try JSONDecoder().decode(PhotoRecipe.self,from:JSONEncoder().encode(r))
        XCTAssertEqual(r,restored)
        XCTAssertNil(restored.mix)
        XCTAssertTrue(restored.gradients[1].settings.isNeutral)
        XCTAssertEqual(restored.gradients[0].settings.highlights,-12)
        let base = CIImage(color: CIColor(red:0.85,green:0.15,blue:0.12))
            .cropped(to:CGRect(x:0,y:0,width:100,height:100))
        let out = PhotoRenderer.apply(restored,to:base,cube:nil)
        let bytes = PhotoRenderer.sample(out,limit:100).3
        func spread(_ x:Int) -> Int {
            let i = (50*100+x)*4
            return abs(Int(bytes[i])-Int(bytes[i+1]))
        }
        XCTAssertLessThan(spread(4),5)
        XCTAssertGreaterThan(spread(96),100)
        r.changeTarget(g.id) { $0 = PhotoRecipe() }
        XCTAssertEqual(r.gradients.first,g)
    }

    func testGradientDirectionAndOverlaySeparation() throws {
        let rect = CGRect(x:0,y:0,width:100,height:100)
        let base = CIImage(color:CIColor(red:0.4,green:0.4,blue:0.4)).cropped(to:rect)
        func value(_ image: CIImage,_ x:Int,_ y:Int) -> Int {
            Int(PhotoRenderer.sample(image,limit:100).3[(100*y+x)*4])
        }
        var g = GPGradient(shape:.linear)
        g.angle = 0
        g.ev = 1
        var r = PhotoRecipe()
        r.gradients = [g]
        let saved = try JSONDecoder().decode(PhotoRecipe.self,from:JSONEncoder().encode(r))
        XCTAssertEqual(saved.gradients,[g])
        XCTAssertTrue(saved.forPaste(raw:false).gradients.isEmpty)
        let normal = PhotoRenderer.apply(r,to:base,cube:nil)
        let red = PhotoRenderer.apply(r,to:base,cube:nil,gradientOverlay:g.id)
        XCTAssertGreaterThan(value(normal,5,50),value(normal,95,50))
        XCTAssertGreaterThan(value(red,5,50),value(normal,5,50))
        g.inverted = true
        XCTAssertGreaterThan(value(g.apply(base),95,50),value(g.apply(base),5,50))
        g.opacity = 0
        XCTAssertEqual(value(g.apply(base),95,50),value(base,95,50))
        var radial = GPGradient(shape:.radial)
        radial.ev = -1
        XCTAssertLessThan(value(radial.apply(base),50,50),value(base,50,50))
        XCTAssertEqual(value(radial.apply(base),0,0),value(base,0,0))
    }

    func testProRegionsAndStats() throws {
        let rect = CGRect(x: 0,y: 0,width: 128,height: 96)
        let blue = CIImage(color: CIColor(red: 0.2,green: 0.55,blue: 0.99)).cropped(to:rect)
        let mask = try XCTUnwrap(PhotoRenderer.regionMask(.sky,in:blue))
        let samples = PhotoRenderer.sample(mask,limit:128).3
        XCTAssertGreaterThan(samples[(90*128+64)*4],samples[64*4])
        var r = PhotoRecipe()
        r.regions[PhotoRegion.sky.rawValue] = LocalEdit(ev: -1,saturation: -50)
        let result = PhotoRenderer.apply(r,to:blue,cube:nil)
        XCTAssertEqual(result.extent,rect)
        XCTAssertEqual(ChannelStats(PhotoRenderer.sample(result,limit:128).3).total,128*96)
    }

    func testPasteAndUndo() async throws {
        let lib = MediaLibrary(folder: folder)
        let item = try await lib.add(data: try jpeg(gps:false), name:"PRO.JPG",camera:"Test",source:.card)
        let photo = try XCTUnwrap(item)
        var r = PhotoRecipe()
        r.exposure = 1
        r.regions["Subject"] = LocalEdit(ev:1)
        let changes = try lib.pasteGlobal(r,to:[photo.id])
        XCTAssertEqual(changes.count,1)
        XCTAssertEqual(lib.shots.first?.edit?.regions.isEmpty,true)
        XCTAssertEqual(try lib.undoPaste(changes),1)
        XCTAssertNil(lib.shots.first?.edit)
    }

    func testStillDetailPipeline() throws {
        let input = CIImage(color: CIColor(red: 0.45, green: 0.36, blue: 0.2))
            .cropped(to: CGRect(x: 0, y: 0, width: 120, height: 80))
        var r = PhotoRecipe()
        for control in EditControl.detail {
            r[keyPath: control.keyPath] = control.range.lowerBound < 0 ? -20 : 24
        }
        let photo = PhotoRenderer.apply(r, to: input, cube: nil)
        XCTAssertEqual(photo.extent, input.extent)
        XCTAssertNotNil(PhotoRenderer.cgImage(photo))
        let video = PhotoRenderer.apply(r, to: input, cube: nil, photo: false)
        XCTAssertTrue(input === video)
    }

    func testXMPAdvancedRender() throws {
        let xml = #"<rdf:Description xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" crs:GrainAmount="35" crs:ColorGradeMidtoneSat="22" crs:RedHue="15"><crs:ToneCurvePV2012><rdf:Seq><rdf:li>0, 12</rdf:li><rdf:li>255, 250</rdf:li></rdf:Seq></crs:ToneCurvePV2012></rdf:Description>"#
        let (r, skipped, _) = try XMPPreset.read(Data(xml.utf8))
        XCTAssertFalse(r.isNeutral)
        XCTAssertEqual(skipped, 0)
        XCTAssertEqual(r.imported?.curves["ToneCurvePV2012"]?.first?.y, 12)
        XCTAssertEqual(try JSONDecoder().decode(PhotoRecipe.self, from: JSONEncoder().encode(r)), r)
        let base = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: CGRect(x: 0,y: 0,width: 64,height: 64))
        let edited = PhotoRenderer.apply(r, to: base, cube: nil)
        XCTAssertEqual(edited.extent, base.extent)
        XCTAssertNotNil(PhotoRenderer.cgImage(edited))
    }

    func testXMPReadsBasicSettingsAndCountsTheRest() throws {
        let soft = #"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" crs:Exposure2012="+0.35" crs:Contrast2012="-12" crs:Saturation="-8" crs:HueAdjustmentGreen="9" crs:Version="15.0"/></rdf:RDF></x:xmpmeta>"#
        let (r, ignored, _) = try XMPPreset.read(Data(soft.utf8))
        XCTAssertEqual(r.exposure, 0.35, accuracy: 0.001)
        XCTAssertEqual(r.contrast, -12)
        XCTAssertEqual(r.saturation, -8)
        XCTAssertEqual(r.mix?[.green, .hue], 9)
        XCTAssertEqual(ignored, 0)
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

    func testExportPathsKeepPendingSaveAlive() throws {
        let first = try MediaLibrary.exportFile("same.JPG")
        defer { try? FileManager.default.removeItem(at: first.deletingLastPathComponent()) }
        try Data([42]).write(to: first)
        let second = try MediaLibrary.exportFile("same.JPG")
        defer { try? FileManager.default.removeItem(at: second.deletingLastPathComponent()) }
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try Data(contentsOf: first), Data([42]))
    }

    func testExportWritesOneFileResizedWithoutLocation() async throws {
        let lib = MediaLibrary(folder: folder)
        let added = try await lib.add(data: try jpeg(gps: true), name: "DSC00002.JPG", camera: "ILCE-7M4", source: .card)
        let shot = try XCTUnwrap(added)
        var r = PhotoRecipe(); r.exposure = 0.5
        var options = ExportOptions(); options.size = .square; options.fill = true
        let url = try await lib.exportEdit(of: shot, recipe: r, options: options)
        XCTAssertEqual(url.lastPathComponent, "DSC00002_GPX.JPG")
        XCTAssertEqual(lib.shots.count, 1, "no second photo in Media")
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
        let exif = try XCTUnwrap(props[kCGImagePropertyExifDictionary] as? [CFString: Any])
        XCTAssertEqual(exif[kCGImagePropertyExifColorSpace] as? Int, 1)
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

    func testVideoExportTrimsIntoOneFile() async throws {
        let clip = folder.appendingPathComponent("clip.mp4")
        let made = await DemoVideo.make(at: clip)
        XCTAssertTrue(made)
        let lib = MediaLibrary(folder: folder.appendingPathComponent("lib"))
        let added = try await lib.add(fileAt: clip, name: "C0001.MP4", camera: "ILCE-7M4", source: .card)
        let shot = try XCTUnwrap(added)
        XCTAssertTrue(shot.isVideo)
        var r = PhotoRecipe(); r.look = "Euro_Film"; r.strength = 0.7; r.trimStart = 0.5; r.trimEnd = 2
        let out = try await lib.exportVideo(of: shot, recipe: r, options: VideoExportOptions()) { _ in }
        XCTAssertEqual(lib.shots.count, 1, "no second clip in Media")
        let info = await VideoTools.info(AVURLAsset(url: out))
        XCTAssertEqual(info.duration, 1.5, accuracy: 0.2, "only the kept part")
        XCTAssertEqual(info.size, CGSize(width: 960, height: 540))
    }

    func testSettingDialOneRibOneClick() {
        var dial = SettingDetents()
        XCTAssertEqual([0.0, 13, 16, 17, 27, 54, 27, 0, -27].map { dial.move(points: $0) },
                       [0, 0, 0, 1, 0, 1, -1, -1, -1])
        // A finger that trembles or rolls off between two teeth changes nothing.
        dial = SettingDetents()
        XCTAssertEqual([17.0, 12, 16, 11, 18, 13].map { dial.move(points: $0) }, [1, 0, 0, 0, 0, 0])
        XCTAssertEqual(dial.move(points: 10), -1)
        // The last value is the end, and turning back counts from there at once.
        dial = SettingDetents(room: -1...2)
        XCTAssertEqual([200.0, 500, 480, 450].map { dial.move(points: $0) }, [2, 0, 0, -1])
        XCTAssertEqual(SettingDetents.room(98, step: 1, range: -100...100), -198...2)
        XCTAssertEqual(SettingDetents.room(0.3, step: 0.1, range: 0.3...3), 0...27)
        // The drawn ring never turns back while the finger goes on.
        dial = SettingDetents()
        var last = -1.0
        for x in 0...300 {
            _ = dial.move(points: Double(x))
            XCTAssertGreaterThan(dial.shown, last)
            last = dial.shown
        }
        // Live settings stand further apart: one value for every 44 points.
        dial = SettingDetents(travel: 44)
        XCTAssertEqual([26.0, 28, 70, 72, 44, 0].map { dial.move(points: $0) }, [0, 1, 0, 1, -1, -1])
        // Engraved: the current value, every second one beside it, none past the end.
        XCTAssertEqual((-2...2).map { SettingDetents.mark(7, $0, step: 1, range: -100...100) }, [nil, 6, 7, 8, nil])
        XCTAssertNil(SettingDetents.mark(100, 2, step: 1, range: -100...100))
        for c in EditControl.allCases {
            let expected = c == .exposure || c == .radius ? 0.1 : c == .strength ? 0.01 : 1
            XCTAssertEqual(c.step, expected)
            let low = c.range.lowerBound
            XCTAssertEqual(SettingDetents.value(low, clicks: 1, step: c.step, range: c.range), low + expected, accuracy: 1e-8)
        }
    }

    func testEverySettingAndToolHasItsSymbol() {
        for name in EditControl.allCases.map(\.symbol) + PhotoEditorView.Tab.allCases.map(\.symbol) {
            XCTAssertNotNil(UIImage(systemName: name), name)
        }
        XCTAssertEqual(Set(EditControl.basic + EditControl.detail + EditControl.sharpening).count, EditControl.allCases.count - 1,
                       "every setting but the look strength sits on one page of Adjust")
    }

    func testFadeLiftsBlackAndBlackAndWhiteHasNoColour() {
        func pixel(_ r: PhotoRecipe, _ color: CIColor) -> [UInt8] {
            let input = CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
            var px = [UInt8](repeating: 0, count: 4)
            PhotoRenderer.context.render(PhotoRenderer.apply(r, to: input, cube: nil), toBitmap: &px, rowBytes: 4,
                                         bounds: CGRect(x: 1, y: 1, width: 1, height: 1), format: .RGBA8, colorSpace: PhotoRenderer.sRGB)
            return px
        }
        var fade = PhotoRecipe(); fade.fade = 100
        XCTAssertEqual(Double(pixel(fade, .black)[0]), 0.16 * 255, accuracy: 3)
        XCTAssertEqual(Double(pixel(fade, .white)[0]), 0.96 * 255, accuracy: 3)
        var mono = PhotoRecipe(); var mix = ColorMix()
        mix.gray = [40, 0, 0, 0, 0, 0, 0, 0]
        XCTAssertFalse(mix.isNeutral)
        mono.mix = mix
        let red = pixel(mono, CIColor(red: 0.8, green: 0.2, blue: 0.2))
        XCTAssertEqual(Double(red[0]), Double(red[1]), accuracy: 2)
        XCTAssertEqual(Double(red[1]), Double(red[2]), accuracy: 2)
        mix.gray = [-40, 0, 0, 0, 0, 0, 0, 0]
        mono.mix = mix
        XCTAssertLessThan(pixel(mono, CIColor(red: 0.8, green: 0.2, blue: 0.2))[0], red[0])
    }

    /// A blurred edge gets steeper, without a halo and without touching the flat areas.
    func testSharpeningTakesBlurBackWithoutHalos() {
        let w = 64, h = 24
        var light: [Float] = []
        for _ in 0..<h {
            for x in 0..<w { light.append(Float(0.1 + 0.6 * rise(Double(x), at: 32, over: 0.9))) }
        }
        let gain = Deconvolution.gains(light, width: w, height: h, radius: 1.2, masking: 0)
        var out: [Float] = []
        for i in 0..<light.count { out.append(light[i] * gain[i]) }
        let at = 12 * w
        let steeper: Float = out[at + 34] - out[at + 30]
        let before: Float = light[at + 34] - light[at + 30]
        XCTAssertGreaterThan(steeper, before + 0.02)
        XCTAssertEqual(out[at + 5], light[at + 5], accuracy: 0.001)
        XCTAssertLessThan(out.max() ?? 1, 0.742)
    }

    /// A soft step from 0 to 1.
    private func rise(_ x: Double, at edge: Double, over width: Double) -> Double {
        let e: Double = exp((edge - x) / width)
        return 1 / (1 + e)
    }

    /// Blur is read from edges of any contrast; noise raises the mask, and a low ISO bounds it.
    func testSharpeningReadsBlurAndNoiseFromThePhoto() throws {
        func edges(_ sigma: Double, noise: Float) -> [Float] {
            var seed: UInt32 = 7
            var light: [Float] = []
            for i in 0..<128 * 128 {
                let x = Double(i % 128)
                let up: Double = 0.5 * rise(x, at: 40.3, over: sigma / 1.7)
                let down: Double = 0.3 * rise(x, at: 88.6, over: sigma / 1.7)
                seed = seed &* 1664525 &+ 1013904223
                let grain: Float = Float(seed >> 16) / 65535 - 0.5
                light.append(Float(0.15 + up - down) + noise * grain)
            }
            return light
        }
        let sharp = Deconvolution.measure(edges(0.8, noise: 0), width: 128, height: 128)
        let soft = Deconvolution.measure(edges(1.8, noise: 0), width: 128, height: 128)
        XCTAssertGreaterThan(try XCTUnwrap(soft.blur), try XCTUnwrap(sharp.blur) + 0.4)
        XCTAssertNil(Deconvolution.measure([Float](repeating: 0.4, count: 4096), width: 64, height: 64).blur)
        let clean = Deconvolution.settings([sharp], iso: 6400)
        let grainy = Deconvolution.measure(edges(0.8, noise: 0.06), width: 128, height: 128)
        XCTAssertGreaterThan(Deconvolution.settings([grainy], iso: 6400).masking, clean.masking + 20)
        XCTAssertLessThanOrEqual(Deconvolution.settings([grainy], iso: 100).masking, 26)
        XCTAssertEqual(Deconvolution.settings([], iso: nil).radius, 1)
    }

    /// The same through Core Image, over the border between two tiles.
    func testSharpeningKeepsSizeAndHasNoSeams() throws {
        let rect = CGRect(x: 0, y: 0, width: 1700, height: 40)
        let bars = try XCTUnwrap(CIFilter(name: "CIStripesGenerator", parameters: ["inputWidth": 6, "inputSharpness": 0.5])?.outputImage).cropped(to: rect)
        let out = Deconvolution.apply(to: bars, amount: 1, radius: 1, masking: 0)
        XCTAssertEqual(out.extent, rect)
        var px = [UInt8](repeating: 0, count: 48 * 4)
        PhotoRenderer.context.render(out, toBitmap: &px, rowBytes: 48 * 4, bounds: CGRect(x: 1512, y: 20, width: 48, height: 1),
                                     format: .RGBA8, colorSpace: PhotoRenderer.sRGB)
        print("sharpened stripes", (0..<48).map { px[$0 * 4] })
        var plain = [UInt8](repeating: 0, count: 48 * 4)
        PhotoRenderer.context.render(bars, toBitmap: &plain, rowBytes: 48 * 4, bounds: CGRect(x: 1512, y: 20, width: 48, height: 1),
                                     format: .RGBA8, colorSpace: PhotoRenderer.sRGB)
        print("plain stripes", (0..<48).map { plain[$0 * 4] })
        XCTAssertGreaterThan(px[0], 200, "the stripes are there")
        // The stripes repeat every 12 pixels, also across x = 1536.
        for x in 0..<36 { XCTAssertEqual(Double(px[x * 4]), Double(px[(x + 12) * 4]), accuracy: 3, "x \(1512 + x)") }
    }

    func testLightroomPresetReadsBackWithItsSettings() async throws {
        let look = try XCTUnwrap(CameraLooks.look("cam:NC-XE5"))
        var r = PhotoRecipe()
        r.look = look.id; r.contrast = 12; r.dehaze = -10; r.exposure = 0.35; r.sharpen = 40; r.sharpenRadius = 1.4; r.sharpenMasking = 30; r.fade = 50
        let data = LightroomExport.preset(name: "A & <B>", recipe: r, cube: CameraLooks.cube(look))
        let (back, ignored, name) = try XMPPreset.read(data)
        XCTAssertEqual(name, "A & <B>")
        XCTAssertEqual(ignored, 0)
        XCTAssertEqual(back.contrast, 12)
        XCTAssertEqual(back.dehaze, -10)
        XCTAssertEqual(back.exposure, 0.35, accuracy: 0.001)
        XCTAssertEqual(back.sharpen, 40, accuracy: 0.5)
        XCTAssertEqual(back.sharpenRadius, 1.4, accuracy: 0.01)
        XCTAssertEqual(back.sharpenMasking, 30)
        XCTAssertGreaterThan(back.imported?.curves["ToneCurvePV2012"]?.first?.y ?? 0, 15, "Fade sits in the curve")
        XCTAssertNotNil(back.mix, "the look's colours sit in the mixer")
    }

    func testLightroomPresetOfAMonochromeLookIsBlackAndWhite() throws {
        let look = try XCTUnwrap(CameraLooks.look("cam:NGRAPH"))
        var r = PhotoRecipe(); r.look = look.id
        let (back, _, _) = try XMPPreset.read(LightroomExport.preset(name: "x", recipe: r, cube: CameraLooks.cube(look)))
        XCTAssertEqual(back.mix?.gray?.count, 8)
    }

    func testLightroomProfileHoldsTheTable() throws {
        var r = PhotoRecipe(); r.look = "x"
        XCTAssertNil(LightroomExport.profile(name: "x", recipe: r, cube: nil))
        let cube = try LUTCube(text: identity)
        let table = LightroomExport.tableBytes(try XCTUnwrap(LightroomExport.Table(cube, strength: 1)), size: 3)
        XCTAssertEqual(table.count, 16 + 27 * 6 + 12 + 16)
        XCTAssertEqual([UInt8](table[16..<178]), [UInt8](repeating: 0, count: 162), "no change is all zeros")
        let text = String(decoding: try XCTUnwrap(LightroomExport.profile(name: "x", recipe: r, cube: cube)), as: UTF8.self)
        XCTAssertTrue(text.contains("crs:PresetType=\"Look\""))
        XCTAssertTrue(text.contains("crs:RGBTable=\""))
        XCTAssertEqual(LightroomExport.fileName("Portra 400 · A/B", .profile), "Portra 400 · A-B Profile.xmp")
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
