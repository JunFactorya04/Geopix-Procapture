import AVFoundation
import CoreImage

/// One source of a picture: which track, how it is edited, and when it plays.
struct TimelineLayer {
    let track: CMPersistentTrackID
    let recipe: PhotoRecipe
    let cube: LUTCube?
    let map: SpeedMap
    let start: Double
    /// Turns the stored picture upright.
    let upright: CGAffineTransform
    var motion = TimelineProject.Motion.none
    let depth = DepthStream()
}

/// What `TimelineCompositor` draws between two times.
final class TimelineInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    struct Over {
        let layer: TimelineLayer
        let scale: Double, x: Double, y: Double
    }

    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid

    let main: [TimelineLayer]
    let over: [Over]
    let transition: TimelineProject.Transition.Kind
    /// When the clip coming in is all there; its start is that of `main[1]`.
    let arrived: Double
    let fill: Bool

    init(_ range: CMTimeRange, main: [TimelineLayer], over: [Over], transition: TimelineProject.Transition.Kind, arrived: Double, fill: Bool) {
        timeRange = range
        self.main = main; self.over = over; self.transition = transition; self.arrived = arrived; self.fill = fill
        requiredSourceTrackIDs = (main.map(\.track) + over.map(\.layer.track)).map { NSNumber(value: $0) }
    }
}

/// Draws the clips of a timeline: each through its own edit, then the change between two, then what lies on top.
final class TimelineCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private let queue = DispatchQueue(label: "timeline.compositor", qos: .userInitiated)

    var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA), kCVPixelBufferMetalCompatibilityKey as String: true]
    }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA), kCVPixelBufferMetalCompatibilityKey as String: true]
    }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        queue.async {
            autoreleasepool {
                guard let part = request.videoCompositionInstruction as? TimelineInstruction, let out = request.renderContext.newPixelBuffer() else {
                    request.finish(with: EditError.export)
                    return
                }
                let canvas = CGRect(origin: .zero, size: CGSize(width: CVPixelBufferGetWidth(out), height: CVPixelBufferGetHeight(out)))
                let image = Self.picture(part, at: request.compositionTime.seconds, canvas: canvas) { request.sourceFrame(byTrackID: $0) }
                PhotoRenderer.context.render(image, to: out, bounds: canvas, colorSpace: PhotoRenderer.video)
                CVBufferSetAttachment(out, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
                CVBufferSetAttachment(out, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
                request.finish(withComposedVideoFrame: out)
            }
        }
    }

    private static func picture(_ part: TimelineInstruction, at time: Double, canvas: CGRect, frame: (CMPersistentTrackID) -> CVPixelBuffer?) -> CIImage {
        let black = CIImage(color: .black).cropped(to: canvas)
        let clips = part.main.map { layer -> CIImage in
            guard let buffer = frame(layer.track) else { return black }
            return draw(layer, buffer, at: time, into: canvas.size, fill: part.fill).composited(over: black).cropped(to: canvas)
        }
        var image = clips.first ?? black
        if clips.count == 2 {
            let start = part.main[1].start
            image = change(part.transition, clips[0], clips[1], min(1, max(0, (time - start) / max(part.arrived - start, 0.001))), canvas)
        }
        for over in part.over {
            guard let buffer = frame(over.layer.track) else { continue }
            // As wide as asked, whatever its own shape.
            let own = shape(over.layer, buffer)
            let width = canvas.width * over.scale
            let size = CGSize(width: width.rounded(), height: (width * own.height / max(own.width, 1)).rounded())
            let small = draw(over.layer, buffer, at: time, into: size, fill: true)
            let at = CGAffineTransform(translationX: (canvas.width * over.x - size.width / 2).rounded(),
                                       y: (canvas.height * (1 - over.y) - size.height / 2).rounded())
            image = small.transformed(by: at).composited(over: image)
        }
        return image.cropped(to: canvas)
    }

    /// Size of the clip once upright and framed.
    private static func shape(_ layer: TimelineLayer, _ buffer: CVPixelBuffer) -> CGSize {
        let raw = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer)).applying(layer.upright)
        let size = (layer.recipe.clip ?? ClipEdit()).outputSize(abs(raw.width), abs(raw.height))
        return CGSize(width: size.width, height: size.height)
    }

    private static func draw(_ layer: TimelineLayer, _ buffer: CVPixelBuffer, at time: Double, into canvas: CGSize, fill: Bool) -> CIImage {
        // Read with the same curve that it is written with: an untouched clip stays as it is.
        var source = CIImage(cvPixelBuffer: buffer, options: [.colorSpace: PhotoRenderer.video])
        if !layer.upright.isIdentity {
            // Track transforms count y downwards, Core Image upwards.
            let h = source.extent.height
            let turned = CGRect(origin: .zero, size: source.extent.size).applying(layer.upright)
            source = source.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h)
                .concatenating(layer.upright)
                .concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: -turned.minX, ty: turned.maxY)))
        }
        let own = shape(layer, buffer)
        let wide = canvas.width / max(own.width, 1), high = canvas.height / max(own.height, 1)
        let scale = fill ? max(wide, high) : min(wide, high)
        let size = CGSize(width: (own.width * scale).rounded(), height: (own.height * scale).rounded())
        let clip = layer.recipe.clip
        let placed = ClipFraming.place(source, clip: clip, into: size)
        var moment = LightMoment(time: layer.map.source(at: time - layer.start), from: source.extent, clip: clip, into: size)
        moment.depth = layer.depth
        var drawn = PhotoRenderer.apply(layer.recipe, to: placed.image, cube: layer.cube, photo: false, shrink: placed.scale, moment: moment)
        if layer.motion != .none {
            let m = layer.motion.at((time - layer.start) / max(layer.map.duration, 0.01))
            drawn = drawn.clampedToExtent().transformed(by: CGAffineTransform(translationX: -size.width / 2, y: -size.height / 2)
                .concatenating(CGAffineTransform(scaleX: m.scale, y: m.scale))
                .concatenating(CGAffineTransform(translationX: size.width * (0.5 + m.shift), y: size.height / 2)))
                .cropped(to: CGRect(origin: .zero, size: size))
        }
        return drawn.transformed(by: CGAffineTransform(translationX: ((canvas.width - size.width) / 2).rounded(), y: ((canvas.height - size.height) / 2).rounded()))
            .cropped(to: CGRect(origin: .zero, size: canvas))
    }

    private static func change(_ kind: TimelineProject.Transition.Kind, _ a: CIImage, _ b: CIImage, _ share: Double, _ canvas: CGRect) -> CIImage {
        func mix(_ from: CIImage, _ to: CIImage, _ t: Double) -> CIImage {
            from.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: to, kCIInputTimeKey: t]).cropped(to: canvas)
        }
        func pushed(_ t: Double) -> CIImage {
            a.transformed(by: CGAffineTransform(translationX: -canvas.width * t, y: 0))
                .composited(over: b.transformed(by: CGAffineTransform(translationX: canvas.width * (1 - t), y: 0)))
        }
        let eased = share * share * (3 - 2 * share)
        switch kind {
        case .cut: return b
        case .dissolve: return mix(a, b, share)
        case .dip:
            let black = CIImage(color: .black).cropped(to: canvas)
            return share < 0.5 ? mix(a, black, share * 2) : mix(black, b, share * 2 - 1)
        case .slide: return pushed(eased).cropped(to: canvas)
        case .whip:
            // Fastest and most smeared half way.
            let quick = share < 0.5 ? 8 * pow(share, 4) : 1 - 8 * pow(1 - share, 4)
            let smear = canvas.width * 0.09 * sin(share * .pi)
            let moving = pushed(quick).cropped(to: canvas)
            guard smear > 1 else { return moving }
            return moving.clampedToExtent().applyingFilter("CIMotionBlur", parameters: [kCIInputRadiusKey: smear, kCIInputAngleKey: 0]).cropped(to: canvas)
        }
    }
}

/// A sound effect that comes with the app.
struct SoundEffect: Identifiable, Hashable {
    enum Kind: String, CaseIterable {
        case whoosh = "Whoosh", riser = "Riser", drop = "Impact", glitch = "Glitch", pop = "Pop"
        fileprivate var file: String {
            switch self {
            case .whoosh: return "whoosh"
            case .riser: return "riser"
            case .drop: return "drop"
            case .glitch: return "glitch"
            case .pop: return "pop"
            }
        }
        fileprivate var count: Int { [.riser: 10, .pop: 14][self] ?? 12 }
        /// Where its loudest moment is, 0…1: a riser ends on the cut, an impact starts on it.
        var peak: Double {
            switch self {
            case .whoosh: return 0.5
            case .riser: return 0.96
            case .drop, .glitch, .pop: return 0.02
            }
        }
    }

    let kind: Kind
    let number: Int
    var id: String { "sfx_\(kind.file)_" + (number < 10 ? "0" : "") + "\(number)" }
    var title: String { "\(kind.rawValue) \(number)" }
    var url: URL? { Self.url(id) }

    static func all(_ kind: Kind) -> [SoundEffect] { (1...kind.count).map { SoundEffect(kind: kind, number: $0) } }
    static func url(_ id: String) -> URL? { Bundle.main.url(forResource: id, withExtension: "wav") }
}

/// A timeline ready to play or to write.
struct TimelinePlay {
    let composition: AVMutableComposition
    let audioMix: AVAudioMix
    let duration: Double
    let size: CGSize
    /// Tracks and turns of the clips, by segment.
    fileprivate let used: [UUID: (track: CMPersistentTrackID, upright: CGAffineTransform)]
    fileprivate let cubes: [String: LUTCube]
    fileprivate let fps: Double
}

enum TimelineBuilder {
    /// Files of the library's clips. Clips that were removed from the library are simply missing.
    typealias Files = [UUID: URL]

    static func make(_ project: TimelineProject, files: Files, cubes: [String: LUTCube], loud: [UUID: [Double]]) async throws -> TimelinePlay {
        let composition = AVMutableComposition()
        let time = VideoTools.time
        var used: [UUID: (track: CMPersistentTrackID, upright: CGAffineTransform)] = [:]
        var fps = 0.0
        var assets: [URL: AVURLAsset] = [:]
        func asset(_ url: URL) -> AVURLAsset {
            if let old = assets[url] { return old }
            let new = AVURLAsset(url: url)
            assets[url] = new
            return new
        }

        /// Tracks of one kind, each free again after its last piece.
        final class Lanes {
            let type: AVMediaType
            var all: [(track: AVMutableCompositionTrack, end: Double)] = []
            init(_ type: AVMediaType) { self.type = type }
            func free(at start: Double, until end: Double, in composition: AVMutableComposition) -> AVMutableCompositionTrack? {
                if let i = all.firstIndex(where: { $0.end <= start + 0.0001 }) { all[i].end = end; return all[i].track }
                guard let new = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
                all.append((new, end))
                return new
            }
        }
        let pictures = Lanes(.video), sounds = Lanes(.audio)

        /// Puts a part of a source on a lane at its speed.
        func lay(_ source: AVAssetTrack, _ lanes: Lanes, map: SpeedMap, from: Double, to: Double, at start: Double, changesSpeed: Bool) async throws -> AVMutableCompositionTrack? {
            let kept = CMTimeRange(start: time(from), end: time(to))
            let there = CMTimeRangeGetIntersection(try await source.load(.timeRange), otherRange: kept)
            guard !there.isEmpty, let track = lanes.free(at: start, until: start + map.duration, in: composition) else { return nil }
            try track.insertTimeRange(there, of: source, at: time(start) + (there.start - kept.start))
            if changesSpeed {
                // From the back, so that the pieces in front stay where they are.
                for p in map.pieces.reversed() {
                    let a = time(start) + time(p.source - from), b = time(start) + time(p.source - from + p.sourceLength)
                    track.scaleTimeRange(CMTimeRange(start: a, end: b), toDuration: time(p.output + p.outputLength) - time(p.output))
                }
            }
            return track
        }

        struct Heard { let track: CMPersistentTrackID; let start: Double, end: Double; let volume: Double, up: Double, down: Double }
        var heard: [Heard] = []
        let places = project.places
        // Equally loud: the others come down to the quietest, by 12 dB at most.
        var trims: [UUID: Double] = [:]
        if project.match {
            var talk: [UUID: Double] = [:]
            for s in project.segments where s.volume > 0 {
                let parts = TimelineProject.active(loud[s.shot] ?? [])
                let values = (loud[s.shot] ?? []).enumerated().filter { v in parts.contains { $0.contains(Double(v.offset) * 0.1 + 0.05) } }.map(\.element)
                if !values.isEmpty { talk[s.shot] = values.reduce(0, +) / Double(values.count) }
            }
            if let least = talk.values.min() { trims = talk.mapValues { pow(10, max(-12, least - $0) / 20) } }
        }

        func segment(_ s: TimelineProject.Segment, at start: Double, up: Double, down: Double) async throws {
            guard let url = files[s.shot] else { return }
            let source = asset(url), map = s.map, clip = s.recipe.clip
            if let video = try await source.loadTracks(withMediaType: .video).first,
               let track = try await lay(video, pictures, map: map, from: s.from, to: s.to, at: start, changesSpeed: clip?.changesSpeed ?? false) {
                used[s.id] = (track.trackID, try await video.load(.preferredTransform))
                fps = max(fps, Double(try await video.load(.nominalFrameRate)))
            }
            guard s.volume > 0, let audio = try await source.loadTracks(withMediaType: .audio).first,
                  let track = try await lay(audio, sounds, map: map, from: s.from, to: s.to, at: start, changesSpeed: clip?.changesSpeed ?? false) else { return }
            let soft = min(1.5, map.duration / 3)
            heard.append(Heard(track: track.trackID, start: start, end: start + map.duration, volume: s.volume * (trims[s.shot] ?? 1),
                               up: max(up, clip?.fadeIn == true ? soft : 0.01), down: max(down, clip?.fadeOut == true ? soft : 0.01)))
        }
        for (i, s) in project.segments.enumerated() {
            try await segment(s, at: places[i].start, up: places[i].overlap, down: places.indices.contains(i + 1) ? places[i + 1].overlap : 0)
        }
        let total = project.duration
        for o in project.overlays.sorted(by: { project.start(of: $0) < project.start(of: $1) }) where project.start(of: o) < total - 0.05 {
            try await segment(o.clip, at: project.start(of: o), up: 0, down: 0)
        }
        for s in project.sounds.sorted(by: { project.start(of: $0) < project.start(of: $1) }) where project.start(of: s) < total - 0.05 {
            let url: URL?
            switch s.source {
            case .effect(let id): url = SoundEffect.url(id)
            case .file(let name): url = ClipMusic.url(name)
            case .clip(let shot): url = files[shot]
            }
            guard let url, let audio = try await asset(url).loadTracks(withMediaType: .audio).first else { continue }
            let start = project.start(of: s)
            guard let track = try await lay(audio, sounds, map: s.map, from: s.from, to: s.to, at: start, changesSpeed: s.speed?.changesSpeed ?? false) else { continue }
            heard.append(Heard(track: track.trackID, start: start, end: start + s.duration, volume: s.volume, up: 0.005, down: 0.01))
        }
        guard composition.tracks(withMediaType: .video).isEmpty == false else { throw EditError.unreadable }

        var volumes: [CMPersistentTrackID: AVMutableAudioMixInputParameters] = [:]
        func params(_ id: CMPersistentTrackID) -> AVMutableAudioMixInputParameters {
            if let old = volumes[id] { return old }
            let new = AVMutableAudioMixInputParameters()
            new.trackID = id
            new.audioTimePitchAlgorithm = .spectral
            volumes[id] = new
            return new
        }
        for h in heard {
            // The two slopes never meet.
            let long = h.end - h.start, share = min(1, long * 0.98 / max(h.up + h.down, 0.001))
            let up = h.up * share, down = h.down * share, v = Float(h.volume), p = params(h.track)
            p.setVolumeRamp(fromStartVolume: 0, toEndVolume: v, timeRange: CMTimeRange(start: time(h.start), end: time(h.start + up)))
            p.setVolume(v, at: time(h.start + up))
            p.setVolumeRamp(fromStartVolume: v, toEndVolume: 0, timeRange: CMTimeRange(start: time(h.end - down), end: time(h.end)))
        }

        if let music = project.music, let url = ClipMusic.url(music.file), let song = try await asset(url).loadTracks(withMediaType: .audio).first,
           let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let range = try await song.load(.timeRange)
            var at = CMTime.zero
            while range.duration.seconds > 0.5, at < time(total) {
                let part = CMTimeMinimum(range.duration, time(total) - at)
                guard part.seconds > 0.01 else { break }
                try track.insertTimeRange(CMTimeRange(start: range.start, duration: part), of: song, at: at)
                at = at + part
            }
            let talk = project.duck ? self.talk(project, places: places, loud: loud) : []
            let line = TimelineProject.ducked(talk, duration: total, fade: project.fade)
            let p = params(track.trackID)
            for (a, b) in zip(line, line.dropFirst()) {
                p.setVolumeRamp(fromStartVolume: Float(a.gain * music.volume), toEndVolume: Float(b.gain * music.volume),
                                timeRange: CMTimeRange(start: time(a.time), end: time(b.time)))
            }
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = Array(volumes.values)
        let size = project.canvas.size
        return TimelinePlay(composition: composition, audioMix: mix, duration: total, size: CGSize(width: size.width, height: size.height),
                            used: used, cubes: cubes, fps: fps)
    }

    /// When a clip can be heard in the finished video, for the music to step back.
    static func talk(_ project: TimelineProject, places: [TimelineProject.Place], loud: [UUID: [Double]]) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = []
        func add(_ shot: UUID, _ map: SpeedMap, _ from: Double, _ to: Double, _ start: Double) {
            for r in TimelineProject.active(loud[shot] ?? []) where r.upperBound > from && r.lowerBound < to {
                let a = start + map.output(at: max(from, r.lowerBound)), b = start + map.output(at: min(to, r.upperBound))
                if b > a { out.append(a...b) }
            }
        }
        for (s, p) in zip(project.segments, places) where s.volume > 0.05 { add(s.shot, s.map, s.from, s.to, p.start) }
        for o in project.overlays where o.clip.volume > 0.05 { add(o.clip.shot, o.clip.map, o.clip.from, o.clip.to, project.start(of: o)) }
        for s in project.sounds where s.volume > 0.05 {
            if case .clip(let shot) = s.source { add(shot, s.map, s.from, s.to, project.start(of: s)) }
        }
        return out
    }

    /// The drawing plan. Cheap: made again while an overlay is dragged over the picture. `short` = pixels of the short side.
    static func picture(_ project: TimelineProject, _ play: TimelinePlay, short: Double = 1080) -> AVVideoComposition {
        let time = VideoTools.time, places = project.places
        func layer(_ s: TimelineProject.Segment, _ start: Double) -> TimelineLayer? {
            guard let u = play.used[s.id] else { return nil }
            return TimelineLayer(track: u.track, recipe: s.recipe, cube: s.recipe.look.flatMap { play.cubes[$0] }, map: s.map, start: start, upright: u.upright, motion: s.motion)
        }
        let main = project.segments.enumerated().map { layer($0.element, places[$0.offset].start) }
        let over = project.overlays.map { o in layer(o.clip, project.start(of: o)).map { TimelineInstruction.Over(layer: $0, scale: o.scale, x: o.x, y: o.y) } }
        let slices = project.slices
        // Sounds may be a hair longer than the pictures: the last part covers all there is.
        let end = CMTimeMaximum(play.composition.duration, time(play.duration))
        let made = AVMutableVideoComposition()
        made.customVideoCompositorClass = TimelineCompositor.self
        made.instructions = slices.enumerated().map { i, s in
            let coming = s.main.count > 1 ? s.main.last : nil
            return TimelineInstruction(CMTimeRange(start: time(s.start), end: i == slices.count - 1 ? end : time(s.end)),
                                       main: s.main.compactMap { main[$0] }, over: s.over.compactMap { over[$0] },
                                       transition: coming.map { project.segments[$0].into.kind } ?? .cut,
                                       arrived: coming.map { places[$0].start + places[$0].overlap } ?? 0, fill: project.fill)
        }
        let scale = short / min(play.size.width, play.size.height)
        made.renderSize = CGSize(width: (play.size.width * scale / 2).rounded() * 2, height: (play.size.height * scale / 2).rounded() * 2)
        made.frameDuration = CMTime(value: 1000, timescale: CMTimeScale((min(60, max(play.fps, 24)) * 1000).rounded()))
        made.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        made.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        made.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        return made
    }
}
