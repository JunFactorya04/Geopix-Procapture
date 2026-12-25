import Foundation

/// A camera's clock: the digits it shows, and how far its time zone is from UTC (summer time included).
struct ClockReading: Equatable {
    /// The clock's digits read as if they were UTC.
    var wall: Date
    /// nil = the camera does not say.
    var offset: Int?
}

/// The time to put on a camera.
struct ClockTime: Equatable {
    var utc: Date
    /// Seconds from UTC without summer time.
    var standard: Int
    var summer: Bool

    var offset: Int { standard + (summer ? 3600 : 0) }
    var wall: Date { utc.addingTimeInterval(Double(offset)) }

    init(_ utc: Date, zone: TimeZone) {
        self.utc = utc
        let total = zone.secondsFromGMT(for: utc)
        // Cameras know only a whole hour of summer time; any other kind goes into the offset.
        summer = zone.daylightSavingTimeOffset(for: utc) == 3600
        standard = total - (summer ? 3600 : 0)
    }
}

/// How one maker's camera is asked for its clock. Both calls throw when the link broke.
struct ClockPort {
    /// nil = this camera does not tell its time.
    var read: () async throws -> ClockReading?
    /// false = the camera refused.
    var write: (ClockTime) async throws -> Bool
    /// It takes the time zone too, not only the digits.
    var takesZone = true
}

/// Compares a camera's clock with the real time and sets it only when it is wrong: between two
/// links the camera's own clock chip keeps the time.
@MainActor
enum CameraClock {
    enum State: Equatable {
        /// Not compared yet.
        case unknown
        /// It was right, or was set and read back.
        case right
        /// Set, but this camera does not tell its time, so nobody checked.
        case unchecked
        /// The camera did not take the time.
        case refused
    }

    /// Off by this much or more = set again. Less cannot be told from a camera that names whole seconds only.
    nonisolated static let tolerance = 1.0

    /// Seconds the camera is ahead, when read `at` this time.
    nonisolated static func drift(_ reading: ClockReading, at utc: Date, zone: TimeZone) -> Double {
        reading.wall.timeIntervalSince(ClockTime(utc, zone: zone).wall)
    }

    nonisolated static func isRight(_ reading: ClockReading, at utc: Date, zone: TimeZone, takesZone: Bool = true) -> Bool {
        guard abs(drift(reading, at: utc, zone: zone)) < tolerance else { return false }
        guard takesZone, let offset = reading.offset else { return true }
        return offset == ClockTime(utc, zone: zone).offset
    }

    /// `now` gives the real time, `sleep` waits that many seconds (tests bring their own).
    static func sync(_ port: ClockPort, zone: TimeZone, now: () -> Date,
                     sleep: (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) async throws -> State {
        var asked = now()
        let first = try await port.read()
        var trip = now().timeIntervalSince(asked)
        if let first {
            let middle = asked.addingTimeInterval(trip / 2)
            CameraLog.add(String(format: "Camera clock %+.1f s, UTC%+.1f h, answered in %.0f ms", drift(first, at: middle, zone: zone),
                                 Double(first.offset ?? 0) / 3600, trip * 1000))
            if isRight(first, at: middle, zone: zone, takesZone: port.takesZone) { return .right }
        }
        for _ in 0..<2 {
            // Sent so that it arrives when a second begins: exact even on a camera that drops the fraction.
            let way = min(trip / 2, 0.5)
            let second = Date(timeIntervalSince1970: (now().timeIntervalSince1970 + way + 0.05).rounded(.up))
            try await sleep(second.timeIntervalSince(now()) - way)
            try Task.checkCancellation()
            guard try await port.write(ClockTime(second, zone: zone)) else {
                CameraLog.add("Camera clock: refused")
                return .refused
            }
            guard first != nil else {
                CameraLog.add("Camera clock: set, this camera does not tell its time")
                return .unchecked
            }
            // Some cameras answer before the new time counts.
            try await sleep(0.3)
            asked = now()
            guard let after = try await port.read() else { return .unchecked }
            trip = now().timeIntervalSince(asked)
            let middle = asked.addingTimeInterval(trip / 2)
            CameraLog.add(String(format: "Camera clock set, now %+.1f s", drift(after, at: middle, zone: zone)))
            if isRight(after, at: middle, zone: zone, takesZone: port.takesZone) { return .right }
        }
        return .refused
    }

    // MARK: When

    private struct Check {
        var state: State
        var date: Date
        var offset: Int
    }

    /// What each camera answered since the app started, so a link that drops and returns is not checked again.
    private static var checks: [String: Check] = [:]
    /// Links that broke while asking for the clock. Once may be the WiFi; after the second time the
    /// camera is left alone until the app starts again.
    private static var breaks: [String: Int] = [:]
    nonisolated static let quiet = 30 * 60.0

    static func forget() {
        checks = [:]
        breaks = [:]
    }

    /// Called again and again by a running link; does something only when a check is due and nothing is being shot.
    static func tick(_ model: CameraModel?, key: String, port: ClockPort) async {
        guard let model else { return }
        guard breaks[key, default: 0] < 2 else {
            if model.clock != .refused { model.clock = .refused }
            return
        }
        let clock = WorldClock.shared
        let offset = clock.zone.secondsFromGMT(for: clock.now)
        if let last = checks[key], last.offset == offset {
            if model.clock == .unknown { model.clock = last.state }
            // Within one link the camera is asked once.
            if model.clockChecked || Date().timeIntervalSince(last.date) < quiet { return }
        }
        // The real time or the place is on its way: use it rather than ask twice.
        guard !clock.isSettling, !model.clockHeld() else { return }
        do {
            let state = try await sync(port, zone: clock.zone, now: { clock.now })
            checks[key] = Check(state: state, date: Date(), offset: offset)
            model.clock = state
            model.clockChecked = true
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            CameraLog.add("Camera clock: \(error.localizedDescription)")
            breaks[key, default: 0] += 1
        }
    }
}

// MARK: - Sony

enum SonyClock {
    static let get: UInt16 = 0x9248
    static let set: UInt16 = 0x9249
    /// Text property that takes the digits only (the camera never tells them back).
    static let digits: UInt16 = 0xD223

    private static var format: DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss.S"
        return f
    }

    static func text(_ t: ClockTime) -> String { format.string(from: t.wall) }

    static func area(_ seconds: Int) -> String {
        let minutes = abs(seconds) / 60
        return String(format: "%@%02d%02d", seconds < 0 ? "-" : "+", minutes / 60, minutes % 60)
    }

    /// Version, then three fields, each with a "here it comes" byte before it.
    static func payload(_ t: ClockTime) -> Data {
        var d = Data()
        d.appendLE(UInt32(100))
        d.append(1)
        d.append(contentsOf: Array(text(t).utf8) + [0])
        d.append(1)
        d.append(contentsOf: Array(area(t.standard).utf8) + [0])
        d.append(contentsOf: [1, t.summer ? 1 : 0])
        return d
    }

    /// Version, "20261225T204105.3", "+0800", summer time.
    static func parse(_ data: Data) -> ClockReading? {
        guard data.count > 4 else { return nil }
        let parts = data.dropFirst(4).split(separator: 0, maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let summer = parts[2].first,
              let digits = String(bytes: parts[0], encoding: .ascii), let wall = format.date(from: digits),
              let area = String(bytes: parts[1], encoding: .ascii), area.count == 5, let number = Int(area.dropFirst()),
              let sign = area.first, sign == "+" || sign == "-" else { return nil }
        let standard = (number / 100 * 3600 + number % 100 * 60) * (sign == "-" ? -1 : 1)
        return ClockReading(wall: wall, offset: standard + (summer == 1 ? 3600 : 0))
    }

    /// PTP text: number of characters with the closing zero, then UTF-16.
    static func digitsPayload(_ t: ClockTime) -> Data {
        let s = text(t)
        var d = Data([UInt8(s.utf16.count + 1)])
        d.appendUTF16Z(s)
        return d
    }

    static func port(_ client: PTPChannel) -> ClockPort {
        ClockPort(read: {
            let r = try await client.transaction(get, name: "Clock")
            return r.ok ? parse(r.data) : nil
        }, write: { time in
            if try await client.transaction(set, dataOut: payload(time), name: "SetClock").ok { return true }
            return try await client.transaction(SonyOp.setExtDevicePropValue, params: [UInt32(digits)],
                                                dataOut: digitsPayload(time), name: "SetClockDigits").ok
        })
    }
}

// MARK: - Canon

enum CanonClock {
    /// EOS PTP property: the camera's digits as seconds since 1970.
    static let digits: UInt32 = 0xD113

    private static var format: DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return f
    }

    /// "Fri, 25 Dec 2026 20:41:05 +0800"
    static func text(_ t: ClockTime) -> String {
        let f = format
        f.timeZone = TimeZone(secondsFromGMT: t.offset)
        return f.string(from: t.utc)
    }

    static func parse(_ text: String) -> ClockReading? {
        guard let utc = format.date(from: text), let zone = text.split(separator: " ").last, let number = Int(zone.dropFirst()) else { return nil }
        let offset = (number / 100 * 3600 + number % 100 * 60) * (zone.first == "-" ? -1 : 1)
        return ClockReading(wall: utc.addingTimeInterval(Double(offset)), offset: offset)
    }
}
