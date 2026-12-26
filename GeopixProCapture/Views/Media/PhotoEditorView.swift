import SwiftUI
import PhotosUI
import AVFoundation
import AVKit
import CoreImage
import UniformTypeIdentifiers

/// The editor: the photo fills the top (before/after line to drag, pinch to zoom), one row with every
/// tool and one panel below it, so it fits one screen without scrolling. A second tap on the open tool
/// folds the panel away and gives its room to the photo. Adjust works like the Live View
/// console: tap a setting cell, the toothed ring changes it. Nothing is written to the camera's file;
/// Done keeps the recipe, Export writes a new copy into the library. Inside Media › Edit there is no
/// Cancel or Done: every change is kept as it is made, and Undo sits on the picture.
struct PhotoEditorView: View {
    enum Tab: String, CaseIterable {
        case looks = "Looks", effect = "Effect", skin = "Skin", adjust = "Adjust", color = "Color", curve = "Curve", grade = "Grade", raw = "RAW", mask = "Mask"
        case frame = "Frame", trim = "Trim", speed = "Speed", crop = "Crop", sound = "Sound", export = "Export"
        /// Tools only a clip has.
        static let clipOnly: [Tab] = [.trim, .speed, .crop, .sound]

        var symbol: String {
            switch self {
            case .looks: return "camera.filters"
            case .effect: return "sparkles"
            case .skin: return "face.smiling"
            case .adjust: return "slider.horizontal.3"
            case .color: return "paintpalette"
            case .curve: return "point.topleft.down.to.point.bottomright.curvepath"
            case .grade: return "circle.hexagongrid"
            case .raw: return "camera.aperture"
            case .mask: return "person.and.background.dotted"
            case .frame: return "photo.artframe"
            case .trim: return "scissors"
            case .speed: return "gauge.with.needle"
            case .crop: return "crop.rotate"
            case .sound: return "music.note"
            case .export: return "square.and.arrow.up"
            }
        }
    }

    /// Tools that share one button of the row: Curve and Grade sit in Color; for a clip Color sits in Adjust.
    private func home(_ t: Tab) -> Tab {
        switch t {
        case .curve, .grade: return .color
        case .color: return isVideo ? .adjust : .color
        default: return t
        }
    }

    /// The settings of Adjust, eight at most at a time.
    enum AdjustPage: String, CaseIterable {
        case basic = "Basic", detail = "Detail", sharpen = "Sharpen"
        var controls: [EditControl] {
            switch self {
            case .basic: return EditControl.basic
            case .detail: return EditControl.detail
            case .sharpen: return EditControl.sharpening
            }
        }
    }

    private struct SharedFiles: Identifiable {
        let id = UUID()
        let urls: [URL]
    }

    let shotID: MediaShot.ID
    /// A piece of the timeline instead of the clip in the library: its own edit is changed.
    private let segment: UUID?
    /// Clips: opens the timeline. Tools that work on the whole timeline are pages of it.
    private let openTimeline: ((TimelinePage) -> Void)?
    private let embedded: Bool
    private let library: MediaLibrary
    private let looks = LookStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSize

    @State private var tab: Tab
    @State private var recipe = PhotoRecipe()
    @State private var initial = PhotoRecipe()
    @State private var undoStack: [PhotoRecipe] = []
    @State private var redoStack: [PhotoRecipe] = []
    @State private var dragging = false
    @State private var control = EditControl.exposure
    @State private var adjustPage = AdjustPage(rawValue: UserDefaults.standard.string(forKey: "demoAdjust") ?? "") ?? .basic

    @State private var base: CIImage?
    @State private var small: CIImage?
    @State private var draftBase: CIImage?
    @State private var previewPending = false
    @State private var refineTask: Task<Void, Never>?
    @State private var frameTask: Task<Void, Never>?
    @State private var thumbVersion = 0
    /// Preview size against the full-size photo: sharpening is set in full-size pixels.
    @State private var shrink: CGFloat = 1
    @State private var fullScreen = false
    /// Radius and masking read from the photo, and which source they were read from.
    @State private var autoSharpen: (radius: Double, masking: Double)?
    @State private var autoSharpenRaw: Bool?
    @State private var sharing: SharedFiles?
    @State private var before: UIImage?
    @State private var after: UIImage?
    @State private var thumbs: [String: UIImage] = [:]
    @State private var lookGroup = Self.ownLooks
    @State private var thumbRun = 0
    /// Looks whose picture shows the photo as it is loaded now; the others are drawn again when needed.
    @State private var currentThumbs: Set<String> = []
    @State private var explainFit = false
    @State private var showGrid = false
    @State private var lookSearch = ""
    /// What the library holds for this photo (embedded editor); nil until the photo's recipe is read.
    @State private var kept: PhotoRecipe?
    @State private var hadEdit = false
    @State private var keeping: Task<Void, Never>?
    @State private var generation = 0
    @State private var failed = false

    @State private var compare = true
    @State private var split: CGFloat = 0.5
    @State private var holding = false

    @State private var importing = false
    @State private var naming = false
    @State private var presetName = ""
    @State private var confirmDiscard = false
    @State private var options = ExportOptions.saved()
    @State private var exporting = false
    @State private var exported: URL?
    @State private var note: String?

    // Colour mixer
    @State private var band = ColorMix.Band.red
    @State private var part = ColorMix.Part.hue

    // Video
    @State private var clipPlayer = ClipPlayer()
    @State private var timeline: ClipTimeline?
    @State private var timelineKey: TimelineKey?
    @State private var playerJob: Task<Void, Never>?
    /// Framing and sound the player has now.
    @State private var playedFraming: [Double] = []
    @State private var playedSound: [Double] = []
    @State private var lightKind = LightEffect.Kind.blackMist
    @State private var blurOpen = false
    @State private var depthOpen = false
    @State private var lightThumbs: [LightEffect.Kind: UIImage] = [:]
    @State private var following: Double?
    @State private var followJob: Task<Void, Never>?
    @State private var cropImage: UIImage?
    @State private var cropFrame: CIImage?
    @State private var cropJob: Task<Void, Never>?
    @State private var levels: [Float] = []
    @State private var info = VideoInfo()
    @State private var frames: [UIImage] = []
    @State private var box = RecipeBox()
    @State private var videoOptions = VideoExportOptions()
    @State private var progress = 0.0
    @State private var exportJob: Task<Void, Never>?
    // Frame and signature
    enum FramePart: String, CaseIterable { case frame = "Style", signature = "Signature" }
    @State private var framePart = FramePart(rawValue: UserDefaults.standard.string(forKey: "demoFramePart") ?? "") ?? .frame
    @State private var framed: UIImage?
    @State private var frameGeneration = 0
    @State private var signature = SignatureInfo()
    @State private var logoImage: UIImage?
    @State private var choosingLogo = false
    @State private var pickedLogo: PhotosPickerItem?

    init(shotID: MediaShot.ID, tab: Tab = .looks, embedded: Bool = false, segment: UUID? = nil, openTimeline: ((TimelinePage) -> Void)? = nil,
         library: MediaLibrary = .shared) {
        self.library = library
        self.segment = segment
        self.openTimeline = openTimeline
        self.shotID = shotID
        self.embedded = embedded
        _tab = State(initialValue: tab)
    }

    private var shot: MediaShot? { library.shots.first { $0.id == shotID } }
    private var canUseRaw: Bool { (shot?.hasRaw ?? false) && (shot?.hasJPEG ?? false) && !isVideo }
    private var isVideo: Bool { shot?.isVideo ?? false }
    private var tabs: [Tab] {
        if segment != nil { return [.looks, .effect, .adjust, .speed, .crop] }
        if isVideo { return [.looks, .effect, .adjust, .trim, .speed, .crop, .sound, .export] }
        return [.looks, .effect, .skin, .adjust, .color] + (shot?.hasRaw == true ? [.raw] : []) + [.mask, .frame, .export]
    }
    /// Tools that work on the picture itself: shown without its frame.
    private var finePicture: Bool { [.effect, .skin, .curve, .grade, .raw, .mask].contains(tab) }
    private var panelHeight: CGFloat { panelOpen || sideways ? openHeight : 0 }
    private var openHeight: CGFloat {
        switch tab {
        case .looks: return 186
        // One row more: the switch between the pages.
        case .color, .curve, .grade, .effect, .mask: return 278
        default: return 236
        }
    }
    /// The phone lies on its side: tools beside the picture instead of under it.
    private var sideways: Bool { verticalSize == .compact }

    /// The screen itself; `body` adds what reacts to changes. In one expression the compiler gives up.
    private var screen: some View {
        VStack(spacing: 0) {
            if !embedded { topBar }
            if sideways {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        stage
                        if isVideo { playBar }
                    }
                    VStack(spacing: 0) {
                        toolRow
                        // Only a small iPhone is too low for the tallest panel.
                        ScrollView { panel.frame(height: panelHeight, alignment: .top) }
                            .scrollBounceBehavior(.basedOnSize)
                    }
                    .frame(width: 370)
                }
            } else {
                stage
                if isVideo { playBar }
                toolRow
                panel
                    .frame(height: panelHeight, alignment: .top)
                    .clipped()
                    .opacity(panelOpen ? 1 : 0)
                    .allowsHitTesting(panelOpen)
                    .accessibilityHidden(!panelOpen)
            }
        }
        .background(Color(.systemGroupedBackground))
        .toolbar { if embedded { embeddedTools } }
        .onChange(of: lookGroup) { _, _ in Task { await renderThumbs() } }
        .onChange(of: looks.favorites) { _, _ in
            if lookGroup == Self.favoriteLooks { Task { await renderThumbs() } }
        }
        // A variant that was not shown yet needs its picture too.
        .onChange(of: recipe.look) { _, new in
            if let new, tab == .looks, !currentThumbs.contains(new) { Task { await renderThumbs() } }
        }
        .alert("ΔE00", isPresented: $explainFit) {
            Button("OK") {}
        } message: {
            Text(fitText)
        }
    }

    private var toolRow: some View {
        HStack(spacing: 0) {
            if let openTimeline {
                ForEach(TimelinePage.allCases.filter { $0.leads && (segment != nil || $0 == .timeline) }) { p in
                    ToolButton(p.rawValue, p.symbol, on: false) { openTimeline(p) }
                }
            }
            ForEach(tabs, id: \.self) { t in
                let on = home(tab) == t
                ToolButton(t.rawValue, t.symbol, on: on) {
                    withAnimation(.snappy) {
                        if on { panelOpen.toggle() } else { tab = t; panelOpen = true }
                    }
                }
                .accessibilityHint(on ? (panelOpen ? "Hides the panel" : "Shows the panel") : "")
            }
            if let openTimeline, segment != nil {
                ForEach(TimelinePage.allCases.filter { !$0.leads }) { p in
                    ToolButton(p.rawValue, p.symbol, on: false) { openTimeline(p) }
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.bottom, 2)
    }

    @ViewBuilder
    private var panel: some View {
        switch tab {
        case .looks: looksPanel
        case .effect:
            EffectPanel(lights: recipe.lights, blur: recipe.blur, depth: recipe.depth, page: effectPage, kind: $lightKind, thumbs: lightThumbs, canFollow: isVideo,
                        following: following, change: lightChange, changeBlur: changeBlur, changeDepth: changeDepth, follow: follow)
                .task(id: "\(effectPage.wrappedValue.rawValue)-\(thumbVersion)-\(small == nil)") { await renderLightThumbs() }
        case .skin: SkinPanel(skin: recipe.skin ?? SkinEdit(), change: changeSkin) { dragging = false }
        case .adjust: adjustPanel
        case .color: VStack(spacing: 6) { colorPages; colorPanel }
        case .curve: VStack(spacing: 6) { colorPages; card { curvePanel } }
        case .grade: VStack(spacing: 6) { colorPages; ScrollView { card { wheels } } }
        case .raw: card { rawPanel }
        case .mask: card { maskPanel }
        case .trim: trimPanel
        case .speed: SpeedPanel(clip: clipEdit, length: keptLength, change: clipChange)
        case .crop: CropPanel(clip: clipEdit, size: info.size, change: clipChange)
        case .sound:
            SoundPanel(clip: clipEdit, hasSound: info.hasAudio, map: timeline?.map ?? SpeedMap(start: 0, length: 1, clip: nil),
                       levels: levels, length: info.duration, change: clipChange) { note = $0 }
        case .frame: framePanel
        case .export: if isVideo { videoExportPanel } else { exportPanel }
        }
    }

    /// The pages of Color; for a clip the way back to the other settings.
    private var colorPages: some View {
        Picker("Color page", selection: $tab) {
            if isVideo {
                Text("Basic").tag(Tab.adjust)
                Text("Color").tag(Tab.color)
            } else {
                Text("Mixer").tag(Tab.color)
                Text("Curve").tag(Tab.curve)
                Text("Grade").tag(Tab.grade)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 12)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 6, content: content)
            .padding(10)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal, 12)
    }

    private var presenting: some View {
        screen
            .sheet(item: $sharing) { ShareFiles(urls: $0.urls).presentationDetents([.medium, .large]) }
            .fullScreenCover(isPresented: $fullScreen) { fullScreenPhoto }
            .onChange(of: options) { _, new in
                new.save()
                exported = nil
            }
    }

    var body: some View {
        presenting
        .task { await start() }
        .onChange(of: options.frame) { _, new in
            new.save()
            renderFrame()
        }
        .onChange(of: options.size) { _, _ in renderFrame() }
        .onChange(of: after) { _, _ in renderFrame() }
        .onChange(of: recipe) { old, new in
            exported = nil
            if embedded { keepSoon() }
            if !isVideo && (old.useRaw != new.useRaw || (new.useRaw && old.develop != new.develop)) {
                baseTask?.cancel()
                generation += 1
                reloadID += 1
                baseTask = Task {
                    try? await Task.sleep(for: .milliseconds(180))
                    if !Task.isCancelled { await loadBase() }
                }
            } else { render() }
        }
        .onChange(of: tab) { old, new in
            if new == .mask {
                showRegion = true
                if currentLayer == nil && recipe.gradients.isEmpty { layerID = nil }
            }
            if new == .looks { Task { await renderThumbs() } }
            else { thumbRun += 1 }
            guard isVideo else {
                if new == .skin { showFace() } else if old == .skin { leaveFace() }
                return
            }
            if new == .crop { openCrop() }
            // Trim shows the whole clip, the others what is kept of it.
            if new == .trim || old == .trim || old == .crop { refreshPlayer() }
        }
        .onChange(of: recipe.gradients.map(\.id)) { _, ids in
            if let id = layerID, !ids.contains(id) { selectTarget(nil) }
        }
        .onChange(of: visibleGradient) { _,_ in render() }
        .onChange(of: visibleMask) { _,_ in render() }
        .onChange(of: showGraph) { _,_ in render() }
        .fileImporter(isPresented: $importing, allowedContentTypes: Self.lookTypes) { result in
            guard case .success(let url) = result else { return }
            Task { await importLook(url) }
        }
        .alert("Save as Preset", isPresented: $naming) {
            TextField("Name", text: $presetName)
            Button("Save") {
                let name = presetName.trimmingCharacters(in: .whitespaces)
                _ = looks.savePreset(name: name.isEmpty ? "My Preset" : name, recipe: recipe)
                note = "Preset saved in Geopix looks"
                Task { await renderThumbs() }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Discard your changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard Changes", role: .destructive) { dismiss() }
        }
        .overlay(alignment: .top) {
            if let note {
                Text(note)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 60)
                    .task(id: note) {
                        try? await Task.sleep(for: .seconds(2.5))
                        if self.note == note { self.note = nil }
                    }
            }
        }
        // A turning ring clicks by itself.
        .sensoryFeedback(trigger: recipe) { _, _ in dragging ? nil : .selection }
        .onDisappear {
            thumbRun += 1
            previewTask?.cancel()
            previewTask = nil
            refineTask?.cancel()
            baseTask?.cancel()
            exportJob?.cancel()
            followJob?.cancel()
            clipPlayer.pause()
            keep()
        }
    }

    // MARK: Inside Media › Edit

    @ToolbarContentBuilder
    private var embeddedTools: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if canUseRaw { rawButton }
            if !isVideo { compareButton }
        }
    }

    private func keepSoon() {
        keeping?.cancel()
        keeping = Task {
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { keep() }
        }
    }

    /// Writes the recipe to the library; a photo put back as it was found stays without an edit.
    private func keep() {
        keeping?.cancel()
        guard embedded, let last = kept, last != recipe else { return }
        kept = recipe
        if let segment { TimelineStore.shared.setRecipe(recipe, for: segment); return }
        library.setEdit(recipe == initial && !hadEdit ? nil : recipe, for: shotID)
    }

    // MARK: Top bar and picture

    private var topBar: some View {
        HStack(spacing: 14) {
            Button("Cancel") {
                if recipe == initial { dismiss() } else { confirmDiscard = true }
            }
            .buttonStyle(.bordered)
            Spacer(minLength: 0)
            undoButton
            redoButton
            if !isVideo { compareButton }
            if canUseRaw { rawButton }
            Spacer(minLength: 0)
            Button("Done") {
                library.setEdit(recipe, for: shotID)
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .fontWeight(.semibold)
        }
        .font(.body.weight(.medium))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var undoButton: some View {
        Button { undo() } label: { Image(systemName: "arrow.uturn.backward").frame(height: 20) }
            .disabled(undoStack.isEmpty)
            .accessibilityLabel("Undo")
    }

    private var redoButton: some View {
        Button { redo() } label: { Image(systemName: "arrow.uturn.forward").frame(height: 20) }
            .disabled(redoStack.isEmpty)
            .accessibilityLabel("Redo")
    }

    private var compareButton: some View {
        Button { compare.toggle() } label: {
            Image(systemName: compare ? "rectangle.split.2x1.fill" : "rectangle.split.2x1")
        }
        .disabled(tab == .mask || (scopedTools && currentLayer != nil))
        .accessibilityLabel(compare ? "Hide before and after" : "Show before and after")
    }

    private var rawButton: some View {
        Button {
            commit { $0.useRaw.toggle() }
        } label: {
            Text("RAW")
                .font(.caption.weight(.bold))
                .padding(.horizontal, 7).padding(.vertical, 3)
                .foregroundStyle(recipe.useRaw ? Color.white : Color.secondary)
                .background(recipe.useRaw ? Color.accentColor : Color(.tertiarySystemFill), in: Capsule())
        }
        .accessibilityLabel(recipe.useRaw ? "Developing from RAW" : "Developing from JPEG")
    }

    private var picture: some View {
        ZStack {
            if isVideo, tab == .crop, let cropImage {
                CropStage(image: cropImage, box: clipEdit.crop, aspect: clipEdit.boxAspect(info.size.width, info.size.height), change: clipChange)
            } else if isVideo, timeline != nil {
                PlayerSurface(player: clipPlayer.player)
                    .onTapGesture { clipPlayer.toggle() }
                    .overlay(alignment: .bottomLeading) {
                        if info.isHDR {
                            Text("HDR → SDR · Rec.709")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(.orange.opacity(0.85), in: Capsule())
                                .padding(8)
                        }
                    }
                    .accessibilityLabel("Clip")
                    .overlay {
                        if tab == .effect, let mark {
                            LightMarker(at: mark.at, follows: mark.follows, name: mark.name, size: shownClip, place: clipPlace, clip: clipPlayer,
                                        map: timeline?.map, move: moveLight, done: lightChange.done)
                        }
                    }
            } else if !finePicture, !(scopedTools && currentLayer != nil), options.frame.isActive, let framed {
                Image(uiImage: framed)
                    .resizable()
                    .scaledToFit()
                    .padding(6)
                    .accessibilityLabel("Photo with frame")
            } else if let after {
                if compare, tab != .mask, !(scopedTools && currentLayer != nil), let before {
                    BeforeAfterView(before: before, after: after, split: $split,
                                    afterLabel: recipe.look == nil ? "Edited" : looks.name(of: recipe.look))
                } else {
                    Image(uiImage: holding ? (before ?? after) : after)
                        .resizable()
                        .scaledToFit()
                        .onLongPressGesture(minimumDuration: 0.15, perform: {}, onPressingChanged: { holding = $0 })
                        .accessibilityLabel("Photo, hold to see the original")
                }
            } else if failed {
                ContentUnavailableView("Can't open this photo", systemImage: "exclamationmark.triangle",
                                       description: Text(EditError.unreadable.localizedDescription))
                    .foregroundStyle(.white)
            } else {
                ProgressView().tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if tab == .mask, guides, let layer = currentLayer, let after, layer.enabled {
                GradientHandles(layer:layer,size:after.size,move:{ i,p,size in
                    adjustLayer { $0.drag(i,to:p,size:size) }
                },done:{ editingPro = false }).id(layer.id)
            }
            if !isVideo, tab == .effect, let after, let mark {
                LightMarker(at: mark.at, follows: mark.follows, name: mark.name, size: after.size, move: moveLight, done: lightChange.done)
            }
        }
    }

    private var stage: some View {
        ZStack {
            Color.black
            if isVideo {
                picture
            } else {
                picture
                    .scaleEffect(zoom * pinch, anchor: zoomAnchor)
                    .simultaneousGesture(MagnifyGesture()
                        .onChanged { g in
                            if pinch == 1, zoom == 1 { zoomAnchor = g.startAnchor }
                            face = nil
                            pinch = min(5 / zoom, max(1 / zoom, g.magnification))
                        }
                        .onEnded { _ in zoom *= pinch; pinch = 1 })
                    .simultaneousGesture(TapGesture(count: 2).onEnded {
                        if tab == .skin, zoom == 1, face == nil { showFace(); return }
                        face = nil
                        withAnimation(.snappy) {
                            if zoom == 1 { zoomAnchor = .center }
                            zoom = zoom > 1 ? 1 : 2
                        }
                    })
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGSize.self, of: \.size) {
            stageSize = $0
            if face != nil { fitFace() }
        }
        .clipped()
        .contentShape(Rectangle())
        .overlay(alignment: .bottomTrailing) { if !isVideo { fullScreenButton } }
        .overlay(alignment: .bottomLeading) {
            if scopedTools && !recipe.gradients.isEmpty { targetMenu }
        }
        .overlay(alignment: .topLeading) {
            if embedded {
                HStack {
                    undoButton
                    redoButton
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .background(.black.opacity(0.6), in: Capsule())
                .padding(6)
            }
        }
        .overlay(alignment: .topTrailing) {
            VStack(alignment: .trailing, spacing: 6) {
                HStack {
                    if !isVideo {
                        Button { showGraph.toggle() } label: { Image(systemName: "chart.bar.xaxis") }
                            .accessibilityLabel("RGB histogram")
                    }
                    // The timeline is written as a whole, from its own Export.
                    if segment == nil { exportButton }
                    moreMenu
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .background(.black.opacity(0.6), in: Capsule())
                if showGraph && !isVideo && visibleMask == nil && visibleGradient == nil { histogram }
            }
            .padding(6)
        }
    }

    /// One tap writes the photo with its edits to iPhone Photos, in the size and format of the Export tool.
    private var exportButton: some View {
        Button {
            if isVideo { startVideoExport() } else { Task { await export() } }
        } label: {
            Image(systemName: "square.and.arrow.down")
                .frame(height: 20)
                .opacity(exporting ? 0 : 1)
                .overlay { if exporting { ProgressView().controlSize(.small).tint(.white) } }
        }
        .disabled(exporting || base == nil)
        .accessibilityLabel("Export to Photos")
    }

    private var moreMenu: some View {
        Menu {
            if !isVideo {
                Button("Copy edits", systemImage: "doc.on.doc") {
                    PhotoClipboard.shared.recipe = recipe
                    note = "Copied global edits"
                }
                Button("Paste edits", systemImage: "doc.on.clipboard") {
                    guard let copied = PhotoClipboard.shared.recipe else { return }
                    commit { r in
                        let local = r.regions, layers = r.gradients
                        r = copied.forPaste(raw: r.useRaw)
                        r.regions = local; r.gradients = layers
                    }
                }
                .disabled(PhotoClipboard.shared.recipe == nil)
                Divider()
            }
            Button("Save as Preset", systemImage: "plus.circle") {
                presetName = looks.name(of: recipe.look)
                naming = true
            }
            .disabled(recipe.isNeutral)
            if !isVideo {
                Section("Lightroom (.xmp)") {
                    Button("Preset", systemImage: "slider.horizontal.3") { exportLightroom(.preset) }
                        .disabled(recipe.isNeutral)
                    Button("Profile (desktop)", systemImage: "camera.filters") { exportLightroom(.profile) }
                        .disabled(recipe.look == nil || recipe.strength == 0)
                }
            }
            Button("Reset All", systemImage: "arrow.counterclockwise", role: .destructive) { resetAll() }
                .disabled(recipe.isNeutral)
        } label: {
            Image(systemName: "ellipsis").frame(height: 20)
        }
        .accessibilityLabel("More")
    }

    private func exportLightroom(_ kind: LightroomExport.Kind) {
        let r = recipe
        let name = r.look == nil ? "Geopix Edit" : looks.name(of: r.look)
        Task {
            let cube = await looks.cube(for: r.look)
            let url = await Task.detached(priority: .userInitiated) { () -> URL? in
                let data = kind == .preset ? LightroomExport.preset(name: name, recipe: r, cube: cube)
                    : LightroomExport.profile(name: name, recipe: r, cube: cube)
                guard let data else { return nil }
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Lightroom", isDirectory: true)
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let file = folder.appendingPathComponent(LightroomExport.fileName(name, kind))
                do { try data.write(to: file, options: .atomic) } catch { return nil }
                return file
            }.value
            if let url { sharing = SharedFiles(urls: [url]) } else { note = "Could not write the Lightroom file" }
        }
    }

    // MARK: Full screen

    @ViewBuilder private var fullScreenPhoto: some View {
        if let after {
            PhotoFullScreen(title: recipe.look == nil ? "Edited" : looks.name(of: recipe.look),
                            preview: .init(before: before ?? after, after: after), load: largePhoto)
        }
    }

    /// Original and edit at up to 4096 pixels, both in the frame when there is one.
    private func largePhoto() async -> PhotoFullScreen.Pair? {
        guard let shot, let file = (recipe.useRaw ? shot.files.first(where: \.isRaw) : nil) ?? shot.previewFile else { return nil }
        let url = library.url(of: file)
        let raw = file.isRaw
        let r = recipe
        let cube = await looks.cube(for: r.look)
        let frame = options.frame
        let shape = options.size.hasShape
        let size = options.size
        let info = signature
        let logo = logoImage?.cgImage
        return await Task.detached(priority: .userInitiated) { () -> PhotoFullScreen.Pair? in
            guard let source = PhotoRenderer.source(url, raw: raw, maxPixels: 4096, develop: r.develop) else { return nil }
            let shrink = PhotoRenderer.shrink(source, of: url, raw: raw)
            let plain = raw && r.develop != RawDevelopment() ? PhotoRenderer.source(url, raw: true, maxPixels: 4096) ?? source : source
            func finish(_ image: CIImage) -> UIImage? {
                guard let cg = PhotoRenderer.cgImage(image) else { return nil }
                guard frame.isActive else { return UIImage(cgImage: cg) }
                let box = shape ? size.box(for: CGSize(width: cg.width, height: cg.height)) : nil
                return UIImage(cgImage: FrameRenderer.compose(cg, options: frame, info: info, logo: logo, shape: box) ?? cg)
            }
            guard let old = finish(plain), let new = finish(PhotoRenderer.apply(r, to: source, cube: cube, shrink: shrink)) else { return nil }
            return PhotoFullScreen.Pair(before: old, after: new)
        }.value
    }

    private var fullScreenButton: some View {
        Button { fullScreen = true } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.footnote.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(.black.opacity(0.6), in: Circle())
        }
        .padding(8)
        .disabled(after == nil)
        .accessibilityLabel("Full screen")
    }

    @State private var panelOpen = true
    @State private var zoom: CGFloat = 1
    @State private var pinch: CGFloat = 1
    @State private var zoomAnchor = UnitPoint.center
    @State private var stageSize = CGSize.zero
    /// The face the picture is zoomed to; nil once the zoom is the person's own.
    @State private var face: CGRect?
    @State private var channel = 0
    @State private var anchor: Int?
    @State private var wheel = "Midtone"
    @State private var region = PhotoRegion.subject
    @State private var showRegion = true
    @State private var layerID: UUID?
    @State private var guides = true
    @State private var emptyMask = false
    @State private var showGraph = false
    @State private var stats = ChannelStats([])
    @State private var reloadID = 0
    @State private var baseTask: Task<Void,Never>?
    @State private var previewTask: Task<Void,Never>?
    @State private var editingPro = false
    @State private var nativeTemperature = 5500.0
    @State private var nativeTint = 0.0
    @State private var nativeBoost = 0.0
    @State private var originalRAW: UIImage?
    private var visibleMask: PhotoRegion? { tab == .mask && showRegion && currentLayer == nil ? region : nil }

    private func continuous(_ change: (inout PhotoRecipe) -> Void) {
        if !editingPro { push(); editingPro = true }
        change(&recipe)
    }
    private func row(_ label: String, _ value: Double, _ range: ClosedRange<Double>,
                     step: Double = 1, set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 6) {
            Text(label).frame(width: 68,alignment: .leading)
            Slider(value: Binding(get: { value }, set: set),in: range,step: step,
                   onEditingChanged: { if !$0 { editingPro = false } })
            Text(String(format: step < 1 ? "%.2f" : "%.0f", value))
                .monospacedDigit().frame(width: 50,alignment: .trailing)
        }.font(.caption.bold())
    }

    private var curveKey: String { ImportedColor.curveKeys[channel] }
    private var points: [ImportedColor.Point] {
        targetRecipe.imported?.curves[curveKey] ?? [.init(x: 0,y: 0),.init(x: 255,y: 255)]
    }
    @ViewBuilder private var curvePanel: some View {
        HStack {
            Picker("Channel",selection: $channel) {
                ForEach(0..<4,id: \.self) { i in Text(["RGB","R","G","B"][i]).tag(i) }
            }.pickerStyle(.segmented)
            Button("Reset") { targetCommit { r in r.updateColor { $0.curves[curveKey] = nil } } }
        }
        Canvas { ctx, size in
            let p = points
            var grid = Path()
            for i in 1...3 {
                let x = size.width * CGFloat(i)/4, y = size.height * CGFloat(i)/4
                grid.move(to: CGPoint(x:x,y:0)); grid.addLine(to: CGPoint(x:x,y:size.height))
                grid.move(to: CGPoint(x:0,y:y)); grid.addLine(to: CGPoint(x:size.width,y:y))
            }
            ctx.stroke(grid,with: .color(.gray.opacity(0.35)))
            var line = Path()
            let color: Color = [Color.accentColor,.red,.green,.blue][channel]
            for (i, point) in p.enumerated() {
                let x = CGFloat(point.x)*size.width/255
                let y = CGFloat(255-point.y)*size.height/255
                if i == 0 { line.move(to: CGPoint(x:x,y:y)) }
                else { line.addLine(to: CGPoint(x:x,y:y)) }
                ctx.fill(Path(ellipseIn: CGRect(x:x-4,y:y-4,width:8,height:8)), with: .color(color))
            }
            ctx.stroke(line,with:.color(color),lineWidth:2)
        }
        .frame(height: 138)
        .background(Color.primary.opacity(0.04))
        .overlay {
            GeometryReader { geo in
                Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        var p = points
                        let x = Int(min(255,max(0,drag.location.x*255/max(1,geo.size.width))).rounded())
                        let y = Int(min(255,max(0,255-drag.location.y*255/max(1,geo.size.height))).rounded())
                        if anchor == nil {
                            let closest = p.indices.min { abs(p[$0].x-x) < abs(p[$1].x-x) } ?? 0
                            if abs(p[closest].x-x) > 9 && p.count < 256 {
                                let insertion = p.firstIndex { $0.x > x } ?? p.count
                                p.insert(.init(x:x,y:y),at:insertion)
                                anchor = insertion
                            } else { anchor = closest }
                        }
                        guard let index = anchor, p.indices.contains(index) else { return }
                        let fixed = index == 0 || index == p.count-1
                        let offset = fixed ? p[index].x : min(p[index+1].x-1,max(p[index-1].x+1,x))
                        p[index] = .init(x:offset,y:y)
                        targetContinuous { r in r.updateColor { $0.curves[curveKey] = p } }
                    }.onEnded { _ in editingPro = false; anchor = nil })
            }
        }.padding(.horizontal,6)
    }

    private func wheelValue(_ zone: String, _ field: String) -> Double {
        let c = targetRecipe.imported ?? ImportedColor()
        return c.values["ColorGrade"+zone+field] ?? c["SplitToning"+zone+(field == "Sat" ? "Saturation" : field)]
    }
    private func dial(_ z: String) -> some View {
        let h = wheelValue(z,"Hue"), s = wheelValue(z,"Sat")
        let colors = (0...24).map { Color(hue:Double($0)/24,saturation:1,brightness:1) }
        return VStack(spacing: 3) {
            GeometryReader { geo in
                let radius = min(geo.size.width,geo.size.height)/2
                ZStack {
                    Circle().fill(AngularGradient(colors: colors,center:.center))
                    Circle().fill(RadialGradient(colors:[.white,.clear],center:.center,startRadius:0,endRadius:radius))
                    Circle().stroke(.black,lineWidth:3).frame(width:11,height:11)
                        .overlay(Circle().stroke(.white,lineWidth:1))
                        .offset(x: CGFloat(cos(h * .pi/180)*s/100)*radius,
                                y: CGFloat(sin(h * .pi/180)*s/100)*radius)
                }.frame(width:2*radius,height:2*radius)
                .position(x:geo.size.width/2,y:geo.size.height/2)
                .gesture(DragGesture(minimumDistance: 1).onChanged { d in
                    wheel = z
                    let x = Double(d.location.x-geo.size.width/2), y = Double(d.location.y-geo.size.height/2)
                    let angle = (atan2(y,x)*180/Double.pi+360).truncatingRemainder(dividingBy:360)
                    let sat = min(100,hypot(x,y)*100/max(1,Double(radius)))
                    targetContinuous { r in r.updateColor {
                        $0.values["ColorGrade"+z+"Hue"] = angle.rounded()
                        $0.values["ColorGrade"+z+"Sat"] = sat.rounded()
                    } }
                }.onEnded { _ in editingPro = false })
            }.frame(height: 84)
            Button(z) { wheel = z }.font(.caption.bold()).tint(wheel == z ? Color.accentColor : Color.secondary)
        }
    }
    @ViewBuilder private var wheels: some View {
        HStack { dial("Shadow"); dial("Midtone"); dial("Highlight") }
        row("Light",wheelValue(wheel,"Lum"),-100...100) { v in
            targetContinuous { r in r.updateColor { $0.values["ColorGrade"+wheel+"Lum"] = v } }
        }
        row("Balance",targetRecipe.imported?["SplitToningBalance"] ?? 0,-100...100) { v in
            targetContinuous { r in r.updateColor { $0.values["SplitToningBalance"] = v } }
        }
        row("Blending",targetRecipe.imported?.values["ColorGradeBlending"] ?? 50,0...100) { v in
            targetContinuous { r in r.updateColor { $0.values["ColorGradeBlending"] = v } }
        }
        Button("Reset " + wheel) {
            targetCommit { r in r.updateColor { c in
                for key in Array(c.values.keys) where key.hasPrefix("ColorGrade"+wheel) || key.hasPrefix("SplitToning"+wheel) {
                    c.values[key] = nil
                }
            } }
        }.font(.caption.bold())
    }

    @ViewBuilder private var rawPanel: some View {
        if recipe.useRaw && shot?.hasRaw == true {
            HStack {
                Text(recipe.develop.kelvin == 0 ? "As shot" : "Manual WB")
                Spacer()
                Button("As shot") { commit { $0.develop.kelvin = 0; $0.develop.tint = 0 } }
                Button("Reset RAW") { commit { $0.develop = RawDevelopment() } }
            }.font(.caption.bold())
            row("Kelvin",recipe.develop.kelvin == 0 ? nativeTemperature : recipe.develop.kelvin,2000...12000,step:50) { v in
                continuous { r in
                    if r.develop.kelvin == 0 { r.develop.tint = nativeTint }
                    r.develop.kelvin = v
                }
            }
            row("Tint",recipe.develop.kelvin == 0 ? nativeTint : recipe.develop.tint,-150...150) { v in
                continuous { r in
                    if r.develop.kelvin == 0 { r.develop.kelvin = nativeTemperature }
                    r.develop.tint = v
                }
            }
            row("RAW EV",recipe.develop.ev,-3...3,step:0.05) { v in continuous { $0.develop.ev = v } }
            row("Boost",recipe.develop.boost < 0 ? nativeBoost : recipe.develop.boost,0...1,step:0.01) { v in continuous { $0.develop.boost = v } }
        } else if canUseRaw {
            Button("Switch to RAW") { commit { $0.useRaw = true } }
        } else {
            Text("No RAW file").font(.callout).foregroundStyle(.secondary)
        }
    }

    private var scopedTools: Bool {
        !isVideo && [.adjust,.color,.curve,.grade].contains(tab)
    }
    private var targetRecipe: PhotoRecipe {
        if scopedTools, let layer = currentLayer { return layer.settings }
        return recipe
    }
    private func targetCommit(_ change: (inout PhotoRecipe) -> Void) {
        let id = scopedTools ? layerID : nil
        commit { $0.changeTarget(id,change) }
    }
    private func targetContinuous(_ change: (inout PhotoRecipe) -> Void) {
        let id = scopedTools ? layerID : nil
        continuous { $0.changeTarget(id,change) }
    }
    private func selectTarget(_ id: UUID?) {
        layerID = id
        dragging = false
        editingPro = false
        anchor = nil
    }
    private var targetMenu: some View {
        let title = currentLayer.map { g in
            g.shape.rawValue + " " + String((recipe.gradients.firstIndex(of:g) ?? 0)+1)
        } ?? "Image Layer"
        return Menu {
            Button("Image Layer") { selectTarget(nil) }
            ForEach(Array(recipe.gradients.enumerated()),id:\.element.id) { index, g in
                Button("\(g.shape.rawValue) \(index+1)") { selectTarget(g.id) }
            }
            if let g = currentLayer, let index = recipe.gradients.firstIndex(of:g) {
                Divider()
                Button(g.enabled ? "Disable layer" : "Enable layer") {
                    commit { $0.gradients[index].enabled.toggle() }
                }
                Button("Reset layer adjustments",role:.destructive) {
                    targetCommit { $0 = PhotoRecipe() }
                }
                Button("Edit mask") { tab = .mask; panelOpen = true }
            }
        } label: {
            Label(title + (currentLayer?.enabled == false ? " · Off" : ""),
                  systemImage: "square.3.layers.3d")
                .font(.caption.bold()).padding(9)
                .foregroundStyle(currentLayer == nil ? Color.white : Color.yellow)
                .background(Color.black.opacity(0.78),in:Capsule())
        }.padding(6)
    }

    private var currentLayer: GPGradient? {
        recipe.gradients.first { $0.id == layerID }
    }
    private var visibleGradient: UUID? {
        tab == .mask && showRegion && currentLayer?.enabled == true ? layerID : nil
    }
    private func addLayer(_ shape: GPGradient.Shape) {
        let layer = GPGradient(shape: shape)
        commit { $0.gradients.append(layer) }
        layerID = layer.id
        showRegion = true
        guides = true
    }
    private func adjustLayer(_ change: (inout GPGradient) -> Void) {
        guard let i = recipe.gradients.firstIndex(where: { $0.id == layerID }) else { return }
        continuous { change(&$0.gradients[i]) }
    }
    private func layerRow(_ title: String, _ key: WritableKeyPath<GPGradient,Double>,
                          _ range: ClosedRange<Double>, _ step: Double = 1) -> some View {
        row(title,currentLayer?[keyPath:key] ?? 0,range,step:step) { v in
            adjustLayer { $0[keyPath:key] = v }
        }
    }
    @ViewBuilder private var maskPanel: some View {
        HStack {
            Menu {
                ForEach(Array(recipe.gradients.enumerated()),id:\.element.id) { index, layer in
                    Button("\(layer.shape.rawValue) \(index+1)") {
                        layerID = layer.id; showRegion = true; guides = true
                    }
                }
                Divider()
                ForEach(PhotoRegion.allCases,id:\.self) { item in
                    Button(item.rawValue) { layerID = nil; region = item; showRegion = true }
                }
            } label: {
                let title = currentLayer.map { layer in
                    layer.shape.rawValue + " " + String((recipe.gradients.firstIndex(of:layer) ?? 0)+1)
                } ?? region.rawValue
                Label(title,systemImage:"square.3.layers.3d").lineLimit(1)
            }
            Spacer()
            Button("+ Linear") { addLayer(.linear) }
            Button("+ Radial") { addLayer(.radial) }
        }.font(.subheadline.bold()).buttonStyle(.bordered)
        HStack {
            Toggle("Overlay",isOn:$showRegion).fixedSize()
            Spacer()
            if let layer = currentLayer, let i = recipe.gradients.firstIndex(of:layer) {
                Button { guides.toggle() } label: { Image(systemName:guides ? "viewfinder.circle.fill" : "viewfinder.circle") }
                    .accessibilityLabel("Show handles")
                Button { commit { $0.gradients[i].enabled.toggle() } } label: {
                    Image(systemName:layer.enabled ? "eye" : "eye.slash")
                }.accessibilityLabel("Enable layer")
                Button(layer.inverted ? "Inverted" : "Invert") { commit { $0.gradients[i].inverted.toggle() } }
                Button(role:.destructive) {
                    commit { $0.gradients.remove(at:i) }
                    layerID = recipe.gradients.last?.id
                } label: { Image(systemName:"trash") }.accessibilityLabel("Delete layer")
            } else {
                Button("Reset") { commit { $0.regions[region.rawValue] = nil } }
            }
        }.font(.caption.bold())
        ScrollView {
            VStack(spacing:6) {
                if let layer = currentLayer {
                    if !layer.enabled { Text("Layer disabled").font(.caption2) }
                    HStack {
                        Button("Adjust layer") { tab = .adjust }
                        Button("Color layer") { tab = .color }
                    }.buttonStyle(.bordered)
                    layerRow("EV",\.ev,-3...3,0.1)
                    layerRow("Opacity",\.opacity,0...100)
                    layerRow("Contrast",\.contrast,-100...100)
                    layerRow("Sat",\.saturation,-100...100)
                    layerRow("Warmth",\.warmth,-100...100)
                    layerRow("Size",\.radius,0.04...1.5,0.01)
                    if layer.shape == .radial { layerRow("Feather",\.feather,0.01...1,0.01) }
                    else { layerRow("Angle",\.angle,-180...180) }
                    layerRow("X",\.x,0...1,0.01)
                    layerRow("Y",\.y,0...1,0.01)
                } else {
                    Text(emptyMask ? "No matching area. Try Linear or Radial." :
                            (region == .subject || region == .background ? "Vision · foreground detection" : "Color selection · check the red overlay"))
                        .font(.caption)
                    row("EV",recipe.regions[region.rawValue]?.ev ?? 0,-2...2,step:0.05) { v in
                        changeRegion { $0.ev = v }
                    }
                    row("Sat",recipe.regions[region.rawValue]?.saturation ?? 0,-100...100) { v in
                        changeRegion { $0.saturation = v }
                    }
                }
            }
        }
    }
    private func changeRegion(_ f: (inout LocalEdit) -> Void) {
        var setting = recipe.regions[region.rawValue] ?? LocalEdit()
        f(&setting)
        continuous { $0.regions[region.rawValue] = setting == LocalEdit() ? nil : setting }
    }

    private var histogram: some View {
        VStack(spacing: 3) {
            Canvas { ctx,size in
                let peak = max(1,stats.bins.map { $0.max() ?? 0 }.max() ?? 0)
                for c in 0..<3 {
                    var line = Path()
                    for i in 0..<256 {
                        let level = sqrt(Double(stats.bins[c][i])/Double(peak))
                        let point = CGPoint(x:CGFloat(i)*size.width/255,y:size.height*(1-CGFloat(level)))
                        if i == 0 { line.move(to:point) } else { line.addLine(to:point) }
                    }
                    ctx.stroke(line,with:.color([Color.red,.green,.blue][c]),lineWidth:1)
                }
            }.frame(width:144,height:54)
            Text(String(format:"Dark %.1f%%   Clip %.1f%%",100*Double(stats.dark)/Double(max(1,stats.total)),
                        100*Double(stats.bright)/Double(max(1,stats.total))))
                .foregroundStyle(stats.bright > 0 ? Color.orange : Color.white)
                .font(.caption2.monospacedDigit())
        }.padding(6).background(.black.opacity(0.75),in:RoundedRectangle(cornerRadius:8))
        .allowsHitTesting(false)
    }

    // MARK: Looks

    /// First group: Geopix's own looks, saved presets, imported files and Import.
    private static let ownLooks = "Geopix"
    private static let favoriteLooks = "Favorites"

    /// One look per film or style, so that a group stays short; the variant in use stands for its family.
    private var cameraLooks: [CameraLook] {
        if lookGroup == Self.favoriteLooks { return looks.favorites.compactMap { CameraLooks.look($0) } }
        let used = CameraLooks.look(recipe.look)
        return CameraLooks.all.filter { $0.group == lookGroup && $0.id == CameraLooks.variants($0).first?.id }
            .map { $0.family == used?.family ? used ?? $0 : $0 }
    }

    private var fitText: String {
        guard let look = CameraLooks.look(recipe.look) else { return "" }
        let mean = String(format: "%.2f", look.mean)
        let p95 = String(format: "%.2f", look.p95)
        return "\(look.name) · R5 source simulation\nMean ΔE00 \(mean) · P95 \(p95)\nThese scores describe the source profile. GeoPix uses an A7C II Standard reference. A7 IV output has not been measured."
    }

    private var looksPanel: some View {
        VStack(spacing: 8) {
            HStack(spacing: 0) {
                Button { showGrid = true } label: {
                    Image(systemName: "square.grid.2x2")
                        .font(.footnote.weight(.semibold))
                        .frame(width: 40, height: 28)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show looks as a grid")
                .padding(.leading, 12)
                groupStrip
            }
            ScrollViewReader { reader in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) { lookTiles }
                        .padding(.horizontal, 12)
                }
                .onChange(of: lookGroup, initial: true) { _, _ in
                    let here = lookGroup == Self.ownLooks ? LookStore.builtIns.map(\.id) : cameraLooks.map(\.id)
                    if let look = recipe.look, here.contains(look) {
                        reader.scrollTo(look, anchor: .center)
                    } else {
                        reader.scrollTo("original", anchor: .leading)
                    }
                }
            }
            .frame(height: 106)

            strengthRow
        }
        .sheet(isPresented: $showGrid, onDismiss: { lookSearch = "" }) { lookGrid }
    }

    @ViewBuilder
    private var lookTiles: some View {
        lookButton(id: "original", name: "Original", selected: recipe.look == nil) {
            commit { $0.look = nil }
        }
        .id("original")
        if lookGroup == Self.ownLooks {
            ownLookButtons
        } else {
            ForEach(cameraLooks) { cameraLookButton($0) }
            if cameraLooks.isEmpty {
                Text("No favorites yet")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// A whole group at a glance; the photo above stays visible and follows each tap.
    private var lookGrid: some View {
        VStack(spacing: 12) {
            HStack {
                Image(systemName: "magnifyingglass")
                TextField("Search all 166 camera looks", text: $lookSearch)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                if !lookSearch.isEmpty {
                    Button { lookSearch = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .accessibilityLabel("Clear search")
                }
            }.padding(10).background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal)
            if lookSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                groupStrip
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 6)], spacing: 10) { lookTiles }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 20)
                }
            } else {
                let results = CameraLooks.matches(lookSearch)
                if results.isEmpty { Text("No matching camera looks").foregroundStyle(.secondary) }
                List(results) { look in
                    Button {
                        lookGroup = look.group
                        commit { r in
                            if CameraLooks.look(r.look)?.family != look.family { r.strength = 1 }
                            r.look = look.id
                        }
                        showGrid = false
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(look.name)
                                Text(look.brand + " · " + look.group).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if looks.favorites.contains(look.id) { Image(systemName: "star.fill").foregroundStyle(.yellow) }
                            if recipe.look == look.id { Image(systemName: "checkmark") }
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }.listStyle(.plain)
            }
        }
        .padding(.top, 24)
        .presentationDetents([.fraction(0.55), .large])
        .presentationDragIndicator(.visible)
        .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.55)))
    }

    /// Which variant of the film (B, NB, Linear, camera body). Same width as the word it replaces.
    @ViewBuilder
    private var variantMenu: some View {
        if let look = CameraLooks.look(recipe.look), CameraLooks.variants(look).count > 1 {
            Menu {
                Picker("Variant", selection: Binding(get: { look.id }, set: { id in commit { $0.look = id } })) {
                    ForEach(CameraLooks.variants(look)) { Text($0.variant).tag($0.id) }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(look.variant).lineLimit(1).minimumScaleFactor(0.6)
                    Image(systemName: "chevron.up.chevron.down").font(.caption2)
                }
                .font(.subheadline.weight(.semibold))
            }
            .accessibilityLabel("Variant \(look.variant)")
        } else {
            Text("Strength").font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private var strengthRow: some View {
        HStack(spacing: 12) {
            variantMenu.frame(width: 84, alignment: .leading)
            Slider(value: Binding(get: { recipe.strength }, set: { v in
                if !dragging { push(); dragging = true }
                recipe.strength = (v * 100).rounded() / 100
            }), in: 0...1) { editing in
                if !editing { dragging = false }
            }
            .disabled(recipe.look == nil)
            .accessibilityLabel("Look strength")
            Text(EditControl.strength.text(recipe.strength))
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .frame(width: 34, alignment: .trailing)
            if !isVideo, DepthFinder.isAvailable {
                Button { commit { $0.lookDepth.toggle() } } label: {
                    Image(systemName: "square.3.layers.3d")
                        .foregroundStyle(recipe.lookDepth ? Color.white : Color.primary)
                        .frame(width: 38, height: 28)
                        .background(recipe.lookDepth ? Color.accentColor : Color(.tertiarySystemFill), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(recipe.look == nil)
                .accessibilityLabel("Look depth")
                .accessibilityAddTraits(recipe.lookDepth ? .isSelected : [])
            }
            // Always there, so the slider keeps its width.
            Button { explainFit = true } label: { Image(systemName: "info.circle") }
                .opacity(CameraLooks.look(recipe.look) == nil ? 0 : 1)
                .disabled(CameraLooks.look(recipe.look) == nil)
                .accessibilityLabel("About ΔE00")
        }
        .frame(height: 32)
        .padding(.horizontal, 16)
        .opacity(recipe.look == nil ? 0.4 : 1)
    }

    private func resetAll() {
        commit { r in
            let raw = r.useRaw
            r = PhotoRecipe()
            r.useRaw = raw
        }
    }

    private var groupStrip: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach([Self.ownLooks, Self.favoriteLooks] + CameraLooks.groups, id: \.self) { group in
                        let selected = group == lookGroup
                        Button { lookGroup = group } label: {
                            Group {
                                if group == Self.favoriteLooks { Image(systemName: selected ? "star.fill" : "star") } else { Text(group) }
                            }
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 11)
                            .frame(height: 28)
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .background(selected ? Color.accentColor : Color(.tertiarySystemFill), in: Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(group) looks")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .id(group)
                    }
                }
                .padding(.horizontal, 12)
            }
            .onChange(of: lookGroup, initial: true) { _, new in withAnimation { reader.scrollTo(new, anchor: .center) } }
        }
        .frame(height: 28)
    }

    @ViewBuilder
    private var ownLookButtons: some View {
        ForEach(LookStore.builtIns) { b in
            lookButton(id: b.id, name: b.name, badge: b.id == "Neon_Night" ? "★ Geopix" : nil, selected: recipe.look == b.id) {
                commit { $0.look = b.id; $0.strength = b.strength }
            }
        }
        ForEach(looks.user) { u in
            lookButton(id: u.id.uuidString, name: u.name,
                       selected: u.cubeFile != nil ? recipe.look == u.recipe.look : recipe.sameLook(as: u.recipe)) {
                commit { r in
                    if u.cubeFile != nil {
                        r.look = u.recipe.look
                        r.strength = 1
                    } else {
                        let raw = r.useRaw
                        let local = r.regions, layers = r.gradients
                        let start = r.trimStart, end = r.trimEnd, clip = r.clip
                        r = u.recipe
                        r.useRaw = raw
                        r.regions = local; r.gradients = layers
                        r.trimStart = start
                        r.trimEnd = end
                        r.clip = clip
                    }
                }
            }
            .contextMenu {
                Button("Delete “\(u.name)”", role: .destructive) { looks.remove(u.id) }
            }
        }
        Button { importing = true } label: {
            VStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.secondary.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .frame(width: 72, height: 72)
                    .overlay(Image(systemName: "plus").font(.title2).foregroundStyle(.secondary))
                Text("Import")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(width: 76)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Import a .cube or .xmp look")
    }

    private func cameraLookButton(_ look: CameraLook) -> some View {
        let marked = looks.favorites.contains(look.id)
        return lookButton(id: look.id, name: lookGroup == Self.favoriteLooks && !look.variant.isEmpty ? "\(look.title) \(look.variant)" : look.title,
                          label: look.name, detail: look.brand, badge: look.id.hasPrefix("cam:GR3X_") ? "Same LUT" : (look.variant.isEmpty ? nil : look.variant), selected: recipe.look == look.id) {
            commit { $0.look = look.id; $0.strength = 1 }
        }
        .overlay(alignment: .topTrailing) {
            if marked {
                Image(systemName: "star.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.yellow)
                    .shadow(radius: 1)
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .contextMenu {
            Section(look.name) {
                Button(marked ? "Remove from Favorites" : "Add to Favorites", systemImage: marked ? "star.slash" : "star") {
                    looks.toggleFavorite(look.id)
                }
            }
        }
    }

    private func lookButton(id: String, name: String, label: String? = nil, detail: String? = nil, badge: String? = nil, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Group {
                    if let image = thumbs[id] {
                        Image(uiImage: image).resizable().scaledToFill().allowsHitTesting(false)
                    } else {
                        Color(.tertiarySystemFill)
                    }
                }
                .frame(width: 72, height: 72)
                .overlay(alignment: .bottomLeading) {
                    if let badge {
                        Text(badge)
                            .font(.system(size: 9, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
                            .padding(4)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2.5))
                Text(name)
                    .font(.caption2.weight(selected ? .bold : .regular))
                    .foregroundStyle(selected ? Color.accentColor : Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(width: 76)
                Text(detail ?? " ")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.top, -4)
            }
            // The picture is wider than the tile; without this its hidden ends take the taps of the next look.
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label ?? name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Adjust (cells + ring, like the Live View console)

    private var adjustPanel: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(control.title)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.accentColor)
                        .textCase(.uppercase)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(EditControl.text(control, targetRecipe))
                        .font(.title3.weight(.bold))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                }
                .frame(width: 88, alignment: .leading)
                if isVideo { colorPages } else {
                    Picker("Settings", selection: $adjustPage) {
                        ForEach(AdjustPage.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: adjustPage) { _, page in
                        dragging = false
                        if !page.controls.contains(control) { control = page.controls[0] }
                    }
                }
                Button {
                    targetCommit { $0[keyPath: control.keyPath] = control.neutral }
                } label: {
                    Image(systemName: "arrow.counterclockwise").font(.caption.weight(.semibold))
                }
                .accessibilityLabel("Reset \(control.title)")
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(targetRecipe[keyPath: control.keyPath] == control.neutral)
            }
            FocusRing(enabled: control != .strength || targetRecipe.look != nil, nearLabel: "", farLabel: "", height: 58,
                      label: { k in
                          SettingDetents.mark(targetRecipe[keyPath: control.keyPath], k, step: control.step, range: control.range)
                              .map { control.text($0) }
                      },
                      onEnd: { dragging = false }, onStep: { nudge($0) },
                      room: { SettingDetents.room(targetRecipe[keyPath: control.keyPath], step: control.step, range: control.range) })
            .id("\(control.rawValue)-\(layerID?.uuidString ?? "global")")
            .accessibilityLabel("Dial")
            .accessibilityValue(EditControl.text(control, targetRecipe))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 4), spacing: 5) {
                ForEach(isVideo ? EditControl.basic : adjustPage.controls) { c in cell(c) }
            }
            // Sharpen has one row and its Auto button; the panel keeps its height.
            .frame(height: 109, alignment: .top)
            .overlay(alignment: .bottom) { if !isVideo && adjustPage == .sharpen { autoSharpenButton } }
        }
        .task(id: "\(adjustPage.rawValue) \(recipe.useRaw) \(base != nil)") { await measureSharpness() }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 12)
    }

    private var autoSharpenOn: Bool {
        guard let auto = autoSharpen, targetRecipe.sharpen > 0 else { return false }
        return targetRecipe.sharpenRadius == auto.radius && targetRecipe.sharpenMasking == auto.masking
    }

    private var autoSharpenButton: some View {
        Button {
            guard let auto = autoSharpen else { return }
            targetCommit { r in
                r.sharpenRadius = auto.radius
                r.sharpenMasking = auto.masking
                if r.sharpen == 0 { r.sharpen = 40 }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "wand.and.stars").font(.subheadline.weight(.semibold))
                Text("Auto").font(.subheadline.weight(.bold))
                Text(autoSharpen.map { String(format: "Radius %.1f · Masking %.0f", $0.radius, $0.masking) } ?? "")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Color.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                Image(systemName: "checkmark").font(.caption.weight(.bold)).opacity(autoSharpenOn ? 1 : 0)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
        .disabled(autoSharpen == nil)
        .accessibilityLabel("Auto sharpening")
        .accessibilityAddTraits(autoSharpenOn ? .isSelected : [])
    }

    /// Runs when the Sharpen page opens, once per photo and source (RAW and JPEG are not equally sharp).
    private func measureSharpness() async {
        guard adjustPage == .sharpen, tab == .adjust, base != nil, let shot, !shot.isVideo, autoSharpenRaw != recipe.useRaw else { return }
        let raw = recipe.useRaw
        guard let file = (raw ? shot.files.first(where: \.isRaw) : nil) ?? shot.previewFile else { return }
        let url = library.url(of: file)
        let develop = recipe.develop
        let isRaw = file.isRaw
        autoSharpen = nil
        let found = await Task.detached(priority: .userInitiated) { Deconvolution.settings(for: url, raw: isRaw, develop: develop) }.value
        guard !Task.isCancelled, let found else { return }
        autoSharpen = found
        autoSharpenRaw = raw
        // Sharpen was turned up while the photo was still being read: only values nobody touched change.
        if currentLayer == nil, recipe.sharpen > 0, recipe.sharpenRadius == 1, recipe.sharpenMasking == 0, recipe.sharpen != initial.sharpen {
            recipe.sharpenRadius = found.radius
            recipe.sharpenMasking = found.masking
        }
    }

    private func cell(_ c: EditControl) -> some View {
        let selected = control == c
        let changed = targetRecipe[keyPath: c.keyPath] != c.neutral && !(c == .strength && targetRecipe.look == nil)
        return Button {
            withAnimation(.snappy) { control = c }
        } label: {
            VStack(spacing: 1) {
                Image(systemName: c.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .frame(height: 14)
                    .accessibilityHidden(true)
                Text(c.title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(c == .strength && targetRecipe.look == nil ? "--" : c.text(targetRecipe[keyPath: c.keyPath]))
                    .font(.subheadline.weight(.bold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .foregroundStyle(changed ? Color.accentColor : Color.primary)
            }
            .frame(maxWidth: .infinity, minHeight: 52, maxHeight: 52)
            .background(selected ? Color.accentColor.opacity(0.18) : Color(.tertiarySystemFill),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(c.title) \(c.text(targetRecipe[keyPath: c.keyPath]))")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func nudge(_ n: Int) {
        if control == .strength, targetRecipe.look == nil { return }
        let kp = control.keyPath
        let snapped = SettingDetents.value(targetRecipe[keyPath: kp], clicks: n, step: control.step, range: control.range)
        guard snapped != targetRecipe[keyPath: kp] else { return }
        if !dragging { push(); dragging = true }
        var next = targetRecipe
        next[keyPath: kp] = snapped
        // The first step of Sharpen starts from the values read from the photo.
        if control == .sharpen, targetRecipe.sharpen == 0, targetRecipe.sharpenRadius == 1, targetRecipe.sharpenMasking == 0, let auto = autoSharpen {
            next.sharpenRadius = auto.radius
            next.sharpenMasking = auto.masking
        }
        recipe.changeTarget(scopedTools ? layerID : nil) { $0 = next }
    }

    // MARK: Frame and signature

    private var framePanel: some View {
        VStack(spacing: 8) {
            Picker("Part", selection: $framePart) {
                ForEach(FramePart.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            if framePart == .frame { frameControls } else { signatureControls }
        }
        .onChange(of: pickedLogo) { _, item in
            guard let item else { return }
            Task {
                pickedLogo = nil
                if let data = try? await item.loadTransferable(type: Data.self), FrameOptions.saveLogo(data: data) {
                    logoImage = FrameOptions.loadLogo().map(UIImage.init(cgImage:))
                    options.frame.mark = .logo
                    renderFrame()
                } else {
                    note = "Couldn't read that image"
                }
            }
        }
        .fileImporter(isPresented: $choosingLogo, allowedContentTypes: [.png, .image]) { result in
            guard case .success(let url) = result else { return }
            if FrameOptions.saveLogo(from: url) {
                logoImage = FrameOptions.loadLogo().map(UIImage.init(cgImage:))
                options.frame.mark = .logo
                renderFrame()
            } else {
                note = "That file isn't an image"
            }
        }
    }

    private var frameControls: some View {
        let style = options.frame.style
        let floats = style == .float3D || style == .floating
        return VStack(spacing: 6) {
            Picker("Style", selection: $options.frame.style) {
                ForEach(FrameOptions.Style.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            HStack(spacing: 10) {
                Text("Paper")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Picker("Paper", selection: $options.frame.paper) {
                    ForEach(FrameOptions.Paper.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu)
                .fixedSize()
                if style == .float3D {
                    Picker("Backdrop", selection: $options.frame.backdrop) {
                        ForEach(FrameOptions.Backdrop.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityLabel("Backdrop")
                } else {
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 32)
            .padding(.horizontal, 16)
            .disabled(style == .none)
            .opacity(style == .none ? 0.4 : 1)
            if style != .floating {
                frameSlider("Border", $options.frame.border, 0.01...0.12, text: "\(Int((options.frame.border * 100).rounded()))%")
                    .disabled(style == .none)
                    .opacity(style == .none ? 0.4 : 1)
            }
            if floats {
                frameSlider("Shadow", $options.frame.shadow, 0...1, text: "\(Int((options.frame.shadow * 100).rounded()))")
                frameSlider("Turn", $options.frame.tilt, -1...1, text: String(format: "%+.0f", options.frame.tilt * 100))
            }
            Text(options.size.hasShape ? "Shape from Export: \(options.size.rawValue)" : "Pick a size in Export (Auto: 4:5 or 16:9) for a fixed shape.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
        }
    }

    private var signatureControls: some View {
        VStack(spacing: 6) {
            Picker("Signature", selection: $options.frame.mark) {
                ForEach(FrameOptions.Mark.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            Group {
                switch options.frame.mark {
                case .off:
                    Color.clear
                case .exif:
                    VStack(alignment: .leading, spacing: 1) {
                        Text(signature.camera.isEmpty ? "No camera in EXIF" : signature.camera).font(.subheadline.weight(.semibold))
                        Text(signature.details.isEmpty ? "No exposure in EXIF" : signature.details).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                case .text:
                    TextField("Signature", text: $options.frame.text)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.done)
                case .logo:
                    HStack(spacing: 10) {
                        if let logoImage {
                            Image(uiImage: logoImage).resizable().scaledToFit()
                                .frame(width: 64, height: 30)
                                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 6))
                        }
                        PhotosPicker(selection: $pickedLogo, matching: .images, preferredItemEncoding: .current) {
                            Text(logoImage == nil ? "Logo from Photos…" : "Change…")
                        }
                        .buttonStyle(.bordered)
                        .contextMenu {
                            Button("Choose from Files…") { choosingLogo = true }
                        }
                        Picker("Logo color", selection: $options.frame.logoColor) {
                            ForEach(FrameOptions.LogoColor.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .disabled(logoImage == nil)
                    }
                }
            }
            .frame(height: 34)
            .padding(.horizontal, 12)
            HStack(spacing: 4) {
                ForEach(FrameOptions.Place.allCases, id: \.self) { place in
                    let on = options.frame.place == place
                    Button { options.frame.place = place } label: {
                        Image(systemName: place.symbol)
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 30)
                            .foregroundStyle(on ? Color.white : Color.primary)
                            .background(on ? Color.accentColor : Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(place.label)
                    .accessibilityAddTraits(on ? .isSelected : [])
                    if place == .stripRight { Divider().frame(height: 22).padding(.horizontal, 2) }
                }
            }
            .padding(.horizontal, 12)
            .disabled(options.frame.mark == .off)
            frameSlider("Size", $options.frame.markSize, 0.015...0.08, text: "\(Int((options.frame.markSize * 1000).rounded()))")
                .disabled(options.frame.mark == .off)
            frameSlider("Opacity", $options.frame.markOpacity, 0.1...1, text: "\(Int((options.frame.markOpacity * 100).rounded()))%")
                .disabled(options.frame.mark == .off)
        }
    }

    private func frameSlider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, text: String) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(width: 62, alignment: .leading)
            Slider(value: value, in: range)
                .accessibilityLabel(title)
            Text(text)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .frame(width: 50, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .frame(height: 30)
    }

    // MARK: Export

    private var exportPanel: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(ExportOptions.Size.allCases) { size in
                        let on = options.size == size
                        Button { options.size = size } label: {
                            Text(size.rawValue)
                                .font(.subheadline.weight(on ? .semibold : .regular))
                                .padding(.horizontal, 11).padding(.vertical, 6)
                                .foregroundStyle(on ? Color.white : Color.primary)
                                .background(on ? Color.accentColor : Color(.secondarySystemGroupedBackground), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 12)
            }
            HStack(spacing: 8) {
                Picker("Shape", selection: $options.fill) {
                    Text("Fit").tag(false)
                    Text("Fill").tag(true)
                }
                .pickerStyle(.segmented)
                .disabled(!options.size.hasShape)
                Picker("Format", selection: $options.format) {
                    ForEach(ExportOptions.Format.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            .padding(.horizontal, 12)
            VStack(spacing: 0) {
                Toggle("Remove location", isOn: $options.removeLocation)
                    .padding(.horizontal, 14).frame(height: 40)
            }
            .font(.subheadline)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 12)
            HStack(spacing: 8) {
                Button {
                    Task { await export() }
                } label: {
                    HStack {
                        if exporting { ProgressView().tint(.white) }
                        Text(exporting ? "Exporting…" : "Export")
                    }
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.borderedProminent)
                .disabled(exporting || base == nil)
                .accessibilityLabel("Export now")
                if let exported {
                    ShareLink(item: exported) {
                        Image(systemName: "square.and.arrow.up").frame(minWidth: 34, minHeight: 34)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Share the export")
                }
            }
            .padding(.horizontal, 12)
        }
    }

    private func export() async {
        guard let shot, !exporting else { return }
        exporting = true
        defer { exporting = false }
        do {
            let o = options
            let snapshot = recipe
            let file = try await library.exportEdit(of: shot, recipe: snapshot, options: o)
            try await MediaLibrary.addToPhotos(file, video: false)
            if snapshot == recipe && o == options { exported = file }
            note = o.size == .full ? "Saved to Photos" : "Saved to Photos · \(o.size.rawValue)"
        } catch {
            note = error.localizedDescription
        }
    }

    // MARK: Undo

    private func push() {
        undoStack.append(recipe)
        if undoStack.count > 50 { undoStack.removeFirst() }
        redoStack = []
    }

    private func commit(_ change: (inout PhotoRecipe) -> Void) {
        var r = recipe
        change(&r)
        guard r != recipe else { return }
        push()
        recipe = r
    }

    private func undo() {
        guard let last = undoStack.popLast() else { return }
        redoStack.append(recipe)
        recipe = last
    }

    private func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(recipe)
        recipe = next
    }

    // MARK: Loading and rendering

    // MARK: Effect

    private var lightChange: LightChange {
        LightChange(apply: { live, edit in
            var lights = recipe.lights
            edit(&lights)
            guard lights != recipe.lights else { return }
            if live {
                if !dragging { push(); dragging = true }
                recipe.lights = lights
            } else {
                commit { $0.lights = lights }
            }
        }, done: { dragging = false })
    }

    private var effectPage: Binding<EffectPage> {
        Binding(get: { depthOpen ? .depth : (blurOpen ? .blur : EffectPage(lightKind)) }, set: { page in
            followJob?.cancel()
            blurOpen = page == .blur
            depthOpen = page == .depth
            // An effect of the page that is on, else its first.
            if page != .blur, let kind = page.kinds.first(where: { recipe.lights[$0] != nil }) ?? page.kinds.first { lightKind = kind }
        })
    }

    /// What the ring on the picture stands for.
    private struct Mark {
        let at: (Double) -> (spot: LightEffect.Spot, strength: Double)?
        let follows: Bool
        let name: String
    }
    private var mark: Mark? {
        if depthOpen { return nil }
        if blurOpen {
            guard let blur = recipe.blur else { return nil }
            return Mark(at: { time in (spot: blur.focus(at: time), strength: 1) }, follows: blur.track != nil, name: "Focus")
        }
        guard let light = recipe.lights[lightKind] else { return nil }
        return Mark(at: { time in light.light(at: time) }, follows: light.track != nil, name: "Light")
    }

    private func changeBlur(_ live: Bool, _ edit: (inout LensBlur?) -> Void) {
        var blur = recipe.blur
        edit(&blur)
        guard blur != recipe.blur else { return }
        if live {
            if !dragging { push(); dragging = true }
            recipe.blur = blur
        } else {
            commit { $0.blur = blur }
        }
    }

    private func changeDepth(_ path: WritableKeyPath<DepthLight, Double>, _ value: Double) {
        var depth = recipe.depth ?? DepthLight()
        depth[keyPath: path] = value
        let new = depth == DepthLight() ? nil : depth
        guard new != recipe.depth else { return }
        if !dragging { push(); dragging = true }
        recipe.depth = new
    }

    /// Skin is judged up close: the largest face fills the stage, with the line of Before and after on it.
    private func showFace() {
        guard let photo = base else { return }
        Task {
            let found = await Task.detached(priority: .userInitiated) { SkinRenderer.mainFace(in: photo) }.value
            guard tab == .skin, base === photo, let found else { return }
            face = found
            split = found.midX
            withAnimation(.snappy) { fitFace() }
        }
    }

    private func fitFace() {
        guard let face, let base else { return }
        let fit = FaceZoom(face: face, photo: base.extent.size, stage: stageSize)
        zoom = fit.zoom
        zoomAnchor = fit.anchor
    }

    private func leaveFace() {
        guard face != nil else { return }
        face = nil
        withAnimation(.snappy) { zoom = 1 }
    }

    private func changeSkin(_ live: Bool, _ edit: (inout SkinEdit) -> Void) {
        var skin = recipe.skin ?? SkinEdit()
        edit(&skin)
        let new = skin == SkinEdit() ? nil : skin
        guard new != recipe.skin else { return }
        if live {
            if !dragging { push(); dragging = true }
            recipe.skin = new
        } else {
            commit { $0.skin = new }
        }
    }

    /// Moving a light by hand ends what it followed.
    private func moveLight(_ spot: LightEffect.Spot) {
        followJob?.cancel()
        if blurOpen {
            changeBlur(true) { $0?.focus = spot; $0?.track = nil }
            return
        }
        lightChange.apply(true) { l in
            l[lightKind]?.spot = spot
            l[lightKind]?.track = nil
        }
    }

    /// The clip as shown, and from its untouched picture (0…1, top left) to that.
    private var shownClip: CGSize {
        let size = clipEdit.outputSize(info.size.width, info.size.height, long: 1920, short: 1080)
        return CGSize(width: size.width, height: size.height)
    }
    private var clipPlace: CGAffineTransform {
        let out = shownClip
        guard out.width > 0, out.height > 0 else { return .identity }
        let flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 1)
        return flip.concatenating(CGAffineTransform(scaleX: info.size.width, y: info.size.height))
            .concatenating(ClipFraming.transform(from: CGRect(origin: .zero, size: info.size), clip: recipe.clip, into: out))
            .concatenating(CGAffineTransform(scaleX: 1 / out.width, y: 1 / out.height))
            .concatenating(flip)
    }

    /// Follows what is under the light from the frame the player stands on; tapped again, stops.
    private func follow() {
        if following != nil { followJob?.cancel(); return }
        let kind = lightKind
        let blur = blurOpen
        if (blur ? recipe.blur?.track : recipe.lights[kind]?.track) != nil {
            if blur { commit { $0.blur?.track = nil } } else { commit { $0.lights[kind]?.track = nil } }
            return
        }
        guard let timeline, let file = shot?.files.first(where: \.isVideo) else { return }
        clipPlayer.pause()
        let at = timeline.map.source(at: clipPlayer.position)
        guard let spot = blur ? recipe.blur?.focus(at: at) : recipe.lights[kind]?.light(at: at)?.spot else { return }
        let asset = AVURLAsset(url: library.url(of: file)), info = info
        let range = (recipe.trimStart ?? 0)...max(recipe.trimEnd ?? info.duration, (recipe.trimStart ?? 0) + 0.1)
        following = 0
        followJob = Task {
            defer { following = nil }
            do {
                let track = try await ObjectTracker.follow(asset, info: info, spot: spot, at: at, in: range) { share in
                    Task { @MainActor in if following != nil { following = min(1, max(following ?? 0, share)) } }
                }
                try Task.checkCancellation()
                if blur { commit { $0.blur?.track = track } } else { commit { $0.lights[kind]?.track = track } }
            } catch {
                if !(error is CancellationError), !Task.isCancelled { note = error.localizedDescription }
            }
        }
    }

    /// The photo or the clip's first frame through each effect.
    private func renderLightThumbs() async {
        guard let small else { return }
        for kind in effectPage.wrappedValue.kinds where lightThumbs[kind] == nil {
            while previewTask != nil && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(40))
            }
            guard !Task.isCancelled else { return }
            let image = await Task.detached(priority: .utility) { () -> UIImage? in
                var light = LightEffect(kind)
                light.amount = 80
                if kind.takesPoint { light.spot = .start }
                return PhotoRenderer.cgImage(LightRenderer.apply([light], to: small)).map(UIImage.init(cgImage:))
            }.value
            guard !Task.isCancelled else { return }
            guard self.small === small else { return }
            lightThumbs[kind] = image
        }
    }

    // MARK: Color (8 bands × hue / saturation / luminance, same ring)

    private var mono: Bool { targetRecipe.mix?.gray != nil }
    /// Black and white keeps one value per colour: how bright it becomes.
    private var mixValue: Double { targetRecipe.mix?.gray?[band.rawValue] ?? (targetRecipe.mix ?? ColorMix())[band, part] }

    private var colorPanel: some View {
        VStack(spacing: 8) {
            HStack(spacing: 0) {
                ForEach(ColorMix.Band.allCases) { b in
                    let on = band == b
                    Button {
                        withAnimation(.snappy) { band = b }
                    } label: {
                        Circle()
                            .fill(b.color)
                            .frame(width: 26, height: 26)
                            .overlay(Circle().strokeBorder(Color.primary, lineWidth: on ? 2.5 : 0).padding(-4))
                            .overlay(alignment: .bottom) {
                                Circle().fill(Color.accentColor).frame(width: 5, height: 5)
                                    .offset(y: 9)
                                    .opacity((targetRecipe.mix?.changed(b) ?? false) ? 1 : 0)
                            }
                            .frame(maxWidth: .infinity, minHeight: 40)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(b.name)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(mono ? "\(band.name) · B&W" : "\(band.name) · \(part.rawValue)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.accentColor)
                        .textCase(.uppercase)
                    Text(mixValue == 0 ? "0" : String(format: "%+.0f", mixValue))
                        .font(.title3.weight(.bold))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: 150, alignment: .leading)
                Spacer()
                Button {
                    targetCommit { r in
                        var mix = r.mix ?? ColorMix()
                        mix.gray = mix.gray == nil ? [Double](repeating: 0, count: 8) : nil
                        r.mix = mix.isNeutral ? nil : mix
                    }
                } label: {
                    Label("B&W", systemImage: "circle.lefthalf.filled").font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(mono ? Color.accentColor : Color.secondary)
                .accessibilityAddTraits(mono ? .isSelected : [])
                Button {
                    targetCommit { $0.mix = nil }
                } label: {
                    Label("Reset", systemImage: "arrow.counterclockwise").font(.caption.weight(.semibold))
                }
                .accessibilityLabel("Reset Colors")
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(targetRecipe.mix?.isNeutral ?? true)
            }
            FocusRing(enabled: true, nearLabel: "", farLabel: "", height: 58,
                      label: { k in
                          SettingDetents.mark(mixValue, k, step: 1, range: -100...100).map { $0 == 0 ? "0" : String(format: "%+.0f", $0) }
                      },
                      onEnd: { dragging = false }, onStep: { nudgeMix($0) },
                      room: { SettingDetents.room(mixValue, step: 1, range: -100...100) })
            .id("\(band.rawValue)-\(part.rawValue)-\(mono)-\(layerID?.uuidString ?? "global")")
            .accessibilityLabel("Color dial")
            .accessibilityValue("\(band.name) \(part.rawValue) \(Int(mixValue.rounded()))")
            HStack(spacing: 5) {
                ForEach(ColorMix.Part.allCases) { p in
                    let on = part == p && !mono
                    let v = mono ? 0 : (targetRecipe.mix ?? ColorMix())[band, p]
                    Button {
                        withAnimation(.snappy) { part = p }
                    } label: {
                        VStack(spacing: 1) {
                            Text(p.rawValue)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .textCase(.uppercase)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                            Text(v == 0 ? "0" : String(format: "%+.0f", v))
                                .font(.subheadline.weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(v != 0 ? Color.accentColor : Color.primary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(on ? Color.accentColor.opacity(0.18) : Color(.tertiarySystemFill),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(on ? Color.accentColor : .clear, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                    .disabled(mono)
                    .opacity(mono ? 0.4 : 1)
                    .accessibilityLabel("\(p.rawValue) \(Int(v))")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 12)
    }

    private func nudgeMix(_ n: Int) {
        var mix = targetRecipe.mix ?? ColorMix()
        let new = SettingDetents.value(mixValue, clicks: n, step: 1, range: -100...100)
        guard new != mixValue else { return }
        if !dragging { push(); dragging = true }
        if mono { mix.gray?[band.rawValue] = new } else { mix[band, part] = new }
        recipe.changeTarget(scopedTools ? layerID : nil) { $0.mix = mix.isNeutral ? nil : mix }
    }

    // MARK: Trim (video)

    private var trimPanel: some View {
        VStack(spacing: 10) {
            TrimBar(frames: frames, duration: info.duration,
                    start: Binding(get: { recipe.trimStart ?? 0 }, set: { v in
                        if !dragging { push(); dragging = true }
                        recipe.trimStart = v <= 0.05 ? nil : v
                        clipPlayer.pause()
                        clipPlayer.seek(v)
                    }),
                    end: Binding(get: { recipe.trimEnd ?? info.duration }, set: { v in
                        if !dragging { push(); dragging = true }
                        recipe.trimEnd = v >= info.duration - 0.05 ? nil : v
                        clipPlayer.pause()
                        clipPlayer.seek(v)
                    }),
                    onEnd: { dragging = false })
                .frame(height: 56)
                .padding(.horizontal, 12)
            HStack {
                Text(VideoTools.timeText(recipe.trimStart ?? 0))
                Spacer()
                Text("Length \(VideoTools.timeText((recipe.trimEnd ?? info.duration) - (recipe.trimStart ?? 0)))")
                    .fontWeight(.semibold)
                Spacer()
                Text(VideoTools.timeText(recipe.trimEnd ?? info.duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            HStack(spacing: 10) {
                Button {
                    clipPlayer.toggle(from: recipe.trimStart ?? 0, to: recipe.trimEnd)
                } label: {
                    Label("Play Selection", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                Button {
                    commit { $0.trimStart = nil; $0.trimEnd = nil }
                } label: {
                    Label("Reset Trim", systemImage: "arrow.counterclockwise").frame(maxWidth: .infinity)
                }
                .disabled(recipe.trimStart == nil && recipe.trimEnd == nil)
            }
            .buttonStyle(.bordered)
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 12)
            Text(videoSummary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
        }
    }

    private var videoSummary: String {
        var parts: [String] = []
        if info.size != .zero { parts.append("\(Int(info.size.width))×\(Int(info.size.height))") }
        if info.fps > 0 { parts.append(String(format: "%.0f fps", info.fps)) }
        parts.append(info.hasAudio ? "with sound" : "no sound")
        parts.append(info.isHDR ? "HDR → SDR Rec.709" : "Output SDR Rec.709")
        return parts.joined(separator: " · ")
    }

    // MARK: Export (video)

    private var videoExportPanel: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Picker("Size", selection: $videoOptions.size) {
                    ForEach(VideoExportOptions.Size.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Format", selection: $videoOptions.format) {
                    ForEach(VideoExportOptions.Format.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 120)
            }
            .padding(.horizontal, 12)
            VStack(spacing: 0) {
                Toggle("Remove location", isOn: $videoOptions.removeLocation)
                    .padding(.horizontal, 14).frame(height: 40)
            }
            .font(.subheadline)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 12)
            HStack(spacing: 8) {
                if exporting {
                    ProgressView(value: progress)
                        .frame(maxWidth: .infinity)
                    Text("\(Int(progress * 100))%")
                        .font(.subheadline.monospacedDigit())
                        .frame(width: 44, alignment: .trailing)
                    Button("Cancel", role: .cancel) { exportJob?.cancel() }
                        .buttonStyle(.bordered)
                } else {
                    Button {
                        startVideoExport()
                    } label: {
                        Text("Export")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(timeline == nil)
                    .accessibilityLabel("Export now")
                    if let exported {
                        ShareLink(item: exported) {
                            Image(systemName: "square.and.arrow.up").frame(minWidth: 34, minHeight: 34)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Share the export")
                    }
                }
            }
            .frame(height: 40)
            .padding(.horizontal, 12)
        }
    }

    private func startVideoExport() {
        guard let shot, !exporting else { return }
        clipPlayer.pause()
        exporting = true
        progress = 0
        let r = recipe
        let o = videoOptions
        exportJob = Task {
            defer { exporting = false }
            do {
                let file = try await library.exportVideo(of: shot, recipe: r, options: o) { progress = $0 }
                try await MediaLibrary.addToPhotos(file, video: true)
                if recipe == r && videoOptions.size == o.size && videoOptions.format == o.format && videoOptions.removeLocation == o.removeLocation { exported = file }
                note = "Saved to Photos"
            } catch is CancellationError {
                note = "Export cancelled"
            } catch {
                note = error.localizedDescription
            }
        }
    }

    private func loadVideo() async {
        guard let file = shot?.files.first(where: \.isVideo) else { failed = true; return }
        let asset = AVURLAsset(url: library.url(of: file))
        info = await VideoTools.info(asset)
        guard info.duration > 0 else { failed = true; return }
        let first = await VideoTools.frames(asset, at: [min(0.1, info.duration / 2)], maxPixels: 1600).first
        guard let cg = first?.cgImage else { failed = true; return }
        let big = CIImage(cgImage: cg)
        base = big
        let scale = 200 / max(big.extent.width, big.extent.height)
        small = big.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        refreshPlayer()
        if tab == .crop { openCrop() }
        await renderThumbs(fresh: true)
        // More pictures for a long clip, so that a short kept part still shows its own.
        let count = min(40, max(8, Int(info.duration)))
        frames = await VideoTools.frames(asset, at: (0..<count).map { info.duration * (Double($0) + 0.5) / Double(count) }, maxPixels: 160)
        if info.hasAudio {
            let url = library.url(of: file)
            levels = await Task.detached(priority: .utility) { await VideoTools.levels(url, count: 600) }.value
        }
    }

    // MARK: The clip as it plays

    /// What the player's composition was made of; anything else changes without a new one.
    private struct TimelineKey: Equatable {
        let whole: Bool
        let start: Double?, end: Double?, speed: Double, ramp: [ClipEdit.Point]?, music: String?

        init(_ r: PhotoRecipe, whole: Bool) {
            self.whole = whole
            start = whole ? nil : r.trimStart
            end = whole ? nil : r.trimEnd
            speed = whole ? 1 : r.clip?.speed ?? 1
            ramp = whole ? nil : r.clip?.ramp
            music = whole ? nil : r.clip?.music
        }
    }

    private var clipEdit: ClipEdit { recipe.clip ?? ClipEdit() }
    private var keptLength: Double { max(0, (recipe.trimEnd ?? info.duration) - (recipe.trimStart ?? 0)) }

    private var clipChange: ClipChange {
        ClipChange(apply: { live, edit in
            var clip = clipEdit
            edit(&clip)
            let new = clip == ClipEdit() ? nil : clip
            guard new != recipe.clip else { return }
            if live {
                if !dragging { push(); dragging = true }
                recipe.clip = new
            } else {
                commit { $0.clip = new }
            }
        }, done: { dragging = false })
    }

    /// Gone while cropping, where the picture stands still; Trim has its own film.
    private var playBar: some View {
        Group {
            if tab != .crop, tab != .trim {
                PlayBar(clip: clipPlayer, frames: frames, map: timeline?.map ?? SpeedMap(start: 0, length: 1, clip: nil), length: info.duration)
                    .background(Color.black)
            }
        }
    }

    /// Brings the player in line with the recipe: colours at the next frame, the rest only when it changed.
    private func refreshPlayer() {
        let r = recipe
        let key = TimelineKey(r, whole: tab == .trim)
        playerJob?.cancel()
        playerJob = Task {
            let cube = await looks.cube(for: r.look)
            guard !Task.isCancelled else { return }
            box.set(r, cube)
            if tab == .crop { return }
            guard let file = shot?.files.first(where: \.isVideo) else { return }
            do {
                if key != timelineKey || timeline == nil {
                    if timeline != nil { try await Task.sleep(for: .milliseconds(150)) }
                    let asset = AVURLAsset(url: library.url(of: file))
                    let new = try await VideoTools.timeline(asset, info: info, recipe: r, whole: key.whole)
                    let item = AVPlayerItem(asset: new.composition)
                    item.audioTimePitchAlgorithm = .spectral
                    item.videoComposition = try await VideoTools.composition(new, box: box, clip: r.clip, size: .p1080)
                    item.audioMix = VideoTools.mix(new, clip: key.whole ? nil : r.clip)
                    try Task.checkCancellation()
                    // Stays on the same moment of the clip.
                    let at = timeline.map { new.map.output(at: $0.map.source(at: clipPlayer.position)) } ?? 0
                    timeline = new
                    timelineKey = key
                    clipPlayer.load(item, duration: new.map.duration, at: at)
                } else if let timeline, let item = clipPlayer.player.currentItem {
                    if clipEdit.framing != playedFraming {
                        item.videoComposition = try await VideoTools.composition(timeline, box: box, clip: r.clip, size: .p1080)
                        try Task.checkCancellation()
                    }
                    if !key.whole, clipEdit.sound != playedSound { item.audioMix = VideoTools.mix(timeline, clip: r.clip) }
                    clipPlayer.redraw()
                }
                playedFraming = (r.clip ?? ClipEdit()).framing
                playedSound = key.whole ? [] : (r.clip ?? ClipEdit()).sound
            } catch {
                if !Task.isCancelled, timeline == nil { failed = true }
            }
        }
    }

    /// Crop works on the frame the player stands on.
    private func openCrop() {
        clipPlayer.pause()
        cropFrame = base
        renderCrop()
        guard let timeline, let file = shot?.files.first(where: \.isVideo) else { return }
        let at = timeline.map.source(at: clipPlayer.position)
        let url = library.url(of: file)
        Task {
            guard let cg = await VideoTools.frames(AVURLAsset(url: url), at: [at], maxPixels: 1600).first?.cgImage else { return }
            cropFrame = CIImage(cgImage: cg)
            renderCrop()
        }
    }

    /// The whole frame turned, mirrored and straightened, in its colours; the crop is drawn over it.
    private func renderCrop() {
        guard let frame = cropFrame ?? base else { return }
        let r = recipe
        var clip = clipEdit
        clip.crop = CropBox()
        let at = timeline?.map.source(at: clipPlayer.position) ?? 0
        cropJob?.cancel()
        cropJob = Task {
            let cube = await looks.cube(for: r.look)
            guard !Task.isCancelled else { return }
            let shown = clip
            let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                let size = shown.turned(frame.extent.width, frame.extent.height)
                let out = CGSize(width: size.width, height: size.height)
                let placed = ClipFraming.place(frame, clip: shown, into: out).image
                let moment = LightMoment(time: at, from: frame.extent, clip: shown, into: out)
                return PhotoRenderer.cgImage(PhotoRenderer.apply(r, to: placed, cube: cube, photo: false, moment: moment)).map(UIImage.init(cgImage:))
            }.value
            if !Task.isCancelled, let image { cropImage = image }
        }
    }

    private func start() async {
        guard let shot else { return }
        // Coming back to the tab runs this again: what is loaded stays, with its undo steps.
        if kept != nil, base != nil { return }
        let own = segment.flatMap { TimelineStore.shared.clip($0)?.recipe }
        var r = own ?? shot.edit ?? PhotoRecipe()
        hadEdit = shot.edit != nil
        if shot.edit == nil, own == nil {
            r.useRaw = !shot.hasJPEG
            if DemoMode.launched, UserDefaults.standard.string(forKey: "demoEditor") != nil {
                r.look = UserDefaults.standard.string(forKey: "demoLook") ?? "Japan_Daylight"
                r.strength = CameraLooks.look(r.look) == nil ? 0.75 : 1
                r.exposure = 0.3
                if UserDefaults.standard.string(forKey: "demoEditor") == "Color" {
                    var mix = ColorMix()
                    mix[.orange, .saturation] = 30
                    mix[.orange, .hue] = -10
                    mix[.blue, .luminance] = -24
                    r.mix = mix
                    band = .orange
                    part = .saturation
                }
            }
        }
        if DemoMode.launched, UserDefaults.standard.bool(forKey: "demoBlur"), DepthFinder.isAvailable {
            r.blur = LensBlur()
            r.blur?.amount = 95
            blurOpen = true
        }
        if DemoMode.launched, UserDefaults.standard.bool(forKey: "demoDepth"), DepthFinder.isAvailable {
            r.depth = DepthLight()
            r.depth?.near = 40; r.depth?.far = -40; r.depth?.warmth = 30; r.depth?.fog = 50
            r.lookDepth = true
            depthOpen = true
        }
        // Screenshots: -demoLight "Black Mist,Anamorphic" puts these on, the last one open.
        if DemoMode.launched, let names = UserDefaults.standard.string(forKey: "demoLight") {
            for kind in names.split(separator: ",").compactMap({ LightEffect.Kind(rawValue: String($0)) }) {
                var light = LightEffect(kind)
                light.amount = 70
                if kind.takesPoint { light.spot = .start }
                r.lights[kind] = light
                lightKind = kind
            }
        }
        initial = r
        recipe = r
        kept = r
        if let camera = CameraLooks.look(r.look) { lookGroup = camera.group }
        if let first = adjustPage.controls.first, !shot.isVideo { control = first }
        // Screenshots show the look they name, also on the demo photo that already has an edit.
        if DemoMode.launched, let look = UserDefaults.standard.string(forKey: "demoLook"),
           CameraLooks.look(look) != nil || LookStore.builtIns.contains(where: { $0.id == look }) {
            recipe.look = look
            recipe.strength = 1
            initial = recipe
            kept = recipe
            lookGroup = CameraLooks.look(look)?.group ?? Self.ownLooks
        }
        if DemoMode.launched, UserDefaults.standard.bool(forKey: "demoFullScreen") {
            Task {
                try? await Task.sleep(for: .seconds(2))
                fullScreen = after != nil
            }
        }
        if !shot.isVideo {
            var frame = FrameOptions.load()
            if DemoMode.launched, UserDefaults.standard.string(forKey: "demoLook") != nil { frame = FrameOptions() }
            if DemoMode.launched, let demo = UserDefaults.standard.string(forKey: "demoFrame") {
                frame = FrameOptions()
                frame.style = demo == "Border" ? .border : (demo == "Float" ? .floating : .float3D)
                frame.mark = demo == "Border" ? .text : .exif
                frame.text = "© Geopix Studio"
                frame.tilt = demo == "3D" ? 0.35 : 0
                options.size = demo == "Border" ? .instagram : (demo == "Float" ? .auto : .story)
            }
            options.frame = frame
            let meta = library.url(of: shot.files.first { !$0.isRaw } ?? shot.files[0])
            signature = await Task.detached(priority: .utility) { SignatureInfo.read(meta) }.value
            if signature.camera.isEmpty { signature.camera = shot.camera }
            logoImage = FrameOptions.loadLogo().map(UIImage.init(cgImage:))
        }
        if shot.isVideo { await loadVideo() } else { await loadBase() }
    }

    private func loadBase() async {
        guard let shot else { return }
        reloadID += 1
        let token = reloadID
        let settings = recipe.develop
        let raw = recipe.useRaw ? shot.files.first(where: \.isRaw) : nil
        guard let file = raw ?? shot.previewFile else { failed = true; return }
        let url = library.url(of: file)
        let isRaw = raw != nil
        let needOriginal = isRaw && originalRAW == nil
        let (big, tiny, original, defaults, scale) = await Task.detached(priority: .userInitiated) {
            var src = PhotoRenderer.source(url, raw: isRaw, maxPixels: 1600, develop: settings)
            // Resolve the lazy RAW graph once, preserving linear highlights for further edits.
            if isRaw, let input = src, let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB),
               let pixels = PhotoRenderer.context.createCGImage(input, from: input.extent, format: .RGBAh, colorSpace: space) {
                src = CIImage(cgImage: pixels)
            }
            let reduced = src.map { $0.transformed(by: CGAffineTransform(scaleX: 0.125,y: 0.125)) }
            let thumb = reduced.flatMap { PhotoRenderer.cgImage($0) }.map { CIImage(cgImage: $0) } ?? reduced
            let reference = needOriginal && settings != RawDevelopment()
                ? PhotoRenderer.source(url,raw: true,maxPixels:1600) : src
            let unedited = (!isRaw || needOriginal) ? reference.flatMap { PhotoRenderer.cgImage($0) } : nil
            var defaults: [Double] = []
            if needOriginal, let decoder = CIRAWFilter(imageURL:url) {
                defaults = [Double(decoder.neutralTemperature),Double(decoder.neutralTint),Double(decoder.boostAmount)]
            }
            return (src,thumb,unedited,defaults,src.map { PhotoRenderer.shrink($0, of: url, raw: isRaw) } ?? 1)
        }.value
        guard token == reloadID, !Task.isCancelled else { return }
        guard let big else {
            generation += 1
            base = nil; before = nil; after = nil; framed = nil; failed = true
            note = "Cannot decode this file. Switch to JPEG if available."
            return
        }
        if defaults.count == 3 {
            nativeTemperature = min(12000,max(2000,defaults[0]))
            nativeTint = min(150,max(-150,defaults[1]))
            nativeBoost = min(1,max(0,defaults[2]))
        }
        failed = false
        base = big
        draftBase = big.transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5))
        lightThumbs.removeAll()
        thumbVersion += 1
        small = tiny
        shrink = scale
        if let original {
            before = UIImage(cgImage:original)
            if isRaw { originalRAW = before }
        } else { before = originalRAW }
        render(refine: true)
        if tab == .skin { showFace() }
        await renderThumbs(fresh: true)
    }

    /// Draws the photo again. One picture at a time, each with the newest settings, so it follows a finger
    /// that keeps moving: a half-size draft first, the sharp one once the finger rests.
    private func render(refine: Bool = false) {
        if isVideo {
            if tab == .crop { renderCrop() }
            refreshPlayer()
            return
        }
        guard base != nil else { return }
        generation += 1
        refineTask?.cancel()
        let quick = !refine && (tab == .looks || tab == .effect || tab == .adjust || tab == .color || tab == .grade || tab == .curve || (tab == .mask && currentLayer != nil))
        if quick {
            let token = generation
            refineTask = Task {
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled, token == generation else { return }
                render(refine: true)
            }
        }
        wantsDraft = quick
        previewPending = true
        guard previewTask == nil else { return }
        previewTask = Task {
            await drainPreview()
            if !Task.isCancelled { previewTask = nil }
        }
    }

    @State private var wantsDraft = false

    private func drainPreview() async {
        while previewPending, !Task.isCancelled, let source = self.base {
            previewPending = false
            let g = generation
            let draft = wantsDraft && draftBase != nil
            let base = draft ? (draftBase ?? source) : source
            let r = recipe
            let mask = visibleMask, gradient = visibleGradient
            let graph = !draft && showGraph && mask == nil && gradient == nil
            let scale = shrink * (draft ? 0.5 : 1)
            let cube = await looks.cube(for: r.look)
            guard !Task.isCancelled, g == generation else { continue }
            if r.look?.hasPrefix("cam:") == true && r.strength > 0 && cube == nil {
                note = EditError.missingCameraLook.localizedDescription
            }
            let (output, chart, missing, faceless) = await Task.detached(priority: .userInitiated) {
                let missing: Bool
                if let mask {
                    if let selection = PhotoRenderer.regionMask(mask,in:base) {
                        let bytes = PhotoRenderer.sample(selection,limit:96).3
                        missing = !stride(from:0,to:bytes.count,by:4).contains { bytes[$0] > 12 }
                    } else { missing = true }
                } else { missing = false }
                let result = PhotoRenderer.apply(r,to:base,cube:cube,overlay:mask,gradientOverlay:gradient,shrink:scale)
                let cg = PhotoRenderer.cgImage(result)
                let chart = graph ? cg.map { ChannelStats(PhotoRenderer.sample(CIImage(cgImage:$0),limit:512).3) } : nil
                return (cg,chart,missing,!draft && (r.skin.map { !$0.isIdle && !SkinRenderer.hasFace(base) } ?? false))
            }.value
            guard !Task.isCancelled, self.base === source, let output else { continue }
            // Allow intermediate frames while dragging, never after switching looks.
            guard g == generation || (previewPending && r.look == recipe.look && mask == visibleMask && gradient == visibleGradient) else { continue }
            emptyMask = missing
            if faceless, tab == .skin { note = "No face found" }
            if let chart { stats = chart }
            after = UIImage(cgImage:output)
        }
    }

    /// The preview with its frame and signature (same renderer as the export, at preview size). Like
    /// `render`, one at a time.
    private func renderFrame() {
        frameGeneration += 1
        guard frameTask == nil else { return }
        frameTask = Task {
            var drawn: Int?
            while drawn != frameGeneration {
                drawn = frameGeneration
                await renderFrameOnce()
            }
            frameTask = nil
        }
    }

    private func renderFrameOnce() async {
        guard !isVideo, options.frame.isActive, let after, let cg = after.cgImage else {
            framed = nil
            return
        }
        let o = options.frame
        let info = signature
        let logo = logoImage?.cgImage
        let shape = options.size.hasShape ? options.size.box(for: after.size) : nil
        let image = await Task.detached(priority: .userInitiated) {
            FrameRenderer.compose(cg, options: o, info: info, logo: logo, shape: shape).map(UIImage.init(cgImage:))
        }.value
        // Taken off or another photo meanwhile: the next round shows that.
        guard options.frame.isActive, self.after != nil else { return }
        framed = image
    }

    /// Small pictures of this photo through the looks of the open group, each shown as soon as it is ready.
    private func renderThumbs(fresh: Bool = false) async {
        guard let small else { return }
        if fresh { currentThumbs = []; thumbs.removeAll(keepingCapacity: true) }
        thumbRun += 1
        let run = thumbRun
        guard tab == .looks else { return }
        var items: [(String, PhotoRecipe)] = [("original", PhotoRecipe())]
        func add(_ id: String, _ strength: Double) {
            var r = PhotoRecipe()
            r.look = id
            r.strength = strength
            items.append((id, r))
        }
        if lookGroup == Self.ownLooks {
            LookStore.builtIns.forEach { add($0.id, $0.strength) }
            items += looks.user.map { ($0.id.uuidString, $0.recipe) }
        } else {
            cameraLooks.forEach { add($0.id, 1) }
        }
        let still = !isVideo
        if let selected = recipe.look, let i = items.firstIndex(where: { $0.0 == selected }) {
            items.insert(items.remove(at: i), at: 0)
        }
        for (id, r) in items where !currentThumbs.contains(id) {
            guard !Task.isCancelled, run == thumbRun else { return }
            while previewTask != nil && run == thumbRun && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(40))
            }
            guard !Task.isCancelled, run == thumbRun else { return }
            let cube = await looks.cube(for: r.look)
            guard !Task.isCancelled, run == thumbRun else { return }
            if r.look?.hasPrefix("cam:") == true && cube == nil { continue }
            let image = await Task.detached(priority: .utility) { PhotoRenderer.cgImage(PhotoRenderer.apply(r, to: small, cube: cube, photo: still, shrink: 0.05)).map(UIImage.init(cgImage:)) }.value
            guard !Task.isCancelled, run == thumbRun else { return }
            thumbs[id] = image
            currentThumbs.insert(id)
        }
    }

    private func importLook(_ url: URL) async {
        do {
            let (entry, ignored) = try await looks.importFile(url)
            lookGroup = Self.ownLooks
            commit { r in
                if entry.cubeFile != nil {
                    r.look = entry.recipe.look
                    r.strength = 1
                } else {
                    let raw = r.useRaw
                    let local = r.regions, layers = r.gradients
                    let start = r.trimStart, end = r.trimEnd, clip = r.clip
                    r = entry.recipe
                    r.useRaw = raw
                    r.regions = local; r.gradients = layers
                    r.trimStart = start
                    r.trimEnd = end
                    r.clip = clip
                }
            }
            if !isVideo && !recipe.useRaw && entry.recipe.develop.kelvin > 0 {
                note = "Absolute Kelvin requires RAW"
            } else { note = ignored > 0 ? "Imported “\(entry.name)” · \(ignored) settings not supported" : "Imported “\(entry.name)”"
            }
            await renderThumbs()
        } catch {
            note = error.localizedDescription
        }
    }

    private static let lookTypes: [UTType] = {
        var types: [UTType] = []
        if let cube = UTType(filenameExtension: "cube") { types.append(cube) }
        if let xmp = UTType(filenameExtension: "xmp") { types.append(xmp) }
        return types.isEmpty ? [.data] : types
    }()
}

extension EditControl {
    static func text(_ c: EditControl, _ r: PhotoRecipe) -> String {
        c == .strength && r.look == nil ? "No look" : c.text(r[keyPath: c.keyPath])
    }
}

/// How far and from where a photo fitted into the stage is enlarged so that a face fills it.
struct FaceZoom: Equatable {
    var zoom: CGFloat = 1
    var anchor = UnitPoint.center

    /// `face`: 0…1 of the photo from its top left.
    init(face: CGRect, photo: CGSize, stage: CGSize) {
        guard photo.width > 0, photo.height > 0, stage.width > 0, stage.height > 0, face.width > 0, face.height > 0 else { return }
        let shown = AVMakeRect(aspectRatio: photo, insideRect: CGRect(origin: .zero, size: stage))
        // Beyond 4 the preview has no more detail to show.
        let z = min(4, stage.width / (face.width * shown.width), stage.height / (face.height * shown.height))
        guard z > 1.05 else { return }
        zoom = z
        // The place that stays still, chosen so that the middle of the face lands in the middle.
        func still(_ middle: CGFloat) -> CGFloat { min(1, max(0, (z * middle - 0.5) / (z - 1))) }
        anchor = UnitPoint(x: still((shown.minX + face.midX * shown.width) / stage.width),
                           y: still((shown.minY + face.midY * shown.height) / stage.height))
    }
}

/// Before on the left of the line, after on the right; drag anywhere to move the line.
struct BeforeAfterView: View {
    let before: UIImage
    let after: UIImage
    @Binding var split: CGFloat
    var afterLabel = "After"

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let fitted = AVMakeRect(aspectRatio: after.size, insideRect: CGRect(origin: .zero, size: size))
            let x = fitted.minX + split * fitted.width
            ZStack(alignment: .topLeading) {
                Image(uiImage: after).resizable().scaledToFit().frame(width: size.width, height: size.height)
                Image(uiImage: before).resizable().scaledToFit().frame(width: size.width, height: size.height)
                    .mask(alignment: .leading) { Rectangle().frame(width: max(0, x)) }
                tag("Before").position(x: fitted.minX + 36, y: fitted.minY + 16)
                tag(afterLabel).position(x: fitted.maxX - 60, y: fitted.minY + 16)
                Rectangle().fill(.white).frame(width: 2, height: fitted.height).position(x: x, y: fitted.midY)
                    .shadow(color: .black.opacity(0.5), radius: 3)
                Image(systemName: "arrow.left.and.right")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.black)
                    .frame(width: 32, height: 32)
                    .background(.white, in: Circle())
                    .shadow(radius: 3)
                    .position(x: x, y: fitted.midY)
            }
            .environment(\.layoutDirection, .leftToRight)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                split = min(1, max(0, (drag.location.x - fitted.minX) / max(1, fitted.width)))
            })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Before and after")
            .accessibilityValue("\(Int((1 - split) * 100)) percent edited")
            .accessibilityAdjustableAction { direction in
                split = min(1, max(0, split + (direction == .increment ? -0.05 : 0.05)))
            }
        }
    }

    private func tag(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(.black.opacity(0.55), in: Capsule())
            .fixedSize()
    }
}

/// Frames of the clip with two handles: drag either end to keep only the part between them.
struct TrimBar: View {
    let frames: [UIImage]
    let duration: Double
    @Binding var start: Double
    @Binding var end: Double
    var onEnd: () -> Void = {}

    private let handle: CGFloat = 14

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width - handle * 2
            let d = max(duration, 0.01)
            let x0 = handle + CGFloat(start / d) * w
            let x1 = handle + CGFloat(end / d) * w
            ZStack(alignment: .topLeading) {
                HStack(spacing: 0) {
                    ForEach(frames.indices, id: \.self) { i in
                        Image(uiImage: frames[i]).resizable().scaledToFill()
                            .frame(width: w / CGFloat(max(frames.count, 1)), height: proxy.size.height)
                            .clipped()
                    }
                }
                .frame(width: w, height: proxy.size.height)
                .background(Color(.tertiarySystemFill))
                .offset(x: handle)
                // Dim what is cut away.
                Rectangle().fill(.black.opacity(0.55)).frame(width: max(0, x0 - handle), height: proxy.size.height).offset(x: handle)
                Rectangle().fill(.black.opacity(0.55)).frame(width: max(0, handle + w - x1), height: proxy.size.height).offset(x: x1)
                // Kept part: yellow frame with a grip at each end.
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.yellow, lineWidth: 3)
                    .frame(width: max(handle * 2, x1 - x0 + handle * 2), height: proxy.size.height)
                    .offset(x: x0 - handle)
                    .allowsHitTesting(false)
                grip.offset(x: x0 - handle)
                    .gesture(DragGesture(coordinateSpace: .named("trim")).onChanged { g in
                        start = min(max(0, Double((g.location.x + handle / 2 - handle) / w) * d), end - 0.5)
                    }.onEnded { _ in onEnd() })
                    .accessibilityLabel("Start")
                    .accessibilityValue(VideoTools.timeText(start))
                grip.offset(x: x1)
                    .gesture(DragGesture(coordinateSpace: .named("trim")).onChanged { g in
                        end = max(min(d, Double((g.location.x - handle / 2 - handle) / w) * d), start + 0.5)
                    }.onEnded { _ in onEnd() })
                    .accessibilityLabel("End")
                    .accessibilityValue(VideoTools.timeText(end))
            }
            .coordinateSpace(name: "trim")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Trim")
    }

    private var grip: some View {
        RoundedRectangle(cornerRadius: 5)
            .fill(Color.yellow)
            .frame(width: handle)
            .overlay(Capsule().fill(.black.opacity(0.6)).frame(width: 3, height: 18))
            .contentShape(Rectangle().inset(by: -10))
    }
}

/// One tool of the row under the picture.
struct ToolButton: View {
    let name: String, symbol: String
    let on: Bool
    let tap: () -> Void

    init(_ name: String, _ symbol: String, on: Bool, tap: @escaping () -> Void) {
        self.name = name; self.symbol = symbol; self.on = on; self.tap = tap
    }

    var body: some View {
        Button(action: tap) {
            VStack(spacing: 2) {
                Image(systemName: symbol).font(.system(size: 16, weight: .semibold)).frame(height: 20)
                Text(name).font(.system(size: 10, weight: on ? .bold : .medium)).lineLimit(1).minimumScaleFactor(0.7)
                    .padding(.horizontal, 2)
            }
            .foregroundStyle(on ? Color.accentColor : Color.primary)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
