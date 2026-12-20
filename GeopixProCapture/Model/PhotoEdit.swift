import SwiftUI
import CoreImage
import ImageIO
import UniformTypeIdentifiers

// Photo editing for the Media tab. An edit is a recipe (look + adjustments) stored next to the shot;
// the camera's file is never written. A new file is made only on Export, as a separate shot.

enum EditError: LocalizedError {
    case badLook, unreadable, export
    var errorDescription: String? {
        switch self {
        case .badLook: return "This file is not a 3D LUT (.cube, 2…65 points, values 0…1) or a Lightroom preset (.xmp)."
        case .unreadable: return "Geopix can't read this photo."
        case .export: return "The copy could not be written. Check free space and try again."
        }
    }
}

/// A 3D colour lookup table from a .cube file: RGBA float32, red changing fastest.
struct LUTCube: Equatable, @unchecked Sendable {
    let size: Int
    let data: Data

    init(text: String) throws {
        var n = 0
        var values: [Float] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.prefix { $0 != "#" }.split(whereSeparator: \.isWhitespace)
            guard let key = parts.first else { continue }
            switch key {
            case "TITLE", "LUT_1D_INPUT_RANGE", "LUT_3D_INPUT_RANGE":
                continue
            case "LUT_3D_SIZE":
                guard n == 0, parts.count == 2, let k = Int(parts[1]), (2...65).contains(k) else { throw EditError.badLook }
                n = k
                values.reserveCapacity(k * k * k * 4)
            case "DOMAIN_MIN", "DOMAIN_MAX":
                let expected: Float = key == "DOMAIN_MIN" ? 0 : 1
                guard parts.count == 4, parts.dropFirst().allSatisfy({ Float($0) == expected }) else { throw EditError.badLook }
            case "LUT_1D_SIZE":
                throw EditError.badLook
            default:
                guard n > 0, parts.count == 3, values.count < n * n * n * 4 else { throw EditError.badLook }
                for p in parts {
                    guard let f = Float(p), f.isFinite, (-0.001...1.001).contains(f) else { throw EditError.badLook }
                    values.append(min(1, max(0, f)))
                }
                values.append(1)
            }
        }
        guard n > 0, values.count == n * n * n * 4 else { throw EditError.badLook }
        size = n
        data = values.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}

/// What the person did to one photo. Neutral values = no change.
struct PhotoRecipe: Codable, Hashable {
    /// Built-in look name ("Japan_Daylight") or "user:<uuid>" for an imported .cube. nil = no look.
    var look: String?
    /// How much of the look: 0…1.
    var strength = 1.0
    /// EV, −3…+3.
    var exposure = 0.0
    /// −100…+100 each.
    var contrast = 0.0
    var highlights = 0.0
    var shadows = 0.0
    var saturation = 0.0
    var temperature = 0.0
    var tint = 0.0
    /// Develop from the RAW file instead of the camera JPEG.
    var useRaw = false

    var isNeutral: Bool {
        look == nil && exposure == 0 && contrast == 0 && highlights == 0 && shadows == 0
            && saturation == 0 && temperature == 0 && tint == 0
    }

    /// Same adjustments, ignoring which file it is developed from.
    func sameLook(as other: PhotoRecipe) -> Bool {
        var a = self, b = other
        a.useRaw = false; b.useRaw = false
        return a == b
    }
}

/// One adjustable value of the recipe: what the setting cells and the ring work on.
enum EditControl: String, CaseIterable, Identifiable {
    case strength, exposure, contrast, highlights, shadows, saturation, temperature, tint
    var id: String { rawValue }

    var title: String {
        switch self {
        case .strength: return "Look"
        case .exposure: return "Exp"
        case .contrast: return "Contrast"
        case .highlights: return "Highlights"
        case .shadows: return "Shadows"
        case .saturation: return "Saturation"
        case .temperature: return "Temp"
        case .tint: return "Tint"
        }
    }

    var range: ClosedRange<Double> {
        switch self {
        case .strength: return 0...1
        case .exposure: return -3...3
        default: return -100...100
        }
    }

    /// One tooth of the ring.
    var step: Double {
        switch self {
        case .strength: return 0.05
        case .exposure: return 0.1
        default: return 2
        }
    }

    var neutral: Double { self == .strength ? 1 : 0 }

    var keyPath: WritableKeyPath<PhotoRecipe, Double> {
        switch self {
        case .strength: return \.strength
        case .exposure: return \.exposure
        case .contrast: return \.contrast
        case .highlights: return \.highlights
        case .shadows: return \.shadows
        case .saturation: return \.saturation
        case .temperature: return \.temperature
        case .tint: return \.tint
        }
    }

    func text(_ v: Double) -> String {
        switch self {
        case .strength: return "\(Int((v * 100).rounded()))"
        case .exposure: return v == 0 ? "0.0" : String(format: "%+.1f", v)
        default: return v == 0 ? "0" : String(format: "%+.0f", v)
        }
    }
}

// MARK: - Looks

/// The built-in looks (bundled .cube files) and the person's own: imported .cube / .xmp files and
/// saved presets, kept in Application Support/Looks.
@MainActor
@Observable
final class LookStore {
    static let shared = LookStore()

    struct BuiltIn: Identifiable, Hashable {
        let id: String
        let strength: Double
        var name: String { id.replacingOccurrences(of: "_", with: " ") }
    }

    struct UserLook: Codable, Identifiable, Hashable {
        var id = UUID()
        var name: String
        var recipe: PhotoRecipe
        /// File name of an imported .cube inside the Looks folder.
        var cubeFile: String?
    }

    static let builtIns: [BuiltIn] = [
        BuiltIn(id: "Japan_Daylight", strength: 0.75), BuiltIn(id: "HongKong_Neon", strength: 0.65),
        BuiltIn(id: "Euro_Film", strength: 0.70), BuiltIn(id: "Korea_Soft", strength: 0.60),
    ]

    private(set) var user: [UserLook] = []
    let folder: URL
    @ObservationIgnored private var cubes: [String: LUTCube] = [:]

    init(folder: URL? = nil) {
        if let folder {
            self.folder = folder
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.folder = support.appendingPathComponent(DemoMode.launched ? "LooksDemo" : "Looks", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: listURL), let list = try? JSONDecoder().decode([UserLook].self, from: data) {
            user = list
        }
    }

    private var listURL: URL { folder.appendingPathComponent("looks.json") }

    func name(of look: String?) -> String {
        guard let look else { return "Original" }
        if let b = Self.builtIns.first(where: { $0.id == look }) { return b.name }
        if let u = user.first(where: { "user:\($0.id)" == look }) { return u.name }
        return "Look"
    }

    /// The LUT behind a look id, parsed once (off the main thread) and cached.
    func cube(for look: String?) async -> LUTCube? {
        guard let look else { return nil }
        if let hit = cubes[look] { return hit }
        guard let url = cubeURL(for: look) else { return nil }
        let cube = await Task.detached(priority: .userInitiated) {
            (try? String(contentsOf: url, encoding: .utf8)).flatMap { try? LUTCube(text: $0) }
        }.value
        if let cube { cubes[look] = cube }
        return cube
    }

    private func cubeURL(for look: String) -> URL? {
        if Self.builtIns.contains(where: { $0.id == look }) {
            return Bundle.main.url(forResource: look, withExtension: "cube")
                ?? Bundle.main.url(forResource: look, withExtension: "cube", subdirectory: "Looks")
        }
        guard let u = user.first(where: { "user:\($0.id)" == look }), let file = u.cubeFile else { return nil }
        return folder.appendingPathComponent(file)
    }

    /// Imports a .cube (a new look) or .xmp (a preset of adjustments). Returns the new entry and, for
    /// XMP, how many settings Geopix could not use.
    func importFile(_ url: URL) async throws -> (UserLook, ignored: Int) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.lowercased()
        let name = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ")
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 0, size <= 16_000_000 else { throw EditError.badLook }
        let data = try Data(contentsOf: url)
        var entry: UserLook
        var ignored = 0
        if ext == "cube" {
            let text = String(decoding: data, as: UTF8.self)
            let cube = try await Task.detached(priority: .userInitiated) { try LUTCube(text: text) }.value
            entry = UserLook(name: name, recipe: PhotoRecipe())
            let file = "\(entry.id).cube"
            try data.write(to: folder.appendingPathComponent(file), options: .atomic)
            entry.cubeFile = file
            entry.recipe.look = "user:\(entry.id)"
            cubes[entry.recipe.look!] = cube
        } else if ext == "xmp" {
            let (recipe, skipped, title) = try XMPPreset.read(data)
            entry = UserLook(name: title ?? name, recipe: recipe)
            ignored = skipped
        } else {
            throw EditError.badLook
        }
        user.append(entry)
        save()
        return (entry, ignored)
    }

    func savePreset(name: String, recipe: PhotoRecipe) -> UserLook {
        var r = recipe
        r.useRaw = false
        let entry = UserLook(name: name, recipe: r)
        user.append(entry)
        save()
        return entry
    }

    func remove(_ id: UserLook.ID) {
        guard let entry = user.first(where: { $0.id == id }) else { return }
        if let file = entry.cubeFile { try? FileManager.default.removeItem(at: folder.appendingPathComponent(file)) }
        cubes["user:\(id)"] = nil
        user.removeAll { $0.id == id }
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(user) else { return }
        try? data.write(to: listURL, options: .atomic)
    }
}

/// The part of a Lightroom / Camera Raw preset Geopix can follow: the first rdf:Description's crs:
/// attributes. Core Image and Adobe sliders respond differently, so this is close, not identical.
enum XMPPreset {
    private static let used: Set<String> = [
        "crs:Exposure2012", "crs:Contrast2012", "crs:Highlights2012", "crs:Shadows2012",
        "crs:Saturation", "crs:IncrementalTemperature", "crs:IncrementalTint",
    ]
    /// Bookkeeping attributes that are not looks.
    private static let meta: Set<String> = [
        "crs:PresetType", "crs:UUID", "crs:Version", "crs:ProcessVersion", "crs:HasSettings",
        "crs:SupportsAmount", "crs:SupportsColor", "crs:SupportsMonochrome", "crs:SupportsHighDynamicRange",
        "crs:SupportsNormalDynamicRange", "crs:SupportsSceneReferred", "crs:SupportsOutputReferred",
        "crs:CameraModelRestriction", "crs:Copyright", "crs:ContactInfo", "crs:Cluster",
    ]

    static func read(_ data: Data) throws -> (PhotoRecipe, ignored: Int, name: String?) {
        guard data.count <= 1_048_576, let xml = String(data: data, encoding: .utf8),
              !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY") else { throw EditError.badLook }
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse(), !reader.attributes.isEmpty else { throw EditError.badLook }
        let a = reader.attributes
        func v(_ k: String, _ limit: Double = 100) -> Double {
            guard let s = a[k], let d = Double(s.replacingOccurrences(of: "+", with: "")), d.isFinite else { return 0 }
            return min(limit, max(-limit, d))
        }
        var r = PhotoRecipe()
        r.exposure = v("crs:Exposure2012", 3)
        r.contrast = v("crs:Contrast2012")
        r.highlights = v("crs:Highlights2012")
        r.shadows = v("crs:Shadows2012")
        r.saturation = v("crs:Saturation")
        r.temperature = v("crs:IncrementalTemperature")
        r.tint = v("crs:IncrementalTint")
        guard a.keys.contains(where: used.contains) else { throw EditError.badLook }
        let ignored = a.filter { k, value in
            k.hasPrefix("crs:") && !used.contains(k) && !meta.contains(k) && value != "0" && value != "False"
        }.count
        return (r, ignored, reader.name)
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var attributes: [String: String] = [:]
        var name: String?
        private var seen = false
        private var inName = false
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                    qualifiedName: String?, attributes attrs: [String: String] = [:]) {
            if element == "rdf:Description", !seen {
                seen = true
                attributes = attrs
            } else if element == "crs:Name" {
                inName = true
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inName { text += string }
        }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            if element == "crs:Name" {
                inName = false
                let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { name = t }
            }
        }
    }
}

// MARK: - Rendering

/// Core Image pipeline: adjustments first, then the look blended in by its strength.
enum PhotoRenderer {
    static let context = CIContext(options: [.cacheIntermediates: false])
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    /// The picture to edit. `maxPixels` nil = full size (Export). RAW goes through Apple's RAW engine;
    /// if the RAW can't be developed the JPEG (or the RAW's own preview) is used.
    static func source(_ url: URL, raw: Bool, maxPixels: Int?) -> CIImage? {
        if raw, let filter = CIRAWFilter(imageURL: url) {
            if let maxPixels {
                let native = filter.nativeSize
                let long = max(native.width, native.height)
                if long > 0 { filter.scaleFactor = Float(min(1, CGFloat(maxPixels) / long)) }
            }
            if let image = filter.outputImage, !image.extent.isEmpty, !image.extent.isInfinite { return image }
        }
        if let maxPixels {
            return MediaLibrary.downsample(url, maxPixels: maxPixels)?.cgImage.map { CIImage(cgImage: $0) }
        }
        return CIImage(contentsOf: url, options: [.applyOrientationProperty: true])
    }

    static func apply(_ r: PhotoRecipe, to input: CIImage, cube: LUTCube?) -> CIImage {
        var image = input
        if r.exposure != 0 {
            image = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: r.exposure])
        }
        if r.highlights != 0 || r.shadows != 0 {
            // Core Image can only pull highlights down (1 = unchanged); a + value lifts the midtones a bit instead.
            image = image.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputHighlightAmount": min(1, 1 + r.highlights / 100),
                "inputShadowAmount": r.shadows / 100,
            ])
            if r.highlights > 0 {
                image = image.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1 - r.highlights / 400])
            }
        }
        if r.contrast != 0 || r.saturation != 0 {
            image = image.applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: 1 + r.contrast / 250,
                kCIInputSaturationKey: max(0, 1 + r.saturation / 100),
            ])
        }
        if r.temperature != 0 || r.tint != 0 {
            // A higher source neutral makes the picture warmer; tint + = magenta.
            image = image.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500 + r.temperature * 35, y: r.tint),
                "inputTargetNeutral": CIVector(x: 6500, y: 0),
            ])
        }
        if let cube, r.strength > 0 {
            let looked = image.applyingFilter("CIColorCubeWithColorSpace", parameters: [
                "inputCubeDimension": cube.size, "inputCubeData": cube.data, "inputColorSpace": sRGB,
            ])
            image = r.strength >= 1 ? looked : image.applyingFilter("CIDissolveTransition", parameters: [
                kCIInputTargetImageKey: looked, kCIInputTimeKey: r.strength,
            ])
        }
        return image.cropped(to: input.extent)
    }

    static func cgImage(_ image: CIImage) -> CGImage? {
        context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: sRGB)
    }
}

// MARK: - Export

struct ExportOptions: Equatable {
    enum Size: String, CaseIterable, Identifiable {
        case full = "Full", facebook = "Facebook 2048", instagram = "Instagram 4:5", square = "Square", story = "Story 9:16"
        var id: String { rawValue }
        /// Target box in pixels (nil = keep size).
        var box: CGSize? {
            switch self {
            case .full: return nil
            case .facebook: return CGSize(width: 2048, height: 2048)
            case .instagram: return CGSize(width: 1080, height: 1350)
            case .square: return CGSize(width: 1080, height: 1080)
            case .story: return CGSize(width: 1080, height: 1920)
            }
        }
        /// Fixed shape that Fill crops to.
        var hasShape: Bool { self != .full && self != .facebook }
    }
    enum Format: String, CaseIterable { case jpeg = "JPEG", heif = "HEIF" }

    var size = Size.full
    var fill = false
    var format = Format.jpeg
    var removeLocation = true
    var alsoToPhotos = false
}

enum PhotoExporter {
    /// Fits (or, for a fixed shape, crops to fill) the target box. Never enlarges.
    static func resize(_ image: CIImage, _ options: ExportOptions) -> CIImage {
        guard let box = options.size.box else { return image }
        var img = image
        let e = img.extent
        if options.fill, options.size.hasShape {
            let target = box.width / box.height
            var crop = e
            if e.width / e.height > target {
                crop.size.width = e.height * target
                crop.origin.x = e.midX - crop.width / 2
            } else {
                crop.size.height = e.width / target
                crop.origin.y = e.midY - crop.height / 2
            }
            img = img.cropped(to: crop.integral).transformed(by: CGAffineTransform(translationX: -crop.integral.minX, y: -crop.integral.minY))
        }
        let ex = img.extent
        let scale = min(1, box.width / ex.width, box.height / ex.height)
        guard scale < 1 else { return img }
        return img.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1.0])
            .cropped(to: CGRect(x: 0, y: 0, width: (ex.width * scale).rounded(.down), height: (ex.height * scale).rounded(.down)))
    }

    /// Renders the edit at full quality into `dest`, copying the camera's EXIF (orientation reset,
    /// location removed unless asked to keep it).
    static func write(source: URL, raw: Bool, metadataFrom: URL, recipe: PhotoRecipe, cube: LUTCube?,
                                  options: ExportOptions, to dest: URL) throws {
        guard let input = PhotoRenderer.source(source, raw: raw, maxPixels: nil) else { throw EditError.unreadable }
        let edited = resize(PhotoRenderer.apply(recipe, to: input, cube: cube), options)
        let normalized = edited.transformed(by: CGAffineTransform(translationX: -edited.extent.minX, y: -edited.extent.minY))
        guard let cg = PhotoRenderer.cgImage(normalized) else { throw EditError.export }
        let type = options.format == .heif ? UTType.heic : UTType.jpeg
        guard let out = CGImageDestinationCreateWithURL(dest as CFURL, type.identifier as CFString, 1, nil) else { throw EditError.export }
        var props: [CFString: Any] = [:]
        if let src = CGImageSourceCreateWithURL(metadataFrom as CFURL, nil),
           let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            for key in [kCGImagePropertyExifDictionary, kCGImagePropertyTIFFDictionary, kCGImagePropertyExifAuxDictionary,
                        kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] {
                if let v = p[key] { props[key] = v }
            }
        }
        if options.removeLocation { props[kCGImagePropertyGPSDictionary] = nil }
        if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            tiff[kCGImagePropertyTIFFSoftware] = "Geopix"
            props[kCGImagePropertyTIFFDictionary] = tiff
        }
        if var exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = cg.width
            exif[kCGImagePropertyExifPixelYDimension] = cg.height
            props[kCGImagePropertyExifDictionary] = exif
        }
        props[kCGImagePropertyOrientation] = 1
        props[kCGImageDestinationLossyCompressionQuality] = 0.92
        CGImageDestinationAddImage(out, cg, props as CFDictionary)
        guard CGImageDestinationFinalize(out) else { throw EditError.export }
    }
}

// MARK: - Library

extension MediaLibrary {
    /// Stores (or clears) the edit of a shot. The camera's files are not touched.
    func setEdit(_ recipe: PhotoRecipe?, for id: MediaShot.ID) {
        updateShot(id) { $0.edit = (recipe?.isNeutral ?? true) ? nil : recipe }
    }

    /// Renders the edit and adds it to the library as a new shot linked to the original.
    func exportEdit(of shot: MediaShot, recipe: PhotoRecipe, options: ExportOptions) async throws -> MediaShot {
        let raw = recipe.useRaw ? shot.files.first(where: \.isRaw) : nil
        guard let file = raw ?? shot.previewFile else { throw EditError.unreadable }
        let source = url(of: file)
        let metadata = url(of: shot.files.first { !$0.isRaw } ?? file)
        let cube = await LookStore.shared.cube(for: recipe.look)
        let ext = options.format == .heif ? "HEIC" : "JPG"
        let tmp = folder.appendingPathComponent(UUID().uuidString + ".partial")
        try await Task.detached(priority: .userInitiated) {
            try PhotoExporter.write(source: source, raw: raw != nil, metadataFrom: metadata, recipe: recipe, cube: cube,
                                    options: options, to: tmp)
        }.value
        guard let added = try await add(fileAt: tmp, name: "\(shot.title)_GPX.\(ext)", camera: shot.camera,
                                        source: .edited, byContent: true) else { throw EditError.export }
        updateShot(added.id) { $0.parentID = shot.id }
        let final = shots.first { $0.id == added.id } ?? added
        if options.alsoToPhotos { try await saveToPhotos(final) }
        return final
    }
}
