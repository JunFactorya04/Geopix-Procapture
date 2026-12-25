import SwiftUI

/// Date, time to the second and place, and whether the cameras' clocks agree.
struct ClockCard: View {
    @Environment(CameraRig.self) private var rig
    @Environment(\.openURL) private var openURL
    private let clock = WorldClock.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Starts on a whole second of the real time, so the digits turn when it does.
            TimelineView(.periodic(from: Self.start(clock), by: 1)) { _ in
                let now = clock.now
                HStack(alignment: .firstTextBaseline) {
                    Text(Self.time(now, clock.zone))
                        .font(.system(.largeTitle, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                        .accessibilityIdentifier("clock.time")
                    Spacer()
                    Text(WorldClock.utcText(clock.zone.secondsFromGMT(for: now)))
                        .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                row("Date", Self.date(now, clock.zone))
                    .accessibilityIdentifier("clock.date")
            }
            if clock.access == .denied {
                HStack {
                    Text("Location").foregroundStyle(.secondary)
                    Spacer()
                    Button("Turn on") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
                }
                .font(.subheadline)
            } else {
                row("Location", clock.place?.name ?? "--")
            }
            ForEach(rig.slots.filter { !$0.isDemo && $0.model.connection == .connected }) { slot in
                Divider()
                TimelineView(.periodic(from: Self.start(clock), by: 1)) { _ in camera(slot) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .card()
        .onAppear {
            clock.askForPlace()
            clock.refresh()
        }
    }

    private func camera(_ slot: CameraSlot) -> some View {
        let (color, text) = Self.status(slot.model.clock, held: slot.model.clockHeld(), now: clock.now, zone: clock.zone)
        return VStack(alignment: .leading, spacing: 2) {
            Text(slot.title).font(.subheadline.weight(.semibold))
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 8, height: 8).accessibilityHidden(true)
                Text(text).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .accessibilityElement(children: .combine)
    }

    /// Green only when the camera's clock was read and agrees.
    static func status(_ state: CameraClock.State, held: Bool, now: Date, zone: TimeZone) -> (Color, String) {
        switch state {
        case .right: return (.green, "Clock synced · \(time(now, zone)) · \(WorldClock.utcText(zone.secondsFromGMT(for: now)))")
        case .unchecked: return (.orange, "Clock set, not verified")
        case .refused: return (.red, "Clock not set")
        case .unknown: return (.yellow, held ? "Clock waits for the shoot to end" : "Syncing")
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.subheadline)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .accessibilityElement(children: .combine)
    }

    private static func start(_ clock: WorldClock) -> Date {
        let now = clock.now.timeIntervalSince1970
        return Date().addingTimeInterval(now.rounded(.down) - now)
    }

    private static func text(_ date: Date, _ zone: TimeZone, _ format: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = format
        return f.string(from: date)
    }

    static func time(_ date: Date, _ zone: TimeZone) -> String { text(date, zone, "HH:mm:ss") }
    static func date(_ date: Date, _ zone: TimeZone) -> String { text(date, zone, "EEE, d MMM yyyy") }
}
