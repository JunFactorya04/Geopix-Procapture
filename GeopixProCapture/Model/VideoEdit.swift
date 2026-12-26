import SwiftUI
import AVFoundation
import CoreImage

// Video editing for the Media tab: the same recipe as photos (look, strength, adjustments) applied
// frame by frame through Core Image, plus trim, speed, framing and sound (ClipEdit). SDR output. HDR traits are reported. Log gamma and camera gamut require a known source.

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
        /// Longest and shortest side at most, whichever way the picture stands.
        var limit: (long: Double, short: Double) {
            switch self {
            case .full: return (.infinity, .infinity)
            case .p1080: return (1920, 1080)
            case .p720: return (1280, 720)
            }
        }
    }
    enum Format: String, CaseIterable { case mov = "MOV", mp4 = "MP4" }

    var size = Size.full
    var format = Format.mov
    var removeLocation = true
}

/// What the editor needs to know about a clip before it touches it.
struct VideoInfo {
    var duration: Double = 0
    var size: CGSize = .zero
    var fps: Float = 0
    var hasAudio = false
    var isHDR = false
}

/// A clip as it plays: its kept part at its speed, its sound and the music.
struct ClipTimeline {
    let composition: AVMutableComposition
    let map: SpeedMap
    let sound: CMPersistentTrackID?
    let music: CMPersistentTrackID?
    let info: VideoInfo
    let changesSpeed: Bool
}

enum ClipFraming {
    /// Turns, mirrors, straightens and crops `image` into a picture of `size` at the origin, sampled once.
    /// `scale` = pixels of the result per pixel of the clip, at most 1.
    static func place(_ image: CIImage, clip: ClipEdit?, into size: CGSize) -> (image: CIImage, scale: CGFloat) {
        let from = image.extent
        guard from.width > 0, from.height > 0, !from.isInfinite else { return (image, 1) }
        let t = transform(from: from, clip: clip, into: size)
        let rect = CGRect(origin: .zero, size: size)
        if t.isIdentity, from == rect { return (image, 1) }
        let turned = (clip ?? ClipEdit()).turned(from.width, from.height)
        return (image.clampedToExtent().transformed(by: t).cropped(to: rect), min(1, size.width / (turned.width * (clip?.crop.w ?? 1))))
    }

    /// From the untouched picture to the framed one.
    static func transform(from: CGRect, clip: ClipEdit?, into size: CGSize) -> CGAffineTransform {
        let clip = clip ?? ClipEdit()
        var w = from.width, h = from.height
        var t = CGAffineTransform(translationX: -from.minX, y: -from.minY)
        // Core Image counts y upwards: clockwise sends (x, y) to (y, width − x).
        for _ in 0..<(clip.turns % 4) {
            t = t.concatenating(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w))
            swap(&w, &h)
        }
        if clip.mirrored { t = t.concatenating(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0)) }
        if clip.straighten != 0 {
            let angle = CGFloat(clip.straighten * .pi / 180)
            let fill = cos(angle) + max(w / h, h / w) * abs(sin(angle))
            t = t.concatenating(CGAffineTransform(translationX: -w / 2, y: -h / 2))
                .concatenating(CGAffineTransform(rotationAngle: -angle))
                .concatenating(CGAffineTransform(scaleX: fill, y: fill))
                .concatenating(CGAffineTransform(translationX: w / 2, y: h / 2))
        }
        let c = clip.crop
        let sx = size.width / (w * c.w), sy = size.height / (h * c.h)
        return t.concatenating(CGAffineTransform(translationX: -w * c.x, y: -h * (1 - c.y - c.h)))
            .concatenating(CGAffineTransform(scaleX: sx, y: sy))
    }
}

/// Songs for clips, copied into the app so that an edit still finds its music later.
enum ClipMusic {
    static var folder: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Clip Music", isDirectory: true)
    }

    static func url(_ name: String?) -> URL? {
        guard let name else { return nil }
        let file = folder.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    /// Copies a picked song; the same song twice is kept once. Returns its file name.
    static func add(_ picked: URL) async throws -> String {
        let open = picked.startAccessingSecurityScopedResource()
        defer { if open { picked.stopAccessingSecurityScopedResource() } }
        guard let tracks = try? await AVURLAsset(url: picked).loadTracks(withMediaType: .audio), !tracks.isEmpty else { throw EditError.badMusic }
        return try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            var name = picked.lastPathComponent
            if fm.fileExists(atPath: folder.appendingPathComponent(name).path) {
                if fm.contentsEqual(atPath: folder.appendingPathComponent(name).path, andPath: picked.path) { return name }
                name = "\(UUID().uuidString.prefix(8)) \(name)"
            }
            try fm.copyItem(at: picked, to: folder.appendingPathComponent(name))
            return name
        }.value
    }
}

enum VideoTools {
    /// Request the same SDR delivery space in the single-clip and multitrack pipelines.
    static func configureSDR(_ composition: AVMutableVideoComposition) {
        composition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        composition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
    }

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

    /// The kept part at its speed, with the music under it. `whole` = the untouched clip, for setting the trim.
    static func timeline(_ asset: AVAsset, info: VideoInfo, recipe: PhotoRecipe, whole: Bool = false) async throws -> ClipTimeline {
        let clip = whole ? nil : recipe.clip
        let start = whole ? 0 : min(recipe.trimStart ?? 0, info.duration)
        let end = whole ? info.duration : min(recipe.trimEnd ?? info.duration, info.duration)
        let map = SpeedMap(start: start, length: max(end - start, 0.05), clip: clip)
        let kept = CMTimeRange(start: time(start), end: time(max(end, start + 0.05)))
        let composition = AVMutableComposition()

        func insert(_ track: AVAssetTrack, _ type: AVMediaType) async throws -> CMPersistentTrackID? {
            let there = CMTimeRangeGetIntersection(try await track.load(.timeRange), otherRange: kept)
            guard !there.isEmpty, let new = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { return nil }
            try new.insertTimeRange(there, of: track, at: there.start - kept.start)
            if type == .video { new.preferredTransform = try await track.load(.preferredTransform) }
            return new.trackID
        }
        guard let video = try await asset.loadTracks(withMediaType: .video).first, try await insert(video, .video) != nil
        else { throw EditError.unreadable }
        var sound: CMPersistentTrackID?
        if let track = try await asset.loadTracks(withMediaType: .audio).first { sound = try await insert(track, .audio) }

        if clip?.changesSpeed == true {
            // From the back, so that the pieces in front stay where they are.
            for p in map.pieces.reversed() {
                let from = time(p.source - start), to = time(p.source - start + p.sourceLength)
                composition.scaleTimeRange(CMTimeRange(start: from, end: to), toDuration: time(p.output + p.outputLength) - time(p.output))
            }
        }

        var music: CMPersistentTrackID?
        if let file = ClipMusic.url(clip?.music) {
            let song = AVURLAsset(url: file)
            if let track = try await song.loadTracks(withMediaType: .audio).first,
               let new = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                let range = try await track.load(.timeRange)
                var at = CMTime.zero
                // A song shorter than the clip starts again.
                while range.duration.seconds > 0.5, at < composition.duration {
                    let part = CMTimeMinimum(range.duration, time(map.duration) - at)
                    guard part.seconds > 0.01 else { break }
                    try new.insertTimeRange(CMTimeRange(start: range.start, duration: part), of: track, at: at)
                    at = at + part
                }
                music = new.trackID
            }
        }
        return ClipTimeline(composition: composition, map: map, sound: sound, music: music, info: info,
                            changesSpeed: clip?.changesSpeed ?? false)
    }

    /// Draws each frame through the recipe in `box` (read at every frame): framing first, then colours.
    static func composition(_ timeline: ClipTimeline, box: RecipeBox, clip: ClipEdit?, size: VideoExportOptions.Size) async throws -> AVVideoComposition {
        let info = timeline.info
        let map = timeline.map
        let limit = size.limit
        let out = (clip ?? ClipEdit()).outputSize(info.size.width, info.size.height, long: limit.long, short: limit.short)
        let target = CGSize(width: out.width, height: out.height)
        let depth = DepthStream()
        let made = try await AVVideoComposition.videoComposition(with: timeline.composition, applyingCIFiltersWithHandler: { request in
            let (r, cube) = box.get()
            let placed = ClipFraming.place(request.sourceImage, clip: r.clip, into: target)
            var moment = r.lights.isEmpty && r.blur == nil ? LightMoment()
                : LightMoment(time: map.source(at: request.compositionTime.seconds), from: request.sourceImage.extent, clip: r.clip, into: target)
            moment.depth = depth
            request.finish(with: PhotoRenderer.apply(r, to: placed.image, cube: cube, photo: false, shrink: placed.scale, moment: moment),
                           context: PhotoRenderer.context)
        })
        guard let composition = made.mutableCopy() as? AVMutableVideoComposition else { throw EditError.export }
        configureSDR(composition)
        composition.renderSize = target
        if timeline.changesSpeed {
            // Eight times faster would otherwise ask for eight times the frames.
            composition.frameDuration = CMTime(value: 1000, timescale: CMTimeScale((min(60, max(info.fps, 10)) * 1000).rounded()))
            composition.sourceTrackIDForFrameTiming = kCMPersistentTrackID_Invalid
        }
        return composition
    }

    /// Volume of the clip and of the music, faded together at the ends.
    static func mix(_ timeline: ClipTimeline, clip: ClipEdit?) -> AVAudioMix {
        let clip = clip ?? ClipEdit()
        let length = timeline.map.duration
        let fade = min(1.5, length / 3)
        func part(_ id: CMPersistentTrackID?, _ volume: Double) -> AVAudioMixInputParameters? {
            guard let id else { return nil }
            let p = AVMutableAudioMixInputParameters()
            p.trackID = id
            p.audioTimePitchAlgorithm = .spectral
            p.setVolume(Float(volume), at: .zero)
            if clip.fadeIn {
                p.setVolumeRamp(fromStartVolume: 0, toEndVolume: Float(volume), timeRange: CMTimeRange(start: .zero, end: time(fade)))
            }
            if clip.fadeOut {
                p.setVolumeRamp(fromStartVolume: Float(volume), toEndVolume: 0, timeRange: CMTimeRange(start: time(length - fade), end: time(length)))
            }
            return p
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = [part(timeline.sound, clip.volume), part(timeline.music, clip.musicVolume)].compactMap { $0 }
        return mix
    }

    /// Loudness of a file from start to end in `count` steps, the loudest = 1. Empty without sound.
    static func levels(_ url: URL, count: Int) async -> [Float] {
        let loud = await rms(url) { _ in count }
        let top = max(loud.max() ?? 0, 1.0 / 32768)
        return loud.map { Float($0 / top) }
    }

    /// Loudness in dB below the loudest possible, one value per tenth of a second.
    static func loudness(_ url: URL) async -> [Double] {
        await rms(url) { max(1, Int(($0 * 10).rounded(.up))) }.map { 20 * log10(max($0, 0.00001)) }
    }

    /// Loudness 0…1 in even steps, as many as `count` says for the length in seconds.
    private static func rms(_ url: URL, steps: (Double) -> Int) async -> [Double] {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let seconds = try? await asset.load(.duration).seconds, seconds > 0,
              let reader = try? AVAssetReader(asset: asset) else { return [] }
        let count = steps(seconds)
        let rate = 8000.0
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }
        var sums = [Double](repeating: 0, count: count), counts = [Double](repeating: 0, count: count)
        let perStep = seconds * rate / Double(count)
        while !Task.isCancelled, let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let first = max(0, CMSampleBufferGetPresentationTimeStamp(buffer).seconds * rate)
            var samples = [Int16](repeating: 0, count: CMBlockBufferGetDataLength(block) / 2)
            guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: samples.count * 2, destination: &samples) == noErr else { continue }
            for (i, sample) in samples.enumerated() {
                let step = min(count - 1, Int((first + Double(i)) / perStep))
                sums[step] += Double(sample) * Double(sample)
                counts[step] += 1
            }
        }
        reader.cancelReading()
        return zip(sums, counts).map { $1 > 0 ? ($0 / $1).squareRoot() / 32768 : 0 }
    }

    /// Writes the file; a cancelled or failed export leaves none.
    @MainActor
    static func run(_ session: AVAssetExportSession, to file: URL, progress: @escaping @MainActor (Double) -> Void) async throws {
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
            try? FileManager.default.removeItem(at: file)
            throw CancellationError()
        }
        guard session.status == .completed else {
            try? FileManager.default.removeItem(at: file)
            throw session.error ?? EditError.export
        }
        progress(1)
    }

    static func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 60000) }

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

    /// Renders the edited clip (look, adjustments, trim, speed, framing, sound) into a file for
    /// Photos. `progress` gets 0…1; cancelling the task cancels the export.
    func exportVideo(of shot: MediaShot, recipe: PhotoRecipe, options: VideoExportOptions,
                     progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        guard let file = shot.files.first(where: \.isVideo) else { throw EditError.unreadable }
        let asset = AVURLAsset(url: url(of: file))
        let box = RecipeBox()
        box.set(recipe, try await LookStore.shared.exportCube(recipe))
        let info = await VideoTools.info(asset)
        guard info.duration > 0 else { throw EditError.unreadable }
        let timeline = try await VideoTools.timeline(asset, info: info, recipe: recipe)
        let composition = try await VideoTools.composition(timeline, box: box, clip: recipe.clip, size: options.size)
        guard let session = AVAssetExportSession(asset: timeline.composition, presetName: AVAssetExportPresetHighestQuality) else { throw EditError.export }
        let ext = options.format == .mp4 ? "MP4" : "MOV"
        let tmp = try Self.exportFile("\(shot.title)_GPX.\(ext)")
        session.outputURL = tmp
        session.outputFileType = options.format == .mp4 ? .mp4 : .mov
        session.videoComposition = composition
        session.shouldOptimizeForNetworkUse = true
        session.audioMix = VideoTools.mix(timeline, clip: recipe.clip)
        session.audioTimePitchAlgorithm = .spectral
        let facts = (try? await asset.load(.metadata)) ?? []
        session.metadata = options.removeLocation ? AVMetadataItem.metadataItems(from: facts, filteredBy: .forSharing()) : facts
        try await VideoTools.run(session, to: tmp, progress: progress)
        return tmp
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
