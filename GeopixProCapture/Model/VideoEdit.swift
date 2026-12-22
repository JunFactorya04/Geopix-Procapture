import SwiftUI
import AVFoundation
import CoreImage

// Video editing for the Media tab: the same recipe as photos (look, strength, adjustments) applied
// frame by frame through Core Image, plus a trim. SDR clips; HDR / Log clips are flagged, never guessed.

/// The recipe the player's frames are drawn with. The video compositor calls from its own thread.
final class RecipeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var recipe = PhotoRecipe()
    private var cube: LUTCube?

    func set(_ r: PhotoRecipe, _ c: LUTCube?) {
        lock.lock(); recipe = r; cube = c; lock.unlock()
    }

    func get() -> (PhotoRecipe, LUTCube?) {
        lock.lock(); defer { lock.unlock() }
        return (recipe, cube)
    }
}

struct VideoExportOptions: Equatable {
    enum Size: String, CaseIterable, Identifiable {
        case full = "Full", p1080 = "1080p", p720 = "720p"
        var id: String { rawValue }
        var preset: String {
            switch self {
            case .full: return AVAssetExportPresetHighestQuality
            case .p1080: return AVAssetExportPreset1920x1080
            case .p720: return AVAssetExportPreset1280x720
            }
        }
    }
    enum Format: String, CaseIterable { case mov = "MOV", mp4 = "MP4" }

    var size = Size.full
    var format = Format.mov
    var removeLocation = true
    var alsoToPhotos = false
}

/// What the editor needs to know about a clip before it touches it.
struct VideoInfo {
    var duration: Double = 0
    var size: CGSize = .zero
    var fps: Float = 0
    var hasAudio = false
    var isHDR = false
}

enum VideoTools {
    static func info(_ asset: AVAsset) async -> VideoInfo {
        var info = VideoInfo()
        info.duration = (try? await asset.load(.duration).seconds) ?? 0
        if let track = try? await asset.loadTracks(withMediaType: .video).first {
            let natural = (try? await track.load(.naturalSize)) ?? .zero
            let transform = (try? await track.load(.preferredTransform)) ?? .identity
            let fps = (try? await track.load(.nominalFrameRate)) ?? 0
            let traits = (try? await track.load(.mediaCharacteristics)) ?? []
            let r = CGRect(origin: .zero, size: natural).applying(transform)
            info.size = CGSize(width: abs(r.width), height: abs(r.height))
            info.fps = fps
            info.isHDR = traits.contains(.containsHDRVideo)
        }
        info.hasAudio = !((try? await asset.loadTracks(withMediaType: .audio)) ?? []).isEmpty
        return info
    }

    /// Frames for the editor: upright, at most `maxPixels` on the long side.
    static func frames(_ asset: AVAsset, at times: [Double], maxPixels: Int) async -> [UIImage] {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixels, height: maxPixels)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        var out: [UIImage] = []
        for t in times {
            if let result = try? await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)) {
                out.append(UIImage(cgImage: result.image))
            }
        }
        return out
    }

    /// A composition that draws each frame through the recipe in `box` (read at every frame).
    static func composition(_ asset: AVAsset, box: RecipeBox) async throws -> AVVideoComposition {
        try await AVVideoComposition.videoComposition(with: asset, applyingCIFiltersWithHandler: { request in
            let (r, cube) = box.get()
            request.finish(with: PhotoRenderer.apply(r, to: request.sourceImage, cube: cube, photo: false), context: PhotoRenderer.context)
        })
    }

    static func timeText(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "0:00" }
        let t = Int(s.rounded(.down))
        let tenth = Int((s - Double(t)) * 10)
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
                         : String(format: "%d:%02d.%d", t / 60, t % 60, tenth)
    }
}

extension MediaLibrary {
    /// First frame of a clip for its tile / detail picture.
    nonisolated static func videoFrame(_ url: URL, maxPixels: Int) async -> UIImage? {
        await VideoTools.frames(AVURLAsset(url: url), at: [0.1], maxPixels: maxPixels).first
    }

    /// Renders the edited clip (look, adjustments, trim; sound and orientation kept) into a new shot
    /// linked to the original. `progress` gets 0…1; cancelling the task cancels the export.
    func exportVideo(of shot: MediaShot, recipe: PhotoRecipe, options: VideoExportOptions,
                     progress: @escaping @MainActor (Double) -> Void) async throws -> MediaShot {
        guard let file = shot.files.first(where: \.isVideo) else { throw EditError.unreadable }
        let asset = AVURLAsset(url: url(of: file))
        let box = RecipeBox()
        box.set(recipe, await LookStore.shared.cube(for: recipe.look))
        let composition = try await VideoTools.composition(asset, box: box)
        guard let session = AVAssetExportSession(asset: asset, presetName: options.size.preset) else { throw EditError.export }
        let ext = options.format == .mp4 ? "MP4" : "MOV"
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext.lowercased())
        session.outputURL = tmp
        session.outputFileType = options.format == .mp4 ? .mp4 : .mov
        session.videoComposition = composition
        session.shouldOptimizeForNetworkUse = true
        if options.removeLocation { session.metadataItemFilter = .forSharing() }
        let duration = (try? await asset.load(.duration)) ?? .zero
        if recipe.trimStart != nil || recipe.trimEnd != nil {
            let start = CMTime(seconds: recipe.trimStart ?? 0, preferredTimescale: 600)
            let end = recipe.trimEnd.map { CMTime(seconds: $0, preferredTimescale: 600) } ?? duration
            session.timeRange = CMTimeRange(start: start, end: end)
        }
        let poll = Task { @MainActor in
            while !Task.isCancelled {
                progress(Double(session.progress))
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        await withTaskCancellationHandler {
            await session.export()
        } onCancel: {
            session.cancelExport()
        }
        poll.cancel()
        if session.status == .cancelled {
            try? FileManager.default.removeItem(at: tmp)
            throw CancellationError()
        }
        guard session.status == .completed else {
            try? FileManager.default.removeItem(at: tmp)
            throw session.error ?? EditError.export
        }
        progress(1)
        guard let added = try await add(fileAt: tmp, name: "\(shot.title)_GPX.\(ext)", camera: shot.camera,
                                        source: .edited, byContent: true) else { throw EditError.export }
        updateShot(added.id) { $0.parentID = shot.id }
        let final = shots.first { $0.id == added.id } ?? added
        if options.alsoToPhotos { try await saveToPhotos(final) }
        return final
    }
}

/// Demo clip for screenshots and App Review: 2 s of the demo lens racking focus, 540p, 30 fps.
enum DemoVideo {
    static func make(at url: URL) async -> Bool {
        try? FileManager.default.removeItem(at: url)
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return false }
        let size = CGSize(width: 960, height: 540)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height,
        ])
        guard writer.canAdd(input) else { return false }
        writer.add(input)
        guard writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)
        // The demo scene is slow to draw: 6 focus steps, each held for half a second.
        let steps = 4, hold = 15
        var scenes: [CGImage] = []
        for k in 0..<steps {
            let focus = 0.15 + 0.7 * Double(k) / Double(steps - 1)
            if let cg = await MainActor.run(body: { CameraModel.renderDemoScene(focus: focus, scale: 0.5) }) { scenes.append(cg) }
        }
        guard scenes.count == steps else { return false }
        for i in 0..<(steps * hold) {
            let cg = scenes[i / hold]
            guard let pool = adaptor.pixelBufferPool else { break }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { break }
            PhotoRenderer.context.render(CIImage(cgImage: cg).transformed(by: CGAffineTransform(
                scaleX: size.width / CGFloat(cg.width), y: size.height / CGFloat(cg.height))), to: buffer)
            while !input.isReadyForMoreMediaData { try? await Task.sleep(for: .milliseconds(5)) }
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return writer.status == .completed
    }
}
