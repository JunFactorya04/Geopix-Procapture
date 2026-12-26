import SwiftUI
import UniformTypeIdentifiers

// Live Control in Video: the look on the phone's picture (not recorded), and what the camera records.

/// LOG switch, the looks as small pictures of the scene, + for .cube files, and the look in use as a file.
struct LUTStrip: View {
    @Environment(CameraModel.self) private var camera
    @State private var importing = false
    @State private var saving: CubeFile?
    @State private var savingNow = false
    private let store = LookStore.shared

    private static let cubeTypes: [UTType] = [UTType(filenameExtension: "cube"), .data].compactMap { $0 }

    private var looks: [String] {
        SLog3Look.all.map(\.id) + store.user.filter { $0.cubeFile != nil }.map { "user:\($0.id)" }
    }

    var body: some View {
        let lut = camera.lut
        HStack(spacing: 6) {
            Button { lut.log.toggle() } label: {
                item(selected: false) {
                    Text("LOG").font(.caption.weight(.heavy))
                        .foregroundStyle(lut.log ? Color.black : Color.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(lut.log ? Color.orange : Color(white: 0.2))
                }
            }
            .frame(width: 50)
            .accessibilityLabel("S-Log3 to Rec.709")
            .accessibilityValue(lut.log ? "On" : "Off")
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    lookButton(nil)
                    ForEach(looks, id: \.self) { lookButton($0) }
                }
                .padding(.horizontal, 2)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            Button { importing = true } label: {
                item(selected: false) {
                    Image(systemName: "plus").font(.headline)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(.tertiarySystemFill))
                }
            }
            .frame(width: 40)
            .accessibilityLabel("Import .cube LUTs")
            // On this view: SwiftUI keeps only one file dialog per view.
            .fileImporter(isPresented: $importing, allowedContentTypes: Self.cubeTypes, allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result, !urls.isEmpty else { return }
                Task { await add(urls) }
            }
            Button {
                Task {
                    guard let file = await lut.file() else { return }
                    saving = CubeFile(name: file.name, text: file.text)
                    savingNow = true
                }
            } label: {
                item(selected: false) {
                    Image(systemName: "square.and.arrow.down").font(.subheadline.weight(.semibold))
                        .foregroundStyle(lut.isActive ? Color.primary : Color.secondary.opacity(0.5))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(.tertiarySystemFill))
                }
            }
            .frame(width: 40)
            .disabled(!lut.isActive)
            .accessibilityLabel("Save the LUT in use")
            .fileExporter(isPresented: $savingNow, document: saving, contentType: CubeFile.type,
                          defaultFilename: saving?.name) { result in
                saving = nil
                if case .failure = result { camera.touchAFHint = "The LUT could not be saved." }
            }
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: false, vertical: true)
        // The small pictures follow the scene, slowly: they must not cost the live picture its speed.
        .task(id: "\(lut.log)-\(looks.count)") {
            while !Task.isCancelled {
                if let raw = camera.rawFrame { await lut.refreshThumbs(from: raw, looks: looks) }
                try? await Task.sleep(for: .seconds(camera.lut.thumbs.isEmpty ? 0.3 : 3))
            }
        }
    }

    private func lookButton(_ id: String?) -> some View {
        let name = id.map { LiveLUT.shortName($0) } ?? "None"
        let selected = camera.lut.look == id
        return Button { camera.lut.choose(id) } label: {
            item(selected: selected) {
                if let thumb = camera.lut.thumbs[id ?? ""] {
                    Color.clear.overlay { Image(uiImage: thumb).resizable().scaledToFill() }
                } else {
                    Color(.tertiarySystemFill)
                }
            }
        }
        .frame(width: 46)
        .accessibilityLabel("LUT \(name)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func item<Picture: View>(selected: Bool, @ViewBuilder picture: () -> Picture) -> some View {
        picture()
            .frame(height: 36)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2.5))
            .contentShape(Rectangle())
    }

    private func add(_ urls: [URL]) async {
        var first: String?, bad = 0
        for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard url.pathExtension.lowercased() == "cube", let (entry, _) = try? await store.importFile(url) else {
                bad += 1
                continue
            }
            if first == nil { first = entry.recipe.look }
        }
        if let first { camera.lut.choose(first) }
        if bad > 0 { camera.touchAFHint = "\(bad) of \(urls.count) files are not a 3D LUT Geopix can use (.cube, 2 to 65 points)." }
    }
}

struct CubeFile: FileDocument {
    static let type = UTType(filenameExtension: "cube") ?? .data
    static let readableContentTypes = [type]
    let name: String
    let text: String

    init(name: String, text: String) {
        self.name = name
        self.text = text
    }

    init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: Data(text.utf8)) }
}

/// File format, frame rate, quality, picture profile and Cine EI as the camera reports them. A tap hands the
/// ring to one; a value the camera keeps locked is grey and says why.
struct MovieRow: View {
    @Environment(CameraModel.self) private var camera
    @Binding var dial: DialTarget

    var body: some View {
        Group {
            if camera.movieValues.isEmpty {
                // Canon reports one read-only line.
                Text(camera.movieFormat ?? "--")
                    .font(.subheadline.weight(.bold))
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityLabel("Recording format \(camera.movieFormat ?? "unknown")")
            } else {
                GeometryReader { geo in
                    let unit = (geo.size.width - 20) / 4.4
                    HStack(spacing: 5) {
                        cell(.file).frame(width: unit)
                        cell(.rate).frame(width: unit * 0.65)
                        cell(.quality).frame(width: unit * 1.25)
                        cell(.profile).frame(width: unit * 0.7)
                        cell(.ei).frame(width: unit * 0.8)
                    }
                }
                .frame(height: 40)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// "140M 4:2:2 10bit" in a small cell: "140M 422 10".
    static func short(_ quality: String) -> String {
        quality.replacingOccurrences(of: ":", with: "").replacingOccurrences(of: "bit", with: "")
    }

    private func cell(_ s: CameraModel.MovieSetting) -> some View {
        let selected = dial == .movie(s)
        let value = camera.movieValues[s] ?? "--"
        let open = camera.canChange(s)
        return Button {
            guard open else {
                camera.explainLocked(s)
                return
            }
            withAnimation(.snappy) { dial = selected ? .focus : .movie(s) }
        } label: {
            VStack(spacing: 1) {
                Text(s.rawValue).font(.caption2.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
                Text(s == .quality ? Self.short(value) : value).font(.footnote.weight(.bold)).monospacedDigit().foregroundStyle(open ? Color.primary : Color.secondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 3)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(selected ? Color.accentColor.opacity(0.18) : Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(s.rawValue) \(value)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Menus of the full screen monitor

struct LUTMenu: View {
    @Environment(CameraModel.self) private var camera
    private let store = LookStore.shared

    var body: some View {
        Section("Preview only, not recorded") {
            Toggle("S-Log3 to Rec.709", isOn: Binding(get: { camera.lut.log }, set: { camera.lut.log = $0 }))
            Picker("LUT", selection: Binding(get: { camera.lut.look }, set: { camera.lut.choose($0) })) {
                Text("None").tag(String?.none)
                ForEach(SLog3Look.all) { Text($0.title).tag(String?.some($0.id)) }
                ForEach(store.user.filter { $0.cubeFile != nil }) { Text($0.name).tag(String?.some("user:\($0.id)")) }
            }
        }
    }
}

struct MovieOptions: View {
    @Environment(CameraModel.self) private var camera
    let setting: CameraModel.MovieSetting

    var body: some View {
        if camera.canChange(setting) {
            Picker(setting.rawValue, selection: Binding(get: { camera.movieValues[setting] ?? "" },
                                                        set: { camera.setMovieSoon(setting, value: $0) })) {
                ForEach(camera.movieOptions[setting] ?? [], id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.inline)
        } else {
            Button("\(camera.movieValues[setting] ?? "--") (set it on the camera)") {}.disabled(true)
        }
    }
}
