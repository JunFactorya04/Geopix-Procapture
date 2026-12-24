import Foundation

/// A simulated Geopix box (hub A + members B and C) that speaks the same JSON as the firmware.
/// Lets people (and App Review) try the whole app without hardware.
@MainActor
final class DemoBox {
    /// `-multiCam`: one box with three cameras (mcV 1). `-triggerFleet`: one camera on each of three boxes.
    private let multi: Bool
    /// Same rows as `st.cams`: state, brand, half-press ms, hold ms, address suffix.
    private var rows: [[Any]] = [
        [3, 1, 100, 5, "01:02:11"], [3, 2, 100, 5, "01:02:22"], [3, 3, 0, 5, "01:02:33"],
    ]
    private var names = ["ILCE-7M4", "EOS R6m2", "Nikon Z6 III"]
    /// Own timing per camera, as `st.camO`; 0 follows the shared settings.
    private var own = [0, 0, 0]
    private var cameraCount: Int { rows.indices.filter(cameraReady).count }
    private struct Sim {
        var label: String
        var online = true
        var mode = "MENU"
        var run = false
        var shots = 0
        var battery = 75
        var cfg: [String: Double] = [:]
        // Bluetooth peers, as multi-link firmware reports them: 0 off, 1 waiting, 2 linked.
        var sony = 0
        var remote = 0
        var bleTarget: String { sony > 0 ? "SONY" : (remote > 0 ? "PHONE" : "OFF") }
        var bleUp: Bool { sony > 0 ? sony == 2 : remote == 2 }
        var bonds = 0
        // sensor
        var distance = 4.2
        var detectedUntil = Date.distantPast
        var nextRunner = Date().addingTimeInterval(3)
        // bulb modes (Trail / Multi Box Main)
        var phase = 0          // 0 ready, 1 bulb open, 2 rest
        var phaseStart = Date()
        var nextShot = Date()
        var history: [[Any]] = []
        var endAt: Date?
        // timelapse
        var tpCount = 0
        var tpPaused = false
        var tpNext = Date()
        var tpStart = Date()
    }

    private var sims: [Int: Sim] = [:]
    private var scanning = false
    private var scanFound: [JSONObject] = []
    private let sections: [Any]
    private let deliver: (JSONObject, Int) -> Void
    private let started = Date()

    init(multi: Bool = ProcessInfo.processInfo.arguments.contains("-multiCam"),
         deliver: @escaping (JSONObject, Int) -> Void) {
        self.multi = multi
        self.deliver = deliver
        sections = (try? JSONSerialization.jsonObject(with: Data(DemoData.sectionsJSON.utf8))) as? [Any] ?? []
        let base = ((try? JSONSerialization.jsonObject(with: Data(DemoData.cfgJSON.utf8))) as? [String: Double]) ?? [:]

        var a = Sim(label: "A")
        a.cfg = base
        a.mode = "AUTO SHOOT"
        a.run = true
        a.shots = 128
        a.sony = 2
        a.remote = 2
        a.bonds = 3
        var b = Sim(label: "B")
        b.cfg = base
        b.mode = "TIMELAPSE"
        b.run = true
        b.battery = 62
        b.tpCount = 41
        b.cfg["mb.role"] = 1
        var c = Sim(label: "C")
        c.cfg = base
        c.online = false
        c.battery = 40
        // Screenshots / previews can open the hub in another mode: `-demoMode "TRAIL MODE"`.
        if let mode = UserDefaults.standard.string(forKey: "demoMode"), !mode.isEmpty {
            a.mode = mode
            a.run = mode != "SETTING" && mode != "TRIGGER" && mode != "SLEEP&WAKEUP" && mode != "MENU"
            a.shots = 0
            a.phase = 1
            a.phaseStart = Date().addingTimeInterval(-6.4)
            a.history = [[4210.0, "D"], [30000.0, "X"], [6120.0, "D"], [2900.0, "M"], [5480.0, "D"]]
            a.tpCount = 87
            a.tpStart = Date().addingTimeInterval(-87 * 5)
            a.tpNext = Date().addingTimeInterval(3.2)
            // `-demoIdle`: that mode is open but not started.
            if ProcessInfo.processInfo.arguments.contains("-demoIdle") {
                a.run = false
                a.tpCount = 0
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-triggerFleet") {
            b.run = false
            c.online = true
            b.sony = 2
            c.sony = 2
            b.bonds = 1
            c.bonds = 1
        }
        if multi {
            a.run = false
            a.remote = 0
            a.bonds = 1
            sims = [0: a]
        } else { sims = [0: a, 1: b, 2: c] }
    }

    // MARK: Phone → box

    /// Same checks as the box: empty takes the name away.
    func rename(_ code: String) {
        guard code.isEmpty || BoxName(code: code) != nil else {
            return reply(["t": "err", "k": "name", "msg": "Bad name"], 0)
        }
        nameCode = code
        reply(["t": "ack", "k": "name"], 0)
    }
    private var nameCode = ""

    func receive(t: String, k: String?, v: Double?, box: Int) {
        guard sims[box]?.online ?? false else { return } // out of reach: no answer
        switch t {
        case "ping": reply(["t": "pong"], box)
        case "hi": reply(snapshot(box), box, after: box == 0 ? 0.15 : 0.6)
        case "set":
            guard let k, let v else { return }
            guard let item = item(for: k) else { return reply(["t": "err", "k": k, "msg": "Unknown setting"], box) }
            if let lo = item.num("min"), v < lo { return reply(["t": "err", "k": k, "msg": "Out of range"], box) }
            if let hi = item.num("max"), v > hi { return reply(["t": "err", "k": k, "msg": "Out of range"], box) }
            sims[box]?.cfg[k] = v
            reply(["t": "ack", "k": k, "v": v], box)
        case "act":
            guard let k else { return }
            act(k, v, box)
        default:
            break
        }
    }

    /// The three shutter targets of `-multiCam`, with the box's rules: at most 3, never drop one to add another.
    private func cameraAct(_ k: String, _ value: Int) {
        guard var s = sims[0] else { return }
        let free = freeTargets(s)
        var ok = true
        switch k {
        case "bt.phone":
            if s.remote == 0 {
                ok = free > 0
                if ok { s.remote = 2 }
            }
        case "bt.po":
            s.remote = 0
        case "mc.t1":
            ok = ShutterFleet(status(0))?.permits(value) == true
            if ok { s.shots += 1 }
        default:
            guard let slot = k.last.flatMap({ Int(String($0)) }), (1...3).contains(slot) else {
                ok = false
                break
            }
            let i = slot - 1
            let brand = rows[i][1] as? Int ?? 0
            switch k.dropLast() {
            case "mc.p":
                ok = free > 0 && brand == 0
                if ok { rows[i] = [3, slot, slot == 3 ? 0 : 100, 5, "01:02:0\(slot)"]; names[i] = ""; own[i] = 0 }
            case "mc.c":
                ok = brand != 0 && (cameraReady(i) || free > 0)
                if ok { rows[i][0] = 3 }
            case "mc.d":
                ok = brand != 0
                if ok { rows[i][0] = 4 }
            case "mc.f":
                rows[i] = [0, 0, 0, 0, ""]
                names[i] = ""
            case "mc.h":
                ok = brand != 0 && brand != 3 && (-1...300).contains(value)
                if ok { rows[i][2] = value < 0 ? 100 : value; own[i] = value < 0 ? own[i] & ~1 : own[i] | 1 }
            case "mc.w":
                ok = brand != 0 && (value == -1 || (5...500).contains(value))
                if ok { rows[i][3] = value < 0 ? 5 : value; own[i] = value < 0 ? own[i] & ~2 : own[i] | 2 }
            default:
                ok = false
            }
        }
        s.sony = cameraCount > 0 ? 2 : 0
        sims[0] = s
        reply(ok ? ["t": "ack", "k": k] : ["t": "err", "k": k, "msg": "Unavailable"], 0)
        reply(["t": "st", "st": status(0)], 0, after: 0.1)
    }

    private func cameraReady(_ i: Int) -> Bool { (rows[i][0] as? Int) == 3 }
    private func freeTargets(_ s: Sim) -> Int { 3 - cameraCount - (s.remote == 0 ? 0 : 1) }

    private func act(_ k: String, _ v: Double?, _ box: Int) {
        guard var s = sims[box] else { return }
        if multi, box == 0, k.hasPrefix("mc.") || k == "bt.phone" || k == "bt.po" {
            return cameraAct(k, Int(v ?? 0))
        }
        let now = Date()
        switch k {
        case "start":
            guard ["AUTO SHOOT", "TIMELAPSE", "TRAIL MODE", "MULTI BOX"].contains(s.mode) else {
                return reply(["t": "err", "k": k, "msg": "Open AUTO SHOOT on the box first"], box)
            }
            if s.mode == "MULTI BOX" && s.cfg["mb.role"] != 3 {
                return reply(["t": "err", "k": k, "msg": "Start and Stop are on the Main box"], box)
            }
            if s.mode == "TIMELAPSE" && s.tpPaused {
                s.tpPaused = false
            } else {
                if s.mode == "TIMELAPSE" { s.tpCount = 0; s.tpStart = now; s.tpNext = now.addingTimeInterval(s.cfg["tp.int"] ?? 5) }
                if s.mode == "TRAIL MODE" || s.mode == "MULTI BOX" { s.phase = 1; s.phaseStart = now; s.shots = 0 }
            }
            s.run = true
        case "stop":
            if s.phase == 1 { s.history.append([now.timeIntervalSince(s.phaseStart) * 1000, "M"]) }
            s.run = false
            s.phase = 0
            s.tpPaused = false
        case "pause":
            s.tpPaused = true
        case "open":
            let map: [Int: String] = [-1: "MENU", 0: "AUTO SHOOT", 1: "MULTI BOX", 2: "TIMELAPSE", 4: "TRIGGER",
                                      5: "SETTING", 6: "SLEEP&WAKEUP", 8: "TRAIL MODE"]
            guard let mode = map[Int(v ?? -99)] else {
                return reply(["t": "err", "k": k, "msg": "Cannot open that from a phone"], box)
            }
            s.mode = mode
            s.run = false
            s.phase = 0
            s.shots = 0
            s.history = []
        case "tr.test", "tr.test1", "time", "beep", "bt.off", "bt.so", "bt.po", "bt.fs", "bt.fp", "bt.phone":
            if k == "bt.off" { s.sony = 0; s.remote = 0 }
            if k == "bt.fs" { s.bonds &= ~1 }
            if k == "bt.fp" { s.bonds &= ~2 }
            if k == "bt.so" { s.sony = 0 }
            if k == "bt.po" { s.remote = 0 }
            if k == "bt.phone" {
                s.remote = 1
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(4))
                    guard let self, self.sims[box]?.remote == 1 else { return }
                    self.sims[box]?.remote = 2
                    self.sims[box]?.bonds |= 2
                }
            }
            sims[box] = s
            return reply(["t": "ack", "k": k], box)
        case "bt.sony":
            s.sony = 1
            sims[box] = s
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard let self else { return }
                self.sims[box]?.sony = 2
                self.sims[box]?.bonds |= 1
                self.reply(["t": "ack", "k": k, "msg": "Sony camera paired"], box)
            }
            return
        case "bl.scan":
            scanning = true
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                self?.scanning = false
                self?.scanFound = [["n": "D", "bat": 88, "m": "SETTING"]]
            }
        case "bl.add":
            guard !scanFound.isEmpty else { return reply(["t": "err", "k": k, "msg": "That box is gone, search again"], box) }
            scanFound = []
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                guard let self else { return }
                var d = Sim(label: "D")
                d.cfg = self.sims[0]?.cfg ?? [:]
                d.mode = "SETTING"
                d.battery = 88
                self.sims[(self.sims.keys.max() ?? 0) + 1] = d
                self.reply(["t": "bl", "r": "P", "n": "D"], 0)
            }
        case "bl.del":
            let slot = Int(v ?? 0)
            guard slot > 0, sims[slot] != nil else { return reply(["t": "err", "k": k, "msg": "No such box"], box) }
            sims[slot] = nil
            // keep slots contiguous like the firmware's member list
            let rest = sims.filter { $0.key > 0 }.sorted { $0.key < $1.key }.map(\.value)
            sims = sims.filter { $0.key == 0 }
            for (i, m) in rest.enumerated() { sims[i + 1] = m }
            return reply(["t": "ack", "k": k], box)
        case "mb.pair":
            guard s.mode == "MULTI BOX" else { return reply(["t": "err", "k": k, "msg": "Open MULTI BOX on this box first"], box) }
        default:
            break // tsync, bat.hist
        }
        sims[box] = s
        reply(["t": "st", "st": status(box), "dev": dev(box, full: false)], box, after: 0.05)
    }

    private func reply(_ msg: JSONObject, _ box: Int, after delay: Double = 0.08) {
        let deliver = self.deliver
        Task {
            try? await Task.sleep(for: .seconds(delay))
            deliver(msg, box)
        }
    }

    // MARK: Simulation

    /// Called ~4×/s by the store. Sends `st` for the hub and the member on screen.
    func tick(current: Int, watched: Set<Int> = []) {
        let now = Date()
        for key in sims.keys { step(key, now) }
        deliver(["t": "st", "st": status(0), "dev": dev(0, full: false)], 0)
        for i in watched.union([current]).sorted() where i > 0 && sims[i]?.online == true {
            deliver(["t": "st", "st": status(i), "dev": dev(i, full: false)], i)
        }
    }

    private func step(_ i: Int, _ now: Date) {
        guard var s = sims[i], s.online else { return }
        let base = 4.25
        // A runner crosses every 4–7 s.
        var runner = false
        if now >= s.nextRunner {
            s.detectedUntil = now.addingTimeInterval(0.6)
            s.nextRunner = now.addingTimeInterval(Double.random(in: 4...7))
            runner = true
        }
        let detecting = now < s.detectedUntil
        s.distance = detecting ? 1.4 + Double.random(in: -0.1...0.1) : base + Double.random(in: -0.04...0.04)

        switch s.mode {
        case "AUTO SHOOT":
            if s.run && runner { s.shots += Int(s.cfg["as.burst"] ?? 1) }
        case "TRAIL MODE", "MULTI BOX":
            let prefix = s.mode == "TRAIL MODE" ? "tl" : "mb"
            guard s.run else { break }
            let minB = s.cfg["\(prefix).minb"] ?? 2, maxB = s.cfg["\(prefix).maxb"] ?? 30
            let el = now.timeIntervalSince(s.phaseStart)
            if s.phase == 1 {
                if let end = s.endAt, now >= end {
                    s.history.append([el * 1000, "D"])
                    s.endAt = nil
                    s.phase = 2; s.phaseStart = now; s.shots += 1
                } else if s.endAt == nil, runner, el >= minB {
                    s.endAt = now.addingTimeInterval((s.cfg["\(prefix).edly"] ?? 0) / 1000)
                } else if el >= maxB {
                    s.history.append([el * 1000, "X"])
                    s.phase = 2; s.phaseStart = now; s.shots += 1
                }
            } else if s.phase == 2, el * 1000 >= (s.cfg["\(prefix).rest"] ?? 1000) {
                let single = s.mode == "TRAIL MODE" && (s.cfg["tl.single"] ?? 0) != 0
                if single { s.run = false; s.phase = 0 } else {
                    s.phase = 0
                    s.nextShot = now.addingTimeInterval(s.mode == "TRAIL MODE" ? (s.cfg["tl.int"] ?? 5) : 1)
                }
            } else if s.phase == 0, now >= s.nextShot {
                s.phase = 1; s.phaseStart = now
            }
            if s.history.count > 8 { s.history.removeFirst(s.history.count - 8) }
        case "TIMELAPSE":
            if s.run && !s.tpPaused && now >= s.tpNext {
                s.tpCount += 1
                s.tpNext = now.addingTimeInterval(s.cfg["tp.int"] ?? 5)
                let total = Int(s.cfg["tp.shots"] ?? 0)
                if total > 0 && s.tpCount >= total { s.run = false }
            }
        default:
            break
        }
        sims[i] = s
    }

    // MARK: Frames

    private func snapshot(_ i: Int) -> JSONObject {
        let s = sims[i] ?? Sim(label: "?")
        return ["t": "snap", "v": 1, "ui": "demo0002", "dev": dev(i, full: true), "st": status(i),
                "sections": i == 0 ? sections : sections.filter { (($0 as? JSONObject)?.str("id")) != "ota" },
                "cfg": s.cfg]
    }

    private func dev(_ i: Int, full: Bool) -> JSONObject {
        let s = sims[i] ?? Sim(label: "?")
        var d: JSONObject = ["bat": s.battery, "batMv": 3600 + s.battery * 6, "heap": 118000, "up": Int(Date().timeIntervalSince(started)) + 1260,
                             "bst": "N", "bt": 0, "drain": -1, "left": -1, "tm": BoxStore.localEpoch]
        if full {
            d["name"] = "GEOPIX-\(s.label)"
            if i == 0 { d["nm"] = nameCode }
            d["fw"] = "v2.2"
            d["sta"] = i == 0 ? 2 : 0
            d["ip"] = i == 0 ? "192.168.1.42" : ""
            d["host"] = "geopix-\(s.label.lowercased())"
        }
        return d
    }

    private func status(_ i: Int) -> JSONObject {
        let s = sims[i] ?? Sim(label: "?")
        let now = Date()
        let sensor = ["AUTO SHOOT", "TRAIL MODE", "MULTI BOX"].contains(s.mode)
        var st: JSONObject = [
            "mode": s.mode, "run": s.run ? 1 : 0, "shots": s.shots, "ble": s.bleTarget, "bleUp": s.bleUp ? 1 : 0,
            "bleT": s.sony == 1 || s.remote == 1 ? 42 : 0, "bsT": s.sony == 1 ? 42 : 0, "bhT": s.remote == 1 ? 42 : 0, "bs": s.sony, "bh": s.remote, "bp": s.bonds, "wifi": i == 0 ? 1 : 0,
            "en": (s.mode == "MULTI BOX" || s.mode == "TRAIL MODE") ? 1 : 0, "sum": summaries(s), "me": s.label,
            "join": i == 0 ? 0 : 1, "scanning": scanning ? 1 : 0, "scan": i == 0 ? scanFound : [],
            "boxes": i == 0 ? members() : [],
            "d": sensor ? (s.distance as Any) : (NSNull() as Any),
        ]
        if ProcessInfo.processInfo.arguments.contains("-triggerFleet"), (0..<3).contains(i), s.sony > 0 {
            st["bsP"] = ["S07", "C10", "N03"][i]
            st["bsB"] = ["S", "C", "N"][i]
        }
        if multi && i == 0 {
            st["mcV"] = 1
            st["mcFree"] = freeTargets(s)
            st["cams"] = rows
            st["camN"] = names
            st["camO"] = own
            st["bhApp"] = 0
        }
        if sensor {
            st["base"] = 4.25
            st["amp"] = now < s.detectedUntil ? 4200 : 1380
            st["hz"] = 248 + Int.random(in: -3...2)
            st["hzT"] = 250
            st["noise"] = 4
            st["eng"] = "ARMED"
            st["det"] = now < s.detectedUntil ? 1 : 0
        }
        let el = now.timeIntervalSince(s.phaseStart) * 1000
        let bulb: JSONObject = ["ss": s.phase, "el": el, "end": s.endAt != nil ? 1 : 0,
                                "endL": max(0, (s.endAt?.timeIntervalSince(now) ?? 0) * 1000),
                                "arun": s.run ? 1 : 0, "next": max(0, s.nextShot.timeIntervalSince(now) * 1000), "h": s.history]
        if s.mode == "TRAIL MODE" { st["tl"] = bulb }
        if s.mode == "MULTI BOX" {
            var mb = bulb
            mb["role"] = Int(s.cfg["mb.role"] ?? 0)
            mb["ss"] = s.run ? ([0: 1, 1: 3, 2: 4][s.phase] ?? 0) : 0
            mb["n"] = s.shots
            mb["ms"] = s.run ? 1 : 0
            mb["fl"] = 0
            mb["scan"] = 0
            mb["peers"] = [[2, 1, 1], [3, 2, 0]]
            st["mb"] = mb
        }
        if s.mode == "TIMELAPSE" {
            st["tp"] = ["run": s.run ? 1 : 0, "pau": s.tpPaused ? 1 : 0, "exp": 0, "set": 0, "n": s.tpCount,
                        "next": max(0, s.tpNext.timeIntervalSince(now) * 1000), "bl": 0, "sl": 0,
                        "el": now.timeIntervalSince(s.tpStart) * 1000, "pulse": s.cfg["tp.pulse"] ?? 6] as JSONObject
        }
        return st
    }

    private func members() -> [JSONObject] {
        sims.keys.sorted().filter { $0 > 0 }.compactMap { key -> JSONObject? in
            guard let m = sims[key] else { return nil }
            return ["n": m.label, "on": m.online ? 1 : 0, "bat": m.battery, "r": m.run ? 1 : 0, "m": m.mode,
                    "mr": Int(m.cfg["mb.role"] ?? 0), "ms": m.mode == "MULTI BOX" ? 1 : 0]
        }
    }

    private func summaries(_ s: Sim) -> JSONObject {
        let c = s.cfg
        func f(_ k: String, _ d: Int = 0) -> String { String(format: "%.\(d)f", c[k] ?? 0) }
        let roles = ["None", "Start", "Flash", "Main"]
        return [
            "as": "\((c["as.af"] ?? 0) == 0 ? "MF" : "AF") · Burst \(f("as.burst")) · Detect \(f("as.det")) cm",
            "sw": (c["sw.en"] ?? 0) != 0 ? "22:00 - 06:00 · MTWTF--" : "Off",
            "tr": "Pulse \(f("tr.pulse")) ms · Beep \((c["tr.beep"] ?? 0) != 0 ? "on" : "off") · BLE \(s.bleTarget)",
            "mb": "\(roles[min(max(Int(c["mb.role"] ?? 0), 0), 3)]) · ID \(s.label == "A" ? 1 : 2)",
            "tp": "Every \(f("tp.int", 1)) s · \((c["tp.shots"] ?? 0) > 0 ? "\(f("tp.shots")) shots" : "until Stop")",
            "tl": "\((c["tl.single"] ?? 0) != 0 ? "Single" : "Auto") · every \(f("tl.int", 1)) s · Bulb \(f("tl.minb"))-\(f("tl.maxb")) s",
            "st": "Bright \(f("st.bri"))% · Speaker \((c["st.spk"] ?? 0) != 0 ? "on" : "off")",
            "ota": "Firmware v2.2",
        ]
    }

    private func item(for key: String) -> JSONObject? {
        for case let section as JSONObject in sections {
            for case let item as JSONObject in section.arr("items") ?? [] where item.str("k") == key {
                return item
            }
        }
        return nil
    }
}
