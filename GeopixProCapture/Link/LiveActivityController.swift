import ActivityKit
import UIKit

/// Mirrors the hub's running job onto a Live Activity (Lock Screen + Dynamic Island).
///
/// The box has no internet, so there are no push updates: the app updates the activity while it
/// runs. When the app goes to the background iOS keeps the socket for roughly 30 s (background
/// task); after that the activity ends, so the island never shows old numbers. If the link is still
/// up then (Bluetooth), the next status starts it again. Quitting the app ends it too, and anything
/// left from an earlier run (app killed while suspended) is cleared at launch.
@MainActor
final class LiveActivityController {
    private var terminateObserver: NSObjectProtocol?

    init() {
        Self.endAll()
        terminateObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            // The app is going away: end every activity before the process exits (bounded wait).
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                for activity in Activity<GeopixActivityAttributes>.activities {
                    await activity.end(nil, dismissalPolicy: .immediate)
                }
                done.signal()
            }
            _ = done.wait(timeout: .now() + 2)
        }
    }

    /// Ends every Geopix activity on the phone, including ones from a previous launch.
    private static func endAll() {
        let all = Activity<GeopixActivityAttributes>.activities
        guard !all.isEmpty else { return }
        Task.detached {
            for activity in all { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    private var activity: Activity<GeopixActivityAttributes>?
    private var lastState: GeopixActivityAttributes.ContentState?
    private var lastPush = Date.distantPast
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    private static let minInterval: TimeInterval = 1.5

    /// Called on every status/snapshot of the hub.
    func update(from box: BoxState, name: String, linkLive: Bool) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let active = Self.isJobActive(box)
        if !active {
            if activity != nil { end(final: lastState.map { var s = $0; s.running = false; s.detail = "Stopped"; return s }) }
            return
        }
        let state = Self.state(for: box, linkLive: linkLive)
        if activity == nil {
            start(state: state, name: name)
            return
        }
        guard state != lastState else { return }
        // Throttle routine ticks, but let a phase change through at once.
        let phaseChanged = state.detail != lastState?.detail || state.running != lastState?.running
        guard phaseChanged || Date().timeIntervalSince(lastPush) >= Self.minInterval else { return }
        push(state)
    }

    /// App moved to the background: keep the link a little longer, then mark the activity stale.
    func appDidEnterBackground() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "GeopixLink") { [weak self] in
            MainActor.assumeIsolated { self?.backgroundExpired() }
        }
    }

    func appDidBecomeActive() {
        finishBackgroundTask()
    }

    /// Ends the activity right away (for example when the user leaves the demo box).
    func endNow() {
        end(final: nil, immediately: true)
    }

    // MARK: Private

    /// The background grace is over and iOS will suspend the app: the numbers would freeze, so the
    /// activity ends now instead of staying on the island.
    private func backgroundExpired() {
        end(final: nil, immediately: true)
        Self.endAll()
        finishBackgroundTask()
    }

    private func finishBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func start(state: GeopixActivityAttributes.ContentState, name: String) {
        do {
            activity = try Activity.request(attributes: GeopixActivityAttributes(boxName: name),
                                            content: ActivityContent(state: state, staleDate: Self.staleDate),
                                            pushType: nil)
            lastState = state
            lastPush = Date()
        } catch {
            activity = nil
        }
    }

    private func push(_ state: GeopixActivityAttributes.ContentState) {
        guard let activity else { return }
        lastState = state
        lastPush = Date()
        let content = ActivityContent(state: state, staleDate: Self.staleDate)
        Task { await activity.update(content) }
    }

    private func end(final state: GeopixActivityAttributes.ContentState?, immediately: Bool = false) {
        guard let activity else { return }
        self.activity = nil
        lastState = nil
        let content = state.map { ActivityContent(state: $0, staleDate: nil) }
        let policy: ActivityUIDismissalPolicy = immediately ? .immediate : .after(Date().addingTimeInterval(60))
        Task { await activity.end(content, dismissalPolicy: policy) }
    }

    /// Without updates for a minute the data is old: the widget then shows its stale hint.
    private static var staleDate: Date { Date().addingTimeInterval(60) }

    private static let jobModes: Set<String> = ["AUTO SHOOT", "TIMELAPSE", "TRAIL MODE", "MULTI BOX"]

    static func isJobActive(_ box: BoxState) -> Bool {
        guard jobModes.contains(box.mode) else { return false }
        if box.mode == "TIMELAPSE", let tp = box.timelapse { return tp.flag("run") || tp.flag("pau") }
        return box.running
    }

    static func state(for box: BoxState, linkLive: Bool) -> GeopixActivityAttributes.ContentState {
        let section = box.openSection
        return GeopixActivityAttributes.ContentState(
            mode: section?.title ?? box.mode.capitalized,
            symbol: section?.symbol ?? "camera.fill",
            colorHex: section?.colorHex ?? "#ff9500",
            running: box.running || (box.timelapse?.flag("run") ?? false),
            shots: box.mode == "TIMELAPSE" ? (box.timelapse?.int("n") ?? box.shots) : box.shots,
            battery: box.battery ?? -1,
            detail: detail(for: box),
            linkLive: linkLive)
    }

    private static func detail(for box: BoxState) -> String {
        let secs = { (ms: Double) in String(format: "%.1f", max(0, ms) / 1000) }
        switch box.mode {
        case "TRAIL MODE":
            return TrailCard.phase(tl: box.trail ?? [:], running: box.running,
                                   single: (box.cfg["tl.single"] ?? 0) != 0,
                                   minBulbMs: (box.cfg["tl.minb"] ?? 0) * 1000,
                                   maxBulbMs: (box.cfg["tl.maxb"] ?? 0) * 1000,
                                   restMs: box.cfg["tl.rest"] ?? 0).title
        case "MULTI BOX":
            return MainBoxCard.phase(mb: box.multi ?? [:],
                                     minBulbMs: (box.cfg["mb.minb"] ?? 0) * 1000,
                                     maxBulbMs: (box.cfg["mb.maxb"] ?? 0) * 1000,
                                     restMs: box.cfg["mb.rest"] ?? 0).title
        case "TIMELAPSE":
            let tp = box.timelapse ?? [:]
            if tp.flag("pau") { return "Paused" }
            if tp.flag("exp") { return "Exposing · \(secs(tp.num("bl") ?? 0)) s left" }
            let total = Int(box.cfg["tp.shots"] ?? 0)
            let n = tp.int("n") ?? 0
            let progress = total > 0 ? "\(n)/\(total)" : "\(n)"
            return "\(progress) · next in \(secs(tp.num("next") ?? 0)) s"
        default:
            if let d = box.distance { return String(format: "Watching · %.1f m", d) }
            return box.detected ? "Detected" : "Watching"
        }
    }
}
