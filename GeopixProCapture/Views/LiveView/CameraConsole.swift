import SwiftUI

/// What the central ring turns: focus by default, or the setting whose cell was tapped.
enum DialTarget: Hashable {
    case focus
    case setting(CameraModel.Setting)
    case peaking

    var title: String {
        switch self {
        case .focus: return "Focus"
        case .setting(let s): return s.rawValue
        case .peaking: return "Peaking"
        }
    }
}

/// One camera on one screen (no scrolling on a 6.1" iPhone): status line, live view, shutter row,
/// eight setting cells, one ring that turns whatever is selected, and the boxes assigned to it.
struct CameraConsole: View {
    @Environment(CameraRig.self) private var rig
    @Environment(BoxStore.self) private var store
    let slot: CameraSlot
    var onCameras: (() -> Void)? = nil
    @State private var dial: DialTarget = .focus
    @State private var touches = 0
    @State private var showAssist = false
    @State private var showBig = false

    var body: some View {
        let camera = slot.model
        ScrollView {
            VStack(spacing: 8) {
                ConsoleStatusLine(slot: slot)
                Viewfinder(badge: detectBadge(slot: slot, store: store),
                           onReconnect: slot.isOffline ? ({ rig.reconnect(slot) } as () -> Void) : nil)
                    .frame(maxHeight: 184)
                ShootRow()
                SettingCells(dial: $dial)
                CentralDial(target: $dial) { touches += 1 }
                BoxRow(slot: slot)
            }
            .padding(.horizontal)
            .padding(.bottom, 12)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(.systemGroupedBackground))
        .environment(camera)
        .navigationTitle(slot.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let onCameras {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: onCameras) { Label("Cameras", systemImage: "camera.on.rectangle") }
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { showBig = true } label: { Label("Full screen", systemImage: "arrow.up.left.and.arrow.down.right") }
                Menu {
                    Toggle(isOn: Binding(get: { camera.showHistogram }, set: { camera.showHistogram = $0 })) {
                        Label("Histogram", systemImage: "chart.bar")
                    }
                    Toggle(isOn: Binding(get: { camera.peaking }, set: { camera.peaking = $0 })) {
                        Label("Focus peaking", systemImage: "scope")
                    }
                    Toggle(isOn: Binding(get: { camera.zebra }, set: { camera.zebra = $0 })) {
                        Label("Zebra", systemImage: "line.diagonal")
                    }
                    Toggle(isOn: Binding(get: { camera.loupe }, set: { camera.loupe = $0 })) {
                        Label("Focus loupe", systemImage: "magnifyingglass.circle")
                    }
                    Button("Focus assist settings…", systemImage: "slider.horizontal.3") { showAssist = true }
                    if slot.isOffline {
                        Button("Reconnect", systemImage: "arrow.clockwise") { rig.reconnect(slot) }
                    }
                    Button("Copy connection log", systemImage: "doc.on.doc") { UIPasteboard.general.string = CameraLog.text() }
                    Button("Disconnect", systemImage: "xmark.circle", role: .destructive) { rig.remove(slot) }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
            }
        }
        .sheet(isPresented: $showAssist) {
            NavigationStack {
                ScrollView { FocusAssistCard().padding() }
                    .background(Color(.systemGroupedBackground))
                    .navigationTitle("Focus assist")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showAssist = false } } }
            }
            .environment(camera)
            .presentationDetents([.medium, .large])
        }
        .fullScreenCover(isPresented: $showBig) {
            BigMonitor(slot: slot).environment(camera)
        }
        .onChange(of: camera.cameraName) { _, _ in rig.cameraNameChanged(slot) }
        // The ring goes back to focus after 5 s without touching a setting.
        .task(id: "\(dial.title)-\(touches)") {
            guard dial != .focus else { return }
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { withAnimation(.snappy) { dial = .focus } }
        }
    }
}

/// "Box A · Detected" when a box assigned to this camera sees someone, else nil.
@MainActor
func detectBadge(slot: CameraSlot, store: BoxStore) -> String? {
    for label in slot.boxes {
        if let i = store.index(ofLabel: label), store.isOnline(i), store.state(i).detected { return "Box \(label) · Detected" }
    }
    return nil
}

/// fps, maker · IP, focus mode and the shot counter on one line (fixed widths so nothing jumps).
private struct ConsoleStatusLine: View {
    @Environment(CameraModel.self) private var camera
    let slot: CameraSlot

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Circle().fill(fpsColor).frame(width: 7, height: 7)
                Text(camera.isDemo ? "demo" : String(format: "%.1f fps", camera.fps))
                    .monospacedDigit()
            }
            .frame(width: 74, alignment: .leading)
            Text(slot.entry?.detail ?? "Built-in demo lens")
                .lineLimit(1)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(camera.focusMode.rawValue)
                .font(.caption2.weight(.bold))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Color(.tertiarySystemFill), in: Capsule())
            Text("\(camera.shots)")
                .monospacedDigit()
                .frame(minWidth: 28, alignment: .trailing)
                .accessibilityLabel("\(camera.shots) shots")
        }
        .font(.caption.weight(.semibold))
    }

    private var fpsColor: Color {
        if slot.isOffline { return .red }
        if camera.connection == .connecting { return .orange }
        return camera.isDemo || camera.fps >= 8 ? .green : .orange
    }
}

// MARK: - Shutter row

/// Last shot · zoom · half press (AF) · shoot.
struct ShootRow: View {
    @Environment(CameraModel.self) private var camera

    var body: some View {
        HStack(spacing: 8) {
            LastShotButton()
            ActionTile(symbol: "plus.magnifyingglass", title: camera.magnification > 1 ? "×\(Int(camera.magnification))" : "Zoom") {
                camera.magnification = camera.magnification >= 5 ? 1 : (camera.magnification >= 2 ? 5 : 2)
            }
            ActionTile(symbol: "scope", title: "Half press") { camera.autofocusOnce() }
            Button {
                camera.shoot()
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: "circle.inset.filled").font(.title3)
                    Text("Shoot").font(.caption.weight(.bold))
                }
                .frame(maxWidth: .infinity, minHeight: 46)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .sensoryFeedback(.impact(weight: .heavy), trigger: camera.shots)
            .accessibilityLabel("Take a photo")
        }
    }
}

private struct ActionTile: View {
    let symbol: String
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: symbol).font(.body.weight(.semibold))
                Text(title).font(.caption2.weight(.bold)).lineLimit(1).fixedSize()
            }
            .frame(maxWidth: .infinity, minHeight: 46)
        }
        .buttonStyle(.bordered)
        .tint(.primary)
    }
}

// MARK: - Setting cells

/// Eight cells, four across; tapping one hands the ring to it (tap again for focus).
struct SettingCells: View {
    @Environment(CameraModel.self) private var camera
    @Binding var dial: DialTarget

    private let targets: [DialTarget] = [.focus, .setting(.iso), .setting(.aperture), .setting(.shutter),
                                         .setting(.ev), .setting(.wb), .setting(.mode), .peaking]

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
            ForEach(targets, id: \.self) { t in
                let selected = dial == t
                Button {
                    withAnimation(.snappy) { dial = (selected || t == .focus) ? .focus : t }
                } label: {
                    VStack(spacing: 1) {
                        Text(t == .focus ? "Focus" : t.title)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)
                        Text(value(t))
                            .font(.subheadline.weight(.bold))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .foregroundStyle(t == .peaking && camera.peaking ? camera.peakingColor.color : Color.primary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background(selected ? Color.accentColor.opacity(0.18) : Color(.secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(t.title) \(value(t))")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private func value(_ t: DialTarget) -> String {
        switch t {
        case .focus: return camera.focusMode == .mf ? "MF \(camera.focusDistanceText)" : camera.focusMode.rawValue
        case .setting(let s): return camera.value(s)
        case .peaking: return camera.peaking ? camera.peakingColor.rawValue : "Off"
        }
    }
}

// MARK: - Central ring

/// The toothed ring: manual focus by default (steps, A/B marks, focus confirmation); after a cell is
/// tapped, the same ring steps through that setting's values.
struct CentralDial: View {
    @Environment(CameraModel.self) private var camera
    @Binding var target: DialTarget
    let onTouch: () -> Void
    @State private var accumulated = 0.0
    @State private var settingKick = 0.0

    /// Ring travel (focus units) per value step: about 21 pt of drag.
    private static let stepTravel = 0.035

    var body: some View {
        VStack(spacing: 6) {
            header
            if target == .focus {
                FocusRing(enabled: camera.focusMode == .mf, kick: camera.ringKick, height: 40) { delta in
                    camera.nudgeFocus(by: delta)
                }
                focusButtons
            } else {
                ValueStrip(options: options, index: index)
                FocusRing(enabled: true, kick: settingKick, nearLabel: "", farLabel: "", height: 34) { delta in
                    onTouch()
                    accumulated += delta
                    while accumulated >= Self.stepTravel { accumulated -= Self.stepTravel; move(1, roll: false) }
                    while accumulated <= -Self.stepTravel { accumulated += Self.stepTravel; move(-1, roll: false) }
                }
                settingButtons
            }
        }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.accentColor.opacity(0.6), lineWidth: 1.5))
        .onChange(of: target) { _, _ in accumulated = 0 }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 0) {
                Text(target == .focus ? "Focus · \(camera.focusMode.rawValue)" : target.title)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.accentColor)
                    .textCase(.uppercase)
                Text(target == .focus ? camera.focusDistanceText : current)
                    .font(.title3.weight(.bold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .frame(width: 110, alignment: .leading)
            Spacer(minLength: 0)
            if target == .focus {
                Picker("Focus mode", selection: Binding(get: { camera.focusMode }, set: { camera.setFocusMode($0) })) {
                    ForEach(CameraModel.FocusMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
                Image(systemName: camera.assist.inFocus ? "circle.fill" : "circle")
                    .foregroundStyle(camera.assist.inFocus ? Color.green : Color.secondary)
                    .accessibilityLabel(camera.assist.inFocus ? "In focus" : "Not in focus")
            } else {
                Button {
                    withAnimation(.snappy) { target = .focus }
                } label: {
                    Label("Focus", systemImage: "arrow.uturn.backward")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private var focusButtons: some View {
        HStack(spacing: 5) {
            ForEach(CameraModel.FocusStep.allCases, id: \.self) { step in
                Button {
                    camera.step(step)
                } label: {
                    Image(systemName: step.symbol)
                        .font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 30)
                }
                .buttonRepeatBehavior(.enabled)
                .buttonStyle(.bordered)
                .tint(.primary)
                .accessibilityLabel(step.label)
            }
            markButton("A")
            markButton("B")
        }
        .disabled(camera.focusMode != .mf)
        .sensoryFeedback(.selection, trigger: camera.focusPosition)
    }

    private func markButton(_ name: String) -> some View {
        let saved = camera.marks[name] != nil
        return Button {
            if saved { camera.recall(name) } else { camera.mark(name) }
        } label: {
            Text(name).font(.footnote.weight(.bold)).frame(maxWidth: .infinity, minHeight: 30)
        }
        .buttonStyle(.bordered)
        .tint(saved ? .purple : .secondary)
        .contextMenu {
            Button("Save current focus as \(name)", systemImage: "pin") { camera.mark(name) }
            if saved {
                Button("Clear \(name)", systemImage: "xmark", role: .destructive) { camera.marks[name] = nil }
            }
        }
        .accessibilityLabel(saved ? "Go to focus mark \(name)" : "Save focus mark \(name)")
    }

    private var settingButtons: some View {
        HStack(spacing: 6) {
            ForEach([-3, -1, 1, 3], id: \.self) { n in
                Button {
                    onTouch()
                    move(n, roll: true)
                } label: {
                    Image(systemName: n < 0 ? (n == -1 ? "chevron.left" : "chevron.left.2") : (n == 1 ? "chevron.right" : "chevron.right.2"))
                        .font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 30)
                }
                .buttonRepeatBehavior(.enabled)
                .buttonStyle(.bordered)
                .tint(.primary)
                .accessibilityLabel(n < 0 ? "Lower by \(-n)" : "Higher by \(n)")
            }
        }
        .sensoryFeedback(.selection, trigger: index)
    }

    // MARK: Values of the selected setting

    private var options: [String] {
        switch target {
        case .focus: return []
        case .setting(let s): return camera.options(s)
        case .peaking: return ["Off"] + CameraModel.PeakingColor.allCases.map(\.rawValue)
        }
    }

    private var index: Int {
        switch target {
        case .focus: return 0
        case .setting(let s): return camera.settings[s] ?? 0
        case .peaking:
            guard camera.peaking else { return 0 }
            return (CameraModel.PeakingColor.allCases.firstIndex(of: camera.peakingColor) ?? 0) + 1
        }
    }

    private var current: String { options.indices.contains(index) ? options[index] : "--" }

    private func move(_ n: Int, roll: Bool) {
        let new = min(max(index + n, 0), max(options.count - 1, 0))
        guard new != index else { return }
        if roll { settingKick += Double(n) * Self.stepTravel }
        switch target {
        case .focus:
            break
        case .setting(let s):
            camera.setSoon(s, index: new)
        case .peaking:
            if new == 0 {
                camera.peaking = false
            } else {
                camera.peaking = true
                camera.peakingColor = CameraModel.PeakingColor.allCases[new - 1]
            }
        }
    }
}

/// Neighbouring values above the ring, the current one large in the middle.
private struct ValueStrip: View {
    let options: [String]
    let index: Int

    var body: some View {
        HStack(spacing: 0) {
            ForEach(-2...2, id: \.self) { offset in
                let i = index + offset
                Text(options.indices.contains(i) ? options[i] : " ")
                    .font(offset == 0 ? .subheadline.weight(.heavy) : .caption)
                    .foregroundStyle(offset == 0 ? Color.primary : Color.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity)
            }
        }
        .animation(.snappy, value: index)
        .accessibilityHidden(true)
    }
}

// MARK: - Boxes

/// The boxes assigned to this camera share the row: one box takes the full width (with a sensor
/// trace), two or three split it. Unassigned boxes sit behind the + button; with none assigned the
/// row offers them as dashed tiles.
struct BoxRow: View {
    @Environment(CameraRig.self) private var rig
    @Environment(BoxStore.self) private var store
    let slot: CameraSlot
    @State private var detail: String?

    private var labels: [String] {
        let all = Set(["A", "B", "C"]).union(store.knownLabels).union(slot.boxes)
        return Array(all).sorted().prefix(4).map { $0 }
    }

    var body: some View {
        let assigned = slot.boxes.filter { labels.contains($0) }
        let free = labels.filter { !assigned.contains($0) }
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Boxes for this camera").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
                Spacer()
                Text(assigned.isEmpty ? "Tap to assign" : "Tap a box for details").font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                if assigned.isEmpty {
                    ForEach(free, id: \.self) { label in
                        Button { rig.toggle(box: label, on: slot) } label: { BoxTile(label: label, assigned: false) }
                            .buttonStyle(.plain)
                    }
                } else {
                    ForEach(assigned, id: \.self) { label in
                        Button { detail = label } label: { BoxTile(label: label, assigned: true, wide: assigned.count == 1) }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Remove from this camera", systemImage: "minus.circle") { rig.toggle(box: label, on: slot) }
                            }
                    }
                    if !free.isEmpty {
                        Menu {
                            ForEach(free, id: \.self) { label in
                                Button("Assign Box \(label)", systemImage: "plus.circle") { rig.toggle(box: label, on: slot) }
                            }
                        } label: {
                            Image(systemName: "plus")
                                .font(.headline)
                                .frame(width: 40)
                                .frame(maxHeight: .infinity)
                                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .accessibilityLabel("Assign another box")
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .animation(.snappy, value: slot.boxes)
        .sheet(item: Binding(get: { detail.map(BoxPick.init) }, set: { detail = $0?.label })) { pick in
            BoxDetailSheet(label: pick.label, slot: slot)
        }
    }
}

private struct BoxPick: Identifiable {
    let label: String
    var id: String { label }
}

/// One box's live sensor state: Detect (orange), Watching (green), Sensor off, Offline or Not linked.
/// `wide` (the only box of this camera) adds the mode, shots and a 30 s distance trace.
struct BoxTile: View {
    @Environment(BoxStore.self) private var store
    let label: String
    let assigned: Bool
    var wide = false

    var body: some View {
        let index = store.index(ofLabel: label)
        let online = index.map { store.isOnline($0) } ?? false
        let box = index.map { store.state($0) } ?? BoxState()
        let status = Self.status(found: index != nil, online: online, box: box)
        Group {
            if !assigned {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Box \(label)").font(.subheadline.weight(.bold))
                    Text("Not assigned").font(.caption2).foregroundStyle(.secondary)
                    Image(systemName: "plus").font(.title3).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 2)
                }
            } else if wide {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Box \(label)").font(.subheadline.weight(.bold))
                            Text(Self.modeTitle(box.mode)).font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(Color(.tertiarySystemFill), in: Capsule())
                        }
                        Text(status.text).font(.title3.weight(.heavy)).foregroundStyle(status.color)
                            .lineLimit(1).minimumScaleFactor(0.7)
                        Text(box.distance.map { String(format: "%.2f m · %d shots", $0, box.shots) } ?? "\(box.shots) shots")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .frame(width: 150, alignment: .leading)
                    if let index {
                        DistanceTrace(samples: store.sensorHistory[index] ?? [])
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Box \(label)").font(.subheadline.weight(.bold))
                        Spacer(minLength: 0)
                        Image(systemName: "checkmark.circle.fill").font(.caption).foregroundStyle(Color.accentColor)
                    }
                    Text(status.text).font(.subheadline.weight(.heavy)).foregroundStyle(status.color).lineLimit(1).minimumScaleFactor(0.7)
                    Text(box.distance.map { String(format: "%.2f m · ", $0) + Self.modeTitle(box.mode) } ?? Self.modeTitle(box.mode))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 72, alignment: .topLeading)
        .background(assigned ? Color(.secondarySystemGroupedBackground) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(assigned && status.detect ? Color.orange : Color(.separator),
                              style: StrokeStyle(lineWidth: assigned && status.detect ? 2.5 : 1, dash: assigned ? [] : [5, 4]))
        }
        .animation(.snappy, value: status.detect)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(assigned ? "Box \(label), \(status.text)" : "Box \(label), not assigned. Tap to assign.")
    }

    struct Status { let text: String; let color: Color; let detect: Bool }

    static func status(found: Bool, online: Bool, box: BoxState) -> Status {
        if !found { return Status(text: "Not linked", color: .secondary, detect: false) }
        if !online { return Status(text: "Offline", color: .secondary, detect: false) }
        if !box.sensorOn { return Status(text: "Sensor off", color: .secondary, detect: false) }
        if box.detected { return Status(text: "DETECT", color: .orange, detect: true) }
        return Status(text: "Watching", color: .green, detect: false)
    }

    static func modeTitle(_ mode: String) -> String { mode.capitalized }
}

/// Last 30 s of the box's distance; dots where it detected.
private struct DistanceTrace: View {
    let samples: [SensorSample]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            Canvas { ctx, size in
                let now = context.date
                let pts = samples.map { (t: $0.time.timeIntervalSince(now), d: $0.distance, hit: $0.detected) }.filter { $0.t >= -30 }
                guard pts.count > 1 else { return }
                let top = max(pts.map { $0.d }.max() ?? 1, 1) * 1.1
                func point(_ p: (t: Double, d: Double, hit: Bool)) -> CGPoint {
                    CGPoint(x: size.width * CGFloat((p.t + 30) / 30), y: size.height * CGFloat(1 - p.d / top))
                }
                var line = Path()
                line.move(to: point(pts[0]))
                for p in pts.dropFirst() { line.addLine(to: point(p)) }
                ctx.stroke(line, with: .color(.blue), lineWidth: 1.5)
                for p in pts where p.hit {
                    let c = point(p)
                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - 2, y: c.y - 2, width: 4, height: 4)), with: .color(.orange))
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 48)
        .accessibilityHidden(true)
    }
}

/// Sensor chart, Start/Stop and unassign for one box assigned to a camera.
private struct BoxDetailSheet: View {
    @Environment(CameraRig.self) private var rig
    @Environment(BoxStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let label: String
    let slot: CameraSlot

    var body: some View {
        let index = store.index(ofLabel: label)
        let box = index.map { store.state($0) } ?? BoxState()
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    BoxTile(label: label, assigned: true)
                    if let index {
                        SensorChart(detectCm: Self.detectCm(box), box: index)
                        HStack(spacing: 12) {
                            StartButton(disabled: box.running || !store.isOnline(index)) { store.act("start", box: index) }
                            TwoTapStopButton(disabled: !box.running || !store.isOnline(index)) { store.act("stop", box: index) }
                        }
                    } else {
                        Text("Box \(label) is not linked. Add it in Control › Boxes, or connect the phone to it.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Button("Remove Box \(label) from \(slot.title)", role: .destructive) {
                        rig.toggle(box: label, on: slot)
                        dismiss()
                    }
                    .padding(.top, 4)
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Box \(label)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    static func detectCm(_ box: BoxState) -> Double? {
        switch box.mode {
        case "AUTO SHOOT": return box.cfg["as.det"]
        case "TRAIL MODE": return box.cfg["tl.det"]
        case "MULTI BOX": return box.cfg["mb.det"]
        default: return nil
        }
    }
}

// MARK: - Full screen

/// The live picture as large as the phone allows (turn the phone for landscape), with the shutter.
private struct BigMonitor: View {
    @Environment(CameraModel.self) private var camera
    @Environment(BoxStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let slot: CameraSlot

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            VStack(spacing: 12) {
                Spacer(minLength: 0)
                Viewfinder(badge: detectBadge(slot: slot, store: store))
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    overlayToggle("Peaking", "scope", camera.peaking) { camera.peaking.toggle() }
                    overlayToggle("Histogram", "chart.bar", camera.showHistogram) { camera.showHistogram.toggle() }
                    overlayToggle("Zebra", "line.diagonal", camera.zebra) { camera.zebra.toggle() }
                    overlayToggle(camera.magnification > 1 ? "×\(Int(camera.magnification))" : "Zoom", "plus.magnifyingglass",
                                  camera.magnification > 1) {
                        camera.magnification = camera.magnification >= 5 ? 1 : (camera.magnification >= 2 ? 5 : 2)
                    }
                }
                HStack(spacing: 24) {
                    Button { camera.autofocusOnce() } label: { Label("Half press", systemImage: "scope") }
                        .buttonStyle(.bordered).tint(.white)
                    Button { camera.shoot() } label: {
                        Circle().fill(Color.white).frame(width: 64, height: 64)
                            .overlay(Circle().strokeBorder(Color.black.opacity(0.2), lineWidth: 3).padding(4))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Take a photo")
                    Text(String(format: "%.1f fps", camera.fps)).monospacedDigit().foregroundStyle(.white)
                        .frame(width: 80)
                }
                .padding(.bottom, 8)
            }
            .padding(.horizontal)
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.headline).padding(12)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .padding()
            .accessibilityLabel("Close")
        }
    }

    private func overlayToggle(_ title: String, _ symbol: String, _ on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: symbol)
                Text(title).font(.caption2.weight(.bold)).lineLimit(1).fixedSize()
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .tint(on ? .yellow : .white)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
