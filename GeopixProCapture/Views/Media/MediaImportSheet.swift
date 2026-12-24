import SwiftUI
import Photos
import PhotosUI

/// Where photos come from: a connected camera's card (browse and pick), each new shot as it is
/// taken, or iPhone Photos. Each camera says what it can do: the whole card or only new shots.
struct MediaImportSheet: View {
    @Environment(CameraRig.self) private var rig
    @Environment(Navigator.self) private var nav
    @Environment(\.dismiss) private var dismiss
    @State private var picked: [PhotosPickerItem] = []
    @State private var openDemoCard = UserDefaults.standard.bool(forKey: "demoMediaCard")
    @State private var openDemoInbox = UserDefaults.standard.bool(forKey: "demoInboxSteps")
    private let library = MediaLibrary.shared

    private var cameras: [CameraSlot] { rig.slots.filter { !$0.isDemo && !$0.isOffline } }
    private var usbCameras: [USBCameraBrowser.Found] { USBCameraBrowser.shared.found }

    /// The camera on the cable when Live View drives it (Remote Shooting mode).
    private func usbSlot(for found: USBCameraBrowser.Found) -> CameraSlot? {
        rig.slots.first { slot in
            guard let entry = slot.entry, entry.isUSB, !slot.isOffline else { return false }
            return entry.deviceID.map { $0 == found.id } ?? (entry.cameraBrand == found.brand)
        }
    }

    private func sonyCardTrial(_ slot: CameraSlot) -> Bool {
        slot.model.connection == .connected && (slot.model.transport as? SonyPTPTransport)?.canTryCard == true
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if cameras.isEmpty && usbCameras.isEmpty && !DemoMode.launched {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("No camera connected").font(.headline)
                            Text(USBCameraBrowser.shared.status).font(.caption)
                            Text("Plug a Sony or Canon camera into the iPhone with a data cable (camera USB mode: MTP / transfer), or connect one over WiFi in Live View.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Button("Open Live View") {
                                dismiss()
                                nav.tab = .live
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(.vertical, 4)
                    }
                    ForEach(cameras) { slot in
                        if sonyCardTrial(slot) {
                            DisclosureGroup {
                                ForEach([1, 2], id: \.self) { number in
                                    NavigationLink {
                                        CardImportView(source: .camera(slot, sonySlot: UInt32(number))) { dismiss() }
                                    } label: {
                                        Label("Memory card \(number)", systemImage: "sdcard")
                                    }
                                }
                                NavigationLink("Standard PTP") {
                                    CardImportView(source: .camera(slot)) { dismiss() }
                                }
                            } label: {
                                cameraRow(slot.title, slot.entry?.detail ?? "", brand: .sony, tag: .tryCard)
                            }
                        } else if slot.model.canBrowseCard {
                            NavigationLink {
                                CardImportView(source: .camera(slot)) { dismiss() }
                            } label: {
                                cameraRow(slot.title, slot.entry?.detail ?? "", brand: slot.entry?.cameraBrand, tag: .fullCard)
                            }
                        } else {
                            cameraRow(slot.title, slot.entry?.detail ?? "", brand: slot.entry?.cameraBrand, tag: .newShots)
                        }
                    }
                    ForEach(usbCameras) { found in
                        if let slot = usbSlot(for: found), slot.model.canBrowseCard || sonyCardTrial(slot) {
                            // Its Live View transport reads the card itself (row above).
                            EmptyView()
                        } else if usbSlot(for: found) != nil {
                            cameraRow(found.name, "USB cable · in Live View (Remote Shooting)", brand: found.brand, tag: .remote)
                        } else if let source = CardSource.usb(found) {
                            NavigationLink {
                                CardImportView(source: source) { dismiss() }
                            } label: {
                                cameraRow(found.name, "\(found.brand?.rawValue ?? "Camera") · USB cable", brand: found.brand, tag: .fullCard)
                            }
                        }
                    }
                    if DemoMode.launched {
                        NavigationLink {
                            CardImportView(source: .demo) { dismiss() }
                        } label: {
                            cameraRow("ILCE-7M4", "Demo camera · card", brand: .sony, tag: .fullCard)
                        }
                    }
                } header: {
                    Text("Connected cameras")
                } footer: {
                    Text("Memory card won't open? Try Standard PTP or use USB transfer mode. Remote: the cable is in Remote Shooting mode for Live View; set the camera's USB mode to MTP to read its card. Thumbnails are for browsing; only what you pick is saved.")
                }

                // Canon sends review-size JPEGs after each shot; its originals come from the card above.
                let newShotCameras = cameras.filter { !$0.model.canBrowseCard }
                if !newShotCameras.isEmpty {
                    Section {
                        ForEach(newShotCameras) { slot in
                            NavigationLink {
                                SessionShotsView(slot: slot) { dismiss() }
                            } label: {
                                HStack {
                                    Label(slot.title, systemImage: "camera.shutter.button")
                                    Spacer()
                                    Text("\(slot.model.photos.count)")
                                        .font(.subheadline.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(minWidth: 30, alignment: .trailing)
                                }
                            }
                        }
                    } header: {
                        Text("Shots from Live View")
                    } footer: {
                        Text("Shots taken while connected wait here (the last \(CameraModel.keptPhotos)). Nothing is stored until you pick it.")
                    }
                }

                Section {
                    NavigationLink {
                        FTPInboxView()
                    } label: {
                        HStack {
                            Label("Wi-Fi Inbox (FTP)", systemImage: "wifi.circle")
                            Spacer()
                            Text(FTPInbox.shared.isOn ? "On" : "Off")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(FTPInbox.shared.isOn ? Color.green : Color.secondary)
                                .frame(width: 40, alignment: .trailing)
                        }
                    }
                    .accessibilityIdentifier("Open Wi-Fi inbox")
                } header: {
                    Text("Camera sends over Wi-Fi")
                } footer: {
                    Text("For RAW files and older shots: the camera's FTP Transfer sends the shots you pick on the camera (for example the protected ones) straight into Media.")
                }

                Section {
                    PhotosPicker(selection: $picked, maxSelectionCount: 3000, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current, photoLibrary: .shared()) {
                        Label("Photos and Videos from iPhone", systemImage: "photo.on.rectangle.angled")
                    }
                    .disabled(library.isImporting)
                } header: {
                    Text("Other")
                } footer: {
                    Text("Camera switched off? Import with Sony Creators' App or Canon Camera Connect first, then pick the photos here. Geopix can't wake a switched-off camera.")
                }
            }
            .task { if USBCameraBrowser.isAllowed { USBCameraBrowser.shared.start() }; await CardCache.shared.prune() }
            .navigationTitle("Import from")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
            .navigationDestination(isPresented: $openDemoCard) { CardImportView(source: .demo) { dismiss() } }
            .navigationDestination(isPresented: $openDemoInbox) { FTPInboxView() }
            .onChange(of: picked) { _, items in
                guard !items.isEmpty else { return }
                library.importPicked(items)
                picked = []
                dismiss()
            }
        }
    }

    enum Tag {
        case fullCard, newShots, remote, tryCard
        var text: String { self == .tryCard ? "Try card" : self == .fullCard ? "Full card" : (self == .newShots ? "New shots" : "Remote") }
        var color: Color { self == .fullCard ? .green : (self == .newShots ? .orange : .gray) }
    }

    private func cameraRow(_ title: String, _ detail: String, brand: CameraBrand?, tag: Tag) -> some View {
        HStack(spacing: 12) {
            Text(String((brand?.rawValue ?? "?").prefix(1)))
                .font(.headline)
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(brand == .canon ? Color.red : Color.black, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(tag.text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tag.color)
                .frame(width: 76)
                .padding(.vertical, 3)
                .background(tag.color.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
        }
        .accessibilityElement(children: .combine)
    }
}

/// A camera card as one tile per shot (RAW+JPEG together). Opens on "Not imported"; pick, choose
/// JPEG / RAW / both and whether to also copy to iPhone Photos. Thumbnails only until Import.
/// The list itself lives in `CardSession`, so it is still there when the card is opened again.
struct CardImportView: View {
    typealias Shot = CardSession.Shot

    let source: CardSource
    /// Closes the whole import sheet once the batch has started (the strip on Media shows it).
    var onDone: () -> Void = {}
    @State private var session: CardSession?

    var body: some View {
        Group {
            if let session {
                CardGrid(session: session, source: source, onDone: onDone)
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
        .navigationTitle("\(source.camera) · Card")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            let session = self.session ?? CardSession.of(source)
            self.session = session
            open(session)
        }
        .onChange(of: source.link()) { _, link in
            // The camera came back after a drop: its old addresses are gone, list again.
            if !link.isEmpty, let session { open(session) }
        }
        .onDisappear {
            session?.close()
            if !MediaLibrary.shared.isImporting { source.release?() }
        }
    }

    private func open(_ session: CardSession) {
        session.open(source, known: Set(MediaLibrary.shared.shots.flatMap { $0.files.compactMap(\.cardKey) }))
    }
}

private struct CardGrid: View {
    typealias Show = CardSession.Show
    typealias Format = CardSession.Format
    typealias Shot = CardSession.Shot

    @Bindable var session: CardSession
    let source: CardSource
    let onDone: () -> Void
    private let library = MediaLibrary.shared
    @State private var viewing: CardFile?
    @State private var alsoToPhotos = false
    @State private var forVideo = false
    @State private var selection = Set<String>()

    private var shown: [Shot] {
        session.shots.filter { shot in
            guard session.store.isEmpty || shot.preview.storage == session.store, shot.has(session.format) else { return false }
            switch session.show {
            case .all: return true
            case .protected: return shot.protected
            case .notImported: return !session.isImported(shot)
            }
        }
    }

    var body: some View {
        // Worked out once per redraw: a card can hold thousands of shots.
        let list = shown
        let chosen = selection.isEmpty ? [] : session.shots.filter { selection.contains($0.id) }
        Group {
            if session.shots.isEmpty && session.fetching {
                ProgressView("Reading the card…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = session.error, session.shots.isEmpty {
                VStack {
                    ContentUnavailableView("Can't read the card", systemImage: "sdcard", description: Text(error))
                    Button("Retry") {
                        session.open(source, known: Set(library.shots.flatMap { $0.files.compactMap(\.cardKey) }))
                    }
                    .buttonStyle(.bordered).padding()
                }
            } else {
                grid(list)
                    .safeAreaInset(edge: .bottom) { bottomBar(chosen) }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(selection.count == list.count && !list.isEmpty ? "None" : "All loaded") {
                    if selection.count == list.count { selection = [] } else { selection = Set(list.map(\.id)) }
                }
                .disabled(list.isEmpty)
            }
        }
        .sheet(item: $viewing) { file in
            CardPreviewSheet(file: file, source: source, cached: session.cachedThumb(file))
        }
        .task(id: "\(session.show.rawValue)-\(session.shots.count)-\(session.fetching)") {
            if session.show == .protected && !session.fetching { await session.readProperties() }
        }
        .onChange(of: session.store) { _, _ in selection.removeAll() }
        .onChange(of: session.show) { _, _ in selection.removeAll() }
        .onChange(of: session.format) { _, _ in selection.removeAll() }
    }

    private func grid(_ list: [Shot]) -> some View {
        let last = list.last?.id
        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                options.padding(.horizontal)
                Picker("Show", selection: $session.show) {
                    Text("Not imported").tag(Show.notImported)
                    Text("🔒 \(session.shots.count(where: \.protected))").tag(Show.protected)
                    Text("All \(session.shots.count)").tag(Show.all)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                HStack {
                    Text(source.detail)
                    Spacer()
                    Text("\(selection.count) selected")
                }
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal)
                if list.isEmpty && !session.fetching {
                    Group {
                        if session.show == .protected {
                            ContentUnavailableView("No protected shots", systemImage: "lock",
                                                   description: Text("Lock the shots that matter with the camera's Protect key; they show here."))
                        } else {
                            ContentUnavailableView("No matching files", systemImage: "photo", description: Text("Try All, a different storage or load more files."))
                        }
                    }
                    .padding(.top, 30)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 3), spacing: 2) {
                    ForEach(list) { shot in
                        CardTile(session: session, shot: shot, isSelected: selection.contains(shot.id),
                                 isImported: session.isImported(shot), dimImported: session.show == .all,
                                 toggle: { if selection.remove(shot.id) == nil { selection.insert(shot.id) } },
                                 preview: { viewing = shot.preview })
                            .onAppear {
                                session.prefetch(after: shot.id, in: list)
                                if shot.id == last && session.error == nil { session.loadMore() }
                            }
                    }
                }
                if session.fetching {
                    ProgressView().frame(maxWidth: .infinity)
                } else if session.more {
                    Button("Load more") { session.loadMore() }
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                }
            }
            .padding(.top, 6)
            .padding(.bottom, 8)
        }
    }

    private func bottomBar(_ chosen: [Shot]) -> some View {
        let files = chosen.flatMap { $0.wanted(session.format) }
        // Shots of an earlier visit download only after the camera has listed them again.
        let checking = chosen.contains { !$0.confirmed }
        return VStack(spacing: 8) {
            Picker("Format", selection: $session.format) {
                ForEach(Format.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            if let all = PickRange.filled(selection, in: shown.map(\.id)) {
                Button { selection = all } label: {
                    Label("Select all \(all.count) from first to last", systemImage: "arrow.left.and.right.square")
                        .font(.subheadline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            HStack(spacing: 16) {
                Toggle("Also to Photos", isOn: $alsoToPhotos)
                Toggle("4K for video", isOn: $forVideo)
            }
            .font(.subheadline)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            Button {
                library.importCard(files, from: source, alsoToPhotos: alsoToPhotos, forVideo: forVideo)
                onDone()
            } label: {
                Text(library.isImporting ? "Import running…" : checking ? "Checking the card…"
                     : "Import \(chosen.count) shots · \(files.count) files")
                    .font(.body.weight(.semibold).monospacedDigit())
                    .frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.borderedProminent)
            .disabled(files.isEmpty || library.isImporting || checking)
            .accessibilityIdentifier("Import selected")
        }
        .padding(.horizontal)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .background(.bar)
    }

    private var storageLabels: [String] {
        Array(Set(session.shots.map { $0.preview.storage }.filter { !$0.isEmpty })).sorted()
    }

    @ViewBuilder private var options: some View {
        Text("Tap to select · Hold for preview").font(.caption).foregroundStyle(.secondary)
        let labels = storageLabels
        if !labels.isEmpty {
            Picker("Storage", selection: $session.store) {
                Text("All storage").tag("")
                ForEach(labels, id: \.self) { Text(CardFile.storageName($0)).tag($0) }
            }
            .pickerStyle(.menu)
        }
        let note = session.checking ? "Checking the card for changes…" : session.note
        if !note.isEmpty { Text(note).font(.caption).foregroundStyle(.secondary) }
        if session.show == .protected && session.shots.contains(where: { $0.files.contains { !$0.protectionKnown } }) {
            Text("Protection status unavailable for some files.").font(.caption)
        }
        if let error = session.error { Text(error).font(.caption).foregroundStyle(.orange) }
        if !session.retryFiles.isEmpty {
            Button("Retry \(session.retryFiles.count) pending files from loaded pages") {
                library.importCard(session.retryFiles, from: source, alsoToPhotos: alsoToPhotos)
                onDone()
            }.disabled(library.isImporting)
        }
    }
}

/// One shot of the card. It holds its own picture, so an arriving thumbnail redraws one tile and
/// not the grid.
private struct CardTile: View {
    let session: CardSession
    let shot: CardSession.Shot
    let isSelected: Bool
    let isImported: Bool
    let dimImported: Bool
    let toggle: () -> Void
    let preview: () -> Void
    @State private var image: UIImage?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        Color(.tertiarySystemFill)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image = image ?? session.cachedThumb(shot.preview) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else if failed {
                    Text(shot.stem).font(.caption2).lineLimit(1).minimumScaleFactor(0.6)
                } else {
                    Image(systemName: "photo").foregroundStyle(.tertiary)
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
            .overlay(alignment: .topLeading) {
                if shot.protected {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 18)
                        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
                        .padding(4)
                        .accessibilityLabel("Protected")
                }
            }
            .overlay(alignment: .topTrailing) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Color.accentColor)
                    .shadow(radius: 2)
                    .frame(width: 24, height: 24)
                    .padding(5)
            }
            .overlay(alignment: .bottomTrailing) {
                if isImported {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 17))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.green)
                        .padding(4)
                }
            }
            .opacity(isImported && dimImported ? 0.6 : 1)
            .contentShape(Rectangle())
            .onTapGesture(perform: toggle)
            .contextMenu {
                Button("Preview", systemImage: "eye", action: preview)
                if failed {
                    Button("Retry thumbnail", systemImage: "arrow.clockwise") { attempt += 1 }
                }
            }
            .task(id: "\(shot.preview.path)|\(shot.confirmed)|\(attempt)") {
                guard image == nil else { return }
                failed = false
                do {
                    image = try await session.thumb(shot.preview, confirmed: shot.confirmed)
                } catch {
                    if !Task.isCancelled && !(error is CancellationError) { failed = true }
                }
            }
            // The shared cache keeps it; thousands of tiles must not.
            .onDisappear { image = nil }
            .accessibilityElement()
            .accessibilityLabel("\(shot.stem), \(shot.badge)\(shot.protected ? ", protected" : "")")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// The shots this camera sent while connected (kept in memory for Live View's review). Pick the
/// ones to keep; only those are written into the Media library.
struct SessionShotsView: View {
    let slot: CameraSlot
    var onDone: () -> Void = {}
    private let library = MediaLibrary.shared
    @State private var selection = Set<CameraPhoto.ID>()
    @State private var saving = false

    private var photos: [CameraPhoto] { Array(slot.model.photos.reversed()) }
    private var camera: String { slot.model.mediaCameraName }

    var body: some View {
        Group {
            if photos.isEmpty {
                ContentUnavailableView("No new shots", systemImage: "camera",
                                       description: Text("Shots taken while this camera is connected show up here."))
            } else {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 3), spacing: 2) {
                        ForEach(photos) { photo in tile(photo) }
                    }
                    .padding(.top, 6)
                }
                .safeAreaInset(edge: .bottom) {
                    Button {
                        save()
                    } label: {
                        Text(saving ? "Saving…" : "Save \(selection.count) to Media")
                            .font(.body.weight(.semibold).monospacedDigit())
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selection.isEmpty || saving)
                    .padding()
                    .background(.bar)
                }
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(slot.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(selection.count == photos.count && !photos.isEmpty ? "None" : "All") {
                    if selection.count == photos.count { selection = [] } else { selection = Set(photos.map(\.id)) }
                }
                .disabled(photos.isEmpty)
            }
        }
    }

    private func tile(_ photo: CameraPhoto) -> some View {
        let isSelected = selection.contains(photo.id)
        let saved = library.contains(camera: camera, name: photo.name)
        return Color(.tertiarySystemFill)
            .aspectRatio(1, contentMode: .fit)
            .overlay { Image(uiImage: photo.image).resizable().scaledToFill() }
            .clipped()
            .overlay(alignment: .topTrailing) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Color.accentColor)
                    .shadow(radius: 2)
                    .frame(width: 24, height: 24)
                    .padding(5)
            }
            .overlay(alignment: .bottomTrailing) {
                if saved {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 17))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.green)
                        .padding(4)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if isSelected { selection.remove(photo.id) } else { selection.insert(photo.id) }
            }
            .accessibilityElement()
            .accessibilityLabel(photo.name + (saved ? ", in Media" : ""))
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func save() {
        let chosen = photos.filter { selection.contains($0.id) }
        saving = true
        Task {
            for photo in chosen {
                _ = try? await library.add(data: photo.data, name: photo.name, camera: camera, source: .camera)
            }
            saving = false
            selection = []
            onDone()
        }
    }
}

private struct CardPreviewSheet: View {
    let file: CardFile
    let source: CardSource
    let cached: UIImage?
    @Environment(\.dismiss) private var close
    @State private var image: UIImage?
    @State private var loading = true
    @State private var note = ""
    var body: some View {
        NavigationStack {
            VStack {
                if let photo = image ?? cached {
                    Image(uiImage: photo).resizable().scaledToFit()
                }
                if loading { ProgressView() }
                Text(file.storageName + " · " + file.name).font(.caption)
                if let bytes = file.bytes {
                    Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)).font(.caption)
                }
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
            .navigationTitle("Preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { close() } }
            .task {
                defer { loading = false }
                if let preview = source.preview, let data = try? await preview(file),
                   let full = UIImage(data: data) {
                    image = full
                    return
                }
                if cached == nil, !Task.isCancelled, let small = try? await source.thumbnail(file) {
                    image = UIImage(data: small)
                }
                note = image == nil && cached == nil ? "Preview unavailable" : "Thumbnail only"
            }
        }
    }
}
