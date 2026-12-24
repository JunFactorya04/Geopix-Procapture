import SwiftUI

/// Last shot next to the shutter, like the Camera app; tap to review.
struct LastShotButton: View {
    @Environment(CameraModel.self) private var camera
    var size: CGFloat = 52
    /// Orientation of the screen the button sits on, restored when the review closes.
    var hostOrientation: UIInterfaceOrientationMask = .portrait
    // `-demoReview` opens the review straight away (screenshots).
    @State private var showReview = UserDefaults.standard.bool(forKey: "demoReview")

    var body: some View {
        Button {
            OrientationLock.reviewOpen = true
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
        .fullScreenCover(isPresented: $showReview) { PhotoReviewSheet(restoreOrientation: hostOrientation) }
    }
}

/// Review: the photo large (pinch or double-tap to zoom, tap for full frame), its histogram, save /
/// share, a strip of this session's shots and, on Canon, the newest files on the card. Two focus
/// checks sit on the photo: the AF point the camera recorded (Sony MakerNote) and the sharp area
/// worked out from the picture itself. Portrait puts the photo on top; landscape puts it on the left
/// with the histogram and strip beside it, so the photo keeps the full height.
struct PhotoReviewSheet: View {
    @Environment(CameraModel.self) private var camera
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSize
    /// Orientation to go back to on close (the full-screen monitor is landscape).
    var restoreOrientation: UIInterfaceOrientationMask = .portrait
    @State private var selected: CameraPhoto.ID?
    @State private var source = Source.session
    @State private var histogram: FocusAnalyzer.Histogram?
    @State private var toast: String?
    /// Full frame: only the photo, on black, edge to edge.
    @State private var fullFrame = UserDefaults.standard.bool(forKey: "demoReviewFullFrame")
    @State private var showPoint = UserDefaults.standard.bool(forKey: "demoReviewFocus")
    @State private var showArea = UserDefaults.standard.bool(forKey: "demoReviewFocus")
    @State private var focusPoint: FocusPoint?
    @State private var area: FocusAnalyzer.FocusArea?
    @State private var areaFor: CameraPhoto.ID?
    @State private var areaBusy = false

    enum Source: String, CaseIterable { case session = "Last shot", grid = "Recent 60", card = "On the card" }

    private struct AreaJob: Hashable { let id: CameraPhoto.ID?; let on: Bool }

    private var current: CameraPhoto? {
        camera.photos.first { $0.id == selected } ?? camera.photos.last
    }

    private var landscape: Bool { verticalSize == .compact }

    /// Orientations the review allows. Opened from the landscape monitor it stays landscape: that
    /// screen is turned by the app, often with the phone's rotation lock on, so allowing portrait
    /// here made iOS snap the review back to portrait. From a portrait screen the phone may be turned
    /// either way, so landscape shots can fill the screen sideways.
    static func reviewMask(host: UIInterfaceOrientationMask, demoLandscape: Bool = false) -> UIInterfaceOrientationMask {
        if demoLandscape || host == .landscape || host == .landscapeLeft || host == .landscapeRight { return .landscape }
        return .allButUpsideDown
    }

    var body: some View {
        NavigationStack {
            Group {
                if fullFrame, source == .session, let photo = current {
                    viewer(photo)
                        .background(Color.black)
                        .ignoresSafeArea()
                } else if landscape {
                    landscapeLayout
                } else {
                    portraitLayout
                }
            }
            .background(fullFrame ? Color.black : Color(.systemGroupedBackground))
            .navigationTitle(source == .card ? "Card" : (source == .grid ? "\(camera.photos.count) photos" : (current?.name ?? "Photos")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(fullFrame ? .hidden : .visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                if source == .session, let photo = current {
                    ToolbarItemGroup(placement: .primaryAction) {
                        ShareLink(item: Image(uiImage: photo.image), preview: SharePreview(photo.name, image: Image(uiImage: photo.image)))
                        Button {
                            Task {
                                let ok = await CameraModel.saveToPhotos(photo.data)
                                toast = ok ? "Saved to Photos" : "Allow Photos access in Settings › Geopix"
                            }
                        } label: {
                            Label("Save to Photos", systemImage: "square.and.arrow.down")
                        }
                    }
                }
            }
            .overlay(alignment: .top) {
                if let toast {
                    Text(toast)
                        .font(.subheadline.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .padding(.top, 12)
                        .padding(.horizontal, 24)
                        .task(id: toast) {
                            try? await Task.sleep(for: .seconds(3))
                            self.toast = nil
                        }
                }
            }
            .task(id: current?.id) { await analyze() }
            .task(id: AreaJob(id: current?.id, on: showArea)) { await computeArea() }
        }
        .statusBarHidden(fullFrame)
        .onAppear {
            // See reviewMask: stays landscape from the monitor, free from portrait screens.
            OrientationLock.reviewOpen = true
            // `-demoReviewLandscape` turns the screen sideways for the landscape screenshot.
            OrientationLock.set(Self.reviewMask(host: restoreOrientation,
                                                demoLandscape: UserDefaults.standard.bool(forKey: "demoReviewLandscape")))
        }
        .onDisappear {
            OrientationLock.reviewOpen = false
            OrientationLock.set(restoreOrientation)
        }
    }

    // MARK: Layouts

    private var sourcePicker: some View {
        Picker("Source", selection: $source) {
            ForEach(Source.allCases.filter { $0 != .card || camera.canBrowseCard }, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
    }

    @ViewBuilder private var otherSource: some View {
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
        } else {
            ContentUnavailableView("No photos yet", systemImage: "camera",
                                   description: Text(camera.shotHint ?? "Shots taken from Live View show up here."))
        }
    }

    private var portraitLayout: some View {
        VStack(spacing: 12) {
            sourcePicker.padding(.horizontal)
            if source == .session, let photo = current {
                viewer(photo)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let histogram {
                    HistogramView(histogram: histogram)
                        .frame(height: 64)
                        .padding(.horizontal)
                }
                strip(thumb: 56)
            } else {
                otherSource
            }
        }
        .padding(.vertical, 8)
    }

    /// Photo on the left at full height; picker, histogram and strip in a column on the right.
    @ViewBuilder private var landscapeLayout: some View {
        if source == .session, let photo = current {
            HStack(spacing: 10) {
                viewer(photo)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                VStack(spacing: 10) {
                    sourcePicker
                    if let histogram {
                        HistogramView(histogram: histogram)
                            .frame(height: 56)
                    }
                    Spacer(minLength: 0)
                    strip(thumb: 48, padded: false)
                }
                .frame(width: 280)
                .padding(.vertical, 6)
            }
            .padding(.horizontal, 8)
        } else {
            VStack(spacing: 8) {
                sourcePicker.padding(.horizontal)
                otherSource
            }
            .padding(.vertical, 6)
        }
    }

    // MARK: Photo + focus checks

    private func viewer(_ photo: CameraPhoto) -> some View {
        ZoomableImage(image: photo.image, onSingleTap: {
            withAnimation(.snappy) { fullFrame.toggle() }
        }) { scale in
            if showArea, areaFor == photo.id, let overlay = area?.overlay {
                Image(decorative: overlay, scale: 1)
                    .resizable()
                    .interpolation(.medium)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            if showPoint, let focusPoint {
                FocusPointMark(point: focusPoint, zoom: scale)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) {
            ReviewTools(showPoint: Binding(get: { showPoint }, set: { setShowPoint($0) }),
                        showArea: $showArea, areaBusy: areaBusy, fullFrame: $fullFrame)
                .padding(.horizontal, 10)
                .padding(.bottom, fullFrame ? 20 : 8)
        }
    }

    private func setShowPoint(_ on: Bool) {
        if on && focusPoint == nil {
            toast = "This file has no AF point. Sony writes it in its JPEGs; some 2M copies sent over Wi-Fi leave it out."
            showPoint = false
            return
        }
        showPoint = on
    }

    private func strip(thumb: CGFloat, padded: Bool = true) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(camera.photos) { photo in
                        Image(uiImage: photo.image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: thumb, height: thumb)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(photo.id == current?.id ? Color.accentColor : .clear, lineWidth: 3))
                            .onTapGesture { selected = photo.id }
                            .accessibilityLabel(photo.name)
                            .accessibilityAddTraits(photo.id == current?.id ? [.isButton, .isSelected] : .isButton)
                            .id(photo.id)
                    }
                }
                .padding(.horizontal, padded ? 16 : 0)
            }
            .frame(height: thumb + 4)
            .onAppear { proxy.scrollTo(current?.id, anchor: .trailing) }
        }
    }

    private func analyze() async {
        guard let photo = current else { histogram = nil; focusPoint = nil; return }
        focusPoint = FocusMetadata.focusPoint(in: photo.data)
        if focusPoint == nil, UserDefaults.standard.bool(forKey: "demoReviewFocus") {
            // Screenshots: demo shots carry no MakerNote, so put the frame where the demo scene is sharp.
            focusPoint = FocusPoint(rect: CGRect(x: 0.45, y: 0.42, width: 0.1, height: 0.15), hasFrameSize: false)
        }
        if showPoint && focusPoint == nil { showPoint = false }
        let image = photo.image
        var options = FocusAnalyzer.Options()
        options.peaking = false
        let result = await Task.detached {
            image.uprightCGImage(longestSide: 800).flatMap { FocusAnalyzer.analyze($0, options: options) }
        }.value
        guard !Task.isCancelled else { return }
        histogram = result?.histogram
    }

    private func computeArea() async {
        guard showArea, let photo = current, areaFor != photo.id else { return }
        areaBusy = true
        defer { areaBusy = false }
        let image = photo.image
        let result = await Task.detached(priority: .userInitiated) {
            image.uprightCGImage(longestSide: 1536).flatMap { FocusAnalyzer.focusArea($0) }
        }.value
        guard !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.2)) {
            area = result
            areaFor = photo.id
        }
        if let result, result.fraction < 0.002 {
            toast = "No sharp area found: the whole photo looks soft."
        }
    }
}

/// The two focus checks and the full-frame key, floating on the photo.
private struct ReviewTools: View {
    @Binding var showPoint: Bool
    @Binding var showArea: Bool
    let areaBusy: Bool
    @Binding var fullFrame: Bool

    var body: some View {
        HStack(spacing: 8) {
            chip("AF point", symbol: "viewfinder", on: showPoint) { showPoint.toggle() }
                .accessibilityHint("Shows where the camera focused, from the photo's metadata")
            chip("Sharp area", symbol: "square.dashed", on: showArea, busy: areaBusy) { showArea.toggle() }
                .accessibilityHint("Paints the parts of the photo that are in focus")
            Spacer(minLength: 0)
            Button {
                withAnimation(.snappy) { fullFrame.toggle() }
            } label: {
                Image(systemName: fullFrame ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 38, height: 38)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(fullFrame ? "Exit full frame" : "Full frame")
        }
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
    }

    private func chip(_ title: String, symbol: String, on: Bool, busy: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                ZStack {
                    Image(systemName: symbol).opacity(busy ? 0 : 1)
                    if busy { ProgressView().controlSize(.small).tint(on ? .black : .white) }
                }
                .frame(width: 18, height: 18)
                Text(title)
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(on ? Color.black : Color.white)
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background {
                if on { Capsule().fill(Color.green) } else { Capsule().fill(.ultraThinMaterial) }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }
}

/// The camera's AF frame on the photo: a square like the one in the camera's playback, line width kept
/// constant on screen whatever the zoom.
private struct FocusPointMark: View {
    let point: FocusPoint
    let zoom: CGFloat

    var body: some View {
        GeometryReader { geo in
            let minSide = 22 / max(zoom, 1)
            let w = max(point.rect.width * geo.size.width, minSide)
            let h = max(point.rect.height * geo.size.height, minSide)
            let cx = point.center.x * geo.size.width, cy = point.center.y * geo.size.height
            let line = 2 / max(zoom, 1)
            ZStack {
                Rectangle().stroke(Color.black.opacity(0.6), lineWidth: line * 2.5)
                Rectangle().stroke(Color.green, lineWidth: line)
            }
            .frame(width: w, height: h)
            .position(x: cx, y: cy)
        }
        .accessibilityHidden(true)
    }
}

extension UIImage {
    /// The picture as shown (EXIF orientation applied), scaled so its longest side is at most `longestSide` px.
    func uprightCGImage(longestSide: CGFloat) -> CGImage? {
        let pixels = CGSize(width: size.width * scale, height: size.height * scale)
        let f = min(1, longestSide / max(pixels.width, pixels.height, 1))
        let target = CGSize(width: max(1, (pixels.width * f).rounded()), height: max(1, (pixels.height * f).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: target))
        }.cgImage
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

/// Pinch to zoom, drag to pan when zoomed, double-tap to zoom 3× on the spot tapped (again for 1×).
/// `overlay` is drawn over the photo in the photo's own frame, so it zooms and pans with it; it gets
/// the zoom factor to keep line widths steady.
struct ZoomableImage<Overlay: View>: View {
    let image: UIImage
    var onSingleTap: (() -> Void)?
    @ViewBuilder var overlay: (CGFloat) -> Overlay
    @State private var scale: CGFloat = 1
    @State private var base: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    init(image: UIImage, onSingleTap: (() -> Void)? = nil, @ViewBuilder overlay: @escaping (CGFloat) -> Overlay) {
        self.image = image
        self.onSingleTap = onSingleTap
        self.overlay = overlay
    }

    var body: some View {
        GeometryReader { geo in
            let fit = fitted(in: geo.size)
            ZStack {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                overlay(scale)
            }
            .frame(width: fit.width, height: fit.height)
            .scaleEffect(scale)
            .offset(offset)
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .contentShape(Rectangle())
            .gesture(
                MagnifyGesture()
                    .onChanged { scale = min(max(base * $0.magnification, 1), 8) }
                    .onEnded { _ in
                        base = scale
                        if scale <= 1 { reset() } else { clamp(fit, geo.size, animated: true) }
                    }
                    .simultaneously(with: DragGesture()
                        .onChanged { v in
                            guard scale > 1 else { return }
                            offset = CGSize(width: lastOffset.width + v.translation.width,
                                            height: lastOffset.height + v.translation.height)
                        }
                        .onEnded { _ in clamp(fit, geo.size, animated: true) })
            )
            .onTapGesture(count: 2, coordinateSpace: .local) { location in
                withAnimation(.snappy) {
                    if scale > 1 {
                        reset()
                    } else {
                        // Bring the tapped spot to the middle at 3×.
                        scale = 3; base = 3
                        offset = CGSize(width: -(location.x - geo.size.width / 2) * 3,
                                        height: -(location.y - geo.size.height / 2) * 3)
                        clamp(fit, geo.size, animated: false)
                    }
                }
            }
            .onTapGesture(count: 1) { onSingleTap?() }
            .onChange(of: image) { _, _ in reset() }
        }
        .accessibilityElement()
        .accessibilityLabel("Photo")
        .accessibilityAddTraits(.isImage)
    }

    private func fitted(in box: CGSize) -> CGSize {
        let w = max(image.size.width, 1), h = max(image.size.height, 1)
        let f = min(box.width / w, box.height / h)
        return CGSize(width: w * f, height: h * f)
    }

    /// Keeps the zoomed photo covering the view (no dragging it off screen).
    private func clamp(_ fit: CGSize, _ box: CGSize, animated: Bool) {
        let maxX = max(0, (fit.width * scale - box.width) / 2)
        let maxY = max(0, (fit.height * scale - box.height) / 2)
        let clamped = CGSize(width: min(maxX, max(-maxX, offset.width)), height: min(maxY, max(-maxY, offset.height)))
        if animated { withAnimation(.snappy) { offset = clamped } } else { offset = clamped }
        lastOffset = clamped
    }

    private func reset() {
        scale = 1; base = 1; offset = .zero; lastOffset = .zero
    }
}

extension ZoomableImage where Overlay == EmptyView {
    init(image: UIImage) {
        self.init(image: image) { _ in EmptyView() }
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
            camera.received(photo: data, name: file.name, fresh: false)
            if let photo = camera.photos.last { onOpen(photo) }
        }
    }
}
