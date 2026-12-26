import SwiftUI

/// The pieces the Auto Ramp cards of Timelapse, Trail and Multi Box share.

extension AutoRamp {
    /// What it is doing, in a few words; orange = needs a look.
    var status: (String, Color) {
        guard isOn else { return ("Off", .secondary) }
        if camera?.connection != .connected { return ("Reconnecting…", .orange) }
        if camera?.rawOnly == true { return ("Set RAW+JPEG", .orange) }
        switch phase {
        case .off: return ("", .secondary)
        case .waiting: return ("Waiting for a photo", .secondary)
        case .switching: return ("Setting mode M…", .secondary)
        case .needsManual: return (bulb == nil ? "Set the camera to M" : "Set the camera to Bulb", .orange)
        case .limit: return (ramp.error < 0 ? "At max ISO" : bulb == nil && !holdsShutter ? "At fastest shutter" : "At lowest ISO", .orange)
        case .focusing: return ("Timelapse paused", .orange)
        case .running where warnsDark: return ("Dark start, raise EV", .orange)
        case .running: return ("\(photos) photos", .green)
        }
    }
}

/// A button that opens a feature; the line under the name says what it is doing.
struct RampOpener: View {
    let title: String
    let symbol: String
    let tint: Color
    let status: (String, Color)
    let open: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundStyle(tint).frame(width: 24)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary)
                    Text(status.0).font(.caption2).foregroundStyle(status.1)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                Image(systemName: open ? "chevron.up" : "chevron.down")
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(open ? tint.opacity(0.18) : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(status.0)
        .accessibilityAddTraits(.isButton)
    }
}

struct RampTile: View {
    let title: String
    let value: String
    var limit = ""

    var body: some View {
        VStack(spacing: 1) {
            Text(value).font(.headline).monospacedDigit().rollingNumber(value)
            Text(limit.isEmpty ? title : "\(title) · \(limit)").font(.caption2).foregroundStyle(.secondary)
        }
        .foregroundStyle(Color.primary)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, minHeight: 42)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) \(value)")
    }
}

/// Shutter and aperture; the lit one stays as it is, and only one can be lit.
struct RampPriorityTiles: View {
    let ramp: AutoRamp
    let camera: CameraModel

    var body: some View {
        let held = ramp.holdsShutter
        Button { ramp.holdsShutter = true } label: { tile("Shutter", camera.value(.shutter), lit: held) }
            .buttonStyle(.plain)
            .accessibilityLabel("Keep shutter")
            .accessibilityValue(camera.value(.shutter))
            .accessibilityAddTraits(held ? .isSelected : [])
        // Held down: all apertures of the lens.
        Menu {
            Picker("Aperture", selection: Binding(get: { camera.settings[.aperture] ?? 0 },
                                                  set: { camera.set(.aperture, index: $0) })) {
                ForEach(Array(camera.options(.aperture).enumerated()), id: \.offset) { Text($1).tag($0) }
            }
        } label: { tile("Aperture", camera.value(.aperture), lit: !held) } primaryAction: { ramp.holdsShutter = false }
            .accessibilityLabel("Keep aperture")
            .accessibilityValue(camera.value(.aperture))
            .accessibilityAddTraits(held ? [] : .isSelected)
    }

    private func tile(_ title: String, _ value: String, lit: Bool) -> some View {
        VStack(spacing: 1) {
            Text(value).font(.headline).monospacedDigit().rollingNumber(value)
            HStack(spacing: 3) {
                Image(systemName: lit ? "lock.fill" : "lock.open")
                Text(title)
            }
            .font(.caption2)
            .foregroundStyle(lit ? Color.orange : Color.secondary)
        }
        .foregroundStyle(Color.primary)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, minHeight: 42)
        .background(lit ? Color.orange.opacity(0.18) : Color(.tertiarySystemFill),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .ignore)
    }
}

struct RampApertureTile: View {
    let camera: CameraModel

    var body: some View {
        Menu {
            Picker("Aperture", selection: Binding(get: { camera.settings[.aperture] ?? 0 },
                                                  set: { camera.set(.aperture, index: $0) })) {
                ForEach(Array(camera.options(.aperture).enumerated()), id: \.offset) { Text($1).tag($0) }
            }
        } label: { RampTile(title: "Aperture", value: camera.value(.aperture)) }
            .accessibilityLabel("Aperture \(camera.value(.aperture))")
    }
}

/// The camera's ISO now; opens the choice of the highest one, which holds for every camera.
struct RampISOTile: View {
    @Environment(CameraRig.self) private var rig
    let ramp: AutoRamp
    let camera: CameraModel
    /// With two cameras: whose ISO it is.
    var name: String?

    var body: some View {
        Menu {
            Picker("Max ISO", selection: Binding(get: { ramp.maxISO }, set: { iso in for r in rig.ramps { r.maxISO = iso } })) {
                ForEach(AutoRamp.isoChoices, id: \.self) { Text("Max ISO \(Int($0))").tag($0) }
            }
        } label: { RampTile(title: name ?? "ISO", value: camera.value(.iso), limit: "max \(Int(ramp.isoCeiling))") }
            .accessibilityLabel("ISO \(camera.value(.iso))" + (name.map { " " + $0 } ?? ""))
    }
}

/// Exposure compensation: how much brighter or darker than the first photo the ramp keeps the next ones.
struct RampEVMenu: View {
    let ramps: [AutoRamp]
    @State private var isOpen = false

    var body: some View {
        let ev = ramps.first?.ev ?? 0
        Button { isOpen = true } label: { RampTile(title: "EV", value: AutoRamp.evText(ev)) }
            .buttonStyle(.plain)
            .accessibilityLabel("EV")
            .accessibilityValue(AutoRamp.evText(ev))
            // Every value in sight: a menu of 13 rows has to be scrolled.
            .popover(isPresented: $isOpen) {
                VStack(spacing: 6) {
                    row(Array(1...6), ev)
                    row([0], ev)
                    row((1...6).map { -$0 }, ev)
                }
                .padding(12)
                .presentationCompactAdaptation(.popover)
            }
    }

    private func row(_ values: [Int], _ ev: Int) -> some View {
        HStack(spacing: 6) {
            ForEach(values, id: \.self) { value in
                Button {
                    for ramp in ramps { ramp.ev = value }
                    isOpen = false
                } label: {
                    Text(AutoRamp.evText(value))
                        .font(.subheadline.weight(.medium)).monospacedDigit()
                        .foregroundStyle(value == ev ? Color.white : Color.primary)
                        .frame(minWidth: 46, maxWidth: values.count == 1 ? .infinity : 46, minHeight: 44)
                        .background(value == ev ? Color.orange : Color(.tertiarySystemFill),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(AutoRamp.evText(value) + " EV")
                .accessibilityAddTraits(value == ev ? .isSelected : [])
            }
        }
    }
}

/// −2…+2 stops around the brightness to keep, a dot per camera.
struct RampScale: View {
    let ramps: [AutoRamp]

    var body: some View {
        let known = ramps.map(\.ramp).filter { $0.reference != nil }
        GeometryReader { area in
            let width = area.size.width
            ZStack {
                Capsule()
                    .fill(LinearGradient(colors: [.indigo, .gray.opacity(0.4), .yellow], startPoint: .leading, endPoint: .trailing))
                    .frame(height: 6)
                Capsule().fill(Color.primary.opacity(0.6)).frame(width: 2, height: 16)
                ForEach(Array(known.enumerated()), id: \.offset) { _, ramp in
                    let place = CGFloat(min(max(ramp.error / 2, -1), 1))
                    Circle()
                        .fill(abs(ramp.error) < 0.5 ? Color.green : Color.orange)
                        .stroke(Color(.systemBackground), lineWidth: 2)
                        .frame(width: 16, height: 16)
                        .offset(x: place * (width / 2 - 8))
                        .animation(.snappy, value: place)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 30)
        .accessibilityElement()
        .accessibilityLabel("Brightness")
        .accessibilityValue(known.isEmpty ? "No photo yet" : known.map { String(format: "%+.1f stops", $0.error) }.joined(separator: ", "))
    }
}
