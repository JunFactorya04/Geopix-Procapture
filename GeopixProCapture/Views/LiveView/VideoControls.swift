import SwiftUI
import UniformTypeIdentifiers

// Live Control in Video: the look on the phone's picture, and what the camera records. The two are
// labelled apart, because only the second one changes the file.

private struct RowCaption: View {
    let title: String
    let note: String

    var body: some View {
        HStack {
            Text(title).fontWeight(.bold)
            Spacer(minLength: 8)
            Text(note).foregroundStyle(.secondary)
        }
        .font(.caption2)
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

/// LOG switch, the looks as small pictures of the scene, and + for a .cube file.
struct LUTStrip: View {
    @Environment(CameraModel.self) private var camera
    @State private var importing = false
    private let store = LookStore.shared

    private static let cubeTypes: [UTType] = [UTType(filenameExtension: "cube"), .data].compactMap { $0 }

    private var looks: [String] {
        LookStore.builtIns.map(\.id) + store.user.filter { $0.cubeFile != nil }.map { "user:\($0.id)" }
    }

    var body: some View {
        let lut = camera.lut
        VStack(spacing: 3) {
            RowCaption(title: "LUT preview", note: "this screen only, not recorded")
            HStack(spacing: 6) {
                Button { lut.log.toggle() } label: {
                    item("S-Log3", selected: false) {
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
                    item(".cube", selected: false) {
                        Image(systemName: "plus").font(.headline)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color(.tertiarySystemFill))
                    }
                }
                .frame(width: 44)
                .accessibilityLabel("Import a .cube LUT")
            }
            .buttonStyle(.plain)
        }
        .fixedSize(horizontal: false, vertical: true)
        .fileImporter(isPresented: $importing, allowedContentTypes: Self.cubeTypes) { result in
            guard case .success(let url) = result else { return }
            Task { await add(url) }
        }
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
            item(name, selected: selected) {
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

    private func item<Picture: View>(_ name: String, selected: Bool, @ViewBuilder picture: () -> Picture) -> some View {
        VStack(spacing: 2) {
            picture()
                .frame(height: 38)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2.5))
            Text(name).font(.system(size: 10, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(selected ? Color.accentColor : Color.primary)
        }
        .contentShape(Rectangle())
    }

    private func add(_ url: URL) async {
        guard url.pathExtension.lowercased() == "cube" else {
            camera.touchAFHint = "Choose a .cube file."
            return
        }
        do {
            let (entry, _) = try await store.importFile(url)
            camera.lut.choose(entry.recipe.look)
        } catch {
            camera.touchAFHint = "This file is not a 3D LUT Geopix can use (.cube, 2 to 65 points)."
        }
    }
}

/// File format, frame rate, quality and picture profile as the camera reports them. A tap hands the
/// ring to one; a value the camera keeps locked is grey and says why.
struct MovieRow: View {
    @Environment(CameraModel.self) private var camera
    @Binding var dial: DialTarget

    var body: some View {
        VStack(spacing: 3) {
            RowCaption(title: "Camera records", note: "changes the file on the card")
            if camera.movieValues.isEmpty {
                // Canon reports one read-only line.
                Text(camera.movieFormat ?? "--")
                    .font(.subheadline.weight(.bold))
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityLabel("Recording format \(camera.movieFormat ?? "unknown")")
            } else {
                GeometryReader { geo in
                    let unit = (geo.size.width - 15) / 4.3
                    HStack(spacing: 5) {
                        cell(.file).frame(width: unit * 1.15)
                        cell(.rate).frame(width: unit * 0.7)
                        cell(.quality).frame(width: unit * 1.7)
                        cell(.profile).frame(width: unit * 0.75)
                    }
                }
                .frame(height: 40)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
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
                Text(value).font(.footnote.weight(.bold)).monospacedDigit().foregroundStyle(open ? Color.primary : Color.secondary)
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
                ForEach(LookStore.builtIns) { Text(LiveLUT.shortName($0.id)).tag(String?.some($0.id)) }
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
