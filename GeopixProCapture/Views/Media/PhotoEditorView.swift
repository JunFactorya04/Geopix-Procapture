import SwiftUI
import AVFoundation
import CoreImage
import UniformTypeIdentifiers

/// The editor: the photo fills the top (before/after line to drag), one fixed-height panel below it
/// (Looks, Adjust or Export), so it fits one screen without scrolling. Adjust works like the Live View
/// console: tap a setting cell, the toothed ring changes it. Nothing is written to the camera's file;
/// Done keeps the recipe, Export writes a new copy into the library.
struct PhotoEditorView: View {
    enum Tab: String, CaseIterable { case looks = "Looks", adjust = "Adjust", export = "Export" }

    let shotID: MediaShot.ID
    private let library = MediaLibrary.shared
    private let looks = LookStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var tab: Tab
    @State private var recipe = PhotoRecipe()
    @State private var initial = PhotoRecipe()
    @State private var undoStack: [PhotoRecipe] = []
    @State private var redoStack: [PhotoRecipe] = []
    @State private var dragging = false
    @State private var accumulated = 0.0
    @State private var control = EditControl.exposure

    @State private var base: CIImage?
    @State private var small: CIImage?
    @State private var before: UIImage?
    @State private var after: UIImage?
    @State private var thumbs: [String: UIImage] = [:]
    @State private var generation = 0
    @State private var failed = false

    @State private var compare = true
    @State private var split: CGFloat = 0.5
    @State private var holding = false

    @State private var importing = false
    @State private var naming = false
    @State private var presetName = ""
    @State private var confirmDiscard = false
    @State private var options = ExportOptions()
    @State private var exporting = false
    @State private var exported: MediaShot?
    @State private var note: String?

    init(shotID: MediaShot.ID, tab: Tab = .looks) {
        self.shotID = shotID
        _tab = State(initialValue: tab)
    }

    private var shot: MediaShot? { library.shots.first { $0.id == shotID } }
    private var canUseRaw: Bool { (shot?.hasRaw ?? false) && (shot?.hasJPEG ?? false) }
    private static let panelHeight: CGFloat = 236

    var body: some View {
        VStack(spacing: 0) {
            topBar
            stage
            Picker("Tool", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)
            Group {
                switch tab {
                case .looks: looksPanel
                case .adjust: adjustPanel
                case .export: exportPanel
                }
            }
            .frame(height: Self.panelHeight, alignment: .top)
        }
        .background(Color(.systemGroupedBackground))
        .task { await start() }
        .onChange(of: recipe) { old, new in
            if old.useRaw != new.useRaw { Task { await loadBase() } } else { render() }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: Self.lookTypes) { result in
            guard case .success(let url) = result else { return }
            Task { await importLook(url) }
        }
        .alert("Save as Preset", isPresented: $naming) {
            TextField("Name", text: $presetName)
            Button("Save") {
                let name = presetName.trimmingCharacters(in: .whitespaces)
                _ = looks.savePreset(name: name.isEmpty ? "My Preset" : name, recipe: recipe)
                note = "Preset saved"
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Keeps this look and every adjustment, to use on other photos.")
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
        .sensoryFeedback(.selection, trigger: recipe)
    }

    // MARK: Top bar and picture

    private var topBar: some View {
        HStack(spacing: 14) {
            Button("Cancel") {
                if recipe.sameLook(as: initial) { dismiss() } else { confirmDiscard = true }
            }
            .buttonStyle(.bordered)
            Spacer(minLength: 0)
            Button { undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(undoStack.isEmpty)
                .accessibilityLabel("Undo")
            Button { redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .disabled(redoStack.isEmpty)
                .accessibilityLabel("Redo")
            Button { compare.toggle() } label: {
                Image(systemName: compare ? "rectangle.split.2x1.fill" : "rectangle.split.2x1")
            }
            .accessibilityLabel(compare ? "Hide before and after" : "Show before and after")
            if canUseRaw {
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

    private var stage: some View {
        ZStack {
            Color.black
            if let after {
                if compare, let before {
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
        .clipped()
    }

    // MARK: Looks

    private var looksPanel: some View {
        VStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    lookButton(id: "original", name: "Original", selected: recipe.look == nil) {
                        commit { $0.look = nil }
                    }
                    ForEach(LookStore.builtIns) { b in
                        lookButton(id: b.id, name: b.name, selected: recipe.look == b.id) {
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
                                    r = u.recipe
                                    r.useRaw = raw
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
                .padding(.horizontal, 12)
            }
            .frame(height: 100)

            HStack(spacing: 12) {
                Text("Strength")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Slider(value: Binding(get: { recipe.strength }, set: { v in
                    if !dragging { push(); dragging = true }
                    recipe.strength = (v * 20).rounded() / 20
                }), in: 0...1) { editing in
                    if !editing { dragging = false }
                }
                .disabled(recipe.look == nil)
                .accessibilityLabel("Look strength")
                Text(EditControl.strength.text(recipe.strength))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .frame(width: 34, alignment: .trailing)
            }
            .padding(.horizontal, 16)
            .opacity(recipe.look == nil ? 0.4 : 1)

            HStack(spacing: 10) {
                Button {
                    presetName = looks.name(of: recipe.look)
                    naming = true
                } label: {
                    Label("Save as Preset", systemImage: "plus.circle")
                        .frame(maxWidth: .infinity)
                }
                .disabled(recipe.isNeutral)
                Button {
                    commit { r in
                        let raw = r.useRaw
                        r = PhotoRecipe()
                        r.useRaw = raw
                    }
                } label: {
                    Label("Reset All", systemImage: "arrow.counterclockwise")
                        .frame(maxWidth: .infinity)
                }
                .disabled(recipe.isNeutral)
            }
            .buttonStyle(.bordered)
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 12)
        }
    }

    private func lookButton(id: String, name: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Group {
                    if let image = thumbs[id] {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else {
                        Color(.tertiarySystemFill)
                    }
                }
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2.5))
                Text(name)
                    .font(.caption2.weight(selected ? .bold : .regular))
                    .foregroundStyle(selected ? Color.accentColor : Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(width: 76)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Adjust (cells + ring, like the Live View console)

    private var adjustPanel: some View {
        VStack(spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(control == .strength ? "Look strength" : control.title)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.accentColor)
                        .textCase(.uppercase)
                    Text(EditControl.text(control, recipe))
                        .font(.title3.weight(.bold))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                }
                .frame(width: 140, alignment: .leading)
                Spacer()
                Button {
                    commit { $0[keyPath: control.keyPath] = control.neutral }
                } label: {
                    Label("Reset", systemImage: "arrow.counterclockwise").font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(recipe[keyPath: control.keyPath] == control.neutral)
            }
            FocusRing(enabled: control != .strength || recipe.look != nil, nearLabel: "", farLabel: "", height: 34,
                      detents: true, onEnd: {
                accumulated = 0
                dragging = false
            }) { delta in
                accumulated += delta
                let travel = 27.0 / 600.0
                while accumulated >= travel / 2 { accumulated -= travel; nudge(1) }
                while accumulated <= -travel / 2 { accumulated += travel; nudge(-1) }
            }
            .accessibilityLabel("Dial")
            .accessibilityValue(EditControl.text(control, recipe))
            .accessibilityAdjustableAction { direction in
                nudge(direction == .increment ? 1 : -1)
                dragging = false
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 4), spacing: 5) {
                ForEach(EditControl.allCases) { c in cell(c) }
            }
        }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 12)
    }

    private func cell(_ c: EditControl) -> some View {
        let selected = control == c
        let changed = recipe[keyPath: c.keyPath] != c.neutral && !(c == .strength && recipe.look == nil)
        return Button {
            withAnimation(.snappy) { control = c }
        } label: {
            VStack(spacing: 1) {
                Text(c.title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(c == .strength && recipe.look == nil ? "--" : c.text(recipe[keyPath: c.keyPath]))
                    .font(.subheadline.weight(.bold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .foregroundStyle(changed ? Color.accentColor : Color.primary)
            }
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(selected ? Color.accentColor.opacity(0.18) : Color(.tertiarySystemFill),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(c.title) \(c.text(recipe[keyPath: c.keyPath]))")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func nudge(_ n: Int) {
        if control == .strength, recipe.look == nil { return }
        let kp = control.keyPath
        let r = control.range
        let new = min(r.upperBound, max(r.lowerBound, ((recipe[keyPath: kp] / control.step).rounded() + Double(n)) * control.step))
        let snapped = (new * 100).rounded() / 100
        guard snapped != recipe[keyPath: kp] else { return }
        if !dragging { push(); dragging = true }
        recipe[keyPath: kp] = snapped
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
                Divider().padding(.leading, 14)
                Toggle("Also save to Photos", isOn: $options.alsoToPhotos)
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
                        Text(exporting ? "Exporting…" : "Export Copy")
                    }
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.borderedProminent)
                .disabled(exporting || base == nil)
                .accessibilityIdentifier("Export copy")
                if let exported, let file = exported.files.first {
                    ShareLink(item: library.url(of: file)) {
                        Image(systemName: "square.and.arrow.up").frame(minWidth: 34, minHeight: 34)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Share the copy")
                }
            }
            .padding(.horizontal, 12)
            Text(exported.map { "Saved as \($0.title) in Media. The original is unchanged." }
                 ?? "Makes a new photo in Media. The original stays as the camera wrote it.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
        }
    }

    private func export() async {
        guard let shot, !exporting else { return }
        exporting = true
        defer { exporting = false }
        do {
            exported = try await library.exportEdit(of: shot, recipe: recipe, options: options)
            note = "Copy saved in Media"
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

    private func start() async {
        guard let shot else { return }
        var r = shot.edit ?? PhotoRecipe()
        if shot.edit == nil {
            r.useRaw = !shot.hasJPEG
            if DemoMode.launched, UserDefaults.standard.string(forKey: "demoEditor") != nil {
                r.look = "Japan_Daylight"
                r.strength = 0.75
                r.exposure = 0.3
            }
        }
        initial = r
        recipe = r
        await loadBase()
    }

    private func loadBase() async {
        guard let shot else { return }
        let raw = recipe.useRaw ? shot.files.first(where: \.isRaw) : nil
        guard let file = raw ?? shot.previewFile else { failed = true; return }
        let url = library.url(of: file)
        let isRaw = raw != nil
        let (big, tiny) = await Task.detached(priority: .userInitiated) {
            (PhotoRenderer.source(url, raw: isRaw, maxPixels: 1600), PhotoRenderer.source(url, raw: isRaw, maxPixels: 200))
        }.value
        guard let big else { failed = true; return }
        base = big
        small = tiny
        before = await Task.detached(priority: .userInitiated) { PhotoRenderer.cgImage(big).map(UIImage.init(cgImage:)) }.value
        render()
        await renderThumbs()
    }

    /// Latest-wins: a render that finishes after a newer change is dropped.
    private func render() {
        guard let base else { return }
        generation += 1
        let g = generation
        let r = recipe
        Task {
            let cube = await looks.cube(for: r.look)
            let image = await Task.detached(priority: .userInitiated) {
                PhotoRenderer.cgImage(PhotoRenderer.apply(r, to: base, cube: cube)).map(UIImage.init(cgImage:))
            }.value
            guard g == generation, let image else { return }
            after = image
        }
    }

    private func renderThumbs() async {
        guard let small else { return }
        var out: [String: UIImage] = [:]
        let plain = PhotoRecipe()
        out["original"] = await Task.detached { PhotoRenderer.cgImage(small).map(UIImage.init(cgImage:)) }.value
        var items: [(String, PhotoRecipe)] = LookStore.builtIns.map { b in
            var r = plain
            r.look = b.id
            r.strength = b.strength
            return (b.id, r)
        }
        items += looks.user.map { ($0.id.uuidString, $0.recipe) }
        for (id, r) in items {
            let cube = await looks.cube(for: r.look)
            out[id] = await Task.detached { PhotoRenderer.cgImage(PhotoRenderer.apply(r, to: small, cube: cube)).map(UIImage.init(cgImage:)) }.value
        }
        thumbs = out
    }

    private func importLook(_ url: URL) async {
        do {
            let (entry, ignored) = try await looks.importFile(url)
            commit { r in
                if entry.cubeFile != nil {
                    r.look = entry.recipe.look
                    r.strength = 1
                } else {
                    let raw = r.useRaw
                    r = entry.recipe
                    r.useRaw = raw
                }
            }
            note = ignored > 0 ? "Imported “\(entry.name)” · \(ignored) settings not supported" : "Imported “\(entry.name)”"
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
