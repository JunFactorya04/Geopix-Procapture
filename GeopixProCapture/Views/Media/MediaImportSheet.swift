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
                                        Label("Sony Remote · Slot \(number)", systemImage: "sdcard")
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
                    Text("Sony Remote checks support before reading a slot. If unavailable, try Standard PTP or use USB transfer mode. Remote: the cable is in Remote Shooting mode for Live View; set the camera's USB mode to MTP to read its card. Thumbnails are for browsing; only what you pick is saved.")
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
                    PhotosPicker(selection: $picked, maxSelectionCount: 200, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current, photoLibrary: .shared()) {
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
struct CardImportView: View {
    enum Show: String, CaseIterable { case notImported = "Not imported", protected = "Protected", all = "All" }
    enum Format: String, CaseIterable { case jpeg = "JPEG", raw = "RAW", both = "RAW + JPEG", all = "All" }

    struct CardShot: Identifiable {
        let stem: String
        var files: [CardFile]
        var id: String { files[0].group }
        var badge: String {
            let exts = files.map { ($0.name as NSString).pathExtension.uppercased() }
            return exts.sorted { MediaFile.rawExtensions.contains($0) && !MediaFile.rawExtensions.contains($1) }
                .map { $0 == "JPEG" ? "JPG" : $0 }.joined(separator: "+")
        }
        /// Locked on the camera (any of its files).
        var protected: Bool { files.contains(where: \.protected) }
        /// Thumbnail source: the JPEG when there is one (CCAPI thumbnails work for both).
        var preview: CardFile { files.first { !$0.isRaw } ?? files[0] }
    }

    let source: CardSource
    /// Closes the whole import sheet once the batch has started (the strip on Media shows it).
    var onDone: () -> Void = {}
    private let library = MediaLibrary.shared
    @State private var shots: [CardShot] = []
    @State private var thumbs: [String: UIImage] = [:]
    @State private var viewing: CardFile?
    @State private var cursor: CardPages?
    @State private var store = ""
    @State private var more = true
    @State private var fetchingPage = false
    @State private var pageRequest = 0
    @State private var importedPaths = Set<String>()
    @State private var note = ""
    @State private var loading = true
    @State private var failedThumbs = Set<String>()
    @State private var error: String?
    @State private var show = Show(rawValue: UserDefaults.standard.string(forKey: "demoCardShow") ?? "") ?? .notImported
    @State private var format = Format.both
    @State private var alsoToPhotos = false
    @State private var selection = Set<String>()

    private func wanted(_ shot: CardShot) -> [CardFile] {
        shot.files.filter { file in
            switch format {
            case .jpeg: return file.isJPEG
            case .raw: return file.isRaw
            case .both: return file.isRaw || file.isJPEG
            case .all: return true
            }
        }
    }

    private func imported(_ shot: CardShot) -> Bool {
        let files = wanted(shot)
        return !files.isEmpty && files.allSatisfy { importedPaths.contains($0.path) }
    }

    private var shown: [CardShot] {
        let visible = shots.filter { (store.isEmpty || $0.preview.storage == store) && !wanted($0).isEmpty }
        switch show {
        case .all: return visible
        case .protected: return visible.filter { $0.protected && !wanted($0).isEmpty }
        case .notImported: return visible.filter { !imported($0) && !wanted($0).isEmpty }
        }
    }

    private var chosenFiles: [CardFile] {
        shots.filter { selection.contains($0.id) }.flatMap(wanted)
    }

    var body: some View {
        Group {
            if loading {
                ProgressView("Reading the card…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error, shots.isEmpty {
                VStack {
                    ContentUnavailableView("Can't read the card", systemImage: "sdcard", description: Text(error))
                    Button("Retry") { cursor = nil; loading = true; pageRequest += 1 }
                        .buttonStyle(.bordered).padding()
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        options.padding(.horizontal)
                        Picker("Show", selection: $show) {
                            Text("Not imported").tag(Show.notImported)
                            Text("🔒 \(shots.filter(\.protected).count)").tag(Show.protected)
                            Text("All \(shots.count)").tag(Show.all)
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
                        if shown.isEmpty {
                            Group {
                            if show == .protected {
                                ContentUnavailableView("No protected shots", systemImage: "lock",
                                                       description: Text("Lock the shots that matter with the camera's Protect key; they show here."))
                            } else {
                                ContentUnavailableView("No matching files", systemImage: "photo", description: Text("Try All, a different storage or load more files."))
                            }
                            }
                            .padding(.top, 30)
                        }
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 3), spacing: 2) {
                            ForEach(shown) { shot in tile(shot) }
                        }
                        if fetchingPage { ProgressView().frame(maxWidth: .infinity) }
                        else if more {
                            Button("Load more") { pageRequest += 1 }
                                .frame(maxWidth: .infinity).padding(.vertical, 12)
                        }
                    }
                    .padding(.top, 6)
                    .padding(.bottom, 8)
                }
                .safeAreaInset(edge: .bottom) { bottomBar }
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("\(source.camera) · Card")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(selection.count == shown.count && !shown.isEmpty ? "None" : "All loaded") {
                    if selection.count == shown.count { selection = [] } else { selection = Set(shown.map(\.id)) }
                }
                .disabled(shown.isEmpty)
            }
        }
        .sheet(item: $viewing) { file in
            CardPreviewSheet(file: file, source: source, cached: thumbs[file.path])
        }
        .task(id: pageRequest) { await load() }
        .task(id: "\(show.rawValue)-\(shots.count)-\(pageRequest)-\(fetchingPage)") {
            if show == .protected && !fetchingPage { await readProperties() }
        }
        .onChange(of: store) { _, _ in selection.removeAll() }
        .onChange(of: show) { _, _ in selection.removeAll() }
        .onChange(of: format) { _, _ in selection.removeAll() }
        .onDisappear { if !library.isImporting { source.release?() } }
    }

    private func tile(_ shot: CardShot) -> some View {
        let isSelected = selection.contains(shot.id)
        return Color(.tertiarySystemFill)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image = thumbs[shot.preview.path] {
                    Image(uiImage: image).resizable().scaledToFill()
                } else if failedThumbs.contains(shot.preview.path) {
                    Text(shot.stem).font(.caption2).lineLimit(1).minimumScaleFactor(0.6)
                } else {
                    ProgressView()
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
                if imported(shot) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 17))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.green)
                        .padding(4)
                }
            }
            .opacity(imported(shot) && show == .all ? 0.6 : 1)
            .contentShape(Rectangle())
            .onTapGesture {
                if isSelected { selection.remove(shot.id) } else { selection.insert(shot.id) }
            }
            .contextMenu {
                Button("Preview", systemImage: "eye") { viewing = shot.preview }
                if failedThumbs.contains(shot.preview.path) {
                    Button("Retry thumbnail", systemImage: "arrow.clockwise") {
                        Task { await thumb(shot.preview) }
                    }
                }
            }
            .task(id: shot.preview.path) { await thumb(shot.preview) }
            .onAppear {
                if more && !fetchingPage && error == nil && shown.last?.id == shot.id {
                    pageRequest += 1
                }
            }
            .onDisappear { for file in shot.files { thumbs[file.path] = nil } }
            .accessibilityElement()
            .accessibilityLabel("\(shot.stem), \(shot.badge)\(shot.protected ? ", protected" : "")")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            Picker("Format", selection: $format) {
                ForEach(Format.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            Toggle("Also save to iPhone Photos", isOn: $alsoToPhotos)
                .font(.subheadline)
            Button {
                library.importCard(chosenFiles, from: source, alsoToPhotos: alsoToPhotos)
                onDone()
            } label: {
                Text(library.isImporting ? "Import running…" : "Import \(selection.count) shots · \(chosenFiles.count) files")
                    .font(.body.weight(.semibold).monospacedDigit())
                    .frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.borderedProminent)
            .disabled(chosenFiles.isEmpty || library.isImporting || fetchingPage)
            .accessibilityIdentifier("Import selected")
        }
        .padding(.horizontal)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .background(.bar)
    }

    private var storageLabels: [String] {
        Array(Set(shots.map { $0.preview.storage }.filter { !$0.isEmpty })).sorted()
    }

    @ViewBuilder private var options: some View {
        Text("Tap to select · Hold for preview").font(.caption).foregroundStyle(.secondary)
        if !storageLabels.isEmpty {
            Picker("Storage", selection: $store) {
                Text("All storage").tag("")
                ForEach(storageLabels, id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.menu)
        }
        if !note.isEmpty { Text(note).font(.caption).foregroundStyle(.secondary) }
        if show == .protected && shots.contains(where: { $0.files.contains { !$0.protectionKnown } }) {
            Text("Protection status unavailable for some files.").font(.caption)
        }
        if let error { Text(error).font(.caption).foregroundStyle(.orange) }
        if pendingCount > 0 {
            Button("Retry \(pendingCount) pending files from loaded pages") {
                library.importCard(retryFiles, from: source, alsoToPhotos: alsoToPhotos)
                onDone()
            }.disabled(library.isImporting)
        }
    }

    private var retryFiles: [CardFile] {
        let pending = source.pending
        guard !pending.isEmpty else { return [] }
        return shots.flatMap(\.files).filter { pending.contains(source.key($0)) }
    }
    private var pendingCount: Int { retryFiles.count }

    private func load() async {
        guard !fetchingPage, more else { return }
        fetchingPage = true
        defer { fetchingPage = false; loading = false }
        let pages = cursor ?? source.pages()
        cursor = pages
        error = nil
        do {
            let batch = try await pages.next()
            try Task.checkCancellation()
            more = batch.more
            note = batch.note
            var next = shots
            var index = Dictionary(uniqueKeysWithValues: next.enumerated().map { ($1.id, $0) })
            let known = Set(library.shots.flatMap { $0.files.compactMap(\.cardKey) })
            for file in batch.files {
                if file.versioned && known.contains(source.key(file)) { importedPaths.insert(file.path) }
                if let i = index[file.group] {
                    if !next[i].files.contains(where: { $0.path == file.path }) { next[i].files.append(file) }
                } else {
                    index[file.group] = next.count
                    next.append(CardShot(stem: file.stem, files: [file]))
                }
            }
            shots = next
            CameraLog.add("Card grid: \(shots.count) shots, \(batch.files.count) new files")
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
            CameraLog.add("Card browser: \(error.localizedDescription)")
        }
    }

    private func readProperties() async {
        guard let properties = source.properties else { return }
        var unknown = 0
        for i in shots.indices {
            for j in shots[i].files.indices where !shots[i].files[j].protectionKnown {
                guard !Task.isCancelled, unknown < 3 else { return }
                let original = shots[i].files[j]
                if let item = try? await properties(original), item.protectionKnown {
                    shots[i].files[j] = item
                } else { unknown += 1 }
            }
        }
    }

    private func thumb(_ file: CardFile) async {
        guard thumbs[file.path] == nil else { return }
        failedThumbs.remove(file.path)
        let key = source.key(file)
        if file.versioned, let data = await CardCache.shared.image(key), let hit = UIImage(data: data) {
            thumbs[file.path] = hit
            return
        }
        do {
            try Task.checkCancellation()
            let data = try await source.thumbnail(file)
            try Task.checkCancellation()
            guard let image = UIImage(data: data) else { throw URLError(.cannotDecodeContentData) }
            thumbs[file.path] = image
            if file.versioned { await CardCache.shared.store(data, key: key) }
        } catch {
            if !Task.isCancelled { failedThumbs.insert(file.path) }
        }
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
                Text(file.storage + " · " + file.name).font(.caption)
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
