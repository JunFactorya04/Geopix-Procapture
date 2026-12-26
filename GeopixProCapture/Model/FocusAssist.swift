import SwiftUI
import Observation

/// Live focus-assist state for the viewfinder: runs `FocusAnalyzer` off the main thread on the
/// newest frame (dropping frames while busy), and keeps a peak-hold sharpness meter like the focus
/// guides in pro cameras and monitors.
@MainActor
@Observable
final class FocusAssist {
    enum Hint: Equatable {
        case waiting, inFocus, sharper, pastPeak, search
        var text: String {
            switch self {
            case .waiting: return "Waiting for picture"
            case .inFocus: return "In focus"
            case .sharper: return "Getting sharper"
            case .pastPeak: return "Past the peak, turn back"
            case .search: return "Turn the ring to find the peak"
            }
        }
    }

    private(set) var overlay: CGImage?
    private(set) var histogram = FocusAnalyzer.Histogram()
    private(set) var vector = FocusAnalyzer.Vectorscope()
    private(set) var hasPicture = false
    /// Smoothed sharpness in the focus frame, and the best value seen since the last reset.
    private(set) var score: Double = 0
    private(set) var peak: Double = 0
    /// Recent sharpness levels (0…1 of peak), oldest first.
    private(set) var history: [Double] = []
    private(set) var trend: Double = 0
    /// Last frame analysed, for the loupe.
    private(set) var source: CGImage?
    private(set) var analysisSize = CGSize.zero

    @ObservationIgnored private var busy = false
    @ObservationIgnored private var pending: (CGImage, FocusAnalyzer.Options)?
    @ObservationIgnored private var lastOptions = FocusAnalyzer.Options()

    /// Below this the focus region is featureless (sky, a wall): no in-focus claims.
    static let minimumScore = 0.02

    var level: Double { peak > 0 ? min(1, score / peak) : 0 }
    var inFocus: Bool { peak >= Self.minimumScore && level >= 0.93 }

    var hint: Hint {
        guard hasPicture else { return .waiting }
        if peak < Self.minimumScore { return .search }
        if inFocus { return .inFocus }
        if trend > 0.01 { return .sharper }
        if level < 0.85 && trend < -0.005 { return .pastPeak }
        return .search
    }

    func submit(_ image: CGImage, options: FocusAnalyzer.Options) {
        lastOptions = options
        if busy { pending = (image, options); return }
        busy = true
        Task.detached(priority: .userInitiated) {
            let result = FocusAnalyzer.analyze(image, options: options)
            await MainActor.run { [weak self] in self?.finish(result, image: image) }
        }
    }

    /// Re-run on the last frame after a setting change (peaking colour, zebra, focus point…).
    func refresh(options: FocusAnalyzer.Options) {
        guard let source else { lastOptions = options; return }
        submit(source, options: options)
    }

    func resetPeak() {
        peak = score
        history.removeAll()
    }

    func clear() {
        overlay = nil
        source = nil
        hasPicture = false
        score = 0
        peak = 0
        trend = 0
        history.removeAll()
        histogram = FocusAnalyzer.Histogram()
        vector = FocusAnalyzer.Vectorscope()
    }

    private func finish(_ result: FocusAnalyzer.Result?, image: CGImage) {
        busy = false
        if let result {
            source = image
            hasPicture = true
            overlay = result.overlay
            histogram = result.histogram
            vector = result.vector
            analysisSize = CGSize(width: result.width, height: result.height)
            let previous = score
            score = previous == 0 ? result.score : previous * 0.4 + result.score * 0.6
            // Slow decay lets the peak follow a changing scene; a new best replaces it at once.
            peak = max(peak * 0.995, score)
            trend = peak > 0 ? (score - previous) / peak : 0
            history.append(level)
            if history.count > 90 { history.removeFirst(history.count - 90) }
        }
        if let (image, options) = pending {
            pending = nil
            submit(image, options: options)
        }
    }
}
