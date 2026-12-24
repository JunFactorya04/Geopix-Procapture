import SwiftUI

/// Timelapse › Star Focus, on one dark screen: the sky with the chosen star, the star enlarged beside
/// the focus curve (or the pixel check of the test photo), and two actions.
struct StarFocusView: View {
    @Environment(\.dismiss) private var dismiss
    /// A timelapse is being shot: a test exposure would spoil it.
    let blocked: Bool
    @State private var focus: StarFocus

    init(camera: CameraModel, blocked: Bool) {
        self.blocked = blocked
        _focus = State(initialValue: StarFocus(camera: camera))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                sky
                reading
                Group {
                    if focus.report != nil { StarReportGrid(focus: focus) } else { curve }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                steps
                actions
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
            .background(Color.black)
            .navigationTitle("Star Focus")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            focus.camera.viewers += 1
            focus.open()
        }
        .onDisappear {
            focus.camera.viewers -= 1
            focus.close()
        }
    }

    // MARK: Sky

    private var sky: some View {
        GeometryReader { area in
            ZStack {
                Color(white: 0.08)
                if let picture = focus.picture, let image = picture.cgImage {
                    Image(decorative: image, scale: 1).resizable()
                    if let star = focus.star {
                        Circle()
                            .stroke(Color.green, lineWidth: 2)
                            .frame(width: 34, height: 34)
                            .position(x: star.x / Double(picture.width) * area.size.width,
                                      y: star.y / Double(picture.height) * area.size.height)
                    }
                } else {
                    ProgressView()
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { tap in
                guard !focus.phase.isBusy else { return }
                focus.target = CGPoint(x: tap.x / area.size.width, y: tap.y / area.size.height)
            }
        }
        .aspectRatio(1.5, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel("Sky")
        .accessibilityHint("Tap a star to use it")
    }

    /// The star's size now, and what is going on.
    private var reading: some View {
        HStack(spacing: 12) {
            starCut
            VStack(alignment: .leading, spacing: 2) {
                Text(status.0)
                    .font(.headline)
                    .foregroundStyle(status.1)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .accessibilityIdentifier("starStatus")
                Text(focus.usesPhotos && focus.phase == .focusing ? "On test photos" : "Smaller is sharper")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 0) {
                Text(focus.star.map { String(format: "%.1f", $0.hfd) } ?? "--")
                    .font(.system(size: 34, weight: .bold)).monospacedDigit()
                Text("star size, px").font(.caption2).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
        .frame(height: 64)
    }

    private var starCut: some View {
        ZStack {
            Color(white: 0.12)
            if let star = focus.star, let picture = focus.picture,
               let image = picture.crop(x: Int(star.x) - 16, y: Int(star.y) - 16, width: 33, height: 33).stretched().cgImage {
                Image(decorative: image, scale: 1).resizable().interpolation(.none)
            } else {
                Image(systemName: "sparkles").foregroundStyle(.secondary)
            }
        }
        .frame(width: 64, height: 64)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var status: (String, Color) {
        if blocked { return ("Stop the timelapse first", .orange) }
        if focus.camera.connection != .connected { return ("Camera offline", .orange) }
        switch focus.phase {
        case .focusing: return ("Turning the lens", .yellow)
        case .shooting: return ("Taking a test photo", .yellow)
        case .checking: return ("Checking the stars", .yellow)
        case .ready: break
        }
        if let report = focus.report {
            switch report.verdict {
            case .sharp: return ("Sharp, round stars", .green)
            case .soft: return ("Out of focus", .orange)
            case .trailing:
                return (focus.longest.map { "Star trails: \(max(1, Int($0))) s or less" } ?? "Star trails: use a shorter time", .orange)
            case .corners: return ("Sharp centre, soft corner", .yellow)
            case .noStars: return ("No stars in the photo", .orange)
            }
        }
        switch focus.note {
        case .focused: return ("In focus", .green)
        case .failed(.noStar): return ("No star found", .orange)
        case .failed(.noMinimum): return ("No sharpest point found", .orange)
        case .noPhoto: return ("The photo did not arrive", .orange)
        case .none, .smallPhoto: return focus.star == nil ? ("Tap a bright star", .secondary) : ("Star selected", .primary)
        }
    }

    // MARK: Curve

    /// Star size at each lens position, with the fitted curve.
    private var curve: some View {
        Canvas { context, size in
            guard let search = focus.search, !search.points.isEmpty else { return }
            let xs = search.points.map { Double($0.x) }, low = xs.min() ?? 0, high = max(xs.max() ?? 1, low + 1)
            let top = max(search.points.map(\.hfd).max() ?? 1, 1) * 1.1
            // Near on the left, as on the focus ring; positions grow towards near.
            func spot(_ x: Double, _ hfd: Double) -> CGPoint {
                CGPoint(x: 10 + (high - x) / (high - low) * (size.width - 20), y: size.height - 8 - hfd / top * (size.height - 16))
            }
            if let fit = search.fit {
                var path = Path()
                for k in 0...60 {
                    let x = low + (high - low) * Double(k) / 60
                    let hfd = (fit.hfd * fit.hfd + pow(fit.slope * (x - fit.centre), 2)).squareRoot()
                    if k == 0 { path.move(to: spot(x, hfd)) } else { path.addLine(to: spot(x, hfd)) }
                }
                context.stroke(path, with: .color(.green.opacity(0.7)), lineWidth: 2)
            }
            for point in search.points {
                let at = spot(Double(point.x), point.hfd)
                context.fill(Path(ellipseIn: CGRect(x: at.x - 4, y: at.y - 4, width: 8, height: 8)), with: .color(.yellow))
            }
        }
        .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(alignment: .bottomLeading) { Text("Near").font(.caption2).foregroundStyle(.secondary).padding(8) }
        .overlay(alignment: .bottomTrailing) { Text("Far").font(.caption2).foregroundStyle(.secondary).padding(8) }
        .accessibilityLabel("Focus curve")
    }

    // MARK: Actions

    private var steps: some View {
        HStack(spacing: 6) {
            ForEach(CameraModel.FocusStep.allCases, id: \.self) { step in
                Button { focus.camera.step(step) } label: {
                    Image(systemName: step.symbol).frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonRepeatBehavior(.enabled)
                .buttonStyle(.bordered)
                .tint(.secondary)
                .accessibilityLabel(step.label)
            }
        }
        .disabled(idleOnly)
    }

    private var idleOnly: Bool { blocked || focus.phase.isBusy || focus.camera.connection != .connected }

    private var actions: some View {
        HStack(spacing: 10) {
            if focus.phase.isBusy {
                Button(role: .cancel) { focus.cancel() } label: {
                    Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.bordered)
            } else {
                Button { focus.focus() } label: {
                    Label("Auto focus", systemImage: "scope").frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                Button { focus.check() } label: {
                    Label("Check photo", systemImage: "sparkle.magnifyingglass").frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.bordered)
            }
        }
        .font(.headline)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .disabled(!focus.phase.isBusy && idleOnly)
    }
}

/// The four corners and the centre of the test photo, one enlarged star each, placed as in the photo.
private struct StarReportGrid: View {
    let focus: StarFocus

    var body: some View {
        VStack(spacing: 6) {
            HStack { cell(.topLeft); Spacer(); cell(.topRight) }
            cell(.centre)
            HStack { cell(.bottomLeft); Spacer(); cell(.bottomRight) }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(alignment: .leading) {
            if focus.note == .smallPhoto { Text("Small copy").font(.caption2).foregroundStyle(.orange).padding(8) }
        }
    }

    private func cell(_ place: StarReport.Place) -> some View {
        let zone = focus.report?.zones.first { $0.place == place }
        let good = (zone?.hfd ?? 99) <= StarReport.sharpHFD && (zone?.stretch ?? 9) <= 1.7
        return HStack(spacing: 6) {
            Group {
                if let image = focus.samples[place] {
                    Image(decorative: image, scale: 1).resizable().interpolation(.none)
                } else {
                    Color(white: 0.15)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: 56, maxHeight: 56)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 0) {
                Text(zone?.hfd.map { String(format: "%.1f", $0) } ?? "--")
                    .font(.headline).monospacedDigit()
                    .foregroundStyle(zone?.hfd == nil ? Color.secondary : (good ? .green : .orange))
                Text("\(zone?.stars ?? 0) stars").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(Self.name(place)): \(zone?.hfd.map { String(format: "%.1f pixels", $0) } ?? "no star")")
    }

    private static func name(_ place: StarReport.Place) -> String {
        switch place {
        case .topLeft: return "Top left"
        case .topRight: return "Top right"
        case .centre: return "Centre"
        case .bottomLeft: return "Bottom left"
        case .bottomRight: return "Bottom right"
        }
    }
}
