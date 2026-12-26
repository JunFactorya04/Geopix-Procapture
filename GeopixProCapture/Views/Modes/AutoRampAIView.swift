import SwiftUI
import Charts

/// Control › Auto Ramp AI: how Auto Ramp reacts in each mode, by hand or learned from the person's own shoots.
struct AutoRampAIView: View {
    @Environment(BoxStore.self) private var store
    @Environment(CameraRig.self) private var rig
    @State private var kind = RampShoot.Kind.timelapse
    @State private var suggestion: RampTuner.Suggestion?
    @State private var learning = false
    /// Live view of the camera on screen, while nothing is being shot.
    @State private var live: ExposureRamp.Reading?
    private let book = RampBook.shared

    var body: some View {
        let running = rig.ramps.first { $0.isOn && $0.kind == kind }
        ScrollView {
            VStack(spacing: 10) {
                Picker("Mode", selection: $kind) {
                    ForEach(RampShoot.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                light(running?.shoot ?? book.shoots(kind).first, isRunning: running != nil)
                tuning
                learned
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Auto Ramp AI")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Reset") { book.set(.init(), for: kind) }
                    .disabled(book.tuning(kind) == .init())
            }
        }
        .task(id: Question(kind: kind, tuning: book.tuning(kind), shoots: book.shoots(kind).prefix(RampTuner.shoots).map { "\($0.id)-\($0.samples.count)" })) { await learn() }
        .task { await watchLive() }
        // Opens on what the box is doing.
        .onAppear {
            switch store.box.mode {
            case "TRAIL MODE": kind = .trail
            case "MULTI BOX": kind = .multi
            default: break
            }
        }
    }

    // MARK: Light

    /// The light and the photos, both in stops from the first photo.
    private func light(_ shoot: RampShoot?, isRunning: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(isRunning ? "Now" : "Last shoot").font(.subheadline.weight(.semibold))
                Spacer()
                if let live {
                    Text("Live · \(String(format: "%.1f", live.clipped * 100)) % blown out")
                        .font(.caption).monospacedDigit().foregroundStyle(.green)
                }
            }
            if let shoot, let first = shoot.samples.first {
                Chart(Self.points(shoot, first), id: \.id) { point in
                    LineMark(x: .value("Minutes", point.minute), y: .value("Stops", point.stops), series: .value("Line", point.line))
                        .foregroundStyle(by: .value("Line", point.line))
                }
                .chartForegroundStyleScale(["Light": Color.orange, "Photos": Color.green])
                .chartLegend(position: .top, alignment: .trailing, spacing: 2)
                .chartXAxis(.hidden)
                .frame(height: 104)
            } else {
                Text("No shoot yet").font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 104)
            }
        }
        .padding(12)
        .card()
    }

    private struct Point: Identifiable {
        let id: Int
        let line: String
        let minute: Double
        let stops: Double
    }

    private static func points(_ shoot: RampShoot, _ first: RampShoot.Sample) -> [Point] {
        let every = max(shoot.samples.count / 100, 1)
        let shown = stride(from: 0, to: shoot.samples.count, by: every).map { shoot.samples[$0] }
        return shown.enumerated().flatMap { i, s in
            [Point(id: i * 2, line: "Light", minute: s.t / 60, stops: s.scene - first.scene),
             Point(id: i * 2 + 1, line: "Photos", minute: s.t / 60, stops: s.level - first.level)]
        }
    }

    // MARK: By hand

    private var tuning: some View {
        VStack(spacing: 4) {
            choice("Reaction", RampTuner.seconds, \.seconds) { "\(Int($0)) s" }
            choice("Tolerance", RampTuner.tolerances, \.tolerance) { String(format: "%.2f", $0) }
            choice("Step size", RampTuner.steps, \.maxStep) { String(format: "%.1f", $0) }
            choice("Night look", RampTuner.nights.reversed().map { Double($0) * RampTuner.nightStep }, \.night) {
                String(format: "%+.1f", -$0 * 10)
            }
            choice("Protect highlights", (0...3).map { Double($0) / 3 }, \.protect) {
                $0 == 0 ? "Off" : String(format: "%.1f", $0)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .card()
    }

    private func choice(_ title: String, _ values: [Double], _ path: WritableKeyPath<ExposureRamp.Tuning, Double>,
                        text: (Double) -> String) -> some View {
        let now = book.tuning(kind)[keyPath: path], shown = text(now)
        let place = values.indices.min { abs(values[$0] - now) < abs(values[$1] - now) } ?? 0
        return HStack(spacing: 8) {
            Text(title).font(.subheadline).lineLimit(1).minimumScaleFactor(0.8).frame(width: 126, alignment: .leading)
            Slider(value: Binding(get: { Double(place) }, set: { value in
                let i = Int(value.rounded())
                guard i != place, values.indices.contains(i) else { return }
                var tuning = book.tuning(kind)
                tuning[keyPath: path] = values[i]
                book.set(tuning, for: kind)
            }), in: 0...Double(values.count - 1), step: 1) { Text(title) }
                .tint(.orange)
                .accessibilityValue(shown)
            Text(shown).font(.subheadline).monospacedDigit().foregroundStyle(.secondary).frame(width: 42, alignment: .trailing)
        }
        .frame(minHeight: 34)
    }

    // MARK: Learned

    private var learned: some View {
        let shoots = book.shoots(kind)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Learned").font(.subheadline.weight(.semibold))
                Spacer()
                Text(shoots.count == 1 ? "1 shoot" : "\(shoots.count) shoots").font(.caption).foregroundStyle(.secondary)
            }
            if let suggestion {
                if suggestion.after != suggestion.before {
                    row("Off target", String(format: "%.2f", suggestion.before.off), String(format: "%.2f stop", suggestion.after.off))
                    row("Turns back", "\(suggestion.before.turns)", "\(suggestion.after.turns)")
                }
                let night = book.tuning(kind).night
                if suggestion.tuning.night != night {
                    row("Night look", String(format: "%+.1f", -night * 10), String(format: "%+.1f", -suggestion.tuning.night * 10))
                }
                Button { book.set(suggestion.tuning, for: kind) } label: {
                    Text("Use tuned").frame(maxWidth: .infinity, minHeight: 28)
                }
                .primaryActionStyle()
                .tint(.orange)
            } else {
                Text(learning ? "Learning…" : shoots.isEmpty ? "Shoot with Auto Ramp on" : "Nothing better found")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .card()
    }

    private func row(_ title: String, _ before: String, _ after: String) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.subheadline)
            Spacer()
            Text(before).font(.subheadline).foregroundStyle(.secondary)
            Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.secondary)
            Text(after).font(.subheadline.weight(.semibold)).foregroundStyle(.green)
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }

    private struct Question: Equatable {
        var kind: RampShoot.Kind
        var tuning: ExposureRamp.Tuning
        var shoots: [String]
    }

    private func learn() async {
        suggestion = nil
        learning = true
        // A slider on the move asks again and again.
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled else { return }
        let shoots = book.shoots(kind), now = book.tuning(kind)
        let work = Task.detached(priority: .userInitiated) { RampTuner.suggest(shoots, now: now) }
        let found = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !Task.isCancelled else { return }
        suggestion = found
        learning = false
    }

    private func watchLive() async {
        while !Task.isCancelled {
            if let camera = rig.selected?.model, camera.isLive, let frame = camera.rawFrame {
                live = await Task.detached(priority: .utility) { PhotoMeter.read(frame) }.value
            } else {
                live = nil
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }
}
