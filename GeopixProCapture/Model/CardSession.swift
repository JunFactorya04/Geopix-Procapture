import SwiftUI
import ImageIO

/// One camera card as the Import screen shows it. It outlives the screen: opening the card again
/// shows the same list, locks and thumbnails at once while the card is listed again behind it, so
/// new, deleted and newly protected shots appear without starting over.
///
/// Files from an earlier visit are shown but not `confirmed`: their camera addresses may be old
/// (reconnect, another card in the slot), so nothing is downloaded with them until the new listing
/// reaches them.
@MainActor
@Observable
final class CardSession {
    enum Show: String, CaseIterable { case notImported = "Not imported", protected = "Protected", all = "All" }
    enum Format: String, CaseIterable { case jpeg = "JPEG", raw = "RAW", both = "RAW + JPEG", all = "All" }

    /// One tile: RAW + JPEG of the same shot.
    struct Shot: Identifiable {
        let id: String
        let stem: String
        private(set) var files: [CardFile] = []
        private(set) var badge = ""
        /// Locked on the camera (any of its files).
        private(set) var protected = false
        private(set) var hasRaw = false
        private(set) var hasJPEG = false
        /// Listed by the camera during this visit.
        var confirmed = true

        init(_ file: CardFile) {
            id = file.group
            stem = file.stem
            set([file])
        }

        /// Thumbnail source: the JPEG when there is one (CCAPI thumbnails work for both).
        var preview: CardFile { files.first { !$0.isRaw } ?? files[0] }

        mutating func add(_ file: CardFile) {
            if !files.contains(where: { $0.path == file.path }) { set(files + [file]) }
        }

        mutating func replace(_ old: CardFile, with new: CardFile) {
            set(files.map { $0.path == old.path ? new : $0 })
        }

        // Worked out once: the grid asks for these for every shot on each redraw.
        private mutating func set(_ list: [CardFile]) {
            files = list
            protected = list.contains(where: \.protected)
            hasRaw = list.contains(where: \.isRaw)
            hasJPEG = list.contains(where: \.isJPEG)
            let exts = list.map(\.ext)
            badge = exts.sorted { MediaFile.rawExtensions.contains($0) && !MediaFile.rawExtensions.contains($1) }
                .map { $0 == "JPEG" ? "JPG" : $0 }.joined(separator: "+")
        }

        func has(_ format: Format) -> Bool {
            switch format {
            case .jpeg: return hasJPEG
            case .raw: return hasRaw
            case .both: return hasRaw || hasJPEG
            case .all: return true
            }
        }

        func wanted(_ format: Format) -> [CardFile] {
            files.filter { file in
                switch format {
                case .jpeg: return file.isJPEG
                case .raw: return file.isRaw
                case .both: return file.isRaw || file.isJPEG
                case .all: return true
                }
            }
        }
    }

    private static var sessions: [String: CardSession] = [:]

    static func of(_ source: CardSource) -> CardSession {
        let key = [source.id, source.camera, source.detail].joined(separator: "|")
        if let session = sessions[key] { return session }
        let session = CardSession(source)
        sessions[key] = session
        return session
    }

    private(set) var shots: [Shot] = []
    private(set) var more = true
    private(set) var note = ""
    private(set) var error: String?
    private(set) var fetching = false
    /// The listing of this visit has not reached everything on screen yet.
    private(set) var checking = false
    /// Unfinished files of an earlier import that are listed now.
    private(set) var retryFiles: [CardFile] = []
    private(set) var imported = Set<String>()

    // The view the person left, kept for the next visit.
    var show = Show(rawValue: UserDefaults.standard.string(forKey: "demoCardShow") ?? "") ?? .notImported
    var format = Format.both
    var store = ""

    @ObservationIgnored private var source: CardSource
    @ObservationIgnored private var pages: CardPages?
    @ObservationIgnored private var visit = 0
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var ahead: Task<Void, Never>?
    @ObservationIgnored private var endBrowsing: (() -> Void)?
    @ObservationIgnored private var fresh: [Shot] = []
    @ObservationIgnored private var index: [String: Int] = [:]
    @ObservationIgnored private var depth = 0
    @ObservationIgnored private var known = Set<String>()
    @ObservationIgnored private var pending = Set<String>()
    @ObservationIgnored private let gate = ThumbGate(limit: 2)

    init(_ source: CardSource) { self.source = source }

    // MARK: Visits

    /// The grid came on screen (or the camera came back): list the card from the top, behind what is
    /// already shown. `known` holds the card keys that are in the Media library.
    func open(_ source: CardSource, known: Set<String>) {
        close()
        self.source = source
        self.known = known
        pending = source.pending
        endBrowsing = source.browse?()
        pages = source.pages()
        fresh = []
        index = [:]
        depth = shots.count
        for i in shots.indices { shots[i].confirmed = false }
        checking = !shots.isEmpty
        more = true
        retryFiles = []
        markImported(shots.flatMap(\.files), reset: true)
        startLoading()
    }

    /// The grid left the screen: stop asking the camera, keep what is shown.
    func close() {
        visit += 1
        loop?.cancel()
        loop = nil
        ahead?.cancel()
        ahead = nil
        fetching = false
        endBrowsing?()
        endBrowsing = nil
    }

    func loadMore() {
        guard more, !fetching, pages != nil else { return }
        startLoading()
    }

    private func startLoading() {
        let mine = visit
        fetching = true
        error = nil
        loop = Task { [weak self] in await self?.load(mine) }
    }

    /// One page, then on until the earlier depth is covered (or the whole card, when listing is cheap).
    private func load(_ mine: Int) async {
        var retried = false
        while true {
            // Thumbnails on screen go before the rest of the list.
            for _ in 0..<20 where !gate.isIdle && !fresh.isEmpty && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard mine == visit, let pages else { return }
            do {
                let batch = try await pages.next()
                guard mine == visit else { return }
                apply(batch)
            } catch {
                guard mine == visit, !Task.isCancelled else { return }
                if !retried, (error as? SonyCard.Failure)?.isBusy == true {
                    retried = true
                    try? await Task.sleep(for: .milliseconds(800))
                    continue
                }
                self.error = error.localizedDescription
                CameraLog.add("Card browser: \(error.localizedDescription)")
                break
            }
            guard more && (source.listsAll || fresh.count < depth) else { break }
        }
        guard mine == visit else { return }
        fetching = false
    }

    private func apply(_ batch: CardPages.Batch) {
        for file in batch.files {
            if let i = index[file.group] {
                fresh[i].add(file)
            } else {
                index[file.group] = fresh.count
                fresh.append(Shot(file))
            }
        }
        more = batch.more
        note = batch.note
        // Shots of the last visit stay below until the listing reaches them; what it never
        // reaches is no longer on the card.
        let keep = more && (source.listsAll || fresh.count < depth)
        let rest = keep ? shots.filter { !$0.confirmed && index[$0.id] == nil } : []
        shots = fresh + rest
        checking = !rest.isEmpty
        markImported(batch.files)
        if !pending.isEmpty {
            retryFiles += batch.files.filter { pending.contains(source.key($0)) }
        }
        CameraLog.add("Card grid: \(shots.count) shots, \(batch.files.count) files listed, \(rest.count) to check")
    }

    private func markImported(_ files: [CardFile], reset: Bool = false) {
        if reset { imported = [] }
        guard !known.isEmpty else { return }
        imported.formUnion(files.filter { $0.versioned && known.contains(source.key($0)) }.map(\.identity))
    }

    func isImported(_ shot: Shot) -> Bool {
        guard !imported.isEmpty, shot.has(format) else { return false }
        return shot.wanted(format).allSatisfy { imported.contains($0.identity) }
    }

    /// Asks for the lock state of files whose listing did not carry it (Canon CCAPI).
    func readProperties() async {
        guard let properties = source.properties else { return }
        let mine = visit
        var unknown = 0
        for shot in shots where shot.confirmed {
            for file in shot.files where !file.protectionKnown {
                guard mine == visit, !Task.isCancelled, unknown < 3 else { return }
                if let item = try? await properties(file), item.protectionKnown {
                    guard mine == visit else { return }
                    if let i = shots.firstIndex(where: { $0.id == shot.id }) { shots[i].replace(file, with: item) }
                    if let i = index[shot.id] { fresh[i].replace(file, with: item) }
                } else { unknown += 1 }
            }
        }
    }

    // MARK: Thumbnails

    /// Decoded thumbnails of all cards; iOS empties it by itself when memory runs low.
    private static let memory: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    /// Files without size and date cannot be told apart later: their address is part of the key.
    private func thumbKey(_ file: CardFile) -> NSString {
        (source.camera + "|" + file.identity + (file.versioned ? "" : "|" + file.path)) as NSString
    }

    func cachedThumb(_ file: CardFile) -> UIImage? { Self.memory.object(forKey: thumbKey(file)) }

    /// Memory, then the phone's cache, then the camera, two at a time in the order asked. A tile that
    /// scrolled away cancels its task and leaves the queue. Nil: not available before this visit's
    /// listing reaches the file.
    func thumb(_ file: CardFile, confirmed: Bool) async throws -> UIImage? {
        if let hit = cachedThumb(file) { return hit }
        let key = thumbKey(file), source = source
        if file.versioned, let data = await CardCache.shared.image(source.key(file)), let hit = await Self.decode(data) {
            Self.keep(hit, key)
            return hit
        }
        guard confirmed else { return nil }
        guard await gate.enter() else { throw CancellationError() }
        defer { gate.leave() }
        if let hit = cachedThumb(file) { return hit }
        try Task.checkCancellation()
        let data = try await source.thumbnail(file)
        // Received is received: keep it even when the tile has just scrolled away.
        guard let image = await Self.decode(data) else { throw URLError(.cannotDecodeContentData) }
        Self.keep(image, key)
        if file.versioned { await CardCache.shared.store(data, key: source.key(file)) }
        return image
    }

    private static func keep(_ image: UIImage, _ key: NSString) {
        let pixels = image.size.width * image.scale * image.size.height * image.scale
        memory.setObject(image, forKey: key, cost: Int(pixels) * 4)
    }

    /// Decoded off the main thread, no larger than a tile needs, so scrolling only draws.
    nonisolated static func decode(_ data: Data) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 480,
            ]
            guard let file = CGImageSourceCreateWithData(data as CFData, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(file, 0, options as CFDictionary) else { return nil }
            return UIImage(cgImage: cg)
        }.value
    }

    /// Once scrolling rests, fetches the two screens of thumbnails after the last tile that appeared.
    func prefetch(after id: Shot.ID, in list: [Shot]) {
        ahead?.cancel()
        ahead = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let at = list.firstIndex(where: { $0.id == id }) else { return }
            for shot in list[(at + 1)...].prefix(30) {
                guard !Task.isCancelled, let self else { return }
                _ = try? await self.thumb(shot.preview, confirmed: shot.confirmed)
            }
        }
    }
}

/// Lets a few thumbnail requests through at a time, first come first served. Cancelled ones drop out.
@MainActor
final class ThumbGate {
    private let limit: Int
    private var running = 0
    private var waiting: [(id: UUID, go: CheckedContinuation<Bool, Never>)] = []
    var isIdle: Bool { running == 0 && waiting.isEmpty }

    init(limit: Int) { self.limit = limit }

    /// False when cancelled while waiting; otherwise call `leave` when done.
    func enter() async -> Bool {
        if Task.isCancelled { return false }
        if running < limit { running += 1; return true }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { go in
                if Task.isCancelled { go.resume(returning: false) } else { waiting.append((id, go)) }
            }
        } onCancel: {
            Task { @MainActor in self.drop(id) }
        }
    }

    func leave() {
        if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().go.resume(returning: true) }
    }

    private func drop(_ id: UUID) {
        guard let i = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: i).go.resume(returning: false)
    }
}
