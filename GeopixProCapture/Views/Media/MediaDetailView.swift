import SwiftUI
import ImageIO
import AVKit

/// One shot: the picture (pinch / double-tap to zoom), what the camera wrote in EXIF, each file and
/// where it is, and the ways out: Share, Save to Photos, Remove (the app's copy only).
struct MediaDetailView: View {
    let shotID: MediaShot.ID
    private let library = MediaLibrary.shared
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var info: [(String, String)] = []
    @State private var note: String?
    @State private var confirmRemove = false
    @State private var editing = false
    @State private var player: AVPlayer?

    private var shot: MediaShot? { library.shots.first { $0.id == shotID } }

    var body: some View {
        Group {
            if let shot {
                content(shot)
            } else {
                ContentUnavailableView("Removed", systemImage: "photo")
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(shot?.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // Edit up top as in Photos: the action row can sit under the tab bar until scrolled.
            if shot != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button("Edit") { editing = true }
                        .accessibilityIdentifier("Edit photo")
                }
            }
        }
        .fullScreenCover(isPresented: $editing) { PhotoEditorView(shotID: shotID) }
    }

    private func content(_ shot: MediaShot) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ZStack {
                    Color.black
                    if let player {
                        VideoPlayer(player: player)
                    } else if let image {
                        ZoomableImage(image: image)
                    } else {
                        ProgressView().tint(.white)
                    }
                }
                .frame(height: 320)

                if let edit = shot.edit {
                    HStack {
                        Label("Edited · \(LookStore.shared.name(of: edit.look))", systemImage: "slider.horizontal.3")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                        Spacer()
                        Button("Revert") { library.setEdit(nil, for: shot.id) }
                            .font(.subheadline)
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 40)
                    .card()
                    .padding(.horizontal)
                }

                if !info.isEmpty {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(info, id: \.0) { item in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.0).font(.caption).foregroundStyle(.secondary)
                                Text(item.1).font(.subheadline.weight(.semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.8)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .card()
                        }
                    }
                    .padding(.horizontal)
                }

                Text("FILES")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 30)
                    .padding(.top, 4)
                VStack(spacing: 0) {
                    ForEach(shot.files) { file in
                        HStack {
                            Text(file.name).font(.subheadline)
                            Text(ByteCountFormatter.string(fromByteCount: file.bytes, countStyle: .file))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Label(file.inPhotos ? "In Photos" : "On iPhone",
                                  systemImage: file.inPhotos ? "star.circle.fill" : "checkmark.circle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(file.inPhotos ? Color.orange : Color.green)
                                .frame(width: 104, alignment: .trailing)
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        if file.id != shot.files.last?.id { Divider().padding(.leading, 14) }
                    }
                }
                .card()
                .padding(.horizontal)

                Text("Kept exactly as the camera wrote it: original bytes, EXIF and GPS. \(shot.camera) · added \(shot.date.formatted(date: .abbreviated, time: .shortened)).")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 30)

                HStack(spacing: 0) {
                    ShareLink(items: shot.files.map(library.url(of:))) {
                        action("Share", "square.and.arrow.up")
                    }
                    Button {
                        editing = true
                    } label: {
                        action("Edit", "slider.horizontal.3")
                    }
                    .accessibilityLabel("Edit in editor")
                    Button {
                        Task {
                            do {
                                try await library.saveToPhotos(shot)
                                note = "Saved to Photos"
                            } catch {
                                note = error.localizedDescription
                            }
                        }
                    } label: {
                        action(shot.inPhotos ? "Save again" : "Save to Photos", "photo.badge.plus")
                    }
                    Button(role: .destructive) {
                        confirmRemove = true
                    } label: {
                        action("Remove", "trash")
                    }
                }
                .padding(.vertical, 6)
                .card()
                .padding(.horizontal)
            }
            .padding(.bottom, 24)
        }
        .task(id: "\(shot.previewFile?.storedName ?? "")\(shot.edit.map { "\($0.hashValue)" } ?? "")") { await load(shot) }
        .overlay(alignment: .bottom) {
            if let note {
                Text(note)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 20)
                    .task {
                        try? await Task.sleep(for: .seconds(2.5))
                        self.note = nil
                    }
            }
        }
        .confirmationDialog("Remove \(shot.title) from Geopix?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove from Geopix", role: .destructive) {
                library.remove([shot.id])
                dismiss()
            }
        } message: {
            Text("Only the copy in this app is deleted. The camera card and iPhone Photos are not touched.")
        }
    }

    private func action(_ title: String, _ symbol: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.title3)
            Text(title).font(.caption)
        }
        .frame(maxWidth: .infinity, minHeight: 50)
        .contentShape(Rectangle())
    }

    private func load(_ shot: MediaShot) async {
        if let clip = shot.files.first(where: \.isVideo) {
            if player == nil { player = AVPlayer(url: library.url(of: clip)) }
            return
        }
        image = await library.image(for: shot, maxPixels: 2400)
        if let edit = shot.edit { image = await Self.rendered(shot, edit) ?? image }
        guard let file = shot.previewFile else { return }
        let url = library.url(of: file)
        info = await Task.detached(priority: .utility) { Self.exif(url) }.value
    }

    /// The shot with its edit applied (screen size), so the detail shows what Export would make.
    private static func rendered(_ shot: MediaShot, _ edit: PhotoRecipe) async -> UIImage? {
        let library = MediaLibrary.shared
        let raw = edit.useRaw ? shot.files.first(where: \.isRaw) : nil
        guard let file = raw ?? shot.previewFile else { return nil }
        let url = library.url(of: file)
        let cube = await LookStore.shared.cube(for: edit.look)
        return await Task.detached(priority: .userInitiated) {
            guard let src = PhotoRenderer.source(url, raw: raw != nil, maxPixels: 2400, develop: edit.develop) else { return nil }
            let shrink = PhotoRenderer.shrink(src, of: url, raw: raw != nil)
            return PhotoRenderer.cgImage(PhotoRenderer.apply(edit, to: src, cube: cube, shrink: shrink)).map(UIImage.init(cgImage:))
        }.value
    }

    /// Camera, date, exposure and lens from the file's EXIF / TIFF tags (read only, never changed).
    nonisolated static func exif(_ url: URL) -> [(String, String)] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return [] }
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        var out: [(String, String)] = []
        if let model = tiff[kCGImagePropertyTIFFModel] as? String { out.append(("Camera", model)) }
        if let date = exif[kCGImagePropertyExifDateTimeOriginal] as? String { out.append(("Taken", date)) }
        var exposure: [String] = []
        if let t = exif[kCGImagePropertyExifExposureTime] as? Double, t > 0 {
            exposure.append(t >= 1 ? String(format: "%.0f\"", t) : "1/\(Int((1 / t).rounded()))")
        }
        if let f = exif[kCGImagePropertyExifFNumber] as? Double { exposure.append(String(format: "f/%.1f", f)) }
        if let iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first { exposure.append("ISO \(iso)") }
        if !exposure.isEmpty { out.append(("Exposure", exposure.joined(separator: " · "))) }
        var lens: [String] = []
        if let name = exif[kCGImagePropertyExifLensModel] as? String { lens.append(name) }
        if let mm = exif[kCGImagePropertyExifFocalLength] as? Double { lens.append(String(format: "%.0f mm", mm)) }
        if !lens.isEmpty { out.append(("Lens", lens.joined(separator: " · "))) }
        if props[kCGImagePropertyGPSDictionary] != nil { out.append(("Location", "In the file")) }
        if let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int {
            out.append(("Size", "\(w) × \(h)"))
        }
        return out
    }
}
