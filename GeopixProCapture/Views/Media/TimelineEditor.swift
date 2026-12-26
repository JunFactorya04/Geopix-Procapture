import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

/// The tools that work on the whole timeline. `leads` = left of the tools for one clip.
enum TimelinePage: String, CaseIterable, Identifiable {
    case timeline = "Timeline", template = "Template", sound = "Sound", export = "Export"
    var id: String { rawValue }
    var leads: Bool { self == .timeline || self == .template }
    var symbol: String {
        switch self {
        case .timeline: return "timeline.selection"
        case .template: return "rectangle.grid.1x2"
        case .sound: return "music.note"
        case .export: return "square.and.arrow.up"
        }
    }
}

/// What is chosen on the timeline.
enum TimelinePick: Equatable {
    case clip(UUID), over(UUID), sound(UUID)
    /// The change into this clip.
    case cut(UUID)

    var id: UUID {
        switch self {
        case .clip(let id), .over(let id), .sound(let id), .cut(let id): return id
        }
    }
}

/// Media › Video › Timeline: the picture, the rows of clips and sounds under a playhead that stands still,
/// and one panel. Drag the rows to go through the video, spread two fingers for a closer look.
struct TimelineEditor: View {
    @Binding var page: TimelinePage
    let library: MediaLibrary
    /// Opens a tool of the clip editor on one piece.
    let edit: (UUID, PhotoEditorView.Tab) -> Void
    /// Leaves the timeline for the single clips.
    let close: () -> Void

    private let store = TimelineStore.shared
    @Environment(\.verticalSizeClass) private var verticalSize
    @State private var media = TimelineMedia()
    @State private var player = ClipPlayer()
    @State private var play: TimelinePlay?
    @State private var built: TimelineProject?
    @State private var job: Task<Void, Never>?
    @State private var pick: TimelinePick?
    @State private var volumes = false
    @State private var snap = true
    @State private var adding: Adding?
    @State private var note: String?
    @State private var confirmNew = false
    @State private var templateThumbs: [String: UIImage] = [:]

    @State private var options = VideoExportOptions()
    @State private var exporting = false
    @State private var progress = 0.0
    @State private var exportJob: Task<Void, Never>?
    @State private var exported: URL?

    enum Adding: String, Identifiable { case clips, over; var id: String { rawValue } }

    private var project: TimelineProject { store.project }

    var body: some View {
        Group {
            if verticalSize == .compact {
                HStack(spacing: 0) {
                    VStack(spacing: 0) { stage; transport }
                    VStack(spacing: 0) {
                        tools
                        ScrollView { panel }.scrollBounceBehavior(.basedOnSize)
                    }
                    .frame(width: 400)
                }
            } else {
                VStack(spacing: 0) {
                    stage
                    transport
                    panel
                    tools
                }
            }
        }
        .background(Color(.systemGroupedBackground))
        .task { refresh() }
        .onChange(of: project) { _, _ in exported = nil; refresh() }
        .onChange(of: media.loud) { _, _ in built = nil; refresh() }
        .onDisappear { player.pause(); job?.cancel(); exportJob?.cancel() }
        .sheet(item: $adding) { what in
            ClipPicker(library: library, many: what == .clips) { shots in Task { await add(shots, what) } }
                .presentationDetents([.medium, .large])
        }
        .confirmationDialog("Start a new timeline?", isPresented: $confirmNew, titleVisibility: .visible) {
            Button("Clear Timeline", role: .destructive) {
                store.change { $0 = TimelineProject() }
                close()
            }
        }
        .overlay(alignment: .top) {
            if let note {
                Text(note).font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 60)
                    .task(id: note) {
                        try? await Task.sleep(for: .seconds(2.5))
                        if self.note == note { self.note = nil }
                    }
            }
        }
        .sensoryFeedback(.selection, trigger: pick)
    }

    // MARK: Picture

    private var stage: some View {
        ZStack {
            Color.black
            if play != nil {
                PlayerSurface(player: player.player)
                    .onTapGesture { player.toggle() }
                    .overlay { if case .over(let id) = pick, let o = project.overlays.first(where: { $0.id == id }) { overlayBox(o) } }
                    .accessibilityLabel("Video")
            } else if project.segments.isEmpty {
                Button { adding = .clips } label: { Label("Clips", systemImage: "plus") }.buttonStyle(.borderedProminent)
            } else {
                ProgressView().tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .overlay(alignment: .topLeading) {
            HStack {
                Button { store.undo() } label: { Image(systemName: "arrow.uturn.backward").frame(height: 20) }
                    .disabled(store.undoStack.isEmpty).accessibilityLabel("Undo")
                Button { store.redo() } label: { Image(systemName: "arrow.uturn.forward").frame(height: 20) }
                    .disabled(store.redoStack.isEmpty).accessibilityLabel("Redo")
            }
            .buttonStyle(.bordered).tint(.white)
            .background(.black.opacity(0.6), in: Capsule())
            .padding(6)
        }
        .overlay(alignment: .topTrailing) {
            HStack {
                Button { export() } label: {
                    Image(systemName: "square.and.arrow.down").frame(height: 20)
                        .opacity(exporting ? 0 : 1)
                        .overlay { if exporting { ProgressView().controlSize(.small).tint(.white) } }
                }
                .disabled(exporting || play == nil)
                .accessibilityLabel("Export to Photos")
                Menu {
                    Button("Single clips", systemImage: "film", action: close)
                    Button("New Timeline", systemImage: "trash", role: .destructive) { confirmNew = true }
                } label: { Image(systemName: "ellipsis").frame(height: 20) }
                .accessibilityLabel("More")
            }
            .buttonStyle(.bordered).tint(.white)
            .background(.black.opacity(0.6), in: Capsule())
            .padding(6)
        }
    }

    /// The frame around the chosen overlay: one finger moves it, two change its size.
    private func overlayBox(_ o: TimelineProject.Overlay) -> some View {
        GeometryReader { geo in
            let canvas = project.canvas.size
            let fit = AVMakeRect(aspectRatio: CGSize(width: canvas.width, height: canvas.height), insideRect: CGRect(origin: .zero, size: geo.size))
            let rect = TimelineProject.overlayRect(in: fit, heightRatio: overlayShape(o), scale: o.scale, x: o.x, y: o.y)
            RoundedRectangle(cornerRadius: 3).strokeBorder(.yellow, lineWidth: 2)
                .contentShape(Rectangle())
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .gesture(DragGesture(coordinateSpace: .named("stage")).onChanged { g in
                    place(o.id) {
                        $0.x = min(1, max(0, (g.location.x - fit.minX) / max(1, fit.width)))
                        $0.y = min(1, max(0, (g.location.y - fit.minY) / max(1, fit.height)))
                    }
                }.onEnded { _ in store.endLive(); pinched = nil })
                .simultaneousGesture(MagnifyGesture().onChanged { g in
                    if pinched == nil { pinched = o.scale }
                    place(o.id) { $0.scale = min(1, max(0.1, (pinched ?? 0.4) * g.magnification)) }
                }.onEnded { _ in store.endLive(); pinched = nil })
                .accessibilityLabel("Overlay")
        }
        .coordinateSpace(.named("stage"))
    }
    @State private var pinched: Double?

    /// Height to width of an overlay's picture.
    private func overlayShape(_ o: TimelineProject.Overlay) -> Double {
        if let w = o.clip.sourceWidth, let h = o.clip.sourceHeight, w > 0, h > 0 {
            let size = (o.clip.recipe.clip ?? ClipEdit()).outputSize(w, h)
            return size.height / max(1, size.width)
        }
        guard let film = media.film[o.clip.shot]?.first?.size, film.width > 0 else { return 9.0 / 16 }
        let size = (o.clip.recipe.clip ?? ClipEdit()).outputSize(film.width * 10, film.height * 10)
        return size.height / size.width
    }

    private func place(_ id: UUID, _ change: (inout TimelineProject.Overlay) -> Void) {
        store.change(live: true) { p in
            if let i = p.overlays.firstIndex(where: { $0.id == id }) { change(&p.overlays[i]) }
        }
    }

    private var transport: some View {
        HStack(spacing: 10) {
            Button { player.toggle() } label: {
                Image(systemName: player.playing ? "pause.fill" : "play.fill").font(.title3).frame(width: 36, height: 36).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(play == nil)
            .accessibilityLabel(player.playing ? "Pause" : "Play")
            Text("\(VideoTools.timeText(player.position)) / \(VideoTools.timeText(project.duration))")
                .font(.footnote.monospacedDigit())
                .accessibilityIdentifier("Timeline time")
            Spacer()
            Button { adding = .clips } label: { Label("Clip", systemImage: "plus") }
                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
                .accessibilityLabel("Add clips")
        }
        .padding(.horizontal, 12)
        .frame(height: 42)
    }

    // MARK: Tools

    private var tools: some View {
        HStack(spacing: 0) {
            ForEach(TimelinePage.allCases.filter(\.leads)) { p in ToolButton(p.rawValue, p.symbol, on: page == p) { withAnimation(.snappy) { page = p } } }
            ForEach([PhotoEditorView.Tab.looks, .effect, .adjust, .speed, .crop], id: \.self) { t in
                ToolButton(t.rawValue, t.symbol, on: false) {
                    // The chosen clip, else the one on the screen.
                    if case .over(let id) = pick { edit(id, t) } else if case .clip(let id) = pick { edit(id, t) } else if let i = project.index(at: player.position) { edit(project.segments[i].id, t) }
                }
                .disabled(project.segments.isEmpty)
            }
            ForEach(TimelinePage.allCases.filter { !$0.leads }) { p in ToolButton(p.rawValue, p.symbol, on: page == p) { withAnimation(.snappy) { page = p } } }
        }
        .padding(.horizontal, 6)
        .padding(.bottom, 2)
    }

    private var panel: some View {
        Group {
            switch page {
            case .timeline, .template:
                VStack(spacing: 8) {
                    TimelineRows(store: store, media: media, player: player, snap: snap, pick: $pick)
                    if page == .template { templates } else {
                        actions
                        details.frame(height: 78)
                    }
                }
            case .sound: TimelineSounds(store: store, player: player, choose: { pick = .sound($0) }) { note = $0 }
            case .export: exportPanel
            }
        }
        .frame(height: 348, alignment: .top)
    }

    // MARK: Templates

    private var templates: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                templateTile("None", looks: templateThumbs[""], on: project.template == nil) { VideoTemplate.clear(&$0) }
                ForEach(VideoTemplate.all) { t in
                    templateTile(t.name, looks: templateThumbs[t.name], on: project.template == t.name) { t.apply(to: &$0) }
                }
            }
            .padding(.horizontal, 12)
        }
        .frame(height: 130)
        .disabled(project.segments.isEmpty)
        .task(id: project.segments.first?.shot) { await drawTemplates() }
    }

    private func templateTile(_ name: String, looks: UIImage?, on: Bool, _ change: @escaping (inout TimelineProject) -> Void) -> some View {
        Button {
            store.change(change)
            pick = nil
            player.seek(0)
        } label: {
            VStack(spacing: 4) {
                Color(.tertiarySystemFill)
                    // A wide picture is cut to the tile for the eye only: its hidden ends took the taps of the tiles beside it.
                    .overlay { if let looks { Image(uiImage: looks).resizable().scaledToFill().allowsHitTesting(false) } }
                    .frame(width: 74, height: 100)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(on ? Color.accentColor : .clear, lineWidth: 3))
                Text(name).font(.caption.weight(on ? .bold : .medium)).foregroundStyle(on ? Color.accentColor : Color.primary).lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Template \(name)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// The first clip through each template's look and light.
    private func drawTemplates() async {
        guard let first = project.segments.first, let url = TimelineStore.files(library)[first.shot],
              let cg = await VideoTools.frames(AVURLAsset(url: url), at: [first.length / 2], maxPixels: 400).first?.cgImage else { return }
        let source = CIImage(cgImage: cg)
        templateThumbs[""] = UIImage(cgImage: cg)
        for t in VideoTemplate.all {
            var r = PhotoRecipe()
            r.look = t.look; r.strength = t.strength; r.lights = t.lights
            let recipe = r, cube = await LookStore.shared.cube(for: t.look)
            let image = await Task.detached(priority: .utility) {
                PhotoRenderer.cgImage(PhotoRenderer.apply(recipe, to: source, cube: cube, photo: false)).map(UIImage.init(cgImage:))
            }.value
            guard !Task.isCancelled else { return }
            templateThumbs[t.name] = image
        }
    }

    private var actions: some View {
        HStack(spacing: 6) {
            action("Split", "scissors") {
                let id: UUID? = { if case .over(let id) = pick { return id }; if case .sound(let id) = pick { return id }; return nil }()
                let at = player.position
                var made: UUID?
                store.change { made = $0.split(id, at: at) }
                guard let made else { note = "Move the playhead into the clip"; return }
                switch pick {
                case .over: pick = .over(made)
                case .sound: pick = .sound(made)
                default: pick = .clip(made)
                }
            }
            action("Detach", "speaker.badge.exclamationmark", enabled: canDetach) {
                guard let clip = chosenClip else { return }
                let name = library.shots.first { $0.id == clip.shot }?.title ?? "Sound"
                var made: UUID?
                store.change { made = $0.detach(clip.id, name: name) }
                if let made { pick = .sound(made) }
            }
            action("Volume", "speaker.wave.2", on: volumes) { volumes.toggle() }
            action("Overlay", "rectangle.on.rectangle") { adding = .over }
            action("Snap", "arrow.right.and.line.vertical.and.arrow.left", on: snap) { snap.toggle() }
            action("Delete", "trash", enabled: pick != nil) {
                guard let pick else { return }
                store.change { p in
                    if case .cut(let id) = pick {
                        if let i = p.segments.firstIndex(where: { $0.id == id }) { p.segments[i].into = .init() }
                    } else { p.remove(pick.id) }
                }
                self.pick = nil
            }
        }
        .disabled(project.segments.isEmpty)
        .padding(.horizontal, 10)
    }

    private func action(_ name: String, _ symbol: String, on: Bool = false, enabled: Bool = true, tap: @escaping () -> Void) -> some View {
        Button { withAnimation(.snappy) { tap() } } label: {
            VStack(spacing: 2) {
                Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).frame(height: 19)
                Text(name).font(.system(size: 10, weight: .medium))
            }
            .foregroundStyle(on ? Color.accentColor : Color.primary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(on ? Color.accentColor.opacity(0.16) : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// The clip a tool means: the chosen one, else the one on the screen.
    private var chosenClip: TimelineProject.Segment? {
        switch pick {
        case .clip(let id), .over(let id): return store.clip(id)
        case .sound: return nil
        default: return project.index(at: player.position).map { project.segments[$0] }
        }
    }
    private var canDetach: Bool { chosenClip.map { $0.hasSound && !$0.detached } ?? false }

    @ViewBuilder private var details: some View {
        if volumes {
            VStack(spacing: 6) {
                volumeRows
                HStack(spacing: 6) {
                    chip("Auto duck", project.duck) { $0.duck.toggle() }
                    chip("Match level", project.match) { $0.match.toggle() }
                    chip("Fade", project.fade) { $0.fade.toggle() }
                }
            }
            .padding(.horizontal, 12)
        } else if case .cut(let id) = pick, let s = project.segments.first(where: { $0.id == id }) {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    ForEach(TimelineProject.Transition.Kind.allCases, id: \.self) { kind in
                        chip(kind.rawValue, s.into.kind == kind) { p in
                            if let i = p.segments.firstIndex(where: { $0.id == id }) { p.segments[i].into.kind = kind }
                        }
                    }
                }
                slider("Length", value: s.into.length, in: 0.1...2, text: String(format: "%.1f s", s.into.length)) { p, v in
                    if let i = p.segments.firstIndex(where: { $0.id == id }) { p.segments[i].into.length = (v * 10).rounded() / 10 }
                }
                .disabled(s.into.kind == .cut).opacity(s.into.kind == .cut ? 0.4 : 1)
            }
            .padding(.horizontal, 12)
        } else if case .over(let id) = pick, let o = project.overlays.first(where: { $0.id == id }) {
            slider("Size", value: o.scale, in: 0.1...1, text: "\(Int(o.scale * 100))") { p, v in
                if let i = p.overlays.firstIndex(where: { $0.id == id }) { p.overlays[i].scale = v }
            }
            .padding(.horizontal, 12)
        } else {
            HStack(spacing: 6) {
                ForEach(TimelineProject.Canvas.allCases, id: \.self) { c in chip(c.rawValue, project.canvas == c) { $0.canvas = c } }
                chip("Fit", !project.fill) { $0.fill = false }
                chip("Fill", project.fill) { $0.fill = true }
            }
            .padding(.horizontal, 12)
        }
    }

    /// The chosen sound or clip, and the music under everything.
    private var volumeRows: some View {
        VStack(spacing: 2) {
            if case .sound(let id) = pick, let s = project.sounds.first(where: { $0.id == id }) {
                slider("Sound", value: s.volume, in: 0...1, text: "\(Int(s.volume * 100))") { p, v in
                    if let i = p.sounds.firstIndex(where: { $0.id == id }) { p.sounds[i].volume = v }
                }
            } else {
                let clip = chosenClip
                let can = clip.map { $0.hasSound && !$0.detached } ?? false
                slider("Clip", value: clip?.volume ?? 0, in: 0...1, text: "\(Int((clip?.volume ?? 0) * 100))") { p, v in
                    func set(_ s: inout TimelineProject.Segment) {
                        var c = s.recipe.clip ?? ClipEdit()
                        c.volume = (v * 100).rounded() / 100
                        s.recipe.clip = c == ClipEdit() ? nil : c
                    }
                    if let i = p.segments.firstIndex(where: { $0.id == clip?.id }) { set(&p.segments[i]) }
                    if let i = p.overlays.firstIndex(where: { $0.id == clip?.id }) { set(&p.overlays[i].clip) }
                }
                .disabled(!can).opacity(can ? 1 : 0.4)
            }
            slider("Music", value: project.music?.volume ?? 0, in: 0...1, text: "\(Int((project.music?.volume ?? 0) * 100))") { p, v in p.music?.volume = v }
                .disabled(project.music == nil).opacity(project.music == nil ? 0.4 : 1)
        }
    }

    private func slider(_ name: String, value: Double, in range: ClosedRange<Double>, text: String,
                        set: @escaping (inout TimelineProject, Double) -> Void) -> some View {
        HStack(spacing: 8) {
            Text(name).frame(width: 50, alignment: .leading)
            Slider(value: Binding(get: { value }, set: { v in store.change(live: true) { set(&$0, v) } }), in: range) {
                Text(name)
            } onEditingChanged: { if !$0 { store.endLive() } }
            Text(text).monospacedDigit().frame(width: 40, alignment: .trailing)
        }
        .font(.footnote.weight(.medium))
        .frame(height: 24)
    }

    private func chip(_ name: String, _ on: Bool, _ change: @escaping (inout TimelineProject) -> Void) -> some View {
        Button { store.change(change) } label: {
            Text(name).font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(on ? Color.white : Color.primary)
                .frame(maxWidth: .infinity, minHeight: 26)
                .background(on ? Color.accentColor : Color(.tertiarySystemFill), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: Export

    private var exportPanel: some View {
        VStack(spacing: 12) {
            Picker("Size", selection: $options.size) {
                ForEach(VideoExportOptions.Size.allCases) { Text($0 == .full ? "4K" : $0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            Picker("Format", selection: $options.format) {
                ForEach(VideoExportOptions.Format.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            HStack(spacing: 8) {
                if exporting {
                    ProgressView(value: progress).frame(maxWidth: .infinity)
                    Text("\(Int(progress * 100))%").font(.subheadline.monospacedDigit()).frame(width: 44, alignment: .trailing)
                    Button("Cancel", role: .cancel) { exportJob?.cancel() }.buttonStyle(.bordered)
                } else {
                    Button(action: export) { Text("Export · SDR 709").fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 34) }
                        .buttonStyle(.borderedProminent)
                        .disabled(play == nil)
                        .accessibilityLabel("Export now")
                    if let exported {
                        ShareLink(item: exported) { Image(systemName: "square.and.arrow.up").frame(minWidth: 34, minHeight: 34) }
                            .buttonStyle(.bordered).accessibilityLabel("Share the export")
                    }
                }
            }
            .frame(height: 44)
        }
        .padding(.horizontal, 12).padding(.top, 8)
    }

    private func export() {
        guard !exporting, !project.segments.isEmpty else { return }
        player.pause()
        exporting = true
        progress = 0
        let project = project, options = options, loud = media.loud
        exportJob = Task {
            defer { exporting = false }
            do {
                let file = try await TimelineStore.export(project, library: library, loud: loud, options: options) { progress = $0 }
                try await MediaLibrary.addToPhotos(file, video: true)
                exported = file
                note = "Saved to Photos"
            } catch is CancellationError {
                note = "Export cancelled"
            } catch { note = error.localizedDescription }
        }
    }

    // MARK: The player

    private func add(_ shots: [MediaShot], _ what: Adding) async {
        let new = await TimelineStore.segments(of: shots, in: library)
        guard !new.isEmpty else { return }
        let at = player.position
        store.change { p in
            if what == .over, let one = new.first { p.addOverlay(one, at: at) } else {
                // At the end of the video new clips go on after the last one.
                p.insert(new, after: at < p.duration - 0.2 && at > 0.05 ? at : nil)
            }
        }
        pick = what == .over ? .over(new[0].id) : .clip(new[0].id)
    }

    /// Nothing but where an overlay sits: the player then only draws again.
    private func still(_ p: TimelineProject) -> TimelineProject {
        var p = p
        for i in p.overlays.indices { p.overlays[i].x = 0; p.overlays[i].y = 0; p.overlays[i].scale = 0 }
        return p
    }

    private func refresh() {
        let project = project, files = TimelineStore.files(library)
        Task { await media.load(project, files) }
        job?.cancel()
        guard !project.segments.isEmpty else { play = nil; built = nil; return }
        let moved = built.map { still($0) == still(project) } ?? false
        let loud = media.loud
        job = Task {
            do {
                if moved, let play, let item = player.player.currentItem {
                    item.videoComposition = TimelineBuilder.picture(project, play)
                    player.redraw()
                } else {
                    // A slider under the finger changes many times a second.
                    if play != nil { try await Task.sleep(for: .milliseconds(150)) }
                    let new = try await TimelineBuilder.make(project, files: files, cubes: await TimelineStore.cubes(for: project), loud: loud)
                    try Task.checkCancellation()
                    let item = AVPlayerItem(asset: new.composition)
                    item.audioTimePitchAlgorithm = .spectral
                    item.videoComposition = TimelineBuilder.picture(project, new)
                    item.audioMix = new.audioMix
                    play = new
                    player.load(item, duration: new.duration, at: player.position)
                }
                built = project
            } catch {
                if !Task.isCancelled { note = error.localizedDescription }
            }
        }
    }
}

/// Clips of the library to put on the timeline.
struct ClipPicker: View {
    let library: MediaLibrary
    let many: Bool
    let done: ([MediaShot]) -> Void
    @Environment(\.dismiss) private var dismiss
    /// In the order they were tapped.
    @State private var chosen: [MediaShot.ID] = []

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                    ForEach(library.shots.filter(\.isVideo)) { shot in
                        Button {
                            if !many { done([shot]); dismiss(); return }
                            if let i = chosen.firstIndex(of: shot.id) { chosen.remove(at: i) } else { chosen.append(shot.id) }
                        } label: { ClipTile(shot: shot, library: library, number: chosen.firstIndex(of: shot.id).map { $0 + 1 }) }
                        .buttonStyle(.plain)
                    }
                }
                .padding(12)
            }
            .navigationTitle(many ? "Clips" : "Overlay")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if many {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Add") {
                            done(chosen.compactMap { id in library.shots.first { $0.id == id } })
                            dismiss()
                        }
                        .disabled(chosen.isEmpty)
                    }
                }
            }
        }
    }
}

private struct ClipTile: View {
    let shot: MediaShot
    let library: MediaLibrary
    let number: Int?
    @State private var image: UIImage?

    var body: some View {
        Color(.tertiarySystemFill)
            .aspectRatio(16.0 / 10, contentMode: .fit)
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFit() } }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(number == nil ? .clear : Color.accentColor, lineWidth: 3))
            .overlay(alignment: .topTrailing) {
                if let number {
                    Text("\(number)").font(.caption.weight(.bold)).foregroundStyle(.white)
                        .frame(width: 22, height: 22).background(Color.accentColor, in: Circle()).padding(5)
                }
            }
            .task(id: shot.id) { image = await library.image(for: shot, maxPixels: 360) }
            .accessibilityElement()
            .accessibilityLabel("Clip \(shot.title)")
            .accessibilityAddTraits(number == nil ? .isButton : [.isButton, .isSelected])
    }
}

/// The Sound page: effects to hear and put at the playhead or on every cut, and music or sounds from Files.
struct TimelineSounds: View {
    let store: TimelineStore
    let player: ClipPlayer
    let choose: (UUID) -> Void
    let say: (String) -> Void
    @State private var kind = SoundEffect.Kind.whoosh
    @State private var effect = SoundEffect.all(.whoosh)[0]
    @State private var picking: Pick?
    @State private var tester: AVAudioPlayer?

    private enum Pick { case music, sound }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button { picking = .music } label: {
                    Label(store.project.music?.name ?? "Music", systemImage: store.project.music == nil ? "plus" : "music.note")
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, minHeight: 24)
                }
                .accessibilityLabel(store.project.music == nil ? "Add music" : "Change music")
                if store.project.music != nil {
                    Button { store.change { $0.music = nil } } label: { Image(systemName: "xmark").frame(minHeight: 24) }
                        .accessibilityLabel("Remove music")
                }
                Button { picking = .sound } label: { Label("From Files", systemImage: "folder").frame(maxWidth: .infinity, minHeight: 24) }
            }
            .buttonStyle(.bordered)
            .font(.subheadline.weight(.medium))
            Picker("Effects", selection: $kind) { ForEach(SoundEffect.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented)
                .onChange(of: kind) { _, new in effect = SoundEffect.all(new)[0] }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5), spacing: 6) {
                ForEach(SoundEffect.all(kind)) { e in
                    let on = e == effect
                    Button {
                        effect = e
                        hear(e)
                    } label: {
                        VStack(spacing: 2) {
                            Image(systemName: "waveform").font(.system(size: 15, weight: .semibold))
                            Text("\(e.number)").font(.caption2.weight(.semibold).monospacedDigit())
                        }
                        .foregroundStyle(on ? Color.accentColor : Color.primary)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(on ? Color.accentColor.opacity(0.16) : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(e.title)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .frame(height: 152, alignment: .top)
            HStack(spacing: 8) {
                Button { put() } label: { Label("Add", systemImage: "plus").frame(maxWidth: .infinity, minHeight: 28) }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Add at the playhead")
                Button { putAtCuts() } label: { Label("Add at every cut", systemImage: "scissors").frame(maxWidth: .infinity, minHeight: 28) }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.project.segments.count < 2)
            }
            .font(.subheadline.weight(.semibold))
            .disabled(store.project.segments.isEmpty)
        }
        .padding(.horizontal, 12)
        .fileImporter(isPresented: Binding(get: { picking != nil }, set: { if !$0 { picking = nil } }), allowedContentTypes: [.audio]) { [picking] result in
            guard case .success(let url) = result else { return }
            Task { await take(url, music: picking == .music) }
        }
    }

    private func hear(_ e: SoundEffect) {
        guard let url = e.url else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        tester = try? AVAudioPlayer(contentsOf: url)
        tester?.play()
    }

    private func seconds(_ url: URL?) async -> Double {
        guard let url else { return 0 }
        return (try? await AVURLAsset(url: url).load(.duration).seconds) ?? 0
    }

    private func put() {
        let e = effect, at = player.position
        Task {
            let long = await seconds(e.url)
            guard long > 0, let first = store.project.segments.first else { return }
            // The effect is loudest at the playhead.
            let new = TimelineProject.Sound(source: .effect(e.id), name: e.title, length: long, to: long, volume: 0.8, anchor: first.id, offset: 0)
            store.change { $0.addSound(new, at: max(0, at - e.kind.peak * long)) }
            choose(new.id)
            say("\(e.title) added")
        }
    }

    private func putAtCuts() {
        let e = effect
        Task {
            let long = await seconds(e.url)
            guard long > 0 else { return }
            let before = store.project.sounds.count
            store.change { $0.addAtCuts(e.id, title: e.title, length: long, peak: e.kind.peak) }
            say("\(store.project.sounds.count - before) × \(e.title)")
        }
    }

    private func take(_ url: URL, music: Bool) async {
        do {
            let file = try await ClipMusic.add(url)
            let name = url.deletingPathExtension().lastPathComponent
            if music { store.change { $0.music = .init(file: file, name: name, volume: $0.music?.volume ?? 0.6) }; return }
            let long = await seconds(ClipMusic.url(file)), at = player.position
            guard long > 0, let first = store.project.segments.first else { return }
            let new = TimelineProject.Sound(source: .file(file), name: name, length: long, to: long, anchor: first.id, offset: 0)
            store.change { $0.addSound(new, at: at) }
            choose(new.id)
        } catch { say(error.localizedDescription) }
    }
}
