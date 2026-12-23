import SwiftUI

// MARK: - Formatting

enum Fmt {
    /// `1h 05m`, `3m 07s`, `42s`; nil → ∞.
    static func duration(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite else { return "∞" }
        let s = Int(seconds.rounded())
        if s >= 3600 { return String(format: "%dh %02dm", s / 3600, (s % 3600) / 60) }
        if s >= 60 { return String(format: "%dm %02ds", s / 60, s % 60) }
        return "\(s)s"
    }

    /// Long form used on the Device tab: "1 h 5 min" / "21 min".
    static func minutesLong(_ minutes: Int) -> String {
        if minutes >= 60 { return "\(minutes / 60) h \(minutes % 60) min" }
        return "\(minutes) min"
    }

    static func seconds(fromMs ms: Double?, decimals: Int = 1) -> String {
        guard let ms else { return "--" }
        return String(format: "%.\(decimals)f s", ms / 1000)
    }

    static func meters(_ m: Double?) -> String {
        guard let m else { return "--" }
        return String(format: "%.2f", m)
    }

    static func modeName(_ mode: String) -> String {
        mode == "MENU" ? "Main menu" : mode.capitalized
    }

    /// The box clock is local wall time stored as UTC: always format it in UTC.
    static func boxClock(_ epoch: Int?) -> String {
        guard let epoch else { return "--" }
        let f = DateFormatter()
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(epoch)))
    }
}

// MARK: - Card

struct CardBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

extension View {
    func card() -> some View { modifier(CardBackground()) }

    /// For a full-width custom card inside an inset-grouped List.
    func plainListRow() -> some View {
        listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
    }
}

// MARK: - Chip

struct Chip: View {
    enum Tone { case green, blue, orange, red, gray, purple }
    let text: String
    var tone: Tone = .gray

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .textCase(.uppercase)
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
            .accessibilityLabel(text)
    }

    private var color: Color {
        switch tone {
        case .green: return .green
        case .blue: return .blue
        case .orange: return .orange
        case .red: return .red
        case .gray: return .secondary
        case .purple: return .purple
        }
    }
}

// MARK: - Icon tile

struct IconTile: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 32

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color, in: RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
            .accessibilityHidden(true)
    }
}

// MARK: - Brand mark (logo/geopix_mark.svg, viewBox 0 0 5 5)

struct BrandMarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let u = min(rect.width, rect.height) / 5
        let ox = rect.midX - 2.5 * u, oy = rect.midY - 2.5 * u
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * u, y: oy + y * u) }
        var path = Path()
        path.addLines([p(1, 0), p(3, 0), p(4, 1), p(1, 1)]); path.closeSubpath()
        path.addLines([p(4, 1), p(5, 1), p(5, 3), p(4, 3)]); path.closeSubpath()
        path.addLines([p(2, 3), p(4, 3), p(4, 4), p(2, 4)]); path.closeSubpath()
        path.addLines([p(0, 1), p(1, 1), p(1, 4), p(2, 4), p(2, 5), p(1, 5), p(0, 4)]); path.closeSubpath()
        return path
    }
}

struct BrandBadge: View {
    var size: CGFloat = 28

    var body: some View {
        BrandMarkShape()
            .fill(Color("BrandYellow"))
            .padding(size * 0.18)
            .frame(width: size, height: size)
            .background(.black, in: RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
            .accessibilityLabel("Geopix")
    }
}

// MARK: - Stat footer

struct StatGrid: View {
    struct Item: Identifiable {
        let id = UUID()
        let value: String
        let label: String
        var warn = false
    }

    let items: [Item]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 { Divider() }
                VStack(spacing: 2) {
                    Text(item.value)
                        .font(.headline.weight(.bold))
                        .monospacedDigit()
                        .rollingNumber(item.value)
                        .foregroundStyle(item.warn ? Color.orange : Color.primary)
                    Text(item.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .accessibilityElement(children: .combine)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Start / Stop

struct StartButton: View {
    var title = "Start"
    var symbol = "play.fill"
    var tint: Color = .green
    let disabled: Bool
    let action: () -> Void
    @State private var tapCount = 0

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 40)
        }
        .primaryActionStyle()
        .tint(tint)
        .disabled(disabled)
        .sensoryFeedback(.impact(weight: .medium), trigger: tapCount)
        .simultaneousGesture(TapGesture().onEnded { tapCount += 1 })
    }
}

/// Stop needs two taps: the first arms it ("Tap to confirm") for 3 s, the second sends.
struct TwoTapStopButton: View {
    var title = "Stop"
    let disabled: Bool
    let action: () -> Void
    @State private var armed = false
    @State private var resetTask: Task<Void, Never>?

    /// 3 s for people; UI tests pass `-stopArmSeconds 20` because a busy CI simulator can take longer
    /// than 3 s between finding "Tap to confirm" and tapping it.
    private static let armSeconds: Double = {
        let v = UserDefaults.standard.double(forKey: "stopArmSeconds")
        return v > 0 ? v : 3
    }()

    var body: some View {
        Button {
            if armed {
                armed = false
                resetTask?.cancel()
                action()
            } else {
                armed = true
                resetTask?.cancel()
                resetTask = Task {
                    try? await Task.sleep(for: .seconds(Self.armSeconds))
                    if !Task.isCancelled { armed = false }
                }
            }
        } label: {
            Label(armed ? "Tap to confirm" : title, systemImage: "stop.fill")
                .foregroundStyle(.red)
                .contentTransition(.interpolate)
                .animation(.snappy, value: armed)
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 40)
        }
        .secondaryActionStyle()
        .tint(.red)
        .disabled(disabled)
        .sensoryFeedback(.warning, trigger: armed) { _, new in new }
        .onChange(of: disabled) { _, isDisabled in if isDisabled { armed = false } }
    }
}

// MARK: - Progress line

struct ProgressLine: View {
    let fraction: Double
    var marker: Double?
    var tint: Color = .orange

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color(.tertiarySystemFill))
                if let marker {
                    Rectangle()
                        .fill(Color.secondary.opacity(0.25))
                        .frame(width: geo.size.width * min(max(marker, 0), 1))
                        .clipShape(Capsule())
                }
                Capsule().fill(tint)
                    .frame(width: geo.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: 5)
        .accessibilityElement()
        .accessibilityValue("\(Int(fraction * 100)) percent")
    }
}

// MARK: - Head card (mode not open / no live card)

struct HeadCard: View {
    @Environment(BoxStore.self) private var store
    let section: BoxSection
    /// The firmware's long note; off on pages that have to fit one screen.
    var showsNote = true
    @State private var confirmSwitch = false

    var body: some View {
        let box = store.box
        let isOpen = section.mode == box.mode
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(isOpen ? "Open on the box" : "On the box: \(Fmt.modeName(box.mode))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if let sum = box.summary(section.id), !sum.isEmpty {
                        Text(sum).font(.body)
                    }
                }
                Spacer()
                if isOpen { Chip(text: box.running ? "Running" : "Ready", tone: box.running ? .green : .blue) }
            }
            if showsNote, let note = section.note, !note.isEmpty {
                Text(note).font(.footnote).foregroundStyle(.secondary)
            }
            if section.launch >= 0 && !isOpen {
                Button {
                    if box.running && box.mode != "MENU" {
                        confirmSwitch = true
                    } else {
                        store.open(launch: section.launch, title: section.title)
                    }
                } label: {
                    Label("Open on box", systemImage: "arrow.up.right.square")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .primaryActionStyle()
                .disabled(!store.isLive)
            }
        }
        .padding()
        .card()
        .alert("\(Fmt.modeName(box.mode)) is running on the box. Stop it and open \(section.title)?", isPresented: $confirmSwitch) {
            Button("Cancel", role: .cancel) {}
            Button("Open \(section.title)") { store.open(launch: section.launch, title: section.title) }
        }
    }
}
