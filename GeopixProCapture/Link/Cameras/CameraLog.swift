import UIKit

/// Connection log for camera links, so a failure on a real body can be copied and sent to the developer.
/// Keeps the last 400 lines; live-view frames and settings polls log only when they fail or change result.
enum CameraLog {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var lines: [String] = []
    nonisolated(unsafe) private static var lastResult: [String: String] = [:]
    private static let limit = 400
    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    static func add(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        lines.append("\(time.string(from: Date())) \(message)")
        if lines.count > limit { lines.removeFirst(lines.count - limit) }
    }

    /// Logs a repeating step (frame, poll) only when its result differs from the previous one.
    static func step(_ name: String, _ result: String) {
        lock.lock()
        let changed = lastResult[name] != result
        lastResult[name] = result
        lock.unlock()
        if changed { add("\(name): \(result)") }
    }

    static func clear() {
        lock.lock()
        lines.removeAll()
        lastResult.removeAll()
        lock.unlock()
    }

    /// Header (app, iOS, device) plus every line, ready to paste.
    @MainActor static func text() -> String {
        let app = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        lock.lock()
        let body = lines.joined(separator: "\n")
        lock.unlock()
        return "Geopix camera log · app \(app) (\(build)) · iOS \(UIDevice.current.systemVersion) · \(UIDevice.current.model)\n"
            + (body.isEmpty ? "(empty)" : body)
    }
}
