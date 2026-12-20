import UIKit

/// Canon Camera Control API (CCAPI) over WiFi: `http://<camera>:8080/ccapi/ver100/…`.
///
/// CCAPI must be activated on the camera once (Canon's free developer programme), then the camera is
/// put on the same WiFi as the phone (for example the Geopix box's GEOPIX network) and its IP typed in.
/// Live view is polled as JPEG frames (`shooting/liveview/flip`); manual focus uses
/// `shooting/control/drivefocus` with near1…3 / far1…3 (fine, medium, large steps).
@MainActor
final class CanonCCAPITransport: CameraTransport {
    /// Focus-ring travel (fraction of the ring) that equals one fine step.
    static let nudgePerFineStep = 0.004

    private weak var model: CameraModel?
    private let base: URL
    private let session: URLSession
    private let downloadSession: URLSession
    private var liveTask: Task<Void, Never>?
    private var eventTask: Task<Void, Never>?
    private var fetching = false
    private var focusQueue: [String] = []
    private var focusRunning = false
    private var nudgeRemainder = 0.0

    init(host: String, model: CameraModel) {
        var h = host
        if !h.contains(":") { h += ":8080" }
        base = URL(string: "http://\(h)/ccapi/ver100/") ?? URL(string: "http://192.168.4.2:8080/ccapi/ver100/")!
        self.model = model
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.allowsCellularAccess = false
        config.httpMaximumConnectionsPerHost = 2
        session = URLSession(configuration: config)
        let download = URLSessionConfiguration.ephemeral
        download.timeoutIntervalForRequest = 30
        download.timeoutIntervalForResource = 600
        download.allowsCellularAccess = false
        downloadSession = URLSession(configuration: download)
    }

    // MARK: Lifecycle

    func start() {
        liveTask = Task { [weak self] in await self?.run() }
    }

    func stop() {
        liveTask?.cancel()
        liveTask = nil
        eventTask?.cancel()
        eventTask = nil
        focusQueue.removeAll()
        Task { [session, base] in
            // Leave the camera's own screen as it was.
            var r = URLRequest(url: base.appendingPathComponent("shooting/liveview"))
            r.httpMethod = "POST"
            r.httpBody = try? JSONSerialization.data(withJSONObject: ["liveviewsize": "off", "cameradisplay": "on"])
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            _ = try? await session.data(for: r)
        }
    }

    private func run() async {
        CameraLog.add("CCAPI connect \(base.absoluteString)")
        do {
            let info = try await getJSON("deviceinformation")
            model?.cameraName = info.str("productname") ?? "Canon"
            try await send("POST", "shooting/liveview", ["liveviewsize": "medium", "cameradisplay": "on"])
            await refreshSettings()
            model?.connection = .connected
            startEventWatch()
            var failures = 0
            while !Task.isCancelled {
                do {
                    let data = try await getData("shooting/liveview/flip")
                    model?.showJPEG(data)
                    failures = 0
                } catch is CancellationError {
                    return
                } catch {
                    failures += 1
                    if failures > 15 { throw error }
                    try await Task.sleep(for: .milliseconds(200))
                }
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            CameraLog.add("CCAPI failed: \(error.localizedDescription)")
            model?.connectionFailed("Could not reach the Canon camera: \(error.localizedDescription)")
        }
    }

    private func refreshSettings() async {
        let keys: [(CameraModel.Setting, String)] = [(.mode, "shootingmodedial"), (.shutter, "tv"), (.aperture, "av"),
                                                    (.iso, "iso"), (.ev, "exposure"), (.wb, "wb"), (.drive, "drive")]
        for (setting, key) in keys {
            guard let json = try? await getJSON("shooting/settings/\(key)") else { continue }
            let ability = (json.arr("ability") ?? []).compactMap { $0 as? String }
            model?.applyRemote(setting, value: json.str("value"), ability: ability)
        }
        if let json = try? await getJSON("shooting/settings/moviequality"), let v = json.str("value") {
            model?.movieFormat = Self.movieFormatText(v)
        }
    }

    /// "uhd_2997p_ipb_standard" → "UHD 29.97p".
    static func movieFormatText(_ raw: String) -> String {
        let parts = raw.split(separator: "_")
        guard parts.count >= 2 else { return raw.uppercased() }
        var rate = String(parts[1])
        if rate.hasSuffix("p"), let n = Double(rate.dropLast()), n > 1000 { rate = String(format: "%.2fp", n / 100) }
        return parts[0].uppercased() + " " + rate
    }

    // MARK: Commands

    func focusStep(_ step: CameraModel.FocusStep) {
        let value: String
        switch step {
        case .nearSmall: value = "near1"
        case .nearMedium: value = "near2"
        case .nearLarge: value = "near3"
        case .farSmall: value = "far1"
        case .farMedium: value = "far2"
        case .farLarge: value = "far3"
        }
        enqueueFocus(value)
    }

    /// The focus ring sends fine steps; a long sweep uses medium steps so the lens keeps up.
    func focusNudge(_ delta: Double) {
        nudgeRemainder += delta
        let fine = Int(nudgeRemainder / Self.nudgePerFineStep)
        guard fine != 0 else { return }
        nudgeRemainder -= Double(fine) * Self.nudgePerFineStep
        model?.focusSteps += fine
        var left = abs(fine)
        let dir = fine < 0 ? "near" : "far"
        while left >= 5 {
            enqueueFocus("\(dir)2")
            left -= 5
        }
        for _ in 0..<left { enqueueFocus("\(dir)1") }
    }

    func setFocusMode(_ mode: CameraModel.FocusMode) {
        // MF itself is the lens switch on most Canon lenses; drive focus works with the lens on AF.
        switch mode {
        case .afs: fire("PUT", "shooting/settings/afoperation", ["value": "oneshot"])
        case .afc: fire("PUT", "shooting/settings/afoperation", ["value": "servo"])
        case .mf: break
        }
    }

    func set(_ setting: CameraModel.Setting, value: String) {
        let key: String
        switch setting {
        case .mode: return // the mode dial is physical
        case .shutter: key = "tv"
        case .aperture: key = "av"
        case .iso: key = "iso"
        case .ev: key = "exposure"
        case .wb: key = "wb"
        case .drive: key = "drive"
        }
        fire("PUT", "shooting/settings/\(key)", ["value": value])
    }

    func setMovieMode(_ on: Bool) {
        // EOS R bodies with a stills/movie switch ignore this; the others change mode.
        fire("POST", "shooting/control/moviemode", ["action": on ? "on" : "off"])
    }

    func record(_ start: Bool) {
        fire("POST", "shooting/control/recbutton", ["action": start ? "start" : "stop"])
    }

    func halfPress() {
        Task {
            try? await send("POST", "shooting/control/shutterbutton/manual", ["action": "half_press", "af": true])
            try? await Task.sleep(for: .milliseconds(700))
            try? await send("POST", "shooting/control/shutterbutton/manual", ["action": "release", "af": true])
        }
    }

    func shoot(autofocus: Bool) {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.send("POST", "shooting/control/shutterbutton", ["af": autofocus])
            } catch {
                self.model?.lastError = "Camera refused the shot: \(error.localizedDescription)"
                return
            }
            await self.fetchNewShots()
        }
    }

    // MARK: Photos

    /// After a shot the camera lists the new file under `addedcontents` in its event poll; the
    /// display-size JPEG of it (works for CR3 too) goes to the review strip.
    private func fetchNewShots() async {
        guard !fetching else { return }
        fetching = true
        defer { fetching = false }
        for _ in 0..<8 where !Task.isCancelled {
            if await takeAddedShot() { return }
            try? await Task.sleep(for: .milliseconds(300))
        }
    }

    /// Shots fired by the box (or on the camera itself) also land in `addedcontents`, so the event
    /// queue is checked every 1.5 s while connected and each new file goes to the review strip.
    private func startEventWatch() {
        eventTask?.cancel()
        eventTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1500))
                guard let self, !self.fetching else { continue }
                self.fetching = true
                _ = await self.takeAddedShot()
                self.fetching = false
            }
        }
    }

    /// One event poll; returns true when a new file was found and shown.
    private func takeAddedShot() async -> Bool {
        guard let event = try? await getJSON("event/polling?timeout=immediately"),
              let added = event.arr("addedcontents")?.compactMap({ $0 as? String }), !added.isEmpty else { return false }
        // RAW+JPEG adds two files: prefer the JPEG, one review image per shot.
        let jpeg = added.first { $0.uppercased().hasSuffix(".JPG") } ?? added[0]
        let file = CardFile(path: jpeg)
        if let data = try? await cardImage(file, thumbnail: false) {
            model?.received(photo: data, name: file.name)
        }
        return true
    }

    var canBrowseCard: Bool { true }

    /// Newest files on the first card: storage → last folder → last pages of that folder.
    func listCard(limit: Int) async throws -> [CardFile] {
        // Every page of every folder, newest first, until `limit` (CCAPI pages hold about 100 files).
        let storages = try await getJSON(absolute: "/ccapi/ver100/contents").arr("path")?.compactMap { $0 as? String } ?? []
        guard let storage = storages.first else { return [] }
        let folders = try await getJSON(absolute: storage).arr("path")?.compactMap { $0 as? String } ?? []
        var files: [String] = []
        for folder in folders.reversed() where files.count < limit {
            let count = try await getJSON(absolute: folder + "?kind=number")
            var page = count.int("pagenumber") ?? 1
            while page >= 1, files.count < limit {
                let list = try await getJSON(absolute: folder + "?page=\(page)").arr("path")?.compactMap { $0 as? String } ?? []
                files.append(contentsOf: list.reversed())
                page -= 1
            }
        }
        return files.prefix(limit).map { CardFile(path: $0) }
    }

    func cardImage(_ file: CardFile, thumbnail: Bool) async throws -> Data {
        try await getData(absolute: file.path + (thumbnail ? "?kind=thumbnail" : "?kind=display"))
    }

    /// The original file (CR3 / JPEG, full size) downloaded to a temporary file, with its size when
    /// the camera sent a Content-Length. Own session: a 40 MB RAW needs more than the 5 s live timeout.
    func cardOriginal(_ file: CardFile) async throws -> (URL, Int64?) {
        guard let url = URL(string: file.path, relativeTo: base) else { throw URLError(.badURL) }
        let (tmp, response) = try await downloadSession.download(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            try? FileManager.default.removeItem(at: tmp)
            throw URLError(.badServerResponse)
        }
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".partial")
        try FileManager.default.moveItem(at: tmp, to: kept)
        let length = response.expectedContentLength
        return (kept, length > 0 ? length : nil)
    }

    // MARK: Focus queue (one drivefocus at a time, capped so the lens never lags far behind)

    private func enqueueFocus(_ value: String) {
        if focusQueue.count >= 12 { focusQueue.removeFirst() }
        focusQueue.append(value)
        guard !focusRunning else { return }
        focusRunning = true
        Task {
            while !focusQueue.isEmpty {
                let next = focusQueue.removeFirst()
                try? await send("POST", "shooting/control/drivefocus", ["value": next])
            }
            focusRunning = false
        }
    }

    // MARK: HTTP

    private func fire(_ method: String, _ path: String, _ body: [String: Any]) {
        Task { [weak self] in
            do {
                try await self?.send(method, path, body)
            } catch {
                self?.model?.lastError = "Camera refused \(path.split(separator: "/").last ?? ""): \(error.localizedDescription)"
            }
        }
    }

    private func send(_ method: String, _ path: String, _ body: [String: Any]) async throws {
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: request)
        try check(response, data)
    }

    private func getData(_ path: String) async throws -> Data {
        // Relative to …/ccapi/ver100/ so a query ("event/polling?timeout=short") stays a query.
        guard let url = URL(string: path, relativeTo: base) else { throw URLError(.badURL) }
        let (data, response) = try await session.data(from: url)
        try check(response, data)
        return data
    }

    /// CCAPI returns absolute paths ("/ccapi/ver100/contents/sd/100CANON/IMG_0001.JPG").
    private func getData(absolute path: String) async throws -> Data {
        guard let url = URL(string: path, relativeTo: base) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        let (data, response) = try await session.data(for: request)
        try check(response, data)
        return data
    }

    private func getJSON(absolute path: String) async throws -> JSONObject {
        let data = try await getData(absolute: path)
        return (try JSONSerialization.jsonObject(with: data) as? JSONObject) ?? [:]
    }

    private func getJSON(_ path: String) async throws -> JSONObject {
        let data = try await getData(path)
        return (try JSONSerialization.jsonObject(with: data) as? JSONObject) ?? [:]
    }

    private func check(_ response: URLResponse, _ data: Data) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let path = response.url?.path.replacingOccurrences(of: "/ccapi/ver100/", with: "") ?? "?"
        let query = response.url?.query.map { "?" + $0 } ?? ""
        CameraLog.step("CCAPI \(path)\(query)",
                       (200..<300).contains(status) ? "\(status) OK" : "\(status) \(String(decoding: data.prefix(200), as: UTF8.self))")
        guard (200..<300).contains(status) else {
            let message = ((try? JSONSerialization.jsonObject(with: data)) as? JSONObject)?.str("message")
            throw NSError(domain: "CCAPI", code: status,
                          userInfo: [NSLocalizedDescriptionKey: message ?? "HTTP \(status)"])
        }
    }
}
