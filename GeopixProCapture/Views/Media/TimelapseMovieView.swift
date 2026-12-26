import SwiftUI

/// The picked photos as a timelapse video or a photo of the Milky Way or of star trails, on one screen: picture, brightness
/// before and after, format, and Save.
struct TimelapseMovieView: View {
    let source: TimelapseMovie.Source
    var startRaw = false
    var start = TimelapseMovie.Result.video
    @State private var showRun = false
    @Environment(CameraRig.self) private var rig
    @Environment(\.dismiss) private var dismiss
    @State private var movie = TimelapseMovie()
    @State private var index = 0
    @State private var picture: CGImage?
    @State private var playing: Task<Void, Never>?
    @State private var coloring: Coloring?
    @State private var trails: [StarTrail.Style: CGImage] = [:]
    @State private var trailProblem: String?
    @State private var brush: MilkyWayBrush?
    private let library = MediaLibrary.shared

    private struct Coloring: Identifiable {
        let id: MediaShot.ID
        let library: MediaLibrary
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Picker("Result", selection: $movie.result) {
                    ForEach(TimelapseMovie.Result.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(movie.isExporting)
                stage
                switch movie.state {
                case .reading(let part):
                    ProgressView("Reading photos", value: part)
                    Spacer()
                case .failed:
                    ContentUnavailableView("No photos to read", systemImage: "photo.badge.exclamationmark")
                default:
                    if movie.result == .video {
                        scrubber
                        curve
                        options.disabled(movie.isExporting)
                    } else if movie.result == .milkyWay {
                        MilkyWayPanel(maker: movie.milkyWay, brush: $brush) { formats([.jpeg, .tiff]); sizeChoices }.disabled(movie.isExporting)
                    } else {
                        trailOptions.disabled(movie.isExporting)
                    }
                    Spacer(minLength: 0)
                    saveButton
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
            .background(Color.black)
            .navigationTitle(movie.result == .video ? "Timelapse video" : movie.result.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented:$showRun) {
                if case .log(let session) = source {
                    ScrollView { RunSourceControls(session:session).padding() }
                        .presentationDetents([.medium,.large])
                }
            }
            .toolbar {
                if case .log = source {
                    ToolbarItem(placement:.confirmationAction) {
                        Button("Photos") { stop(); showRun = true }.disabled(movie.isExporting)
                    }
                }
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(movie.isExporting) }
            }
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(movie.isExporting)
        .task {
            movie.result = start
            movie.cards = { [rig] in Self.cards(rig, source) }
            await movie.load(source, library: library, preferRaw:startRaw)
        }
        .task(id: PictureKey(movie, index)) {
            guard !movie.frames.isEmpty, playing == nil else { return }
            if let new = await movie.preview(index), !Task.isCancelled { picture = new }
        }
        .task(id: TrailKey(movie)) {
            guard movie.result == .starTrail, !TrailKey(movie).reading, !movie.frames.isEmpty, trails[movie.trail] == nil else { return }
            stop()
            trailProblem = nil
            let style = movie.trail
            do {
                let new = try await movie.trailPreview()
                if !Task.isCancelled { trails[style] = new }
            } catch {
                if !Task.isCancelled { trailProblem = error.localizedDescription }
            }
        }
        .task(id: MilkyWayKey(movie)) {
            guard movie.result == .milkyWay, !TrailKey(movie).reading, !movie.frames.isEmpty else { return }
            stop()
            await movie.milkyWay.prepare(movie.frames)
        }
        .onChange(of: movie.useRaw) { trails = [:] }
        .fullScreenCover(item: $coloring) { photo in
            // The edit of this one photo becomes the edit of all.
            PhotoEditorView(shotID: photo.id, library: photo.library)
                .onDisappear { movie.recipe = photo.library.shots.first { $0.id == photo.id }?.edit }
        }
        .onDisappear { stop() }
    }

    /// Both cards of the camera a log came from, while it is connected.
    private static func cards(_ rig: CameraRig, _ source: TimelapseMovie.Source) -> [CardSource] {
        guard case .log(let session) = source else { return [] }
        return rig.slots.filter { $0.model.mediaCameraName == session.info.camera && $0.model.connection == .connected }.flatMap { slot in
            slot.model.transport is SonyPTPTransport ? [CardSource.camera(slot, sonySlot: 1), .camera(slot, sonySlot: 2)]
                : slot.model.canBrowseCard ? [.camera(slot)] : []
        }
    }

    private struct PictureKey: Equatable {
        let index: Int, count: Int, gain: Double, shape: TimelapseMovie.Shape, recipe: PhotoRecipe?
        @MainActor init(_ movie: TimelapseMovie, _ index: Int) {
            self.index = index
            count = movie.frames.count
            gain = movie.gains.indices.contains(index) ? movie.gains[index] : 0
            shape = movie.shape
            recipe = movie.recipe
        }
    }

    private struct TrailKey: Equatable {
        let result: TimelapseMovie.Result, style: StarTrail.Style, raw: Bool, reading: Bool
        @MainActor init(_ movie: TimelapseMovie) {
            (result, style, raw) = (movie.result, movie.trail, movie.useRaw)
            if case .reading = movie.state { reading = true } else { reading = false }
        }
    }

    private struct MilkyWayKey: Equatable {
        let shown: Bool, count: Int, raw: Bool, reading: Bool
        @MainActor init(_ movie: TimelapseMovie) {
            (shown, count, raw, reading) = (movie.result == .milkyWay, movie.milkyWay.count, movie.useRaw, TrailKey(movie).reading)
        }
    }

    // MARK: Picture

    private var stage: some View {
        ZStack {
            Color(white: 0.08)
            if movie.result == .milkyWay {
                MilkyWayStage(maker: movie.milkyWay, brush: brush)
            } else if movie.result == .starTrail, let trailProblem {
                Text(trailProblem).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
            } else if let picture = movie.result == .video ? picture : trails[movie.trail] {
                Image(decorative: picture, scale: 1).resizable().scaledToFit()
            } else {
                ProgressView()
            }
        }
        .aspectRatio(1.5, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel("Preview")
    }

    private var scrubber: some View {
        HStack(spacing: 12) {
            Button { playing == nil ? play() : stop() } label: {
                Image(systemName: playing == nil ? "play.fill" : "pause.fill").font(.title3).frame(width: 36, height: 36)
            }
            .accessibilityLabel(playing == nil ? "Play" : "Pause")
            Slider(value: Binding(get: { Double(index) }, set: { stop(); index = Int($0) }), in: 0...Double(max(movie.frames.count - 1, 1)))
                .accessibilityLabel("Photo")
            Text("\(index + 1)/\(movie.frames.count)")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .frame(width: 84, alignment: .trailing)
        }
        .disabled(movie.isExporting)
    }

    /// In real time: photos that take too long to read are jumped over.
    private func play() {
        let first = index >= movie.frames.count - 1 ? 0 : index
        playing = Task {
            let start = Date()
            while !Task.isCancelled {
                let at = first + Int(Date().timeIntervalSince(start) * Double(movie.fps))
                guard at < movie.frames.count else { break }
                let new = await movie.preview(at)
                guard !Task.isCancelled else { return }
                if let new { picture = new }
                index = at
                try? await Task.sleep(for: .milliseconds(10))
            }
            if !Task.isCancelled { playing = nil }
        }
    }

    private func stop() {
        playing?.cancel()
        playing = nil
    }

    // MARK: Brightness

    /// Orange = the photos, green = the video.
    private var curve: some View {
        let before = movie.frames.map(\.facts.level)
        let after = zip(before, movie.gains).map { $0 + $1 }
        return Canvas { context, size in
            guard before.count > 1, let low = (before + after).min(), let high = (before + after).max() else { return }
            let span = max(high - low, 0.5)
            func line(_ values: [Double]) -> Path {
                var path = Path()
                let skip = max(values.count / 600, 1)
                for i in stride(from: 0, to: values.count, by: skip) {
                    let p = CGPoint(x: size.width * Double(i) / Double(values.count - 1),
                                    y: size.height * (0.95 - 0.9 * (values[i] - low) / span))
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                return path
            }
            context.stroke(line(before), with: .color(.orange.opacity(0.8)), lineWidth: 1)
            if movie.deflicker != .off { context.stroke(line(after), with: .color(.green), lineWidth: 2) }
            let x = size.width * Double(index) / Double(before.count - 1)
            context.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(.white.opacity(0.6)))
        }
        .frame(height: 64)
        .padding(8)
        .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel("Brightness")
    }

    // MARK: Options

    private var options: some View {
        VStack(spacing: 10) {
            HStack {
                Label("Deflicker", systemImage: "waveform.path").font(.subheadline).labelStyle(.titleAndIcon)
                Spacer()
                Picker("Deflicker", selection: $movie.deflicker) {
                    ForEach(Deflicker.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 200)
            }
            HStack(spacing: 8) {
                choice("Shape", "aspectratio", movie.shape.rawValue) {
                    Picker("Shape", selection: $movie.shape) { ForEach(TimelapseMovie.Shape.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                }
                choice("Size", "arrow.up.left.and.arrow.down.right", movie.size.rawValue) {
                    Picker("Size", selection: $movie.size) { ForEach(TimelapseMovie.Size.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                }
                choice("Speed", "speedometer", "\(movie.fps) fps") {
                    Picker("Speed", selection: $movie.fps) { ForEach([24, 25, 30, 60], id: \.self) { Text("\($0) fps").tag($0) } }
                }
                if movie.hasBoth { sourceChoice }
                Button {
                    stop()
                    Task {
                        if let (own, id) = await movie.photo(toColor: index, library: library) { coloring = Coloring(id: id, library: own) }
                    }
                } label: {
                    MovieCell("Color", "camera.filters", movie.recipe == nil ? "Off" : LookStore.shared.name(of: movie.recipe?.look))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Color")
            }
            if movie.leftOut > 0 {
                Text("\(movie.leftOut) Star Focus test photos left out").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var sourceChoice: some View {
        choice("Source", "camera.aperture", movie.useRaw ? "RAW" : "JPEG") {
            Picker("Source", selection: Binding(get: { movie.useRaw }, set: { raw in
                stop()
                Task { await movie.use(raw: raw, library: library) }
            })) {
                Text("JPEG").tag(false)
                Text("RAW").tag(true)
            }
        }
    }

    private var trailOptions: some View {
        HStack(spacing: 8) {
            choice("Style", "sparkles", movie.trail.rawValue) {
                Picker("Style", selection: $movie.trail) { ForEach(StarTrail.Style.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
            }
            formats(TimelapseMovie.Format.allCases)
            if movie.format == .video {
                choice("Speed", "speedometer", "\(movie.fps) fps") {
                    Picker("Speed", selection: $movie.fps) { ForEach([6, 12, 24, 25, 30, 60], id: \.self) { Text("\($0) fps").tag($0) } }
                }
            }
            sizeChoices
            if !isTrailVideo { MovieCell("Photos", "photo.stack", "\(TimelapseMovie.night(movie.frames).count)") }
        }
    }

    private func formats(_ all: [TimelapseMovie.Format]) -> some View {
        let now = all.contains(movie.format) ? movie.format : .jpeg
        return choice("Save as", "doc", now.rawValue) {
            Picker("Save as", selection: Binding(get: { now }, set: { movie.format = $0 })) {
                ForEach(all, id: \.self) { Text($0.rawValue).tag($0) }
            }
        }
    }

    private var isTrailVideo: Bool { movie.result == .starTrail && movie.format == .video }

    @ViewBuilder private var sizeChoices: some View {
        if movie.hasBoth { sourceChoice }
        // Photos of the library are used as they are.
        if isTrailVideo || isLog {
            choice("Size", "arrow.up.left.and.arrow.down.right", movie.size.rawValue) {
                Picker("Size", selection: $movie.size) { ForEach(TimelapseMovie.Size.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
            }
        }
    }

    private func choice(_ title: String, _ symbol: String, _ value: String, @ViewBuilder _ menu: () -> some View) -> some View {
        Menu(content: menu) { MovieCell(title, symbol, value) }
            .accessibilityLabel("\(title) \(value)")
    }

    private var isLog: Bool { if case .log = source { true } else { false } }

    // MARK: Save

    @ViewBuilder private var saveButton: some View {
        if case .copying(let n, let all) = movie.state {
            HStack(spacing: 12) {
                ProgressView(value: Double(n), total: Double(max(all, 1)))
                Text(all == 0 ? "Finding originals" : "Originals \(n)/\(all)").font(.subheadline.monospacedDigit())
                Button("Cancel") { movie.cancel() }.buttonStyle(.bordered)
            }
            .frame(minHeight: 50)
        } else if case .exporting(let part) = movie.state {
            HStack(spacing: 12) {
                ProgressView(value: part)
                Text("\(Int(part * 100))%").font(.subheadline.monospacedDigit()).frame(width: 46, alignment: .trailing)
                Button("Cancel") { movie.cancel() }.buttonStyle(.bordered)
            }
            .frame(minHeight: 50)
        } else {
            VStack(spacing: 6) {
                if case .error(let text) = movie.state { Text(text).font(.caption).foregroundStyle(.orange).lineLimit(2) }
                if movie.state == .saved { Label("Saved to Photos", systemImage: "checkmark.circle.fill").font(.subheadline).foregroundStyle(.green) }
                Button {
                    stop()
                    if movie.result == .video { movie.save() } else { movie.savePhoto(into: library) }
                } label: {
                    Label(saveTitle, systemImage: movie.result == .video || isTrailVideo ? "film.stack" : "photo")
                        .font(.headline.monospacedDigit()).frame(maxWidth: .infinity, minHeight: 40)
                }
                .buttonStyle(.borderedProminent)
                .disabled(movie.result == .starTrail && trails[movie.trail] == nil || movie.result == .milkyWay && movie.milkyWay.picture == nil)
            }
        }
    }

    private var saveTitle: String {
        if movie.result == .video { return "Save \(length) video" }
        return isTrailVideo ? "Save video" : "Save photo"
    }

    private var length: String { movie.seconds < 60 ? String(format: "%.1f s", movie.seconds) : Fmt.duration(movie.seconds) }
}

/// A choice of the timelapse screens: symbol, value, name.
struct MovieCell: View {
    let title: String, symbol: String, value: String
    var chosen = false

    init(_ title: String, _ symbol: String, _ value: String, chosen: Bool = false) {
        (self.title, self.symbol, self.value, self.chosen) = (title, symbol, value, chosen)
    }

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: symbol).font(.body).foregroundStyle(Color.accentColor).frame(height: 20)
            Text(value).font(.subheadline.weight(.semibold)).monospacedDigit()
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
        .foregroundStyle(Color.primary)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, minHeight: 62)
        .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay { if chosen { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 1.5) } }
        .contentShape(Rectangle())
    }
}
