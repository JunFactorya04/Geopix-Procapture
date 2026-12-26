import SwiftUI
import AVFoundation

/// The timeline of Media › Video, kept from one start of the app to the next, with its undo steps.
@MainActor @Observable
final class TimelineStore {
    static let shared = TimelineStore()

    private(set) var project: TimelineProject
    private(set) var undoStack: [TimelineProject] = []
    private(set) var redoStack: [TimelineProject] = []
    /// True while one drag changes the project many times: one undo step.
    private var live = false
    @ObservationIgnored private let file: URL
    @ObservationIgnored private var saving: Task<Void, Never>?

    init(file: URL? = nil) {
        let demo = DemoMode.launched
        self.file = file ?? (demo ? FileManager.default.temporaryDirectory : URL.applicationSupportDirectory).appendingPathComponent("Timeline.json")
        let saved = demo && file == nil ? nil : (try? Data(contentsOf: self.file)).flatMap { try? JSONDecoder().decode(TimelineProject.self, from: $0) }
        project = saved ?? TimelineProject()
    }

    func change(live: Bool = false, _ edit: (inout TimelineProject) -> Void) {
        var new = project
        edit(&new)
        guard new != project else { return }
        if !(live && self.live) { push() }
        self.live = live
        project = new
        save()
    }

    func endLive() { live = false }

    /// The editor's own undo covers its changes; here they are one step.
    func setRecipe(_ recipe: PhotoRecipe, for id: UUID) {
        change { p in
            if let i = p.segments.firstIndex(where: { $0.id == id }) { p.segments[i].recipe = recipe }
            if let i = p.overlays.firstIndex(where: { $0.id == id }) { p.overlays[i].clip.recipe = recipe }
        }
    }

    func clip(_ id: UUID?) -> TimelineProject.Segment? {
        guard let id else { return nil }
        return project.segments.first { $0.id == id } ?? project.overlays.first { $0.id == id }?.clip
    }

    func undo() {
        guard let last = undoStack.popLast() else { return }
        redoStack.append(project)
        project = last
        live = false
        save()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(project)
        project = next
        live = false
        save()
    }

    private func push() {
        undoStack.append(project)
        if undoStack.count > 50 { undoStack.removeFirst() }
        redoStack = []
    }

    private func save() {
        saving?.cancel()
        let project = project, file = file
        saving = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(project).write(to: file, options: .atomic)
        }
    }

    /// Clips of the library as pieces of a timeline, with the edits they have.
    static func segments(of shots: [MediaShot], in library: MediaLibrary) async -> [TimelineProject.Segment] {
        var out: [TimelineProject.Segment] = []
        for shot in shots {
            guard let file = shot.files.first(where: \.isVideo) else { continue }
            let info = await VideoTools.info(AVURLAsset(url: library.url(of: file)))
            guard info.duration > 0.1 else { continue }
            var recipe = shot.edit ?? PhotoRecipe()
            // The timeline has one music for all.
            recipe.clip?.music = nil; recipe.clip?.musicName = nil
            out.append(.init(shot: shot.id, recipe: recipe, length: info.duration, hasSound: info.hasAudio,
                             sourceWidth: info.size.width, sourceHeight: info.size.height))
        }
        return out
    }

    static func files(_ library: MediaLibrary) -> TimelineBuilder.Files {
        var out: TimelineBuilder.Files = [:]
        for shot in library.shots { if let file = shot.files.first(where: \.isVideo) { out[shot.id] = library.url(of: file) } }
        return out
    }

    static func cubes(for project: TimelineProject) async -> [String: LUTCube] {
        var out: [String: LUTCube] = [:]
        for look in Set((project.segments + project.overlays.map(\.clip)).compactMap(\.recipe.look)) { out[look] = await LookStore.shared.cube(for: look) }
        return out
    }

    /// Writes the timeline for Photos.
    static func export(_ project: TimelineProject, library: MediaLibrary, loud: [UUID: [Double]], options: VideoExportOptions,
                       progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        let tables = await cubes(for: project)
        for clip in project.segments + project.overlays.map(\.clip) {
            if let id = clip.recipe.look, id.hasPrefix("cam:"), clip.recipe.strength > 0, tables[id] == nil {
                throw EditError.missingCameraLook
            }
        }
        let play = try await TimelineBuilder.make(project, files: files(library), cubes: tables, loud: loud)
        guard let session = AVAssetExportSession(asset: play.composition, presetName: AVAssetExportPresetHighestQuality) else { throw EditError.export }
        let out = try MediaLibrary.exportFile("Timeline_GPX.\(options.format.rawValue)")
        session.outputURL = out
        session.outputFileType = options.format == .mp4 ? .mp4 : .mov
        // Full = 4K, as cameras film it.
        session.videoComposition = TimelineBuilder.picture(project, play, short: options.size == .full ? 2160 : options.size == .p1080 ? 1080 : 720)
        session.audioMix = play.audioMix
        session.audioTimePitchAlgorithm = .spectral
        session.shouldOptimizeForNetworkUse = true
        try await VideoTools.run(session, to: out, progress: progress)
        return out
    }
}

/// Film pictures and loudness of what is on the timeline, each read once.
@MainActor @Observable
final class TimelineMedia {
    private(set) var film: [UUID: [UIImage]] = [:]
    private(set) var waves: [String: [Float]] = [:]
    private(set) var loud: [UUID: [Double]] = [:]
    @ObservationIgnored private var asked: Set<String> = []

    static func key(_ source: TimelineProject.Sound.Source) -> String {
        switch source {
        case .effect(let id): return id
        case .file(let name): return "file:\(name)"
        case .clip(let id): return id.uuidString
        }
    }

    /// Reads what is new. The loudness of clips comes first: the music follows it.
    func load(_ project: TimelineProject, _ files: TimelineBuilder.Files) async {
        let clips = project.segments + project.overlays.map(\.clip)
        for clip in clips where clip.hasSound && loud[clip.shot] == nil && asked.insert("loud\(clip.shot)").inserted {
            guard let url = files[clip.shot] else { continue }
            loud[clip.shot] = await Task.detached(priority: .userInitiated) { await VideoTools.loudness(url) }.value
        }
        for clip in clips where film[clip.shot] == nil && asked.insert("film\(clip.shot)").inserted {
            guard let url = files[clip.shot] else { continue }
            let count = min(40, max(6, Int(clip.length)))
            film[clip.shot] = await VideoTools.frames(AVURLAsset(url: url), at: (0..<count).map { clip.length * (Double($0) + 0.5) / Double(count) }, maxPixels: 160)
        }
        var sounds = clips.filter(\.hasSound).map { (Self.key(.clip($0.shot)), files[$0.shot], $0.length) }
        for s in project.sounds {
            switch s.source {
            case .effect(let id): sounds.append((id, SoundEffect.url(id), s.length))
            case .file(let name): sounds.append((Self.key(s.source), ClipMusic.url(name), s.length))
            case .clip: break
            }
        }
        if let m = project.music { sounds.append(("file:\(m.file)", ClipMusic.url(m.file), 180)) }
        for (key, url, length) in sounds where waves[key] == nil && asked.insert("wave\(key)").inserted {
            guard let url else { continue }
            let count = min(1200, max(40, Int(length * 20)))
            waves[key] = await Task.detached(priority: .utility) { await VideoTools.levels(url, count: count) }.value
        }
    }
}
