import SwiftUI
import AVKit

struct CreateStudio: View {
    let mode: CreateMode
    private let sessionIDs: [UUID]?
    init(mode:CreateMode, run:TimelapseSession? = nil) {
        self.mode = mode
        let ids = run?.info.imported
        sessionIDs = ids
        var initial = CreateSettings()
        initial.raw = run?.info.syncFormat == "RAW"
        _options = State(initialValue:initial)
        let available = Set(MediaLibrary.shared.shots.map(\.id))
        let use = (ids ?? []).filter { available.contains($0) }
        _selected = State(initialValue:Set(mode == .milky ? Array(use.suffix(12)) : use))
    }
    private let library = MediaLibrary.shared
    @Environment(\.dismiss) private var dismiss
    @State private var selected = Set<UUID>()
    @State private var options = CreateSettings()
    @State private var picking = true
    @State private var importing = false
    @State private var result: URL?
    @State private var isPreview = false
    @State private var player: AVPlayer?
    @State private var photo: UIImage?
    @State private var job: Task<Void,Never>?
    @State private var progress = 0.0
    @State private var status = ""
    @State private var saving = false
    @State private var saved = false
    @State private var inLibrary = false
    @State private var timeOrder: TimelapseMovie.Order?

    private var photos: [MediaShot] {
        guard let sessionIDs else { return library.shots.filter { !$0.isVideo } }
        let byID = Dictionary(uniqueKeysWithValues: library.shots.map { ($0.id,$0) })
        return sessionIDs.compactMap { byID[$0] }.filter { !$0.isVideo }
    }
    private var chosen: [MediaShot] { photos.filter { selected.contains($0.id) } }
    private var busy: Bool { saving || job != nil }
    private var valid: Bool { selected.count >= 2 && (mode != .pano || selected.count <= 12) }
    var body: some View {
        NavigationStack {
            VStack(spacing:0) {
                if picking { picker } else { workspace }
                if !status.isEmpty {
                    Text(status).font(.footnote).multilineTextAlignment(.center).padding(8)
                }
                if !picking { actions }
            }
            .navigationTitle(mode.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Close") { dismiss() }.disabled(busy) }
                ToolbarItem(placement:.confirmationAction) {
                    if picking {
                        Button("Next (\(selected.count))") {
                            if mode == .lapse {
                                timeOrder = .init(source:.shots(chosen))
                                return
                            }
                            if chosen.allSatisfy({ $0.hasRaw }) && !chosen.allSatisfy({ $0.hasJPEG }) { options.raw = true }
                            picking = false
                        }.disabled(!valid)
                    } else {
                        Button("Photos (\(selected.count))") { clear(); picking = true }.disabled(busy)
                    }
                }
            }
            .fullScreenCover(item:$timeOrder) { TimelapseMovieView(source:$0.source,startRaw:options.raw) }
            .sheet(isPresented:$importing) { MediaImportSheet() }
            .onChange(of:options) { _,_ in clear() }
            .interactiveDismissDisabled(busy)
        }
        .onDisappear { job?.cancel(); player?.pause() }
    }

    private var picker: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                if let sessionIDs {
                    Text("Timelapse · \(photos.count) of \(sessionIDs.count) available").font(.headline)
                    if mode == .milky { Text("Last 12 selected by default. Choose a short stretch of night with steady exposure.").font(.footnote) }
                }
                Text(mode.help).font(.subheadline).foregroundStyle(.secondary)
                HStack {
                    if sessionIDs == nil { Button("Import") { importing = true } }
                    Spacer()
                    if mode != .pano { Button("Select all") { selected = Set(photos.map(\.id)) } }
                    if mode != .pano, let span = PickRange.filled(selected,in:photos.map(\.id)) {
                        Button("Range") { selected = span }
                    }
                    Button("Clear") { selected.removeAll() }.disabled(selected.isEmpty)
                }.buttonStyle(.bordered)
                Text(mode == .pano ? "Choose 2–12 photos" : "Choose at least 2 photos").font(.caption)
                LazyVGrid(columns:[GridItem(.adaptive(minimum:92),spacing:4)],spacing:4) {
                    ForEach(photos) { shot in
                        Button {
                            if selected.contains(shot.id) { selected.remove(shot.id) }
                            else if mode != .pano || selected.count < 12 { selected.insert(shot.id) }
                        } label: {
                            MediaTile(shot:shot,selecting:true,selected:selected.contains(shot.id))
                        }.buttonStyle(.plain)
                    }
                }
            }.padding()
        }
    }

    private var workspace: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                ZStack {
                    Color.black
                    if let player { VideoPlayer(player:player) }
                    else if let photo { Image(uiImage:photo).resizable().scaledToFit() }
                    else { Label("Tap Preview",systemImage:mode.icon).foregroundStyle(.white) }
                }
                .frame(height:245).clipped().clipShape(RoundedRectangle(cornerRadius:14))
                if result != nil { Text(isPreview ? "Preview only" : "Export ready").font(.caption.bold()) }
                Text(mode.help).font(.footnote).foregroundStyle(.secondary)
                VStack(alignment:.leading,spacing:12) {
                    Picker("Source",selection:$options.raw) {
                        Text("JPEG / HEIF").tag(false)
                        Text("RAW").tag(true)
                    }.pickerStyle(.segmented)
                    Text("Use one format for the whole set. Sorted by capture time, or filename if EXIF is missing.").font(.caption)
                    Toggle("Reverse order",isOn:$options.reverse)
                    if mode == .pano {
                        Text("Overlap · \(Int((options.overlap*100).rounded()))%")
                        Slider(value:$options.overlap,in:0.2...0.7,step:0.05)
                    } else {
                        Text("Sky from top · \(Int((options.horizon*100).rounded()))%")
                        Slider(value:$options.horizon,in:0.1...1,step:0.01)
                    }
                    if mode == .trails {
                        Picker("Trail",selection:$options.decay) {
                            Text("Grow").tag(0.0)
                            Text("Short comet").tag(4.0)
                            Text("Long comet").tag(16.0)
                        }.pickerStyle(.segmented)
                        Text("Noise threshold · \(options.threshold, specifier: "%.3f")")
                        Slider(value:$options.threshold,in:0.001...0.05,step:0.001)
                    }
                    if mode == .milky {
                        Toggle("Precision Stack · Beta",isOn:$options.precision)
                    }
                    if mode == .milky && options.precision {
                        Text("Original size · 16-bit TIFF · 2–32 photos up to 50 MP. Needs five common stars and temporary storage. Outlier rejection starts at five valid samples. Preview up to 1920 px.").font(.caption)
                    } else {
                        Picker("Output",selection:$options.output) {
                            Text("JPEG").tag("JPEG")
                            Text("TIFF 16").tag("TIFF")
                            if mode == .trails { Text("MOV").tag("MOV") }
                        }.pickerStyle(.segmented)
                        if options.output == "MOV" {
                            Picker("Frames per second",selection:$options.fps) {
                                ForEach([6,12,24,30],id:\.self) { Text("\($0) fps").tag($0) }
                            }.pickerStyle(.segmented)
                            Text("Duration · \(Double(selected.count)/Double(options.fps), specifier: "%.2f") s")
                        }
                        Picker(mode == .pano ? "Panel long edge" : "Long edge",selection:$options.side) {
                            Text("1280 px").tag(1280)
                            Text("1920 px").tag(1920)
                        }.pickerStyle(.segmented)
                        Text(mode == .pano ? "Per panel · panorama up to 6144 px wide and 8 MP" : "Maximum long edge per frame").font(.caption)
                    }
                }.disabled(busy)
            }.padding()
        }
    }

    @ViewBuilder private var actions: some View {
        VStack(spacing:8) {
            if job != nil {
                ProgressView(value:progress)
                Button("Cancel",role:.cancel) { job?.cancel() }
            } else {
                HStack {
                    Button("Preview") { run(true) }.buttonStyle(.bordered)
                    Button("Export") { run(false) }.buttonStyle(.borderedProminent)
                }
                if let result, !isPreview {
                    Button(inLibrary ? "Added to Library" : "Add to GeoPix Library") { keep(result) }.disabled(inLibrary)
                    HStack {
                        Button(saved ? "Saved" : "Save to Photos") { save(result) }.disabled(saved)
                        ShareLink(item:result) { Label("Share",systemImage:"square.and.arrow.up") }
                    }
                }
            }
        }.padding().disabled(saving)
    }

    private func clear() {
        player?.pause(); player = nil; photo = nil
        if let result, isPreview { try? FileManager.default.removeItem(at:result) }
        result = nil; status = ""; saved = false; inLibrary = false
    }
    private func keep(_ url: URL) {
        saving = true
        Task {
            defer { saving = false }
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:temp) }
            do {
                try await Task.detached { try FileManager.default.copyItem(at:url,to:temp) }.value
                let name = mode.rawValue + "-" + String(UUID().uuidString.prefix(12)) + "." + url.pathExtension
                let shot = try await library.add(fileAt:temp,name:name,camera:"GeoPix Create",source:.edited)
                inLibrary = shot != nil
                status = inLibrary ? "Saved in GeoPix Library" : "Already in Library"
            } catch { status = error.localizedDescription }
        }
    }
    private func save(_ url: URL) {
        saving = true
        Task {
            defer { saving = false }
            do {
                try await MediaLibrary.addToPhotos(url,video:url.pathExtension=="mov")
                saved = true; status = "Saved to Photos"
            } catch { status = error.localizedDescription }
        }
    }
    private func run(_ preview: Bool) {
        guard !busy else { return }
        clear()
        var files = [CreateSource]()
        let shots = chosen.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        guard valid, shots.count == selected.count else { status = "Select photos again."; return }
        for shot in shots {
            guard let file = shot.files.first(where: { !$0.isVideo && $0.isRaw == options.raw }) else {
                status = "Missing \(options.raw ? "RAW" : "JPEG / HEIF") for \(shot.title). Change source or selection."
                return
            }
            files.append(.init(url:library.url(of:file),raw:file.isRaw))
        }
        let settings = options
        progress = 0
        job = Task {
            defer { job = nil }
            do {
                let url = try await CreateEngine.make(files,mode:mode,options:settings,preview:preview) { fraction in
                    await MainActor.run { progress = fraction }
                }
                if Task.isCancelled { try? FileManager.default.removeItem(at:url); return }
                isPreview = preview; result = url
                if url.pathExtension == "mov" { player = AVPlayer(url:url) }
                else {
                    photo = await Task.detached { MediaLibrary.downsample(url,maxPixels:1440) }.value
                    if photo == nil { status = "Preview unavailable. Check the exported file." }
                }
            } catch is CancellationError { status = "Cancelled" }
            catch { status = error.localizedDescription }
        }
    }
}
