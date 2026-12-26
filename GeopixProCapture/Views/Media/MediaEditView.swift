import SwiftUI
import AVFoundation

/// Media › Photo and Media › Video: the editor is open at once on the last edited (or newest) shot. The
/// strip under the title switches; every change is kept, so there is nothing to open, confirm or close.
/// The strip of Video also holds the timelapses, which open as a video of their own.
struct MediaEditView: View {
    enum Kind { case photo, video }
    let kind: Kind
    @Binding var current: MediaShot.ID?
    var tab = PhotoEditorView.Tab.looks
    let importPhotos: () -> Void
    let openLog: (TimelapseSession) -> Void
    /// Picks photos in the library for a timelapse video.
    let makeVideo: () -> Void
    /// Clips only: the page of the timeline that is open, nil = one clip at a time.
    @State private var timeline: TimelinePage?
    /// The piece of the timeline that is open in the clip editor.
    @State private var piece: Piece?
    private struct Piece: Equatable { let id: UUID; let tab: PhotoEditorView.Tab }
    private let store = TimelineStore.shared
    private let library = MediaLibrary.shared
    @Environment(\.verticalSizeClass) private var verticalSize

    private var lastKey: String { kind == .photo ? "media.edit.last" : "media.edit.lastClip" }
    private var shots: [MediaShot] { library.shots.filter { $0.isVideo == (kind == .video) } }
    private var logs: [TimelapseSession] { kind == .video ? TimelapseLog.shared.finished : [] }

    /// The chosen shot, else the one edited last, else the newest.
    private func pickShot(_ shots: [MediaShot]) -> MediaShot? {
        let last = UserDefaults.standard.string(forKey: lastKey).flatMap(UUID.init(uuidString:))
        return shots.first { $0.id == current } ?? shots.first { $0.id == last } ?? shots.first
    }

    var body: some View {
        Group {
            if kind == .video, let page = timeline { timelineView(page) } else { single }
        }
        .task {
            guard kind == .video, timeline == nil else { return }
            // Screenshots: -demoTimelineEdit Timeline|Template|Sound|Export opens the demo clip in three pieces.
            if DemoMode.launched, let page = UserDefaults.standard.string(forKey: "demoTimelineEdit") { await demo(TimelinePage(rawValue: page) ?? .timeline) }
            // Work goes on where it was left.
            if !store.project.segments.isEmpty { timeline = timeline ?? .timeline }
        }
    }

    @ViewBuilder private func timelineView(_ page: TimelinePage) -> some View {
        if let piece, let clip = store.clip(piece.id) {
            PhotoEditorView(shotID: clip.shot, tab: piece.tab, embedded: true, segment: piece.id) { page in
                self.piece = nil
                timeline = page
            }
            .id(piece.id)
        } else {
            TimelineEditor(page: Binding(get: { timeline ?? page }, set: { timeline = $0 }), library: library,
                           edit: { piece = Piece(id: $0, tab: $1) }, close: { timeline = nil })
        }
    }

    /// Opens the timeline; an empty one begins with the clip on the screen.
    private func openTimeline(_ page: TimelinePage) {
        Task {
            if store.project.segments.isEmpty, let shot = pickShot(shots) {
                let first = await TimelineStore.segments(of: [shot], in: library)
                store.change { $0.insert(first, after: nil) }
            }
            timeline = page
        }
    }

    private func demo(_ page: TimelinePage) async {
        for _ in 0..<200 where shots.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        guard store.project.segments.isEmpty, let shot = shots.first, let one = await TimelineStore.segments(of: [shot], in: library).first else { return }
        store.change { p in
            p.insert([one], after: nil)
            p.split(nil, at: 0.7)
            p.split(nil, at: 1.3)
            p.segments[1].into = .init(kind: .dissolve, length: 0.3)
            var over = one
            over.id = UUID(); over.recipe.trimEnd = 0.6
            p.addOverlay(over, at: 0.2)
            p.addAtCuts("sfx_whoosh_01", title: "Whoosh 1", length: 0.45, peak: 0.4)
        }
        timeline = page
    }

    @ViewBuilder private var single: some View {
        let shots = shots
        let shot = pickShot(shots)
        VStack(spacing: 0) {
            // On its side the phone has no height to spare for the strip.
            if verticalSize != .compact, shot != nil || !logs.isEmpty { strip(shots, shot?.id) }
            if let shot {
                PhotoEditorView(shotID: shot.id, tab: tab, embedded: true, openTimeline: kind == .video ? { openTimeline($0) } : nil).id(shot.id)
                    .onAppear { pick(shot.id) }
            } else {
                empty.frame(maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder private var empty: some View {
        if kind == .photo {
            ContentUnavailableView {
                Label("No photos to edit", systemImage: "photo")
            } actions: {
                Button("Import photos", action: importPhotos).buttonStyle(.borderedProminent)
            }
        } else {
            ContentUnavailableView {
                Label("No clips to edit", systemImage: "film")
            } actions: {
                Button("Import clips", action: importPhotos).buttonStyle(.borderedProminent)
                Button("Timelapse or stars from photos", action: makeVideo)
            }
        }
    }

    private func pick(_ id: MediaShot.ID) {
        current = id
        UserDefaults.standard.set(id.uuidString, forKey: lastKey)
    }

    private func strip(_ shots: [MediaShot], _ selected: MediaShot.ID?) -> some View {
        HStack(spacing: 0) {
            ScrollViewReader { reader in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 6) {
                        ForEach(shots) { shot in
                            Button { pick(shot.id) } label: { StripTile(shot: shot, selected: shot.id == selected) }
                                .buttonStyle(.plain)
                        }
                        ForEach(logs) { session in
                            Button { openLog(session) } label: { StripLogTile(session: session) }
                                .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                }
                .onAppear { reader.scrollTo(selected, anchor: .center) }
                .onChange(of: selected) { _, new in withAnimation { reader.scrollTo(new, anchor: .center) } }
            }
            if kind == .video {
                Menu {
                    Button("Timelapse or stars from photos", systemImage: "film.stack", action: makeVideo)
                    Button("Import clips", systemImage: "square.and.arrow.down", action: importPhotos)
                } label: {
                    Image(systemName: "plus")
                        .font(.title3)
                        .frame(width: 42, height: 42)
                        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .padding(.trailing, 12)
                .accessibilityLabel("Add video")
            }
        }
        .frame(height: 42)
        .padding(.vertical, 4)
    }
}

/// A timelapse in the strip of Video: number of photos on it.
private struct StripLogTile: View {
    let session: TimelapseSession
    @State private var image: UIImage?

    var body: some View {
        Color(.tertiarySystemFill)
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
            .frame(width: 62, height: 42)
            .overlay(alignment: .bottomLeading) { StripMark(text: "\(session.count)", symbol: "film.stack") }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
            .task(id: session.id) {
                let list = session.photos()
                guard !list.isEmpty else { return }
                let url = session.folder.appendingPathComponent(list[list.count / 2].file)
                image = await Task.detached(priority: .utility) { MediaLibrary.downsample(url, maxPixels: 240) }.value
            }
            .accessibilityElement()
            .accessibilityLabel("Timelapse, \(session.count) photos, \(MediaView.day(session.info.started))")
            .accessibilityAddTraits(.isButton)
    }
}

private struct StripMark: View {
    let text: String
    let symbol: String

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: symbol)
            Text(text)
        }
        .font(.system(size: 9, weight: .bold).monospacedDigit())
        .foregroundStyle(.white)
        .lineLimit(1)
        .padding(.horizontal, 3).padding(.vertical, 1)
        .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 4))
        .padding(3)
    }
}

/// One photo or clip of the strip: fixed size, a dot when it has an edit.
private struct StripTile: View {
    let shot: MediaShot
    let selected: Bool
    @State private var image: UIImage?
    @State private var length: String?

    var body: some View {
        Color(.tertiarySystemFill)
            .overlay {
                if let image { Image(uiImage: image).resizable().aspectRatio(contentMode: shot.isVideo ? .fit : .fill) }
            }
            .frame(width: shot.isVideo ? 62 : 42, height: 42)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2.5))
            .overlay(alignment: .topTrailing) {
                if shot.edit != nil {
                    Circle().fill(Color.orange).frame(width: 8, height: 8).shadow(radius: 1).padding(5)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if shot.isVideo { StripMark(text: length ?? "", symbol: "play.fill") }
            }
            .contentShape(Rectangle())
            .task(id: shot.look) {
                if image == nil { image = await MediaLibrary.shared.image(for: shot, maxPixels: 360) }
                image = await MediaLibrary.shared.edited(shot, maxPixels: 360) ?? image
            }
            .task(id: shot.id) {
                guard let file = shot.files.first(where: \.isVideo) else { return }
                let asset = AVURLAsset(url: MediaLibrary.shared.url(of: file))
                if let seconds = try? await asset.load(.duration).seconds { length = PlayBar.text(seconds) }
            }
            .accessibilityElement()
            .accessibilityLabel("Edit \(shot.title), \(shot.badge)\(shot.edit != nil ? ", edited" : "")")
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}
