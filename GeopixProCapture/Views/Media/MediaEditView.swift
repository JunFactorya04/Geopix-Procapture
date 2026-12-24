import SwiftUI

/// Media › Edit: the editor is open at once on the last edited (or newest) photo. The strip under the
/// title switches photos; every change is kept, so there is nothing to open, confirm or close.
struct MediaEditView: View {
    @Binding var current: MediaShot.ID?
    var tab = PhotoEditorView.Tab.looks
    let importPhotos: () -> Void
    private let library = MediaLibrary.shared
    static let lastKey = "media.edit.last"

    /// The chosen photo, else the one edited last, else the newest photo.
    private var shot: MediaShot? {
        let last = UserDefaults.standard.string(forKey: Self.lastKey).flatMap(UUID.init(uuidString:))
        return library.shots.first { $0.id == current } ?? library.shots.first { $0.id == last }
            ?? library.shots.first { !$0.isVideo } ?? library.shots.first
    }

    var body: some View {
        if let shot {
            VStack(spacing: 0) {
                strip(shot.id)
                PhotoEditorView(shotID: shot.id, tab: tab, embedded: true).id(shot.id)
            }
            .onAppear { pick(shot.id) }
        } else {
            ContentUnavailableView {
                Label("No photos to edit", systemImage: "slider.horizontal.3")
            } description: {
                Text("Import a photo and it opens here, ready to edit.")
            } actions: {
                Button("Import photos", action: importPhotos).buttonStyle(.borderedProminent)
            }
        }
    }

    private func pick(_ id: MediaShot.ID) {
        current = id
        UserDefaults.standard.set(id.uuidString, forKey: Self.lastKey)
    }

    private func strip(_ selected: MediaShot.ID) -> some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 6) {
                    ForEach(library.shots) { shot in
                        Button { pick(shot.id) } label: { StripTile(shot: shot, selected: shot.id == selected) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
            }
            .onAppear { reader.scrollTo(selected, anchor: .center) }
            .onChange(of: selected) { _, new in withAnimation { reader.scrollTo(new, anchor: .center) } }
        }
        .frame(height: 48)
        .padding(.vertical, 5)
    }
}

/// One photo of the strip: fixed size, a dot when it has an edit.
private struct StripTile: View {
    let shot: MediaShot
    let selected: Bool
    @State private var image: UIImage?

    var body: some View {
        Color(.tertiarySystemFill)
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill() }
            }
            .frame(width: 48, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2.5))
            .overlay(alignment: .topTrailing) {
                if shot.edit != nil {
                    Circle().fill(Color.orange).frame(width: 8, height: 8).shadow(radius: 1).padding(5)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if shot.isVideo {
                    Image(systemName: "play.fill").font(.system(size: 9)).foregroundStyle(.white).shadow(radius: 1).padding(5)
                }
            }
            .contentShape(Rectangle())
            .task(id: shot.previewFile?.storedName) { image = await MediaLibrary.shared.image(for: shot, maxPixels: 360) }
            .accessibilityElement()
            .accessibilityLabel("Edit \(shot.title), \(shot.badge)\(shot.edit != nil ? ", edited" : "")")
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}
