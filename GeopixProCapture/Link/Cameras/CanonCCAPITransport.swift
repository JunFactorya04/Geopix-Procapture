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
    private var cardReads = 0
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
            let id = info.str("serialnumber") ?? info.str("guid") ?? info.str("macaddress")
            guard !Task.isCancelled, model?.accepts(name: info.str("productname") ?? "Canon", id: id) == true else { return }
            try await send("POST", "shooting/liveview", ["liveviewsize": "medium", "cameradisplay": "on"])
            await refreshSettings()
            model?.connection = .connected
            startEventWatch()
            var failures = 0
            while !Task.isCancelled {
                if cardReads > 0 {
                    try await Task.sleep(for: .milliseconds(60))
                    continue
                }
                do {
                    let data = try await getData("shooting/liveview/flip")
                    model?.showJPEG(data)
                    failures = 0
                    if model?.isLive == true, !fetching {
                        await CameraClock.tick(model, key: "canon \(model?.cameraName ?? "") \(base.host ?? "")", port: clockPort)
                    }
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

    private var clockPort: ClockPort {
        ClockPort(read: { [weak self] in
            guard let json = try? await self?.getJSON("functions/datetime") else { return nil }
            return json.str("datetime").flatMap(CanonClock.parse)
        }, write: { [weak self] time in
            let body: [String: Any] = ["datetime": CanonClock.text(time), "dst": time.summer]
            return (try? await self?.send("PUT", "functions/datetime", body)) != nil
        })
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

    /// Finger off the ring: of the moves still waiting only the next one goes out.
    func focusNudgeEnded() {
        nudgeRemainder = 0
        while focusQueue.count > 1 {
            let move = focusQueue.removeLast()
            let steps = move.hasSuffix("2") ? 5 : (move.hasSuffix("3") ? 20 : 1)
            model?.focusSteps -= move.hasPrefix("near") ? -steps : steps
        }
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

    /// Touch AF: the camera reports where the live view image sits on the sensor (`flipdetail?kind=info`
    /// → image positionx/positiony/positionwidth/positionheight); the tap is mapped into that rectangle
    /// and sent as `afframeposition`. Without that geometry nothing is sent (no guessed coordinates).
    func moveAFFrame(to point: CGPoint, thenFocus: Bool) {
        Task { [weak self] in
            guard let self else { return }
            guard let info = try? await self.getJSON("shooting/liveview/flipdetail?kind=info"),
                  let image = info.obj("image"),
                  let x = image.num("positionx"), let y = image.num("positiony"),
                  let w = image.num("positionwidth"), let h = image.num("positionheight"), w > 0, h > 0 else {
                self.model?.touchAFHint = "This Canon did not report its live view frame, so the AF point can't be moved from here."
                return
            }
            let target = TouchAF.canonPosition(point, image: CGRect(x: x, y: y, width: w, height: h))
            do {
                try await self.send("PUT", "shooting/liveview/afframeposition", ["positionx": target.x, "positiony": target.y])
            } catch {
                self.model?.touchAFHint = "Camera refused the AF point: \(error.localizedDescription)"
                return
            }
            if thenFocus { self.halfPress() }
        }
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
                guard let self, !self.fetching, self.cardReads == 0 else { continue }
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

    func listCard(limit: Int) async throws -> [CardFile] {
        try await pages().first(limit)
    }

    private func contentURL(_ path: String) throws -> URL {
        guard let url = URL(string: path, relativeTo: base)?.absoluteURL,
              url.scheme == base.scheme, url.host == base.host, url.port == base.port,
              url.user == nil, url.password == nil, url.fragment == nil,
              url.path.range(of: "^/ccapi/ver[0-9]{3}/contents(/|$)", options: .regularExpression) != nil else { throw URLError(.badURL) }
        return url
    }

    // Ask for file properties only when needed, since some bodies omit them.
    func info(_ file: CardFile) async throws -> CardFile {
        let json = try await getJSON(absolute: file.path + "?kind=info")
        var item = file
        let properties = json.obj("property") ?? json
        if let raw = (properties.str("protect") ?? properties.str("protected"))?.lowercased(),
           ["true","false","on","off","1","0","enable","disable"].contains(raw) {
            item.protectionKnown = true
            item.protected = ["true","on","1","enable"].contains(raw)
        }
        if let value = json.str("filesize") ?? json.str("size"), let n = Int64(value), n > 0 { item.bytes = n }
        item.stamp = json.str("lastmodifieddate") ?? json.str("datetime") ?? json.str("date") ?? ""
        return item
    }

    // Behaviour informed by open-eos-control (see ThirdParty/OpenEOS).
    // A queue entry is one folder/page. Rotate after each read to avoid starving slot 2.
    func pages() -> CardPages {
        struct Work {
            var path: String
            var page = 0
            var total = 0
            var depth = 0
            var descending = true
            var switchedOrder = false
        }
        var work: [Work] = []
        var initialized = false
        var seen = Set<String>()
        var buffer: [CardFile] = []
        var warnings: [String] = []
        var infoMisses = 0
        var count = 0
        var requests = 0
        return CardPages { [self] in
            if !initialized {
                let root = try await contentsRoot()
                work.append(Work(path: root))
                seen.insert(root)
                initialized = true
            }
            var steps = 0
            while buffer.isEmpty && !work.isEmpty && steps < 32 {
                try Task.checkCancellation()
                var job = work.removeFirst()
                steps += 1
                requests += 1
                guard requests <= 20_000 else { throw SonyCard.Failure("CCAPI listing limit reached. Reopen the card.") }
                do {
                    var json: JSONObject?
                    if job.page == 0 {
                        for query in ["?kind=number", "?type=all,kind=number"] {
                            do {
                                let meta = try await getJSON(absolute: job.path + query)
                                if let n = meta.num("pagenumber") {
                                    guard n.isFinite, n >= 0, n <= 10000, n.rounded() == n else {
                                        throw SonyCard.Failure("Invalid CCAPI page count.")
                                    }
                                    job.total = Int(n)
                                    break
                                }
                                if meta.arr("path") != nil { json = meta; break }
                            } catch let e as NSError where e.domain == "CCAPI" && [400,404,405,501].contains(e.code) {
                                continue
                            }
                        }
                        if job.total == 0 {
                            if json == nil { json = try await getJSON(absolute: job.path) }
                        } else {
                            job.page = job.descending ? 1 : job.total
                        }
                    }
                    if job.page > 0 {
                        if job.descending {
                            do {
                                json = try await getJSON(absolute: job.path + "?page=\(job.page)&order=desc")
                            } catch let e as NSError where e.domain == "CCAPI" && e.code == 400 {
                                job.descending = false
                                job.switchedOrder = job.page > 1
                                job.page = job.total
                            }
                        }
                        if !job.descending {
                            json = try await getJSON(absolute: job.path + "?page=\(job.page)")
                        }
                    }
                    guard let paths = json?.arr("path") as? [String] else {
                        throw SonyCard.Failure("CCAPI returned no path list.")
                    }
                    var added = 0
                    for raw in job.descending ? paths : Array(paths.reversed()) {
                        guard let url = try? contentURL(raw), url.query == nil, url.fragment == nil else { continue }
                        let path = URLComponents(url: url, resolvingAgainstBaseURL: true)?.percentEncodedPath ?? url.path
                        let parts = url.path.split(separator: "/")
                        guard parts.count >= 4, seen.insert(path).inserted else { continue }
                        added += 1
                        let label = parts.count > 4 ? String(parts[3]) : "Camera"
                        let file = CardFile(path: path, storage: label, folder: url.deletingLastPathComponent().path, protectionKnown: false)
                        if file.supported {
                            buffer.append(file)
                        } else if url.pathExtension.isEmpty && job.depth < 12 {
                            work.append(Work(path: path, depth: job.depth + 1))
                        }
                    }
                    if job.page > 0 {
                        job.page += job.descending ? 1 : -1
                        if job.page >= 1 && job.page <= job.total {
                            if added == 0 && !paths.isEmpty && !job.switchedOrder {
                                warnings.append("Repeated CCAPI page. Listing may be incomplete.")
                            } else { work.append(job) }
                        }
                    }
                } catch {
                    try Task.checkCancellation()
                    if job.depth == 0 || (error as NSError).domain != "CCAPI" || [401,403].contains((error as NSError).code) {
                        work.insert(job, at: 0)
                        throw error
                    }
                    warnings.append(error.localizedDescription)
                    CameraLog.add("Canon folder skipped: \(error.localizedDescription)")
                }
            }
            var rows = Array(buffer.prefix(30))
            for i in rows.indices where infoMisses < 2 {
                try Task.checkCancellation()
                if let item = try? await info(rows[i]), item.protectionKnown || item.versioned {
                    rows[i] = item
                } else { infoMisses += 1 }
            }
            buffer.removeFirst(rows.count)
            count += rows.count
            let more = !buffer.isEmpty || !work.isEmpty
            if !more && count == 0, let reason = warnings.first { throw SonyCard.Failure(reason) }
            CameraLog.add("Canon CCAPI V3 · \(count) files · \(requests) pages · \(warnings.count) warnings")
            return CardPages.Batch(files: rows, more: more, note: (["CCAPI · \(count) files"] + warnings.prefix(2)).joined(separator: " · "))
        }
    }

    private func contentsRoot() async throws -> String {
        do {
            let root = try await getJSON("/ccapi")
            for version in root.keys.sorted(by: >) where version.range(of: "^ver[0-9]{3}$", options: .regularExpression) != nil {
                for case let entry as JSONObject in root.arr(version) ?? [] {
                    if entry.str("path") == "/contents", entry["get"] as? Bool == true {
                        return "/ccapi/\(version)/contents"
                    }
                }
            }
        } catch let e as NSError where e.domain == "CCAPI" && [400,404,405].contains(e.code) { }
        return "/ccapi/ver100/contents"
    }

    func cardImage(_ file: CardFile, thumbnail: Bool) async throws -> Data {
        try await getData(absolute: file.path + (thumbnail ? "?kind=thumbnail" : "?kind=display"))
    }

    /// The original file (CR3 / JPEG, full size) downloaded to a temporary file, with its size when
    /// the camera sent a Content-Length. Own session: a 40 MB RAW needs more than the 5 s live timeout.
    func cardOriginal(_ file: CardFile) async throws -> (URL, Int64?) {
        let url = try contentURL(file.path)
        cardReads += 1
        model?.beginTransfer()
        defer { model?.endTransfer(); cardReads -= 1 }
        let item = (try? await info(file)) ?? file
        if file.versioned && item.versioned && item.identity != file.identity {
            throw SonyCard.Failure("File changed. Reopen the card.")
        }
        try Task.checkCancellation()
        // Use byte ranges only when the server advertises a strong validator.
        var head = URLRequest(url: url)
        head.httpMethod = "HEAD"
        head.timeoutInterval = 4
        if let (_, response) = try? await downloadSession.data(for: head),
           let http = response as? HTTPURLResponse, http.statusCode == 200,
           let tag = http.value(forHTTPHeaderField: "ETag"), tag.hasPrefix("\""),
           http.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased() == "bytes",
           http.expectedContentLength > 2_097_152 {
            let size = http.expectedContentLength
            let part = try await CardCache.shared.url(url.absoluteString + tag, ext: "ccapi")
            do {
                let done = try await CardChunks.download(to: part, size: size) { offset, count in
                    let end = offset + Int64(count) - 1
                    var req = URLRequest(url: url)
                    req.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: "Range")
                    req.setValue(tag, forHTTPHeaderField: "If-Range")
                    let (tmp, res) = try await self.downloadSession.download(for: req)
                    defer { try? FileManager.default.removeItem(at: tmp) }
                    guard let r = res as? HTTPURLResponse, r.statusCode == 206,
                          r.value(forHTTPHeaderField: "Content-Range") == "bytes \(offset)-\(end)/\(size)"
                    else { throw URLError(.unsupportedURL) }
                    return try Data(contentsOf: tmp)
                }
                return (done, size)
            } catch let error as URLError where error.code == .unsupportedURL {
                try? FileManager.default.removeItem(at: part)
            }
        }
        let (tmp, response) = try await downloadSession.download(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            try? FileManager.default.removeItem(at: tmp)
            throw URLError(.badServerResponse)
        }
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".partial")
        try FileManager.default.moveItem(at: tmp, to: kept)
        let length = response.expectedContentLength
        return (kept, item.bytes ?? (length > 0 ? length : nil))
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
        cardReads += 1
        model?.beginTransfer()
        defer { cardReads -= 1; model?.endTransfer() }
        let url = try contentURL(path)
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
