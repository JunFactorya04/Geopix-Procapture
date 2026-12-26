import SwiftUI
import AVFoundation

/// The Media tab: photos copied from the cameras into the app. Opens offline; Import brings more in
/// from a camera card, from each new shot, or from iPhone Photos. Library, Photo, Video and Create are its pages.
struct MediaView: View {
    enum Filter: String, CaseIterable { case all = "All", raw = "RAW", notInPhotos = "Not in Photos", inPhotos = "In Photos" }

    private let library = MediaLibrary.shared
    enum Page: String, CaseIterable { case library = "Library", photo = "Photo", video = "Video", create = "Create" }

    @State private var createMode: CreateMode?
    @State private var page = startPage
    @State private var editingPhoto: MediaShot.ID?
    @State private var editingClip: MediaShot.ID?
    @State private var filter = Filter.all
    @State private var selecting = false
    @State private var selection = Set<MediaShot.ID>()
    @State private var showImport = UserDefaults.standard.bool(forKey: "demoMediaImport")
    @State private var movie: TimelapseMovie.Order?
    @State private var forget: TimelapseSession?
    private let log = TimelapseLog.shared
    @State private var lastPaste: [MediaLibrary.EditChange] = []
    @State private var confirmPaste = false
    @State private var confirmRemove = false
    @State private var note: String?
    @State private var demoEditor: MediaShot.ID?
    @State private var demoDetail: MediaShot.ID?
    @State private var showInbox = UserDefaults.standard.bool(forKey: "demoInboxOpen")
    private let inbox = FTPInbox.shared

    private var shown: [MediaShot] {
        switch filter {
        case .all: return library.shots
        case .raw: return library.shots.filter(\.hasRaw)
        case .notInPhotos: return library.shots.filter { !$0.inPhotos }
        case .inPhotos: return library.shots.filter(\.inPhotos)
        }
    }

    /// Consecutive shots of one camera on one day share a header ("Today · ILCE-7M4").
    private struct Group: Identifiable {
        let id: MediaShot.ID
        let title: String
        var shots: [MediaShot]
    }

    private var groups: [Group] {
        var out: [Group] = []
        for shot in shown {
            let title = "\(Self.day(shot.date)) · \(shot.camera)"
            if let last = out.last, last.title == title {
                out[out.count - 1].shots.append(shot)
            } else {
                out.append(Group(id: shot.id, title: title, shots: [shot]))
            }
        }
        return out
    }

    @ViewBuilder private var openPage: some View {
        switch page {
        case .library: grid
        case .create: creation
        case .photo: editor(.photo, $editingPhoto).id(Page.photo)
        case .video: editor(.video, $editingClip).id(Page.video)
        }
    }

    /// Library and Create keep the tab bar and stay upright; the two editors get its room and turn with the phone.
    private var isEditor: Bool { page == .photo || page == .video }

    private var titled: some View {
        openPage
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Media")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: MediaShot.ID.self) { id in MediaDetailView(shotID: id) }
            .navigationDestination(item: $demoDetail) { id in MediaDetailView(shotID: id) }
    }

    @ViewBuilder private var pickerBar: some View {
        if !isEditor {
            pagePicker
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.bar)
        }
    }

    @ToolbarContentBuilder private var tools: some ToolbarContent {
        if isEditor {
            ToolbarItem(placement: .principal) { pagePicker.frame(maxWidth: 285) }
        }
        if page == .library { libraryTools } else { backTool }
    }

    /// Media pages with their title bar; `body` adds sheets and questions. In one expression the compiler gives up.
    private var pages: some View {
        let bar: Visibility = isEditor ? .hidden : .automatic
        return titled
            .safeAreaInset(edge: .top, spacing: 0) { pickerBar }
            .toolbar { tools }
            .toolbar(bar, for: .tabBar)
            .onChange(of: page, initial: true) { turn(isEditor) }
            .onDisappear { turn(false) }
    }

    private var pagePicker: some View {
        Picker("Media page", selection: $page) {
            ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .disabled(selecting)
    }

    private var creation: some View {
        List {
            Section {
                Button { createMode = .lapse } label: {
                    Label("Timelapse", systemImage: "timelapse")
                }
                Button { showImport = true } label: {
                    Label("Import photos", systemImage: "square.and.arrow.down")
                }
            } header: {
                Text("Create a video")
            }
            if !log.finished.isEmpty {
                Section("Recorded sessions") {
                    timelapses.listRowInsets(EdgeInsets())
                }
            }
            Section("Combine photos") {
                ForEach(CreateMode.allCases.filter { $0 != .lapse }) { mode in
                    Button { createMode = mode } label: {
                        Label(mode.rawValue, systemImage: mode.icon)
                    }
                }
            }
        }
        .fullScreenCover(item: $createMode) { CreateStudio(mode: $0) }
    }

    private func turn(_ free: Bool) {
        let mask: UIInterfaceOrientationMask = free ? .allButUpsideDown : .portrait
        if OrientationLock.mask != mask, !OrientationLock.reviewOpen { OrientationLock.set(mask) }
    }

    private var backTool: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button { withAnimation { page = .library } } label: { Image(systemName: "chevron.backward").fontWeight(.semibold) }
                .accessibilityLabel("Back to Library")
        }
    }

    private func editor(_ kind: MediaEditView.Kind, _ current: Binding<MediaShot.ID?>) -> some View {
        let tab = Self.demoTab ?? .looks
        return MediaEditView(kind: kind, current: current,
                             tab: kind == .photo && PhotoEditorView.Tab.clipOnly.contains(tab) ? .looks : tab,
                             importPhotos: { showImport = true }, openLog: { movie = .init(source: .log($0)) }) {
            selection = []
            selecting = true
            page = .library
        }
    }

    var body: some View {
        pages
        .sheet(isPresented: $showImport) { MediaImportSheet() }
        .fullScreenCover(item: $movie) { TimelapseMovieView(source: $0.source) }
        .sheet(isPresented: $showInbox) {
            NavigationStack {
                FTPInboxView()
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { showInbox = false } } }
            }
        }
        .fullScreenCover(isPresented: Binding(get: { demoEditor != nil }, set: { if !$0 { demoEditor = nil } })) {
            if let id = demoEditor { PhotoEditorView(shotID: id, tab: PhotoEditorView.Tab(rawValue: UserDefaults.standard.string(forKey: "demoEditor") ?? "") ?? .looks) }
        }
        .task {
            // Screenshots and tests: -demoTimelapse YES puts a followed timelapse into the library.
            if DemoMode.launched, UserDefaults.standard.bool(forKey: "demoTimelapse") { await log.addDemo() }
        }
        .task {
            // Screenshots: -demoEditor Looks|Adjust|Export opens the editor on the first demo shot.
            if DemoMode.launched, UserDefaults.standard.string(forKey: "demoEditor") != nil, page == .library, demoEditor == nil {
                // Trim opens the demo clip (it is written a moment after the library).
                let wantsClip = Self.demoTab.map(PhotoEditorView.Tab.clipOnly.contains) == true
                for _ in 0..<200 where wantsClip && !library.shots.contains(where: \.isVideo) {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                demoEditor = library.shots.first { $0.source == .demo && $0.isVideo == wantsClip }?.id
            }
            // Screenshots: -demoMediaDetail YES opens the first demo shot, shown with a look applied.
            if DemoMode.launched, UserDefaults.standard.bool(forKey: "demoMediaDetail"), demoDetail == nil,
               let shot = library.shots.first(where: { $0.source == .demo && !$0.isVideo }) {
                var r = PhotoRecipe()
                r.look = "Euro_Film"
                r.strength = 0.7
                library.setEdit(r, for: shot.id)
                demoDetail = shot.id
            }
        }
        .confirmationDialog("Replace global edits on \(selectedShots.filter { !$0.isVideo }.count) photos?",
                            isPresented:$confirmPaste,titleVisibility:.visible) {
            Button("Paste edits") {
                guard let recipe = PhotoClipboard.shared.recipe else { return }
                do {
                    let changed = try library.pasteGlobal(recipe,to:selection)
                    if !changed.isEmpty { lastPaste = changed }
                    note = "Updated \(changed.count) photos"
                } catch { note = error.localizedDescription }
            }
        } message: {
            Text("Masks stay. Videos are skipped.")
        }
        .confirmationDialog("Remove \(selection.count) shots from Geopix?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove from Geopix", role: .destructive) {
                library.remove(selection)
                selection = []
                selecting = false
            }
        } message: {
            Text("Camera card and iPhone Photos are not touched.")
        }
        .overlay(alignment: .bottom) {
            if let note {
                Text(note)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, selecting ? 100 : 20)
                    .task {
                        try? await Task.sleep(for: .seconds(2.5))
                        self.note = nil
                    }
            }
        }
    }

    /// Screenshots: -demoMediaEdit YES opens an editor, -demoMediaPage video that of the clips.
    private static var startPage: Page {
        guard UserDefaults.standard.bool(forKey: "demoMediaEdit") else { return .library }
        let clip = demoTab.map(PhotoEditorView.Tab.clipOnly.contains) == true || UserDefaults.standard.string(forKey: "demoMediaPage") == "video"
        return clip ? .video : .photo
    }

    /// Screenshots: which panel -demoMediaEdit opens on.
    private static var demoTab: PhotoEditorView.Tab? {
        DemoMode.launched ? PhotoEditorView.Tab(rawValue: UserDefaults.standard.string(forKey: "demoEditor") ?? "") : nil
    }

    @ToolbarContentBuilder
    private var libraryTools: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            if !library.shots.isEmpty {
                Button(selecting ? "Done" : "Select") {
                    selecting.toggle()
                    selection = []
                }
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                showImport = true
            } label: {
                Label("Import", systemImage: "square.and.arrow.down")
            }
            .accessibilityIdentifier("Import photos")
        }
    }

    private var grid: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Filter", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                if inbox.isOn {
                    Button { showInbox = true } label: { InboxStrip(inbox: inbox) }
                        .buttonStyle(.plain)
                        .padding(.horizontal)
                        .accessibilityIdentifier("Wi-Fi inbox")
                }

                if let transfer = library.transfer {
                    TransferStrip(transfer: transfer).padding(.horizontal)
                }

                if !log.finished.isEmpty, !selecting { timelapses }

                if library.shots.isEmpty {
                    empty
                } else if shown.isEmpty {
                    ContentUnavailableView("Nothing here", systemImage: "line.3.horizontal.decrease.circle",
                                           description: Text("No shots match “\(filter.rawValue)”."))
                        .padding(.top, 40)
                } else {
                    summary.padding(.horizontal)
                    ForEach(groups) { group in
                        Text(group.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal)
                            .padding(.top, 6)
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 3), spacing: 2) {
                            ForEach(group.shots) { shot in tile(shot) }
                        }
                    }
                }
            }
            .padding(.top, 4)
            .padding(.bottom, selecting ? 90 : 24)
        }
        .safeAreaInset(edge: .bottom) {
            if selecting {
                VStack(spacing: 8) {
                    runBar
                    selectionBar
                }
            }
        }
    }

    /// Timelapses the app followed: one tap opens the video.
    private var timelapses: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 8) {
                ForEach(log.finished) { session in
                    Button { movie = .init(source: .log(session)) } label: { TimelapseTile(session: session) }
                        .buttonStyle(.plain)
                        .contextMenu { Button("Remove", systemImage: "trash", role: .destructive) { forget = session } }
                }
            }
            .padding(.horizontal)
        }
        .frame(height: 84)
        .confirmationDialog("Remove this timelapse from Geopix?", isPresented: Binding(get: { forget != nil }, set: { if !$0 { forget = nil } }),
                            titleVisibility: .visible, presenting: forget) { session in
            Button("Remove from Geopix", role: .destructive) { log.remove(session) }
        } message: { _ in
            Text("Camera card and iPhone Photos are not touched.")
        }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("No photos yet", systemImage: "photo.on.rectangle")
        } actions: {
            Button("Import photos") { showImport = true }
                .buttonStyle(.borderedProminent)
        }
        .padding(.top, 40)
    }

    private var summary: some View {
        HStack {
            Text(selecting ? "\(selection.count) of \(shown.count) picked" : "\(shown.count) shots")
            Spacer()
            Text(ByteCountFormatter.string(fromByteCount: library.totalBytes, countStyle: .file) + " in Geopix")
        }
        .font(.footnote.monospacedDigit())
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func tile(_ shot: MediaShot) -> some View {
        let tileView = MediaTile(shot: shot, selecting: selecting, selected: selection.contains(shot.id))
        if selecting {
            tileView
                .onTapGesture {
                    if selection.contains(shot.id) { selection.remove(shot.id) } else { selection.insert(shot.id) }
                }
                .accessibilityAddTraits(selection.contains(shot.id) ? [.isButton, .isSelected] : .isButton)
        } else {
            NavigationLink(value: shot.id) { tileView }
                .buttonStyle(.plain)
        }
    }

    private var selectedShots: [MediaShot] { library.shots.filter { selection.contains($0.id) } }

    /// A run of photos: fill in everything between the first and the last, then make a video of it.
    @ViewBuilder private var runBar: some View {
        let all = PickRange.filled(selection, in: shown.map(\.id))
        let photos = selectedShots.filter { !$0.isVideo }.count
        if photos > 1 {
            HStack(spacing: 8) {
                if let all {
                    Button { selection = all } label: { Label("Select all \(all.count)", systemImage: "arrow.left.and.right.square") }
                        .buttonStyle(.bordered)
                        .background(.regularMaterial, in: Capsule())
                }
                Button { movie = .init(source: .shots(selectedShots.filter { !$0.isVideo })) } label: { Label("Create · \(photos)", systemImage: "film.stack") }
                    .buttonStyle(.borderedProminent)
            }
            .buttonBorderShape(.capsule)
            .font(.subheadline.weight(.semibold).monospacedDigit())
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 0) {
            ShareLink(items: selectedShots.flatMap(\.files).map(library.url(of:))) {
                barLabel("Share", "square.and.arrow.up")
            }
            .disabled(selection.isEmpty)
            Button {
                let shots = selectedShots
                Task {
                    var ok = 0
                    for shot in shots where (try? await library.saveToPhotos(shot)) != nil { ok += 1 }
                    note = ok == shots.count ? "Saved \(ok) to Photos" : "Allow Photos access in Settings › Geopix"
                }
            } label: {
                barLabel("Save to Photos", "photo.badge.plus")
            }
            .disabled(selection.isEmpty)
            Menu {
                Button("Copy edits") {
                    PhotoClipboard.shared.recipe = selectedShots.first?.edit
                    note = "Copied global edits"
                }.disabled(selectedShots.count != 1 || selectedShots.first?.edit == nil || selectedShots.first?.isVideo == true)
                Button("Paste edits") { confirmPaste = true }
                    .disabled(PhotoClipboard.shared.recipe == nil || !selectedShots.contains { !$0.isVideo })
                Button("Undo last paste") {
                    do {
                        let count = try library.undoPaste(lastPaste)
                        lastPaste = []
                        note = "Restored \(count) photos"
                    } catch { note = error.localizedDescription }
                }.disabled(lastPaste.isEmpty)
            } label: { barLabel("Edits","doc.on.doc") }
            Button(role: .destructive) {
                confirmRemove = true
            } label: {
                barLabel("Remove", "trash")
            }
            .disabled(selection.isEmpty)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
        .floatingGlass(in: Capsule())
        .padding(.horizontal, 24)
        .padding(.bottom, 8)
    }

    private func barLabel(_ title: String, _ symbol: String) -> some View {
        VStack(spacing: 3) {
            Image(systemName: symbol).font(.title3)
            Text(title).font(.caption2)
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
    }

    static func day(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// One shot: thumbnail, a format badge bottom left and a fixed-size state mark bottom right.
struct MediaTile: View {
    let shot: MediaShot
    var selecting = false
    var selected = false
    @State private var image: UIImage?
    @State private var duration: String?

    var body: some View {
        Color(.tertiarySystemFill)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .clipped()
            .overlay(alignment: .bottomLeading) {
                Text(shot.badge)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
                    .padding(4)
            }
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: shot.inPhotos ? "star.circle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 17))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, shot.inPhotos ? Color.orange : Color.green)
                    .frame(width: 20, height: 20)
                    .padding(4)
            }
            .overlay(alignment: .topLeading) {
                if shot.edit != nil || shot.source == .edited {
                    Image(systemName: shot.source == .edited ? "sparkles" : "slider.horizontal.3")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 18)
                        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
                        .padding(4)
                }
            }
            .overlay(alignment: .topTrailing) {
                if selecting {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 22))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.accentColor)
                        .shadow(radius: 2)
                        .frame(width: 24, height: 24)
                        .padding(5)
                }
            }
            .contentShape(Rectangle())
            .overlay(alignment: .bottomTrailing) {
                if let duration {
                    Label(duration, systemImage: "play.fill")
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
                        .padding(.trailing, 28).padding(.bottom, 4)
                }
            }
            .task(id: shot.look) {
                if image == nil { image = await MediaLibrary.shared.image(for: shot, maxPixels: 360) }
                image = await MediaLibrary.shared.edited(shot, maxPixels: 360) ?? image
            }
            .task(id: shot.previewFile?.storedName) {
                if let clip = shot.files.first(where: \.isVideo) {
                    let seconds = (try? await AVURLAsset(url: MediaLibrary.shared.url(of: clip)).load(.duration).seconds) ?? 0
                    let t = Int(seconds.rounded())
                    duration = String(format: "%d:%02d", t / 60, t % 60)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("\(shot.title), \(shot.badge)\(shot.edit != nil ? ", edited" : "")\(shot.inPhotos ? ", in Photos" : "")")
    }
}

/// A followed timelapse: a photo from its middle, how many, and when.
struct TimelapseTile: View {
    let session: TimelapseSession
    @State private var image: UIImage?

    var body: some View {
        Color(.tertiarySystemFill)
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
            .frame(width: 126, height: 84)
            .overlay(alignment: .bottom) {
                HStack(spacing: 4) {
                    Image(systemName: "film.stack")
                    Text("\(session.count)")
                    Spacer(minLength: 0)
                    Text(MediaView.day(session.info.started))
                }
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(.black.opacity(0.55))
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
            .task(id: session.id) {
                let list = session.photos()
                guard !list.isEmpty else { return }
                let url = session.folder.appendingPathComponent(list[list.count / 2].file)
                image = await Task.detached(priority: .utility) { MediaLibrary.downsample(url, maxPixels: 360) }.value
            }
            .accessibilityElement()
            .accessibilityLabel("Timelapse, \(session.count) photos, \(MediaView.day(session.info.started))")
            .accessibilityAddTraits(.isButton)
    }
}

/// The batch in progress: fixed height, counters in monospaced digits, so nothing jumps as files land.
struct TransferStrip: View {
    let transfer: MediaTransfer

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: transfer.finished ? (transfer.failed == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                                : "arrow.down.circle")
                .font(.title3)
                .foregroundStyle(transfer.finished ? (transfer.failed == 0 ? Color.green : Color.orange) : Color.accentColor)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 5) {
                Text(transfer.finished ? (transfer.message ?? "Done") : transfer.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                ProgressView(value: Double(transfer.done + transfer.failed), total: Double(max(transfer.total, 1)))
            }
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(transfer.done)/\(transfer.total)")
                Text(transfer.bytesPerSecond > 0
                     ? ByteCountFormatter.string(fromByteCount: Int64(transfer.bytesPerSecond), countStyle: .file) + "/s"
                     : " ")
                    .foregroundStyle(.secondary)
            }
            .font(.caption.monospacedDigit())
            .lineLimit(1)
            .frame(width: 86, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .frame(height: 58)
        .card()
        .accessibilityElement(children: .combine)
    }
}
