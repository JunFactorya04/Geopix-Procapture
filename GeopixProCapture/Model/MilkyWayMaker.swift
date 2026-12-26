import SwiftUI
import CoreImage
import os

/// Milky Way on the screen: lays the small copies on each other, finds the sky, and draws what the sliders say.
/// The full size is made in the same way when it is saved.
@MainActor
@Observable
final class MilkyWayMaker {
    /// Photos of one timelapse that are laid on each other. More take longer; the sky turns out of the picture.
    static let counts = [10, 20, 40, 80]

    var finish = MilkyWay.Finish() { didSet { if finish != oldValue { refresh() } } }
    var count = 20
    private(set) var strokes: [SkyMask.Stroke] = []
    private(set) var picture: CGImage?
    /// Red where the land is, for the brush.
    private(set) var landTint: CGImage?
    private(set) var problem: String?
    private(set) var isBusy = false
    /// Photos in the picture; shaken and cloudy ones are left out.
    private(set) var used = 0

    @ObservationIgnored private var survey: MilkyWay.Survey?
    @ObservationIgnored private var load: (@Sendable (Int) -> Bitmap?)?
    @ObservationIgnored private var found: SkyMask?
    @ObservationIgnored private var sky: [UInt8]?
    @ObservationIgnored private var stacked: MilkyWay.Picture?
    @ObservationIgnored private var drawing: Task<Void, Never>?
    @ObservationIgnored private var stacking: Task<Void, Never>?

    /// The sky with the strokes of the brush. nil = nothing was found and nothing painted: all sky.
    var mask: SkyMask? {
        guard var mask = found ?? (strokes.isEmpty ? nil : SkyMask(allSky: 600, 400)) else { return nil }
        for stroke in strokes { mask.paint(stroke) }
        return mask
    }

    // MARK: Photos

    /// The photos around the middle of the night, all of about the same exposure.
    nonisolated static func pick(_ frames: [TimelapseMovie.Frame], count: Int) -> [TimelapseMovie.Frame] {
        let night = TimelapseMovie.night(frames)
        let light = night.map { $0.facts.exposure.map { log2($0.shutter * $0.iso) } }, known = light.compactMap { $0 }.sorted()
        let alike = known.isEmpty ? night : zip(night, light).filter { abs(($1 ?? .infinity) - known[known.count / 2]) < 0.7 }.map(\.0)
        let n = min(count, alike.count, MilkyWay.most), from = (alike.count - n) / 2
        return Array(alike[from..<from + n])
    }

    nonisolated private static func times(_ frames: [TimelapseMovie.Frame]) -> [Double]? {
        let dates = frames.compactMap(\.facts.date)
        guard dates.count == frames.count, let first = dates.first, let last = dates.last, last > first else { return nil }
        return dates.map { $0.timeIntervalSince(first) }
    }

    // MARK: Screen

    /// Lines up the small copies and stacks them. Leaving the screen stops it.
    func prepare(_ frames: [TimelapseMovie.Frame]) async {
        stacking?.cancel()
        drawing?.cancel()
        (survey, stacked, picture, found, sky, landTint, problem) = (nil, nil, nil, nil, nil, nil, nil)
        isBusy = true
        defer { isBusy = false }
        let chosen = Self.pick(frames, count: count), files = chosen.map(\.proxy), stop = CancelFlag()
        let load: @Sendable (Int) -> Bitmap? = { i in autoreleasepool { Bitmap.read(files[i], raw: false, maxPixels: 1280) } }
        do {
            let result = try await withTaskCancellationHandler {
                try await Task.detached(priority: .userInitiated) { () -> (MilkyWay.Survey, SkyMask?)? in
                    guard let survey = try MilkyWay.survey(count: files.count, times: Self.times(chosen), load: load, cancelled: { stop.isOn }) else { return nil }
                    return (survey, Self.findSky(survey.land))
                }.value
            } onCancel: { stop.set() }
            guard let result, !Task.isCancelled else { return }
            (survey, found) = result
            self.load = load
            used = result.0.used.count
            await stack()
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }

    /// Stacks the small copies with the sky as it is painted now.
    private func stack() async {
        guard let survey, let load else { return }
        let mask = mask, stop = CancelFlag()
        let result = await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) { () -> ([UInt8]?, MilkyWay.Picture, CGImage?)? in
                let sky = mask?.fitted(to: survey.land)
                guard let made = try? MilkyWay.stack(survey, sky: sky, load: load, cancelled: { stop.isOn }) else { return nil }
                return (sky, made, mask?.tint())
            }.value
        } onCancel: { stop.set() }
        guard let result, !Task.isCancelled else { return }
        (sky, stacked, landTint) = result
        refresh()
        await drawing?.value
    }

    /// Draws the sliders' values; while one is drawn the next waits, and only the last counts.
    private func refresh() {
        guard stacked != nil else { return }
        let old = drawing
        old?.cancel()
        drawing = Task {
            await old?.value
            guard !Task.isCancelled, let stacked else { return }
            let sky = sky, finish = finish
            let new = await Task.detached(priority: .userInitiated) { MilkyWay.finish(stacked, sky: sky, finish).bitmap().cgImage() }.value
            if !Task.isCancelled { picture = new }
        }
    }

    // MARK: Brush

    func paint(_ stroke: SkyMask.Stroke) { change { $0.append(stroke) } }
    func undo() { change { _ = $0.popLast() } }

    private func change(_ edit: (inout [SkyMask.Stroke]) -> Void) {
        edit(&strokes)
        landTint = mask?.tint()
        let old = stacking
        old?.cancel()
        stacking = Task {
            await old?.value
            // A few strokes in a row are worked out once.
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            isBusy = true
            await stack()
            if !Task.isCancelled { isBusy = false }
        }
    }

    /// Depth sees the land against the sky best when the picture is as bright as by day.
    nonisolated private static func findSky(_ land: MilkyWay.Picture) -> SkyMask? {
        guard let bright = land.asByDay().cgImage(), let map = DepthFinder.find(in: CIImage(cgImage: bright)) else { return nil }
        return SkyMask(near: map.values, width: map.width, height: map.height)
    }

    // MARK: Full size

    /// What `make` needs from the screen.
    struct Order: Sendable {
        let count: Int, mask: SkyMask?, finish: MilkyWay.Finish
    }

    var order: Order { Order(count: count, mask: mask, finish: finish) }

    /// As large as the photos are and the memory allows.
    nonisolated static func make(_ frames: [TimelapseMovie.Frame], _ order: Order, deep: Bool, progress: @escaping @Sendable (Double) -> Void) async throws -> CGImage {
        let stop = CancelFlag()
        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                let chosen = pick(frames, count: order.count), files = chosen.map { (url: $0.url, raw: $0.raw) }
                guard let first = chosen.first else { throw MilkyWay.Problem.tooFew }
                let limit = first.longest(bytesPerPixel: 48)
                let load: @Sendable (Int) -> Bitmap? = { i in autoreleasepool { Bitmap.read(files[i].url, raw: files[i].raw, maxPixels: limit) } }
                guard let survey = try MilkyWay.survey(count: files.count, times: times(chosen), load: load, cancelled: { stop.isOn }, progress: { progress($0 * 0.45) }),
                      let picture = try stacked(survey, order, load, stop, progress) else { throw CancellationError() }
                guard let image = deep ? picture.deep() : picture.bitmap().cgImage() else { throw EditError.export }
                return image
            }.value
        } onCancel: { stop.set() }
    }

    nonisolated private static func stacked(_ survey: MilkyWay.Survey, _ order: Order, _ load: @escaping @Sendable (Int) -> Bitmap?, _ stop: CancelFlag,
                                            _ progress: @escaping @Sendable (Double) -> Void) throws -> MilkyWay.Picture? {
        let sky = order.mask?.fitted(to: survey.land)
        guard let picture = try MilkyWay.stack(survey, sky: sky, load: load, cancelled: { stop.isOn }, progress: { progress(0.45 + $0 * 0.5) }), !stop.isOn else { return nil }
        return MilkyWay.finish(picture, sky: sky, order.finish)
    }
}

extension TimelapseMovie.Frame {
    /// Long side at most, so that a picture that needs `bytes` a pixel takes half of what the iPhone still gives.
    func longest(bytesPerPixel bytes: Double) -> Int {
        // The simulator says 0.
        let room = Double(os_proc_available_memory()) / 2 / bytes, side = raw ? 6000.0 : 20000
        guard room > 0 else { return Int(side) }
        let long = max(facts.width, facts.height, 3), short = max(min(facts.width, facts.height), 2)
        return Int(min(side, (room * long / short).squareRoot()))
    }
}

extension MilkyWay.Picture {
    /// All 16 bits, for a TIFF.
    func deep() -> CGImage? {
        var pixels = Data(count: width * height * 6)
        pixels.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            let to = bytes.bindMemory(to: UInt16.self)
            // White is 255 * 256 here.
            for i in 0..<width * height * 3 { to[i] = UInt16(min(UInt32(data[i]) * 257 / 256, 65535)) }
        }
        guard let provider = CGDataProvider(data: pixels as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
        return CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 48, bytesPerRow: width * 6, space: space,
                       bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

extension SkyMask {
    /// The land in red, half seen through.
    func tint() -> CGImage? {
        let out = Bitmap(width: width, height: height)
        for i in values.indices {
            let a = 1 - values[i]
            out.data[i * 4] = UInt8(a * 110)
            out.data[i * 4 + 3] = UInt8(a * 110)
        }
        return CGContext(data: out.data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                         space: PhotoRenderer.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
    }
}
