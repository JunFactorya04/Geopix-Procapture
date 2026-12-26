import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

// Media › Video: the player with its film strip, and the panels Speed, Crop and Sound.

/// Plays the clip as it is edited. The position lives here, so only the film strip redraws while it runs.
@MainActor @Observable
final class ClipPlayer {
    let player = AVPlayer()
    private(set) var position = 0.0
    private(set) var playing = false
    private(set) var duration = 0.0

    init() {
        player.actionAtItemEnd = .pause
        player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.position = min(max(0, time.seconds.isFinite ? time.seconds : 0), self.duration)
                self.playing = self.player.rate != 0
            }
        }
    }

    func load(_ item: AVPlayerItem, duration: Double, at position: Double) {
        let wasPlaying = player.rate != 0
        self.duration = duration
        player.replaceCurrentItem(with: item)
        seek(position)
        if wasPlaying { player.play() }
    }

    func toggle(from start: Double = 0, to end: Double? = nil) {
        if player.rate != 0 { pause(); return }
        // The sound of a clip is part of the edit: it plays with the ring switch off too.
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        if position >= (end ?? duration) - 0.1 || position < start - 0.05 { seek(start) }
        player.play()
        playing = true
    }

    func pause() {
        player.pause()
        playing = false
    }

    func seek(_ seconds: Double) {
        position = min(max(0, seconds), duration)
        player.seek(to: VideoTools.time(position), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// Draws the frame again after a change of colour.
    func redraw() {
        if player.rate == 0 { seek(position) }
    }
}

struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer

    final class Surface: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
    }

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.clipsToBounds = true
        if let layer = view.layer as? AVPlayerLayer {
            layer.player = player
            layer.videoGravity = .resizeAspect
        }
        return view
    }

    func updateUIView(_ view: Surface, context: Context) {
        if let layer = view.layer as? AVPlayerLayer, layer.player !== player { layer.player = player }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Surface, context: Context) -> CGSize? {
        guard let w = proposal.width, let h = proposal.height, w.isFinite, h.isFinite else { return nil }
        return CGSize(width: w, height: h)
    }
}

/// Play, the film to drag along, and the time.
struct PlayBar: View {
    let clip: ClipPlayer
    let frames: [UIImage]
    let map: SpeedMap
    /// Seconds of the untouched clip, which `frames` cover evenly.
    let length: Double

    var body: some View {
        HStack(spacing: 10) {
            Button { clip.toggle() } label: {
                Image(systemName: clip.playing ? "pause.fill" : "play.fill")
                    .font(.title3).foregroundStyle(.white).frame(width: 36, height: 40).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(clip.playing ? "Pause" : "Play")
            GeometryReader { geo in
                let share = clip.duration > 0 ? clip.position / clip.duration : 0
                film.frame(width: geo.size.width, height: geo.size.height)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(alignment: .leading) {
                        Capsule().fill(.white).frame(width: 3, height: geo.size.height + 8)
                            .shadow(radius: 2)
                            .offset(x: share * (geo.size.width - 3))
                    }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                        clip.pause()
                        clip.seek(g.location.x / max(1, geo.size.width) * clip.duration)
                    })
            }
            .frame(height: 34)
            .accessibilityElement()
            .accessibilityLabel("Film")
            .accessibilityValue(Self.text(clip.position))
            .accessibilityAdjustableAction { clip.seek(clip.position + ($0 == .increment ? 1 : -1)) }
            Text("\(Self.text(clip.position)) / \(Self.text(clip.duration))")
                .font(.caption.monospacedDigit()).foregroundStyle(.white)
                .lineLimit(1).minimumScaleFactor(0.7)
                .frame(width: 84, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .frame(height: 50)
    }

    private var film: some View {
        let count = 8
        return HStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { i in
                let at = map.source(at: map.duration * (Double(i) + 0.5) / Double(count))
                let n = min(frames.count - 1, max(0, Int(at / max(length, 0.01) * Double(frames.count))))
                Color(white: 0.2)
                    .overlay { if frames.indices.contains(n) { Image(uiImage: frames[n]).resizable().scaledToFill() } }
                    .clipped()
            }
        }
    }

    static func text(_ s: Double) -> String {
        let t = Int(max(0, s.isFinite ? s : 0).rounded())
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
}

/// How the panels change the clip: `live` while a finger is still down (one undo step), then `done`.
struct ClipChange {
    let apply: (_ live: Bool, (inout ClipEdit) -> Void) -> Void
    let done: () -> Void
}

// MARK: Speed

struct SpeedPanel: View {
    let clip: ClipEdit
    /// Seconds kept of the camera's clip.
    let length: Double
    let change: ClipChange
    /// Point of the ramp the chips set.
    @State private var picked = 1
    @State private var held: Int?

    private var current: Double {
        guard let ramp = clip.ramp else { return clip.speed }
        return ramp[min(picked, ramp.count - 1)].speed
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                ForEach(ClipEdit.speeds, id: \.self) { speed in
                    let on = abs(current - speed) < 0.005
                    Button {
                        change.apply(false) { c in
                            if c.ramp == nil { c.speed = speed } else { c.movePoint(picked, at: c.ramp?[picked].at ?? 0, speed: speed) }
                        }
                    } label: {
                        Text(Self.text(speed))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(on ? Color.white : Color.primary)
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .background(on ? Color.accentColor : Color(.tertiarySystemFill), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Speed \(Self.text(speed))")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            graph
            HStack {
                Button {
                    picked = 1
                    change.apply(false) { $0.setRamp($0.ramp == nil) }
                } label: {
                    Label("Ramp", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(clip.ramp == nil ? Color.primary : Color.white)
                        .padding(.horizontal, 14).frame(height: 34)
                        .background(clip.ramp == nil ? Color(.tertiarySystemFill) : Color.accentColor, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Ramp")
                .accessibilityAddTraits(clip.ramp == nil ? [] : .isSelected)
                Spacer()
                let new = SpeedMap(start: 0, length: length, clip: clip).duration
                Text("\(VideoTools.timeText(length)) → \(VideoTools.timeText(new))")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .accessibilityLabel("Length \(VideoTools.timeText(length)) becomes \(VideoTools.timeText(new))")
            }
        }
        .padding(.horizontal, 12)
    }

    /// 0.25× at the bottom, 8× at the top, one line per step of two.
    private static func height(_ speed: Double) -> Double { 1 - (log2(speed) + 2) / 5 }

    private var graph: some View {
        GeometryReader { geo in
            let area = geo.size
            Canvas { context, size in
                for step in 1...4 {
                    let y = size.height * Double(step) / 5
                    var line = Path()
                    line.move(to: CGPoint(x: 0, y: y)); line.addLine(to: CGPoint(x: size.width, y: y))
                    // 1× is the dashed one.
                    context.stroke(line, with: .color(.gray.opacity(step == 3 ? 0.6 : 0.2)), style: StrokeStyle(lineWidth: 1, dash: step == 3 ? [4, 3] : []))
                }
                var path = Path()
                for i in 0...120 {
                    let at = Double(i) / 120
                    let p = CGPoint(x: at * size.width, y: Self.height(clip.speed(at: at)) * size.height)
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                context.stroke(path, with: .color(.accentColor), lineWidth: 2.5)
                for (i, point) in (clip.ramp ?? []).enumerated() {
                    let r = i == picked ? 9.0 : 7
                    let spot = Path(ellipseIn: CGRect(x: point.at * size.width - r, y: Self.height(point.speed) * size.height - r, width: 2 * r, height: 2 * r))
                    context.fill(spot, with: .color(i == picked ? .accentColor : .white))
                    context.stroke(spot, with: .color(i == picked ? .white : .accentColor), lineWidth: 2.5)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    guard let ramp = clip.ramp else { return }
                    let at = Double(min(1, max(0, g.location.x / max(1, area.width))))
                    if held == nil {
                        held = ramp.indices.min { (a: Int, b: Int) -> Bool in abs(ramp[a].at - at) < abs(ramp[b].at - at) }
                        picked = held ?? 1
                    }
                    guard let held, hypot(g.translation.width, g.translation.height) > 3 else { return }
                    let up = Double(min(1, max(0, 1 - g.location.y / max(1, area.height))))
                    change.apply(true) { $0.movePoint(held, at: at, speed: pow(2, up * 5 - 2)) }
                }
                .onEnded { _ in held = nil; change.done() })
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(height: 112)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel("Speed ramp")
        .accessibilityValue(clip.ramp.map { $0.map { Self.text($0.speed) }.joined(separator: ", ") } ?? Self.text(clip.speed))
    }

    static func text(_ speed: Double) -> String {
        speed == speed.rounded() ? "\(Int(speed))×" : String(format: speed * 10 == (speed * 10).rounded() ? "%.1f×" : "%.2f×", speed)
    }
}

// MARK: Crop

struct CropPanel: View {
    let clip: ClipEdit
    let size: CGSize
    let change: ClipChange

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 6) {
                ForEach(ClipEdit.Shape.allCases, id: \.self) { shape in
                    let on = clip.shape == shape
                    Button { change.apply(false) { $0.setShape(shape, width: size.width, height: size.height) } } label: {
                        VStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 2.5)
                                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: shape == .free ? [3, 2] : []))
                                .aspectRatio(shape.aspect ?? 1.25, contentMode: .fit)
                                .frame(width: 26, height: 24)
                            Text(shape.rawValue).font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(on ? Color.white : Color.primary)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .background(on ? Color.accentColor : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Shape \(shape.rawValue)")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            HStack(spacing: 8) {
                tool("Rotate", "rotate.right") { $0.turn(width: size.width, height: size.height) }
                tool("Mirror", "arrow.left.and.right.righttriangle.left.righttriangle.right") { $0.mirror() }
                tool("Reset", "arrow.counterclockwise") { $0.resetFraming() }
                    .disabled(clip.framing == ClipEdit().framing && clip.shape == .free)
            }
            HStack(spacing: 10) {
                Image(systemName: "level").foregroundStyle(.secondary).accessibilityHidden(true)
                Slider(value: Binding(get: { clip.straighten }, set: { v in change.apply(true) { $0.straighten = abs(v) < 0.4 ? 0 : (v * 10).rounded() / 10 } }),
                       in: -15...15) { if !$0 { change.done() } }
                    .accessibilityLabel("Straighten")
                Text(String(format: "%+.1f°", clip.straighten))
                    .font(.subheadline.weight(.semibold).monospacedDigit()).frame(width: 56, alignment: .trailing)
            }
        }
        .padding(.horizontal, 12)
    }

    private func tool(_ name: String, _ symbol: String, _ edit: @escaping (inout ClipEdit) -> Void) -> some View {
        Button { change.apply(false, edit) } label: {
            Label(name, systemImage: symbol).font(.subheadline.weight(.medium)).frame(maxWidth: .infinity, minHeight: 28)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel(name)
    }
}

/// The whole picture with the kept part bright: drag inside to move it, a corner to size it.
struct CropStage: View {
    let image: UIImage
    let box: CropBox
    /// Width to height in box units; nil = free.
    let aspect: Double?
    let change: ClipChange
    @State private var start: CropBox?

    var body: some View {
        GeometryReader { geo in
            let fit = AVMakeRect(aspectRatio: image.size, insideRect: CGRect(origin: .zero, size: geo.size).insetBy(dx: 18, dy: 14))
            let rect = CGRect(x: fit.minX + box.x * fit.width, y: fit.minY + box.y * fit.height, width: box.w * fit.width, height: box.h * fit.height)
            ZStack(alignment: .topLeading) {
                Image(uiImage: image).resizable().frame(width: fit.width, height: fit.height).offset(x: fit.minX, y: fit.minY)
                    .accessibilityHidden(true)
                Path { p in p.addRect(fit); p.addRect(rect) }.fill(.black.opacity(0.6), style: FillStyle(eoFill: true))
                Path { p in
                    for i in 1...2 {
                        let x = rect.minX + rect.width * Double(i) / 3, y = rect.minY + rect.height * Double(i) / 3
                        p.move(to: CGPoint(x: x, y: rect.minY)); p.addLine(to: CGPoint(x: x, y: rect.maxY))
                        p.move(to: CGPoint(x: rect.minX, y: y)); p.addLine(to: CGPoint(x: rect.maxX, y: y))
                    }
                }.stroke(.white.opacity(0.45), lineWidth: 0.5)
                Rectangle().strokeBorder(.white, lineWidth: 1.5).background(Color.white.opacity(0.001))
                    .frame(width: rect.width, height: rect.height).offset(x: rect.minX, y: rect.minY)
                    .gesture(drag(fit.size) { box, dx, dy in box.moved(dx, dy) })
                    .accessibilityElement()
                    .accessibilityLabel("Crop")
                    .accessibilityValue("\(Int((box.w * 100).rounded())) by \(Int((box.h * 100).rounded())) percent")
                ForEach(0..<4, id: \.self) { i in
                    let right = i % 2 == 1, bottom = i > 1
                    Corner()
                        .stroke(.white, lineWidth: 4)
                        .frame(width: 20, height: 20)
                        .rotationEffect(.degrees([0, 90, 270, 180][i]))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .position(x: right ? rect.maxX - 9 : rect.minX + 9, y: bottom ? rect.maxY - 9 : rect.minY + 9)
                        .gesture(drag(fit.size) { box, dx, dy in box.resized(right: right, bottom: bottom, dx, dy, aspect: aspect) })
                        .accessibilityHidden(true)
                }
            }
            .coordinateSpace(name: "crop")
        }
    }

    private func drag(_ size: CGSize, _ move: @escaping (CropBox, Double, Double) -> CropBox) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named("crop"))
            .onChanged { g in
                let from = start ?? box
                start = from
                let new = move(from, g.translation.width / max(1, size.width), g.translation.height / max(1, size.height))
                change.apply(true) { $0.crop = new }
            }
            .onEnded { _ in start = nil; change.done() }
    }

    private struct Corner: Shape {
        func path(in r: CGRect) -> Path {
            Path { p in
                p.move(to: CGPoint(x: r.minX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            }
        }
    }
}

// MARK: Sound

struct SoundPanel: View {
    let clip: ClipEdit
    let hasSound: Bool
    let map: SpeedMap
    /// Loudness over the untouched clip, `length` seconds.
    let levels: [Float]
    let length: Double
    let change: ClipChange
    let failed: (String) -> Void
    @State private var picking = false
    @State private var song: [Float] = []
    @State private var songLength = 0.0

    var body: some View {
        VStack(spacing: 10) {
            row("Clip", "video", hasSound ? clip.volume : 0) { v in { $0.volume = v } }
                .disabled(!hasSound).opacity(hasSound ? 1 : 0.4)
            row("Music", "music.note", clip.music == nil ? 0 : clip.musicVolume) { v in { $0.musicVolume = v } }
                .disabled(clip.music == nil).opacity(clip.music == nil ? 0.4 : 1)
            wave
            HStack(spacing: 8) {
                Button { picking = true } label: {
                    Label(clip.musicName ?? "Music", systemImage: clip.music == nil ? "plus" : "music.note")
                        .lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, minHeight: 26)
                }
                .accessibilityLabel(clip.music == nil ? "Add music" : "Change music")
                if clip.music != nil {
                    Button { change.apply(false) { $0.music = nil; $0.musicName = nil } } label: {
                        Image(systemName: "xmark").frame(minHeight: 26)
                    }
                    .accessibilityLabel("Remove music")
                }
                fade("Fade in", clip.fadeIn) { $0.fadeIn.toggle() }
                fade("Fade out", clip.fadeOut) { $0.fadeOut.toggle() }
            }
            .buttonStyle(.bordered)
            .font(.subheadline.weight(.medium))
        }
        .padding(.horizontal, 12)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.audio]) { result in
            guard case .success(let url) = result else { return }
            Task {
                do {
                    let file = try await ClipMusic.add(url)
                    let name = url.deletingPathExtension().lastPathComponent
                    change.apply(false) { $0.music = file; $0.musicName = name }
                } catch { failed(error.localizedDescription) }
            }
        }
        .task(id: clip.music) {
            song = []
            guard let url = ClipMusic.url(clip.music) else { return }
            songLength = (try? await AVURLAsset(url: url).load(.duration).seconds) ?? 0
            let new = await VideoTools.levels(url, count: 600)
            if !Task.isCancelled { song = new }
        }
    }

    private func row(_ name: String, _ symbol: String, _ value: Double, _ set: @escaping (Double) -> (inout ClipEdit) -> Void) -> some View {
        HStack(spacing: 10) {
            Label(name, systemImage: symbol).font(.subheadline.weight(.medium)).frame(width: 82, alignment: .leading)
            Slider(value: Binding(get: { value }, set: { v in change.apply(true, set((v * 100).rounded() / 100)) }), in: 0...1) { if !$0 { change.done() } }
                .accessibilityLabel("\(name) volume")
            Text("\(Int((value * 100).rounded()))").font(.subheadline.weight(.semibold).monospacedDigit()).frame(width: 34, alignment: .trailing)
        }
        .frame(height: 32)
    }

    private func fade(_ name: String, _ on: Bool, _ edit: @escaping (inout ClipEdit) -> Void) -> some View {
        Button { change.apply(false, edit) } label: { Text(name).lineLimit(1).fixedSize().frame(minHeight: 26) }
            .tint(on ? Color.accentColor : Color.secondary)
            .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// The finished sound: the clip above the middle, the music below it, as loud as they are set.
    private var wave: some View {
        Canvas { context, size in
            let bars = Int(size.width / 3)
            let total = max(map.duration, 0.01), edge = min(1.5, total / 3), middle = size.height / 2
            func level(_ values: [Float], _ share: Double) -> Double {
                values.isEmpty ? 0 : Double(values[min(values.count - 1, max(0, Int(share * Double(values.count))))])
            }
            for i in 0..<bars {
                let t = (Double(i) + 0.5) / Double(bars) * total
                var gain = 1.0
                if clip.fadeIn { gain = min(gain, t / edge) }
                if clip.fadeOut { gain = min(gain, (total - t) / edge) }
                let own = level(levels, map.source(at: t) / max(length, 0.01)) * clip.volume * gain
                let music = clip.music == nil || songLength <= 0 ? 0
                    : level(song, t.truncatingRemainder(dividingBy: songLength) / songLength) * clip.musicVolume * gain
                let x = Double(i) * 3
                let up = max(1, own * (middle - 2)), down = max(1, music * (middle - 2))
                context.fill(Path(CGRect(x: x, y: middle - up, width: 2, height: up)), with: .color(.green))
                context.fill(Path(CGRect(x: x, y: middle, width: 2, height: down)), with: .color(.accentColor))
            }
        }
        .frame(height: 52)
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityHidden(true)
    }
}
