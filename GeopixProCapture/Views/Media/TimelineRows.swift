import SwiftUI

/// The rows of the timeline: clips on top, the main track, their sounds, effects and music. The playhead
/// stands still in the middle; the rows run under it.
struct TimelineRows: View {
    let store: TimelineStore
    let media: TimelineMedia
    let player: ClipPlayer
    let snap: Bool
    @Binding var pick: TimelinePick?

    /// Points per second.
    @State private var scale = 44.0
    @State private var pinched: Double?
    /// Where the playhead was when the finger went down.
    @State private var scrubbed: Double?
    /// The thing being dragged: where it was, and how far the finger is.
    @State private var held: (id: UUID, start: Double)?
    /// A clip of the main track lifted to another place.
    @State private var lifted: (id: UUID, by: Double)?
    @State private var caught: Double?
    @State private var trimmed = 0.0

    private var project: TimelineProject { store.project }
    private static let rows: [(symbol: String, height: CGFloat)] = [
        ("rectangle.on.rectangle", 34), ("film", 48), ("speaker.wave.2", 28), ("sparkles", 26), ("music.note", 26),
    ]
    private static let height: CGFloat = 16 + rows.reduce(0) { $0 + $1.height + 4 }

    var body: some View {
        GeometryReader { geo in
            let middle = geo.size.width / 2
            let places = project.places
            ZStack(alignment: .topLeading) {
                Color(.secondarySystemGroupedBackground)
                    .contentShape(Rectangle())
                    .onTapGesture { pick = nil }
                ruler(geo.size.width, middle)
                row(0) { ForEach(project.overlays) { overlay($0, geo.size.width, middle) } }
                row(1) {
                    ForEach(Array(project.segments.enumerated()), id: \.element.id) { i, s in clip(s, places[i], geo.size.width, middle) }
                    ForEach(Array(project.segments.enumerated().dropFirst()), id: \.element.id) { i, s in cut(s, places[i], middle) }
                }
                row(2) {
                    ForEach(Array(project.segments.enumerated()), id: \.element.id) { i, s in
                        if s.hasSound, !s.detached {
                            bar(places[i].start, s.duration, geo.size.width, middle, .green.opacity(0.55)) { shown in
                                Wave(levels: media.waves[s.shot.uuidString] ?? [], map: s.map, length: s.length, gain: s.volume, shown: shown, scale: scale)
                            }
                            .onTapGesture { pick = .clip(s.id) }
                        }
                    }
                    ForEach(project.sounds.filter(\.isClip)) { sound($0, .green, geo.size.width, middle) }
                }
                row(3) { ForEach(project.sounds.filter { !$0.isClip }) { sound($0, .orange, geo.size.width, middle) } }
                row(4) { music(geo.size.width, middle) }
                heads
                Rectangle().fill(caught == nil ? Color.primary : Color.yellow)
                    .frame(width: caught == nil ? 2 : 3, height: Self.height - 14)
                    .position(x: middle, y: Self.height / 2 + 6)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(scrub)
            .simultaneousGesture(MagnifyGesture().onChanged { g in
                if pinched == nil { pinched = scale }
                scale = min(220, max(6, (pinched ?? 44) * g.magnification))
            }.onEnded { _ in pinched = nil })
        }
        .frame(height: Self.height)
        .clipped()
        .environment(\.layoutDirection, .leftToRight)
        .sensoryFeedback(.impact(weight: .light), trigger: caught) { _, new in new != nil }
    }

    private var scrub: some Gesture {
        DragGesture(minimumDistance: 4).onChanged { g in
            guard held == nil, lifted == nil, pinched == nil else { return }
            if scrubbed == nil { scrubbed = player.position; player.pause() }
            player.seek((scrubbed ?? 0) - g.translation.width / scale)
        }.onEnded { _ in scrubbed = nil }
    }

    private func top(_ row: Int) -> CGFloat { 16 + Self.rows[..<row].reduce(0) { $0 + $1.height + 4 } }
    private func x(_ time: Double, _ middle: CGFloat) -> CGFloat { middle + (time - player.position) * scale }

    private func row<Content: View>(_ i: Int, @ViewBuilder _ content: () -> Content) -> some View {
        ZStack(alignment: .topLeading, content: content)
            .frame(maxWidth: .infinity, minHeight: Self.rows[i].height, maxHeight: Self.rows[i].height, alignment: .topLeading)
            .offset(y: top(i))
    }

    /// What each row holds, at the left edge.
    private var heads: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Self.rows.indices, id: \.self) { i in
                Image(systemName: Self.rows[i].symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 20)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 5))
                    .offset(x: 3, y: top(i) + (Self.rows[i].height - 20) / 2)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func ruler(_ width: CGFloat, _ middle: CGFloat) -> some View {
        Canvas { context, size in
            let step = [0.5, 1, 2, 5, 10, 30, 60].first { $0 * scale > 52 } ?? 120
            let from = max(0, ((player.position - middle / scale) / step).rounded(.down)), to = (player.position + middle / scale) / step
            guard to >= from else { return }
            for i in Int(from)...Int(to) {
                let t = Double(i) * step
                let text = step < 1 ? VideoTools.timeText(t) : PlayBar.text(t)
                context.draw(Text(text).font(.system(size: 9)).foregroundStyle(.secondary), at: CGPoint(x: x(t, middle), y: 8))
            }
        }
        .frame(width: width, height: 16)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// A bar from `start`, `long` seconds long, of which only what is on the screen gets drawn.
    private func bar<Content: View>(_ start: Double, _ long: Double, _ width: CGFloat, _ middle: CGFloat, _ color: Color,
                                    @ViewBuilder _ content: (ClosedRange<Double>) -> Content) -> some View {
        let left = max(-20, x(start, middle)), right = min(width + 20, x(start + long, middle))
        let shown = max(0, (left - x(start, middle)) / scale)...max(0, (left - x(start, middle)) / scale, (max(left, right) - x(start, middle)) / scale)
        return content(shown)
            .frame(width: max(0, right - left - 1))
            .frame(maxHeight: .infinity)
            .background(color)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .contentShape(Rectangle())
            .opacity(right > left ? 1 : 0)
            .offset(x: left)
    }

    // MARK: Clips

    private func clip(_ s: TimelineProject.Segment, _ p: TimelineProject.Place, _ width: CGFloat, _ middle: CGFloat) -> some View {
        let on = pick == .clip(s.id)
        let by = lifted?.id == s.id ? lifted?.by ?? 0 : 0
        return bar(p.start + by, s.duration, width, middle, .gray) { shown in
            Film(frames: media.film[s.shot] ?? [], map: s.map, length: s.length, shown: shown, scale: scale)
        }
        .overlay(alignment: .topLeading) { frame(on, s.id, p.start + by, s.duration, width, middle) }
        .shadow(color: .black.opacity(by == 0 ? 0 : 0.5), radius: 6)
        .zIndex(by == 0 ? (on ? 1 : 0) : 3)
        .onTapGesture { pick = on ? nil : .clip(s.id) }
        .gesture(LongPressGesture(minimumDuration: 0.3).sequenced(before: DragGesture(minimumDistance: 0)).onChanged { value in
            guard case .second(true, let g) = value else { return }
            if lifted?.id != s.id { player.pause(); pick = .clip(s.id) }
            lifted = (s.id, (g?.translation.width ?? 0) / scale)
        }.onEnded { _ in
            guard let lifted, lifted.id == s.id else { return }
            self.lifted = nil
            let to = project.slot(for: s.id, middle: (p.start + p.end) / 2 + lifted.by)
            withAnimation(.snappy) { store.change { $0.move(s.id, to: to) } }
        })
        .accessibilityElement()
        .accessibilityLabel("Clip \((project.segments.firstIndex { $0.id == s.id } ?? 0) + 1), \(VideoTools.timeText(s.duration))")
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "Move earlier") { move(s.id, -1) }
        .accessibilityAction(named: "Move later") { move(s.id, 1) }
    }

    private func move(_ id: UUID, _ by: Int) {
        guard let i = project.segments.firstIndex(where: { $0.id == id }) else { return }
        store.change { $0.move(id, to: i + by) }
    }

    private func cut(_ s: TimelineProject.Segment, _ p: TimelineProject.Place, _ middle: CGFloat) -> some View {
        let on = pick == .cut(s.id)
        return Button { pick = on ? nil : .cut(s.id) } label: {
            Image(systemName: s.into.kind == .cut ? "line.diagonal" : "arrow.left.arrow.right")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(on ? Color.white : Color.black)
                .frame(width: 22, height: 22)
                .background(on ? Color.accentColor : Color.white, in: RoundedRectangle(cornerRadius: 6))
                .shadow(radius: 2)
                .frame(width: 32, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: x(p.start + p.overlap / 2, middle) - 16)
        .zIndex(2)
        .opacity(lifted == nil ? 1 : 0)
        .accessibilityLabel("Transition \(project.segments.firstIndex { $0.id == s.id } ?? 0), \(s.into.kind.rawValue)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func overlay(_ o: TimelineProject.Overlay, _ width: CGFloat, _ middle: CGFloat) -> some View {
        let on = pick == .over(o.id), start = project.start(of: o)
        return bar(start, o.clip.duration, width, middle, .gray) { shown in
            Film(frames: media.film[o.clip.shot] ?? [], map: o.clip.map, length: o.clip.length, shown: shown, scale: scale)
        }
        .overlay(alignment: .topLeading) { frame(on, o.id, start, o.clip.duration, width, middle) }
        .zIndex(on ? 1 : 0)
        .onTapGesture { pick = on ? nil : .over(o.id) }
        .gesture(on ? shift(o.id, start, o.clip.duration) : nil)
        .accessibilityElement()
        .accessibilityLabel("Overlay clip")
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    private func sound(_ s: TimelineProject.Sound, _ color: Color, _ width: CGFloat, _ middle: CGFloat) -> some View {
        let on = pick == .sound(s.id), start = project.start(of: s), long = s.duration
        return bar(start, long, width, middle, color.opacity(0.7)) { shown in
            Wave(levels: media.waves[TimelineMedia.key(s.source)] ?? [], map: s.map, length: s.length, gain: s.volume, shown: shown, scale: scale)
        }
        .overlay(alignment: .topLeading) { frame(on, s.id, start, long, width, middle) }
        .zIndex(on ? 1 : 0)
        .onTapGesture { pick = on ? nil : .sound(s.id) }
        .gesture(on ? shift(s.id, start, long) : nil)
        .accessibilityElement()
        .accessibilityLabel("Sound \(s.name)")
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private func music(_ width: CGFloat, _ middle: CGFloat) -> some View {
        if let m = project.music, project.duration > 0 {
            let line = TimelineProject.ducked(project.duck ? TimelineBuilder.talk(project, places: project.places, loud: media.loud) : [],
                                              duration: project.duration, fade: project.fade)
            bar(0, project.duration, width, middle, .purple.opacity(0.6)) { shown in
                Canvas { context, size in
                    var path = Path()
                    for (i, p) in line.enumerated() {
                        let at = CGPoint(x: (p.time - shown.lowerBound) * scale, y: 3 + (1 - p.gain) * (size.height - 6))
                        if i == 0 { path.move(to: at) } else { path.addLine(to: at) }
                    }
                    context.stroke(path, with: .color(.yellow), lineWidth: 2)
                }
                .overlay(alignment: .leading) { Text(m.name).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white).lineLimit(1).padding(.leading, 26) }
            }
            .accessibilityElement()
            .accessibilityLabel("Music \(m.name)")
        }
    }

    // MARK: Dragging

    /// Moves a sound or an overlay along its row; it holds on to edges and to the playhead.
    private func shift(_ id: UUID, _ start: Double, _ long: Double) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global).onChanged { g in
            if held?.id != id { held = (id, start); player.pause() }
            let to = max(0, (held?.start ?? start) + g.translation.width / scale)
            store.change(live: true) { $0.shift(id, to: hold(to, long, id)) }
        }.onEnded { _ in release() }
    }

    private func hold(_ time: Double, _ long: Double, _ id: UUID) -> Double {
        guard snap else { return time }
        let got = TimelineProject.snap(time, long: long, to: project.edges(without: id) + [player.position], reach: 9 / scale)
        caught = got.edge
        return got.time
    }

    private func release() {
        held = nil; caught = nil; trimmed = 0
        store.endLive()
    }

    /// Yellow frame of what is chosen, with a grip at each end that trims.
    @ViewBuilder private func frame(_ on: Bool, _ id: UUID, _ start: Double, _ long: Double, _ width: CGFloat, _ middle: CGFloat) -> some View {
        if on {
            let left = x(start, middle), right = x(start + long, middle), shown = max(-20, left)
            RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.yellow, lineWidth: 2.5)
                .frame(width: max(0, min(width + 20, right) - shown))
                .offset(x: shown)
                .allowsHitTesting(false)
            grip(id, leading: true, start).offset(x: left - 12)
            grip(id, leading: false, start + long).offset(x: right - 12)
        }
    }

    private func grip(_ id: UUID, leading: Bool, _ time: Double) -> some View {
        Capsule().fill(.yellow).frame(width: 8)
            .frame(width: 24)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .highPriorityGesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { g in
                if held?.id != id { held = (id, time); trimmed = 0; player.pause() }
                var to = (held?.start ?? time) + g.translation.width / scale
                // On the main track the ends of its own row move along, so only the playhead holds.
                let main = project.segments.contains { $0.id == id }
                if snap {
                    let got = TimelineProject.snap(to, long: 0, to: main ? [player.position] : project.edges(without: id) + [player.position], reach: 9 / scale)
                    to = got.time; caught = got.edge
                }
                let wanted = to - (held?.start ?? time)
                store.change(live: true) { $0.trim(id, leading: leading, by: wanted - trimmed) }
                trimmed = wanted
            }.onEnded { _ in release() })
            .accessibilityElement()
            .accessibilityLabel(leading ? "Trim start" : "Trim end")
    }
}

extension TimelineProject.Sound {
    var isClip: Bool { if case .clip = source { return true } else { return false } }
}

/// Pictures of a clip side by side, only for the part on the screen.
private struct Film: View {
    let frames: [UIImage]
    let map: SpeedMap
    let length: Double
    let shown: ClosedRange<Double>
    let scale: Double

    var body: some View {
        Canvas { context, size in
            guard let first = frames.first, first.size.height > 0 else { return }
            let wide = max(20, size.height * first.size.width / first.size.height)
            var i = Int(shown.lowerBound * scale / wide)
            while Double(i) * wide < shown.upperBound * scale {
                let at = map.source(at: (Double(i) + 0.5) * wide / scale)
                let n = min(frames.count - 1, max(0, Int(at / max(length, 0.01) * Double(frames.count))))
                context.draw(Image(uiImage: frames[n]), in: CGRect(x: Double(i) * wide - shown.lowerBound * scale, y: 0, width: wide + 0.5, height: size.height))
                i += 1
            }
        }
    }
}

/// Loudness of a sound, only for the part on the screen.
private struct Wave: View {
    let levels: [Float]
    let map: SpeedMap
    let length: Double
    let gain: Double
    let shown: ClosedRange<Double>
    let scale: Double

    var body: some View {
        Canvas { context, size in
            guard !levels.isEmpty else { return }
            var path = Path()
            for px in stride(from: 1.0, to: size.width, by: 3) {
                let at = map.source(at: shown.lowerBound + px / scale)
                let v = Double(levels[min(levels.count - 1, max(0, Int(at / max(length, 0.01) * Double(levels.count))))]) * gain
                let h = max(1.5, v * (size.height - 4))
                path.addRect(CGRect(x: px, y: (size.height - h) / 2, width: 2, height: h))
            }
            context.fill(path, with: .color(.white.opacity(0.9)))
        }
    }
}
