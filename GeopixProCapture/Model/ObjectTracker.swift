import AVFoundation
import CoreImage
import Vision

/// Follows a thing through a clip with Apple's Vision, on the iPhone itself.
enum ObjectTracker {
    enum Problem: LocalizedError {
        case lost
        var errorDescription: String? { "Nothing to follow there" }
    }

    /// Below this Vision is guessing.
    private static let sure: Float = 0.3
    /// Backwards, frames are read in pieces this long and turned around.
    private static let piece = 1.5

    /// Follows what is at `spot` at second `start`, both ways through `range` (seconds of the untouched clip).
    static func follow(_ asset: AVAsset, info: VideoInfo, spot: LightEffect.Spot, at start: Double, in range: ClosedRange<Double>,
                       progress: @escaping @Sendable (Double) -> Void) async throws -> [LightEffect.Key] {
        guard info.size.width > 0, info.size.height > 0, let track = try await asset.loadTracks(withMediaType: .video).first else { throw EditError.unreadable }
        let scale = min(1, 640 / max(info.size.width, info.size.height))
        let size = CGSize(width: (info.size.width * scale / 2).rounded() * 2, height: (info.size.height * scale / 2).rounded() * 2)
        let made = try await AVVideoComposition.videoComposition(with: asset, applyingCIFiltersWithHandler: { request in
            request.finish(with: ClipFraming.place(request.sourceImage, clip: nil, into: size).image, context: PhotoRenderer.context)
        })
        guard let upright = made.mutableCopy() as? AVMutableVideoComposition else { throw EditError.unreadable }
        upright.renderSize = size
        upright.frameDuration = CMTime(value: 1, timescale: CMTimeScale(min(30, max(10, info.fps)).rounded()))
        upright.sourceTrackIDForFrameTiming = kCMPersistentTrackID_Invalid
        let source = Source(asset: asset, track: track, composition: upright)

        return try await Task.detached(priority: .userInitiated) {
            let start = min(range.upperBound, max(range.lowerBound, start))
            let whole = max(range.upperBound - range.lowerBound, 0.1)
            // A square a fifth of the short side around the finger.
            let side = 0.2 * min(size.width, size.height)
            let w = side / size.width, h = side / size.height
            let box = CGRect(x: min(1 - w, max(0, spot.x - w / 2)), y: min(1 - h, max(0, 1 - spot.y - h / 2)), width: w, height: h)
            // The light stays where it was put on the thing, not in the middle of the square.
            let dx = spot.x - box.midX, dy = spot.y - (1 - box.midY)
            func key(_ t: Double, _ b: CGRect) -> LightEffect.Key { .init(t: t, x: b.midX + dx, y: 1 - b.midY + dy) }

            var after: [LightEffect.Key] = []
            var run = Run(box)
            try source.read(start...range.upperBound) { frame, t in
                try Task.checkCancellation()
                guard let b = run.next(frame) else { return false }
                after.append(key(t, b))
                progress((t - start) / whole)
                return true
            }
            var before: [LightEffect.Key] = []
            run = Run(box)
            var end = start, going = true
            while going, end > range.lowerBound + 0.01 {
                let from = max(range.lowerBound, end - piece)
                var frames: [(CVPixelBuffer, Double)] = []
                try source.read(from...end) { frame, t in
                    try Task.checkCancellation()
                    frames.append((frame, t))
                    return true
                }
                for (frame, t) in frames.reversed() where t < (before.last?.t ?? .infinity) {
                    guard let b = run.next(frame) else { going = false; break }
                    before.append(key(t, b))
                }
                end = from
                progress((range.upperBound - end) / whole)
            }
            let keys = before.reversed().filter { $0.t < (after.first?.t ?? .infinity) } + after
            guard keys.count > 2 else { throw Problem.lost }
            return LightEffect.smooth(keys)
        }.value
    }

    /// One direction; nil once the thing is out of sight.
    private final class Run {
        private let handler = VNSequenceRequestHandler()
        private var seen: VNDetectedObjectObservation

        init(_ box: CGRect) { seen = VNDetectedObjectObservation(boundingBox: box) }

        func next(_ frame: CVPixelBuffer) -> CGRect? {
            let request = VNTrackObjectRequest(detectedObjectObservation: seen)
            request.trackingLevel = .accurate
            guard (try? handler.perform([request], on: frame)) != nil,
                  let found = request.results?.first as? VNDetectedObjectObservation, found.confidence >= ObjectTracker.sure else { return nil }
            seen = found
            return found.boundingBox
        }
    }

    private struct Source: @unchecked Sendable {
        let asset: AVAsset
        let track: AVAssetTrack
        let composition: AVVideoComposition

        /// Hands over the upright frames of a part in order until `each` says stop.
        func read(_ part: ClosedRange<Double>, each: (CVPixelBuffer, Double) throws -> Bool) throws {
            let reader = try AVAssetReader(asset: asset)
            reader.timeRange = CMTimeRange(start: VideoTools.time(part.lowerBound), end: VideoTools.time(max(part.upperBound, part.lowerBound + 0.05)))
            let output = AVAssetReaderVideoCompositionOutput(videoTracks: [track], videoSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            ])
            output.videoComposition = composition
            guard reader.canAdd(output) else { throw EditError.unreadable }
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? EditError.unreadable }
            defer { reader.cancelReading() }
            while let sample = output.copyNextSampleBuffer() {
                guard let frame = CMSampleBufferGetImageBuffer(sample) else { continue }
                if try !each(frame, CMSampleBufferGetPresentationTimeStamp(sample).seconds) { return }
            }
            if reader.status == .failed { throw reader.error ?? EditError.unreadable }
        }
    }
}
