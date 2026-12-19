import SwiftUI

/// Last shot next to the shutter, like the Camera app; tap to review.
struct LastShotButton: View {
    @Environment(CameraModel.self) private var camera
    var size: CGFloat = 52
    // `-demoReview` opens the review straight away (screenshots).
    @State private var showReview = UserDefaults.standard.bool(forKey: "demoReview")

    var body: some View {
        Button {
            showReview = true
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(.tertiarySystemFill))
                if let last = camera.photos.last {
                    Image(uiImage: last.image)
                        .resizable()
                        .scaledToFill()
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                        .id(last.id)
                } else {
                    Image(systemName: "photo.on.rectangle")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.15)))
            .animation(.snappy, value: camera.photos.last?.id)
        }
        .buttonStyle(.plain)
        .disabled(camera.photos.isEmpty && !(camera.canBrowseCard))
        .accessibilityLabel(camera.photos.isEmpty ? "Photos on the camera" : "Review the last photo")
        .sheet(isPresented: $showReview) { PhotoReviewSheet() }
    }
}

/// Review: the photo large (pinch or double-tap to zoom), its histogram, save / share,
/// a strip of this session's shots and, on Canon, the newest files on the card.
struct PhotoReviewSheet: View {
    @Environment(CameraModel.self) private var camera
    @Environment(\.dismiss) private var dismiss
    @State private var selected: CameraPhoto.ID?
    @State private var source = Source.session
    @State private var histogram: FocusAnalyzer.Histogram?
    @State private var saveState: String?

    enum Source: String, CaseIterable { case session = "Last shot", grid = "Recent 60", card = "On the card" }

    private var current: CameraPhoto? {
        camera.photos.first { $0.id == selected } ?? camera.photos.last
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Picker("Source", selection: $source) {
                    ForEach(Source.allCases.filter { $0 != .card || camera.canBrowseCard }, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                if source == .grid {
                    SessionGrid(photos: camera.photos) { photo in
                        selected = photo.id
                        source = .session
                    }
                } else if source == .card {
                    CardBrowser { photo in
                        selected = photo.id
                        source = .session
                    }
                } else if let photo = current {
                    ZoomableImage(image: photo.image)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if let histogram {
                        HistogramView(histogram: histogram)
                            .frame(height: 64)
                            .padding(.horizontal)
                    }
                    strip
                } else {
                    ContentUnavailableView("No photos yet", systemImage: "camera",
                                           description: Text(camera.shotHint ?? "Shots taken from Live View show up here."))
                }
            }
            .padding(.vertical, 8)
            .background(Color(.systemGroupedBackground))
            .navigationTitle(source == .card ? "Card" : (source == .grid ? "\(camera.photos.count) photos" : (current?.name ?? "Photos")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                if source == .session, let photo = current {
                    ToolbarItemGroup(placement: .primaryAction) {
                        ShareLink(item: Image(uiImage: photo.image), preview: SharePreview(photo.name, image: Image(uiImage: photo.image)))
                        Button {
                            Task {
                                let ok = await CameraModel.saveToPhotos(photo.data)
                                saveState = ok ? "Saved to Photos" : "Allow Photos access in Settings › Geopix"
                            }
                        } label: {
                            Label("Save to Photos", systemImage: "square.and.arrow.down")
                        }
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if let saveState {
                    Text(saveState)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.bottom, 90)
                        .task {
                            try? await Task.sleep(for: .seconds(2))
                            self.saveState = nil
                        }
                }
            }
            .task(id: current?.id) { await analyze() }
        }
    }

    private var strip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(camera.photos) { photo in
                        Image(uiImage: photo.image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(photo.id == current?.id ? Color.accentColor : .clear, lineWidth: 3))
                            .onTapGesture { selected = photo.id }
                            .accessibilityLabel(photo.name)
                            .accessibilityAddTraits(photo.id == current?.id ? [.isButton, .isSelected] : .isButton)
                            .id(photo.id)
                    }
                }
                .padding(.horizontal)
            }
            .frame(height: 60)
            .onAppear { proxy.scrollTo(current?.id, anchor: .trailing) }
        }
    }

    private func analyze() async {
        guard let cg = current?.image.cgImage else { histogram = nil; return }
        var options = FocusAnalyzer.Options()
        options.peaking = false
        let result = await Task.detached { FocusAnalyzer.analyze(cg, options: options) }.value
        histogram = result?.histogram
    }
}

/// The shots pulled from the camera this session (up to 60), newest first; tap one to open it.
private struct SessionGrid: View {
    @Environment(CameraModel.self) private var camera
    let photos: [CameraPhoto]
    let onOpen: (CameraPhoto) -> Void

    var body: some View {
        if photos.isEmpty {
            ContentUnavailableView("No photos yet", systemImage: "camera",
                                   description: Text(camera.shotHint ?? "Shots taken from Live View show up here."))
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 4)], spacing: 4) {
                    ForEach(photos.reversed()) { photo in
                        Image(uiImage: photo.image)
                            .resizable()
                            .scaledToFill()
                            .frame(minWidth: 0, maxWidth: .infinity)
                            .aspectRatio(1, contentMode: .fit)
                            .clipped()
                            .contentShape(Rectangle())
                            .onTapGesture { onOpen(photo) }
                            .accessibilityLabel(photo.name)
                            .accessibilityAddTraits(.isButton)
                    }
                }
                .padding(.horizontal, 4)
            }
        }
    }
}

/// Pinch to zoom, drag to pan when zoomed, double-tap to toggle 1× / 3×.
private struct ZoomableImage: View {
    let image: UIImage
    @State private var scale: CGFloat = 1
    @State private var base: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .scaleEffect(scale)
                .offset(offset)
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
                .contentShape(Rectangle())
                .gesture(
                    MagnifyGesture()
                        .onChanged { scale = min(max(base * $0.magnification, 1), 6) }
                        .onEnded { _ in
                            base = scale
                            if scale <= 1 { reset() }
                        }
                        .simultaneously(with: DragGesture()
                            .onChanged { v in
                                guard scale > 1 else { return }
                                offset = CGSize(width: lastOffset.width + v.translation.width,
                                                height: lastOffset.height + v.translation.height)
                            }
                            .onEnded { _ in lastOffset = offset })
                )
                .onTapGesture(count: 2) {
                    withAnimation(.snappy) {
                        if scale > 1 { reset() } else { scale = 3; base = 3 }
                    }
                }
                .onChange(of: image) { _, _ in reset() }
        }
        .accessibilityElement()
        .accessibilityLabel("Photo")
        .accessibilityAddTraits(.isImage)
    }

    private func reset() {
        scale = 1; base = 1; offset = .zero; lastOffset = .zero
    }
}

/// Newest files on a Canon card as thumbnails; tapping one downloads its display JPEG into the session.
private struct CardBrowser: View {
    @Environment(CameraModel.self) private var camera
    let onOpen: (CameraPhoto) -> Void
    @State private var files: [CardFile] = []
    @State private var thumbs: [String: UIImage] = [:]
    @State private var loading = true
    @State private var error: String?
    @State private var opening: String?

    var body: some View {
        Group {
            if loading {
                ProgressView("Reading the card…").frame(maxHeight: .infinity)
            } else if let error {
                ContentUnavailableView("Can't read the card", systemImage: "sdcard", description: Text(error))
            } else if files.isEmpty {
                ContentUnavailableView("No photos on the card", systemImage: "sdcard")
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 4)], spacing: 4) {
                        ForEach(files) { file in
                            cell(file)
                        }
                    }
                    .padding(.horizontal, 4)
                }
            }
        }
        .task { await load() }
    }

    private func cell(_ file: CardFile) -> some View {
        ZStack {
            Color(.tertiarySystemFill)
            if let thumb = thumbs[file.path] {
                Image(uiImage: thumb).resizable().scaledToFill()
            } else {
                ProgressView()
            }
            if opening == file.path {
                Color.black.opacity(0.35)
                ProgressView().tint(.white)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipped()
        .overlay(alignment: .bottomTrailing) {
            if file.isRaw {
                Text("RAW").font(.caption2.weight(.bold)).padding(3)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4)).foregroundStyle(.white).padding(4)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { open(file) }
        .task { await thumb(file) }
        .accessibilityLabel(file.name)
        .accessibilityAddTraits(.isButton)
    }

    private func load() async {
        do {
            files = try await camera.listCard(limit: 60)
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }

    private func thumb(_ file: CardFile) async {
        guard thumbs[file.path] == nil,
              let data = try? await camera.cardImage(file, thumbnail: true), let image = UIImage(data: data) else { return }
        thumbs[file.path] = image
    }

    private func open(_ file: CardFile) {
        guard opening == nil else { return }
        opening = file.path
        Task {
            defer { opening = nil }
            guard let data = try? await camera.cardImage(file, thumbnail: false) else { return }
            camera.received(photo: data, name: file.name)
            if let photo = camera.photos.last { onOpen(photo) }
        }
    }
}
