import SwiftUI

/// The camera bodies the app has a picture for (same 88 profile IDs as the box's BLE hub, RC7),
/// and the lookup from whatever name a camera reports ("ILCE-7M4", "Canon EOS R6 Mark II") to one.
/// Pictures are illustrations: they help pick the right camera, they say nothing about support.
enum CameraCatalog {
    enum Maker: String { case sony = "Sony", canon = "Canon", nikon = "Nikon" }

    struct Model: Identifiable, Hashable {
        /// Profile ID: S07, C10, N03 …
        let id: String
        let brand: Maker
        /// Marketing name without the maker: "A7 IV", "EOS R5 Mark II".
        let model: String
        /// Product codes the camera itself reports (Sony "ILCE-7M4").
        let codes: [String]

        var asset: String { "camera_" + id.lowercased() }

        /// "Sony α7 IV", "Canon EOS R5".
        var displayName: String {
            let shown = brand == .sony && model.hasPrefix("A") && model.dropFirst().first?.isNumber == true
                ? "α" + model.dropFirst() : model
            return "\(brand.rawValue) \(shown)"
        }
    }

    static let all: [Model] = [
        .init(id: "S01", brand: .sony, model: "A1", codes: ["ILCE-1"]),
        .init(id: "S02", brand: .sony, model: "A1 II", codes: ["ILCE-1M2"]),
        .init(id: "S03", brand: .sony, model: "A9", codes: ["ILCE-9"]),
        .init(id: "S04", brand: .sony, model: "A9 II", codes: ["ILCE-9M2"]),
        .init(id: "S05", brand: .sony, model: "A9 III", codes: ["ILCE-9M3"]),
        .init(id: "S06", brand: .sony, model: "A7 III", codes: ["ILCE-7M3"]),
        .init(id: "S07", brand: .sony, model: "A7 IV", codes: ["ILCE-7M4"]),
        .init(id: "S08", brand: .sony, model: "A7 V", codes: ["ILCE-7M5"]),
        .init(id: "S09", brand: .sony, model: "A7R III", codes: ["ILCE-7RM3"]),
        .init(id: "S10", brand: .sony, model: "A7R IIIA", codes: ["ILCE-7RM3A"]),
        .init(id: "S11", brand: .sony, model: "A7R IV", codes: ["ILCE-7RM4"]),
        .init(id: "S12", brand: .sony, model: "A7R IVA", codes: ["ILCE-7RM4A"]),
        .init(id: "S13", brand: .sony, model: "A7R V", codes: ["ILCE-7RM5"]),
        .init(id: "S14", brand: .sony, model: "A7R VI", codes: ["ILCE-7RM6"]),
        .init(id: "S15", brand: .sony, model: "A7S III", codes: ["ILCE-7SM3"]),
        .init(id: "S16", brand: .sony, model: "A7C", codes: ["ILCE-7C"]),
        .init(id: "S17", brand: .sony, model: "A7C II", codes: ["ILCE-7CM2"]),
        .init(id: "S18", brand: .sony, model: "A7CR", codes: ["ILCE-7CR"]),
        .init(id: "S19", brand: .sony, model: "A6100", codes: ["ILCE-6100"]),
        .init(id: "S20", brand: .sony, model: "A6400", codes: ["ILCE-6400"]),
        .init(id: "S21", brand: .sony, model: "A6600", codes: ["ILCE-6600"]),
        .init(id: "S22", brand: .sony, model: "A6700", codes: ["ILCE-6700"]),
        .init(id: "S23", brand: .sony, model: "ZV-E1", codes: ["ZV-E1"]),
        .init(id: "S24", brand: .sony, model: "ZV-E10", codes: ["ZV-E10"]),
        .init(id: "S25", brand: .sony, model: "ZV-E10 II", codes: ["ZV-E10M2"]),
        .init(id: "S26", brand: .sony, model: "ZV-1", codes: ["DC-ZV1", "ZV-1"]),
        .init(id: "S27", brand: .sony, model: "ZV-1 II", codes: ["ZV-1M2"]),
        .init(id: "S28", brand: .sony, model: "ZV-1F", codes: ["ZV-1F"]),
        .init(id: "S29", brand: .sony, model: "RX0 II", codes: ["DSC-RX0M2"]),
        .init(id: "S30", brand: .sony, model: "RX1R III", codes: ["DSC-RX1RM3"]),
        .init(id: "S31", brand: .sony, model: "RX10 V", codes: ["DSC-RX10M5"]),
        .init(id: "S32", brand: .sony, model: "RX100 VII", codes: ["DSC-RX100M7"]),
        .init(id: "S33", brand: .sony, model: "FX2", codes: ["ILME-FX2"]),
        .init(id: "S34", brand: .sony, model: "FX3", codes: ["ILME-FX3"]),
        .init(id: "S35", brand: .sony, model: "FX3A", codes: ["ILME-FX3A"]),
        .init(id: "S36", brand: .sony, model: "FX30", codes: ["ILME-FX30"]),
        .init(id: "S37", brand: .sony, model: "FX5", codes: ["ILME-FX5"]),
        .init(id: "C01", brand: .canon, model: "EOS R", codes: []),
        .init(id: "C02", brand: .canon, model: "EOS Ra", codes: []),
        .init(id: "C03", brand: .canon, model: "EOS RP", codes: []),
        .init(id: "C04", brand: .canon, model: "EOS R1", codes: []),
        .init(id: "C05", brand: .canon, model: "EOS R3", codes: []),
        .init(id: "C06", brand: .canon, model: "EOS R5", codes: []),
        .init(id: "C07", brand: .canon, model: "EOS R5 Mark II", codes: []),
        .init(id: "C08", brand: .canon, model: "EOS R5 C", codes: []),
        .init(id: "C09", brand: .canon, model: "EOS R6", codes: []),
        .init(id: "C10", brand: .canon, model: "EOS R6 Mark II", codes: []),
        .init(id: "C11", brand: .canon, model: "EOS R6 Mark III", codes: []),
        .init(id: "C12", brand: .canon, model: "EOS R6 V", codes: []),
        .init(id: "C13", brand: .canon, model: "EOS R7", codes: []),
        .init(id: "C14", brand: .canon, model: "EOS R8", codes: []),
        .init(id: "C15", brand: .canon, model: "EOS R8 Mark II", codes: []),
        .init(id: "C16", brand: .canon, model: "EOS R10", codes: []),
        .init(id: "C17", brand: .canon, model: "EOS R50", codes: []),
        .init(id: "C18", brand: .canon, model: "EOS R50 V", codes: []),
        .init(id: "C19", brand: .canon, model: "EOS R100", codes: []),
        .init(id: "C20", brand: .canon, model: "EOS 6D Mark II", codes: []),
        .init(id: "C21", brand: .canon, model: "EOS 90D", codes: []),
        .init(id: "C22", brand: .canon, model: "EOS 77D", codes: []),
        .init(id: "C23", brand: .canon, model: "EOS 850D", codes: []),
        .init(id: "C24", brand: .canon, model: "EOS 800D", codes: []),
        .init(id: "C25", brand: .canon, model: "EOS 250D", codes: []),
        .init(id: "C26", brand: .canon, model: "EOS 200D", codes: []),
        .init(id: "C27", brand: .canon, model: "EOS M6 Mark II", codes: []),
        .init(id: "C28", brand: .canon, model: "EOS M200", codes: []),
        .init(id: "C29", brand: .canon, model: "EOS M50", codes: []),
        .init(id: "C30", brand: .canon, model: "EOS M50 Mark II", codes: []),
        .init(id: "C31", brand: .canon, model: "PowerShot G7 X Mark III", codes: []),
        .init(id: "C32", brand: .canon, model: "PowerShot G5 X Mark II", codes: []),
        .init(id: "C33", brand: .canon, model: "PowerShot SX70 HS", codes: []),
        .init(id: "C34", brand: .canon, model: "PowerShot V1", codes: []),
        .init(id: "C35", brand: .canon, model: "PowerShot V10", codes: []),
        .init(id: "N01", brand: .nikon, model: "Z7 II", codes: []),
        .init(id: "N02", brand: .nikon, model: "Z6 II", codes: []),
        .init(id: "N03", brand: .nikon, model: "Z6 III", codes: []),
        .init(id: "N04", brand: .nikon, model: "Z5", codes: []),
        .init(id: "N05", brand: .nikon, model: "Z5 II", codes: []),
        .init(id: "N06", brand: .nikon, model: "Z50", codes: []),
        .init(id: "N07", brand: .nikon, model: "Z50 II", codes: []),
        .init(id: "N08", brand: .nikon, model: "Z30", codes: []),
        .init(id: "N09", brand: .nikon, model: "Zf", codes: []),
        .init(id: "N10", brand: .nikon, model: "Zfc", codes: []),
        .init(id: "N11", brand: .nikon, model: "ZR", codes: []),
        .init(id: "N12", brand: .nikon, model: "COOLPIX P950", codes: []),
        .init(id: "N13", brand: .nikon, model: "COOLPIX P1000", codes: []),
        .init(id: "N14", brand: .nikon, model: "COOLPIX P1100", codes: []),
        .init(id: "N15", brand: .nikon, model: "COOLPIX A1000", codes: []),
        .init(id: "N16", brand: .nikon, model: "COOLPIX B600", codes: []),
    ]

    /// Letters and digits only, upper case: "Canon EOS R6 Mark II" → "CANONEOSR6MARKII".
    static func key(_ s: String) -> String {
        String(s.uppercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII }.map(Character.init))
    }

    private static let byKey: [String: Model] = {
        var d: [String: Model] = [:]
        for m in all {
            var keys = [m.model, m.brand.rawValue + m.model] + m.codes
            keys += m.codes.map { m.brand.rawValue + $0 }
            if m.brand == .sony { keys.append("ALPHA" + m.model.dropFirst()) }
            // Canon's WiFi API shortens the generation: "Canon EOS R6m2", "EOS R5mII".
            for (roman, digit) in [(" Mark IV", "4"), (" Mark III", "3"), (" Mark II", "2")] where m.model.hasSuffix(roman) {
                let base = String(m.model.dropLast(roman.count))
                for short in [base + "m" + digit, base + "m" + roman.dropFirst(6), base + "Mk" + digit, base + "Mk" + roman.dropFirst(6)] {
                    keys += [short, m.brand.rawValue + short]
                }
            }
            for k in keys { d[key(k)] = d[key(k)] ?? m }
        }
        return d
    }()

    static func model(id: String?) -> Model? {
        guard let id else { return nil }
        let k = id.trimmingCharacters(in: .whitespaces).uppercased()
        return all.first { $0.id == k }
    }

    /// The body a reported name stands for, or nil. Exact match only (an "A7C" is never an "A7CR").
    static func match(_ name: String?) -> Model? {
        guard let name, !name.isEmpty else { return nil }
        return byKey[key(name)]
    }

    /// "Sony", "sony" or the box's letter "S" → .sony.
    static func maker(_ brand: String?) -> Maker? {
        switch brand.map(key) {
        case "SONY", "S": return .sony
        case "CANON", "C": return .canon
        case "NIKON", "N": return .nikon
        default: return nil
        }
    }

    /// Brand-wide picture when the exact body is unknown.
    static func fallbackAsset(brand: String?) -> String {
        maker(brand).map { "camera_" + $0.rawValue.lowercased() } ?? "camera_unknown"
    }

    /// Friendly name for a reported one: "ILCE-7M4" → "Sony α7 IV"; unknown names are kept.
    static func friendlyName(_ reported: String) -> String {
        match(reported)?.displayName ?? reported
    }
}

/// Picture of a camera body: exact model when the name or profile is known, else the maker's
/// generic body, else a neutral one. Fixed frame (4:3) so rows never resize.
struct CameraPicture: View {
    var name: String? = nil
    var brand: String? = nil
    var profileID: String? = nil
    var height: CGFloat = 36
    var dimmed = false
    /// A soft shadow (light mode) or halo (dark mode) so a black body stands out on any background.
    var lifted = true
    @Environment(\.colorScheme) private var scheme

    private var model: CameraCatalog.Model? {
        if let m = CameraCatalog.model(id: profileID) { return m }
        return CameraCatalog.match(name)
    }

    var body: some View {
        let m = model
        // A profile that contradicts a known maker falls back to the maker's picture.
        let known = CameraCatalog.maker(brand)
        let fits = m.map { known == nil || known == $0.brand } ?? false
        Image(fits ? m!.asset : CameraCatalog.fallbackAsset(brand: brand ?? m?.brand.rawValue))
            .renderingMode(.original)
            .resizable()
            .scaledToFit()
            .frame(width: height * 4 / 3, height: height)
            .shadow(color: lifted ? shadowColor : .clear, radius: max(1.5, height / 14), y: scheme == .dark ? 0 : max(1, height / 24))
            .opacity(dimmed ? 0.45 : 1)
            .accessibilityLabel(Text(fits ? m!.displayName : (brand.map { "\($0) camera" } ?? "Camera")))
    }

    private var shadowColor: Color {
        scheme == .dark ? Color.white.opacity(0.38) : Color.black.opacity(0.28)
    }
}
