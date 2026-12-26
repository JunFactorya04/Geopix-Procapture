import Foundation

extension CameraTransport {
    func setMovie(_ setting: CameraModel.MovieSetting, value: String) {}
}

extension CameraModel {
    /// What the camera writes to its card in Video (never the phone's preview).
    enum MovieSetting: String, CaseIterable, Identifiable {
        case file = "File", rate = "Rate", quality = "Quality", profile = "Profile", ei = "Cine EI"
        var id: String { rawValue }
    }

    /// Values from the camera; `options` holds only the settings it accepts changes to right now.
    func applyMovie(values: [MovieSetting: String], options: [MovieSetting: [String]]) {
        for s in MovieSetting.allCases where pendingMovie[s] == nil {
            if movieValues[s] != values[s] { movieValues[s] = values[s] }
        }
        if movieOptions != options { movieOptions = options }
        if let profile = values[.profile] { lut.cameraProfile(profile) }
        let text = [movieValues[.file], movieValues[.rate]].compactMap { $0 }.joined(separator: " · ")
        if !text.isEmpty, movieFormat != text { movieFormat = text }
    }

    func canChange(_ s: MovieSetting) -> Bool { !recording && (movieOptions[s]?.count ?? 0) > 1 }

    /// Shows the value at once and sends it when the ring rests. The camera's own answer is ignored
    /// for a moment, then wins: a value it refused goes back by itself.
    func setMovieSoon(_ s: MovieSetting, value: String) {
        guard canChange(s), movieOptions[s]?.contains(value) == true else { return }
        movieValues[s] = value
        pendingMovie[s]?.cancel()
        pendingMovie[s] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.transport?.setMovie(s, value: value)
            if self?.isSimulated == true, s == .profile { self?.lut.cameraProfile(value) }
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            self?.pendingMovie[s] = nil
        }
    }

    func explainLocked(_ s: MovieSetting) {
        if s == .ei, movieValues[.ei] == nil {
            touchAFHint = "Cine EI needs a Cinema Line camera such as the FX30, set to Cine EI."
            return
        }
        touchAFHint = recording ? "Stop recording to change \(s.rawValue)."
            : "The camera does not offer \(s.rawValue) right now. Try its Movie position, or set it on the camera."
    }

    /// The camera says whether it is recording. Right after REC is pressed it needs a moment.
    func applyRecording(_ on: Bool, failed: Bool = false, now: Date = Date()) {
        if let recPressedAt, now.timeIntervalSince(recPressedAt) < 3, !failed { return }
        let expected = recPressedAt != nil && recording && !on
        recPressedAt = nil
        guard on != recording else { return }
        recording = on
        recordStart = on ? now : nil
        if expected {
            touchAFHint = "The camera is not recording. Check its card and that the MOVIE button works in this mode."
        }
    }
}

// MARK: - Sony

/// Movie properties. Names and numbers as listed by open source PTP projects (libgphoto2, alphawire);
/// Sony gives its own command reference to companies only.
extension SonyPropCode {
    static let movieRecState: UInt16 = 0xD21D // 0 = not recording, 1 = recording, 2 = failed, 3 = waiting
    static let pictureProfile: UInt16 = 0xD23F
    static let movieFile: UInt16 = 0xD241
    static let movieQuality: UInt16 = 0xD242
    static let movieRate: UInt16 = 0xD286
    /// Listed by name only; its values are read as plain EI numbers. Not seen on a real FX30 yet.
    static let exposureIndex: UInt16 = 0xD022
}

enum SonyMovie {
    typealias Setting = CameraModel.MovieSetting

    static func code(_ s: Setting) -> UInt16 {
        switch s {
        case .file: return SonyPropCode.movieFile
        case .rate: return SonyPropCode.movieRate
        case .quality: return SonyPropCode.movieQuality
        case .profile: return SonyPropCode.pictureProfile
        case .ei: return SonyPropCode.exposureIndex
        }
    }

    static let files: [Int64: String] = [
        0x03: "AVCHD", 0x04: "MP4", 0x08: "XAVC S 4K", 0x09: "XAVC S HD", 0x0A: "XAVC HS 8K", 0x0B: "XAVC HS 4K",
        0x0C: "XAVC S-L 4K", 0x0D: "XAVC S-L HD", 0x0E: "XAVC S-I 4K", 0x0F: "XAVC S-I HD", 0x13: "XAVC HS HD",
        0x14: "XAVC S-I DCI 4K",
    ]
    static let rates: [Int64: String] = [
        0x01: "120p", 0x02: "100p", 0x03: "60p", 0x04: "50p", 0x05: "30p", 0x06: "25p", 0x07: "24p", 0x08: "23.98p",
        0x09: "29.97p", 0x0A: "59.94p", 0x16: "24.00p", 0x17: "119.88p",
    ]
    static let qualities: [Int64: String] = [
        0x26: "600M 4:2:2 10bit", 0x27: "500M 4:2:2 10bit", 0x28: "400M 4:2:0 10bit", 0x29: "300M 4:2:2 10bit",
        0x2A: "280M 4:2:2 10bit", 0x2B: "250M 4:2:2 10bit", 0x2C: "240M 4:2:2 10bit", 0x2D: "222M 4:2:2 10bit",
        0x2E: "200M 4:2:2 10bit", 0x2F: "200M 4:2:0 10bit", 0x30: "200M 4:2:0 8bit", 0x31: "185M 4:2:2 10bit",
        0x32: "150M 4:2:0 10bit", 0x33: "150M 4:2:0 8bit", 0x34: "140M 4:2:2 10bit", 0x35: "111M 4:2:2 10bit",
        0x36: "100M 4:2:2 10bit", 0x37: "100M 4:2:0 10bit", 0x38: "100M 4:2:0 8bit", 0x39: "93M 4:2:2 10bit",
        0x3A: "89M 4:2:2 10bit", 0x3B: "75M 4:2:0 10bit", 0x3C: "60M 4:2:0 8bit", 0x3D: "50M 4:2:2 10bit",
        0x3E: "50M 4:2:0 10bit", 0x3F: "50M 4:2:0 8bit", 0x40: "45M 4:2:0 10bit", 0x41: "30M 4:2:0 10bit",
        0x42: "25M 4:2:0 8bit", 0x43: "16M 4:2:0 8bit", 0x44: "520M 4:2:2 10bit", 0x45: "260M 4:2:2 10bit",
    ]

    static func text(_ s: Setting, _ v: Int64) -> String? {
        switch s {
        case .file: return files[v]
        case .rate: return rates[v]
        case .quality: return qualities[v]
        case .profile:
            if v == 0 { return "Off" }
            if (1...11).contains(v) { return "PP\(v)" }
            return (0x41...0x44).contains(v) ? "PPLUT\(v - 0x40)" : nil
        case .ei:
            return (50...409_600).contains(v) ? "\(v)" : nil
        }
    }

    /// The camera's number for a label, only among the values it listed.
    static func raw(_ s: Setting, _ label: String, in prop: SonyProp?) -> Int64? {
        prop?.enumeration.first { text(s, $0) == label }
    }

    static func read(_ props: [UInt16: SonyProp]) -> (values: [Setting: String], options: [Setting: [String]]) {
        var values: [Setting: String] = [:], options: [Setting: [String]] = [:]
        for s in Setting.allCases {
            guard let p = props[code(s)] else { continue }
            values[s] = text(s, p.current)
            let list = p.enumeration.compactMap { text(s, $0) }
            if p.writable, list.count > 1 { options[s] = list }
        }
        return (values, options)
    }
}
