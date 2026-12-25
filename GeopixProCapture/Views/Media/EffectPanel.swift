import SwiftUI
import AVFoundation

/// How the Effect panel changes the lights: `live` while a finger is still down (one undo step), then `done`.
struct LightChange {
    let apply: (_ live: Bool, (inout [LightEffect]) -> Void) -> Void
    let done: () -> Void
}

/// The pages of Effect.
enum EffectPage: String, CaseIterable, Identifiable {
    case light = "Light", depth = "Depth", blur = "Lens blur", retro = "Retro", particles = "Particles"
    var id: String { rawValue }
    /// Depth and Lens blur need the depth model; Depth is for photos.
    static func available(video: Bool) -> [EffectPage] {
        allCases.filter { page in
            switch page {
            case .depth: return !video && DepthFinder.isAvailable
            case .blur: return DepthFinder.isAvailable
            default: return true
            }
        }
    }
    var kinds: [LightEffect.Kind] { LightEffect.Kind.allCases.filter { $0.page.rawValue == rawValue } }
    init(_ kind: LightEffect.Kind) { self = EffectPage(rawValue: kind.page.rawValue) ?? .light }
}

/// Mist, streaks, rays and leaks: tap one to add it, tap it again to take it away. Several work together.
struct EffectPanel: View {
    let lights: [LightEffect]
    let blur: LensBlur?
    let depth: DepthLight?
    @Binding var page: EffectPage
    @Binding var kind: LightEffect.Kind
    let thumbs: [LightEffect.Kind: UIImage]
    /// Clips only: a light can follow a thing. `following` = how far that is, 0…1.
    let canFollow: Bool
    let following: Double?
    let change: LightChange
    let changeBlur: (_ live: Bool, (inout LensBlur?) -> Void) -> Void
    let changeDepth: (WritableKeyPath<DepthLight, Double>, Double) -> Void
    let follow: () -> Void

    private var light: LightEffect? { lights[kind] }

    var body: some View {
        VStack(spacing: 8) {
            Picker("Effect page", selection: $page) {
                ForEach(EffectPage.available(video: canFollow)) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            switch page {
            case .blur: blurPage
            case .depth: depthPage
            default: lightPage
            }
        }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 12)
    }

    @ViewBuilder private var lightPage: some View {
        HStack(spacing: 6) { ForEach(page.kinds) { tile($0) } }
        slider("Amount", \.amount)
        slider(kind.sizeName, \.size)
        HStack(spacing: 6) {
            if kind.takesPoint {
                if !kind.needsPoint { pointButton }
                if canFollow { followButton }
            }
            Spacer(minLength: 0)
            if kind.takesTint { ForEach(LightEffect.Tint.allCases) { swatch($0) } }
        }
        .frame(height: 36)
    }

    // MARK: Depth

    @ViewBuilder private var depthPage: some View {
        VStack(spacing: 2) {
            distance("Near", \.near, -100...100)
            distance("Far", \.far, -100...100)
            distance("Warmth", \.warmth, -100...100)
            distance("Fog", \.fog, 0...100)
            distance("Reach", \.reach, 0...100)
                .disabled(depth == nil)
                .opacity(depth == nil ? 0.4 : 1)
        }
    }

    private func distance(_ name: String, _ path: WritableKeyPath<DepthLight, Double>, _ range: ClosedRange<Double>) -> some View {
        let value = (depth ?? DepthLight())[keyPath: path]
        return HStack(spacing: 8) {
            Text(name).frame(width: 62, alignment: .leading)
            Slider(value: Binding(get: { value }, set: { changeDepth(path, $0.rounded()) }), in: range) {
                Text(name)
            } onEditingChanged: { if !$0 { change.done() } }
            Text(range.lowerBound < 0 && value > 0 ? "+\(Int(value))" : "\(Int(value))").monospacedDigit().frame(width: 42, alignment: .trailing)
        }
        .font(.subheadline.weight(.medium))
        .frame(height: 38)
    }

    // MARK: Lens blur

    @ViewBuilder private var blurPage: some View {
        line("Aperture", blur.map { String(format: "f/%.1f", $0.stop) } ?? "Off", Binding(get: { blur?.amount ?? 0 }, set: { v in
            changeBlur(true) { b in
                if v < 1 { b = nil } else { b = b ?? LensBlur(); b?.amount = v }
            }
        }))
        line("Depth", "\(Int(blur?.depth ?? LensBlur().depth))", Binding(get: { blur?.depth ?? LensBlur().depth }, set: { v in changeBlur(true) { $0?.depth = v } }))
            .disabled(blur == nil)
            .opacity(blur == nil ? 0.4 : 1)
        HStack(spacing: 6) {
            shape("Round", oval: false)
            shape("Oval", oval: true)
            if canFollow { followButton }
            Spacer(minLength: 0)
        }
        .frame(height: 36)
        Spacer(minLength: 0)
    }

    private func line(_ name: String, _ text: String, _ value: Binding<Double>) -> some View {
        HStack(spacing: 8) {
            Text(name).frame(width: 68, alignment: .leading)
            Slider(value: value, in: 0...100, step: 1) { Text(name) } onEditingChanged: { if !$0 { change.done() } }
            Text(text).monospacedDigit().frame(width: 46, alignment: .trailing)
        }
        .font(.subheadline.weight(.medium))
        .frame(height: 40)
    }

    /// Tapped while it is on, it takes the blur away, like the lights.
    private func shape(_ name: String, oval: Bool) -> some View {
        let on = blur?.oval == oval
        return Button(name) {
            changeBlur(false) { b in
                if on { b = nil } else { b = b ?? LensBlur(); b?.oval = oval }
            }
        }
        .font(.caption.weight(.semibold))
        .buttonStyle(.bordered)
        .controlSize(.small)
        .tint(on ? Color.accentColor : Color.secondary)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func tile(_ k: LightEffect.Kind) -> some View {
        let on = lights[k] != nil, open = k == kind
        return Button {
            kind = k
            // An effect that is on but not open is opened first, so its sliders can be reached.
            if !on { change.apply(false) { $0[k] = LightEffect(k) } } else if open { change.apply(false) { $0[k] = nil } }
        } label: {
            VStack(spacing: 3) {
                Color(.tertiarySystemFill)
                    .overlay { if let image = thumbs[k] { Image(uiImage: image).resizable().scaledToFill() } }
                    .frame(height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(open && on ? Color.accentColor : .clear, lineWidth: 2.5))
                    .overlay(alignment: .topTrailing) {
                        if on {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 13, weight: .bold))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.accentColor)
                                .padding(3)
                        }
                    }
                Text(k.rawValue)
                    .font(.system(size: 10, weight: on ? .bold : .medium))
                    .foregroundStyle(on ? Color.accentColor : Color.primary)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(k.rawValue)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func slider(_ name: String, _ path: WritableKeyPath<LightEffect, Double>) -> some View {
        let value = light?[keyPath: path] ?? 50
        return HStack(spacing: 8) {
            Text(name).frame(width: 58, alignment: .leading)
            Slider(value: Binding(get: { value }, set: { v in change.apply(true) { $0[kind]?[keyPath: path] = v } }), in: 0...100, step: 1) {
                Text(name)
            } onEditingChanged: { if !$0 { change.done() } }
            Text("\(Int(value))").monospacedDigit().frame(width: 30, alignment: .trailing)
        }
        .font(.subheadline.weight(.medium))
        .frame(height: 32)
        .disabled(light == nil)
        .opacity(light == nil ? 0.4 : 1)
    }

    /// Puts a light of its own into the picture, to be dragged where it belongs.
    private var pointButton: some View {
        let on = light?.spot != nil
        return Button {
            change.apply(false) { l in
                l[kind]?.spot = on ? nil : .start
                l[kind]?.track = nil
            }
        } label: {
            Label("Light", systemImage: "light.max").font(.caption.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .tint(on ? Color.accentColor : Color.secondary)
        .disabled(light == nil)
        .accessibilityLabel("Add a light")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var followButton: some View {
        let on = page == .blur ? blur?.track != nil : light?.track != nil
        return Button(action: follow) {
            Label {
                // The number takes the place of the word, so nothing moves.
                Text("Follow").opacity(following == nil ? 1 : 0)
                    .overlay { if let following { Text("\(Int(following * 100))%").monospacedDigit() } }
            } icon: { Image(systemName: following == nil ? "viewfinder" : "xmark") }
                .font(.caption.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .tint(on || following != nil ? Color.accentColor : Color.secondary)
        .disabled(page == .blur ? blur == nil : light?.spot == nil)
        .accessibilityLabel(following == nil ? "Follow" : "Stop following")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func swatch(_ tint: LightEffect.Tint) -> some View {
        let on = light.map { ($0.tint ?? $0.ownTint) == tint } ?? false
        return Button {
            change.apply(false) { l in l[kind]?.tint = tint == LightEffect(kind).ownTint ? nil : tint }
        } label: {
            Circle().fill(tint.color)
                .frame(width: 22, height: 22)
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.2), lineWidth: 1))
                .padding(4)
                .overlay(Circle().strokeBorder(on ? Color.accentColor : .clear, lineWidth: 2))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(light == nil)
        .opacity(light == nil ? 0.4 : 1)
        .accessibilityLabel(tint.rawValue)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

extension LightEffect.Tint {
    var color: Color { Color(.sRGBLinear, red: rgb.r, green: rgb.g, blue: rgb.b) }
}

/// The ring over the picture that moves a light; a square while the light follows a thing.
struct LightMarker: View {
    /// Where it is at a second of the untouched clip, and how bright.
    let at: (Double) -> (spot: LightEffect.Spot, strength: Double)?
    let follows: Bool
    var name = "Light"
    /// The picture as shown, and from the untouched picture (0…1, top left) to it.
    let size: CGSize
    var place = CGAffineTransform.identity
    /// The clip's player and speed; nil for a photo.
    var clip: ClipPlayer?
    var map: SpeedMap?
    let move: (LightEffect.Spot) -> Void
    let done: () -> Void

    var body: some View {
        GeometryReader { geo in
            let fit = AVMakeRect(aspectRatio: CGSize(width: max(1, size.width), height: max(1, size.height)), insideRect: CGRect(origin: .zero, size: geo.size))
            let time = clip.map { c in map?.source(at: c.position) ?? 0 } ?? 0
            if let at = at(time) {
                let p = CGPoint(x: at.spot.x, y: at.spot.y).applying(place)
                shape.opacity(0.25 + 0.75 * at.strength)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("light")).onChanged { g in
                        let q = CGPoint(x: (g.location.x - fit.minX) / max(1, fit.width), y: (g.location.y - fit.minY) / max(1, fit.height))
                            .applying(place.inverted())
                        move(LightEffect.Spot(x: q.x, y: q.y).inside)
                    }.onEnded { _ in done() })
                    .position(x: fit.minX + p.x * fit.width, y: fit.minY + p.y * fit.height)
                    .accessibilityElement()
                    .accessibilityLabel(follows ? "\(name), following" : name)
            }
        }
        .coordinateSpace(.named("light"))
        .environment(\.layoutDirection, .leftToRight)
    }

    @ViewBuilder private var shape: some View {
        if !follows {
            Circle().strokeBorder(.yellow, lineWidth: 2.5).frame(width: 30, height: 30).shadow(radius: 2)
        } else {
            RoundedRectangle(cornerRadius: 6).strokeBorder(.yellow, lineWidth: 2.5).frame(width: 40, height: 40).shadow(radius: 2)
        }
    }
}
