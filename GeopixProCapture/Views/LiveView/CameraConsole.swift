import SwiftUI

/// What the central ring turns: focus by default, or the setting whose cell was tapped.
enum DialTarget: Hashable {
    case focus
    case setting(CameraModel.Setting)
    case peaking
    /// Video: strength of the look on the live picture.
    case lutLevel
    /// Video: what the camera records.
    case movie(CameraModel.MovieSetting)

    var isVideoOnly: Bool {
        switch self {
        case .lutLevel, .movie: return true
        default: return false
        }
    }

    var title: String {
        switch self {
        case .focus: return "Focus"
        case .setting(let s): return s.rawValue
        case .peaking: return "Peaking"
        case .lutLevel: return "LUT level"
        case .movie(let s): return s.rawValue
        }
    }
}

/// One camera on one screen (no scrolling on a 6.1" iPhone): status line, live view, shutter row,
/// eight setting cells, one ring that turns whatever is selected, and the boxes assigned to it. Video
/// has a LUT strip under the picture and the camera's recording format in place of the boxes.
struct CameraConsole: View {
    @Environment(CameraRig.self) private var rig
    @Environment(BoxStore.self) private var store
    let slot: CameraSlot
    var onCameras: (() -> Void)? = nil
    @State private var dial: DialTarget = .focus
    @State private var touches = 0
    @State private var showAssist = false
    // `-demoStars YES` opens Star Focus straight away (screenshots).
    @State private var showStars = UserDefaults.standard.bool(forKey: "demoStars")
    // `-demoFullScreen YES` opens the landscape monitor straight away (screenshots).
    @State private var showBig = UserDefaults.standard.bool(forKey: "demoFullScreen")

    /// Below this height (iPhone SE) the console scrolls instead of shrinking the picture further.
    static let minimumHeight: CGFloat = 600

    var body: some View {
        let camera = slot.model
        // Everything fits one screen: the live picture takes whatever height is left. Only a very
        // short screen (iPhone SE) scrolls, with the picture at its smallest useful size.
        GeometryReader { geo in
            let height = max(geo.size.height, Self.minimumHeight)
            ScrollView {
                VStack(spacing: 6) {
                    ConsoleStatusLine(slot: slot)
                    Viewfinder(badge: camera.captureMode == .video ? nil : detectBadge(slot: slot, store: store),
                               onReconnect: slot.isOffline ? ({ rig.reconnect(slot) } as () -> Void) : nil,
                               fill: true)
                        .frame(maxHeight: .infinity)
                    if camera.captureMode == .video { LUTStrip() }
                    HStack(spacing: 5) {
                        SettingCells(dial: $dial).frame(maxWidth: .infinity)
                        ShootKey()
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .disabled(camera.isOffline)
                    .opacity(camera.isOffline ? 0.5 : 1)
                    CentralDial(target: $dial) { touches += 1 }
                        .disabled(camera.isOffline)
                        .opacity(camera.isOffline ? 0.5 : 1)
                    if camera.captureMode == .video {
                        MovieRow(dial: $dial)
                            .disabled(camera.isOffline)
                            .opacity(camera.isOffline ? 0.5 : 1)
                    } else {
                        BoxRow(slot: slot)
                    }
                }
                .padding(.horizontal)
                .padding(.top, 4)
                .padding(.bottom, 6)
                .frame(height: height)
            }
            .scrollDisabled(geo.size.height >= Self.minimumHeight)
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color(.systemGroupedBackground))
        .environment(camera)
        .navigationTitle(slot.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 6) {
                    CameraPicture(name: slot.reportedName, brand: slot.entry?.brand, height: 20)
                    Text(slot.title).font(.headline).lineLimit(1)
                }
                .accessibilityElement(children: .combine)
            }
            if let onCameras {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: onCameras) { Label("Cameras", systemImage: "camera.on.rectangle") }
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { showBig = true } label: { Label("Full screen", systemImage: "arrow.up.left.and.arrow.down.right") }
                Menu {
                    Button("Star Focus", systemImage: "sparkles") { showStars = true }
                        .disabled(camera.connection != .connected || camera.captureMode == .video)
                    Divider()
                    Toggle(isOn: Binding(get: { camera.showHistogram }, set: { camera.showHistogram = $0 })) {
                        Label("Histogram", systemImage: "chart.bar")
                    }
                    Toggle(isOn: Binding(get: { camera.peaking }, set: { camera.peaking = $0 })) {
                        Label("Focus peaking", systemImage: "scope")
                    }
                    Toggle(isOn: Binding(get: { camera.grid }, set: { camera.grid = $0 })) {
                        Label("Grid lines", systemImage: "grid")
                    }
                    Toggle(isOn: Binding(get: { camera.zebra }, set: { camera.zebra = $0 })) {
                        Label("Zebra", systemImage: "line.diagonal")
                    }
                    Toggle(isOn: Binding(get: { camera.loupe }, set: { camera.loupe = $0 })) {
                        Label("Focus loupe", systemImage: "magnifyingglass.circle")
                    }
                    Picker(selection: Binding(get: { camera.ringFeel }, set: { camera.ringFeel = $0 })) {
                        ForEach(FocusRingFeel.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    } label: {
                        Label("Focus ring", systemImage: "dial.medium")
                    }
                    .pickerStyle(.menu)
                    if let smooth = camera.smoothLiveView {
                        Picker(selection: Binding(get: { smooth }, set: { camera.setSmoothLiveView($0) })) {
                            Text("Smoother (small picture)").tag(true)
                            Text("Sharper (large picture)").tag(false)
                        } label: {
                            Label("Live view", systemImage: "speedometer")
                        }
                        .pickerStyle(.menu)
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
        .fullScreenCover(isPresented: $showStars) {
            StarFocusView(camera: camera, blocked: rig.ramp.isOn && rig.ramp.camera === camera)
        }
        .fullScreenCover(isPresented: $showBig) {
            LandscapeMonitor(slots: [slot])
        }
        .onAppear {
            // `-demoVideo YES`: video mode, recording; STBY: not recording; FORMAT: the ring on Quality (screenshots).
            if let demo = UserDefaults.standard.string(forKey: "demoVideo"), camera.captureMode == .photo {
                camera.setCaptureMode(.video)
                if demo == "YES" { camera.toggleRecording() }
                if demo == "FORMAT" { dial = .movie(.quality) }
            }
        }
        .onChange(of: camera.captureMode) { _, mode in
            if (mode == .video && dial == .setting(.drive)) || (mode == .photo && dial.isVideoOnly) { dial = .focus }
        }
        .onChange(of: camera.cameraName) { _, _ in rig.cameraNameChanged(slot) }
        // The ring goes back to focus after 5 s without touching a setting.
        .task(id: "\(dial.title)-\(touches)") {
            guard dial != .focus else { return }
            // UI tests on a slow simulator need longer than 5 s between two taps.
            try? await Task.sleep(for: .seconds(DemoMode.launched ? 60 : 5))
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
                Text(camera.statusText)
                    .monospacedDigit()
            }
            .frame(width: 74, alignment: .leading)
            Spacer(minLength: 4)
            Picker("Capture", selection: Binding(get: { camera.captureMode }, set: { camera.setCaptureMode($0) })) {
                Text("Photo").tag(CameraModel.CaptureMode.photo)
                Text("Video").tag(CameraModel.CaptureMode.video)
            }
            .pickerStyle(.segmented)
            .frame(width: 150)
            .controlSize(.small)
            Spacer(minLength: 4)
            // Last shot: tap to review (the shot count is on the picture).
            LastShotButton(size: 32)
                .frame(width: 74, alignment: .trailing)
        }
        .font(.caption.weight(.semibold))
    }

    private var fpsColor: Color { camera.statusColor(offline: slot.isOffline) }
}

// MARK: - Shutter row

/// mm:ss since recording started (fixed width digits).
struct RecordTimer: View {
    @Environment(CameraModel.self) private var camera

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let seconds = Int(context.date.timeIntervalSince(camera.recordStart ?? context.date))
            Text(String(format: "%02d:%02d", seconds / 60, seconds % 60)).monospacedDigit()
        }
    }
}

/// Shoot (photo) or REC (video) as a tall key at the end of the setting cells.
struct ShootKey: View {
    @Environment(CameraModel.self) private var camera

    var body: some View {
        Button {
            if camera.captureMode == .video { camera.toggleRecording() } else { camera.shoot() }
        } label: {
            VStack(spacing: 4) {
                if camera.captureMode == .video {
                    Image(systemName: camera.recording ? "stop.fill" : "record.circle").font(.title2)
                    if camera.recording { RecordTimer().font(.caption.weight(.bold)) } else { Text("REC").font(.caption.weight(.bold)) }
                } else {
                    Image(systemName: "circle.inset.filled").font(.title2)
                    Text("Shoot").font(.caption.weight(.bold))
                }
            }
            .foregroundStyle(.white)
            .frame(width: 72)
            .frame(maxHeight: .infinity)
            .background(camera.recording ? Color(.darkGray) : Color.red, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.impact(weight: .heavy), trigger: camera.shots)
        .sensoryFeedback(.impact(weight: .heavy), trigger: camera.recording)
        .accessibilityLabel(camera.captureMode == .video ? (camera.recording ? "Stop recording" : "Start recording") : "Take a photo")
    }
}

// MARK: - Setting cells

/// Eight cells, four across; tapping one hands the ring to it (tap again for focus). The exposure
/// mode is not here: it is set on the camera's dial and cannot be changed remotely.
struct SettingCells: View {
    @Environment(CameraModel.self) private var camera
    @Binding var dial: DialTarget

    private var targets: [DialTarget] {
        [.setting(.iso), .setting(.aperture), .setting(.shutter), .setting(.ev),
         .setting(.wb), .focus, .peaking, camera.captureMode == .video ? .lutLevel : .setting(.drive)]
    }

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 4), spacing: 5) {
            ForEach(targets, id: \.self) { t in
                let selected = dial == t
                Button {
                    guard t != .lutLevel || camera.lut.look != nil else { return }
                    withAnimation(.snappy) { dial = (selected || t == .focus) ? .focus : t }
                } label: {
                    VStack(spacing: 1) {
                        Text(t == .focus ? "Focus" : t.title)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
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
        case .lutLevel: return camera.lut.look == nil ? "--" : "\(camera.lut.level)%"
        case .movie(let s): return camera.movieValues[s] ?? "--"
        }
    }
}

// MARK: - Central ring

/// The toothed ring: manual focus by default (fine/coarse steps, focus confirmation); after a cell is
/// tapped, the same ring steps through that setting's values, one value per tooth. Drag right = higher.
/// Zoom −/+ of the live picture sits under the ring in both cases.
struct CentralDial: View {
    @Environment(CameraModel.self) private var camera
    @Binding var target: DialTarget
    let onTouch: () -> Void
    @State private var accumulated = 0.0
    @State private var settingKick = 0.0

    /// Ring travel (focus units) per value step: exactly one tooth passing the needle.
    /// (FocusRing.toothTravel / FocusRing.fullRange = 27 pt of 600 pt.)
    private static let stepTravel = 27.0 / 600.0

    var body: some View {
        VStack(spacing: 6) {
            header
            if target == .focus {
                FocusRing(enabled: camera.focusMode == .mf, kick: camera.ringKick, height: 40, feel: camera.ringFeel,
                          onEnd: { camera.endFocusNudge() }) { delta in
                    camera.nudgeFocus(by: delta)
                }
                focusButtons
            } else {
                ValueStrip(options: options, index: index, neighbours: target.isVideoOnly && target != .lutLevel ? 1 : 2)
                FocusRing(enabled: true, kick: settingKick, nearLabel: "", farLabel: "", height: 34,
                          detents: true, onEnd: { accumulated = 0 }) { delta in
                    onTouch()
                    accumulated += delta
                    // Round to the nearest tooth: the ring snaps to the same tooth when let go.
                    while accumulated >= Self.stepTravel / 2 { accumulated -= Self.stepTravel; move(1, roll: false) }
                    while accumulated <= -Self.stepTravel / 2 { accumulated += Self.stepTravel; move(-1, roll: false) }
                }
                settingButtons
            }
        }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.accentColor.opacity(0.6), lineWidth: 1.5))
        .onChange(of: target) { _, _ in accumulated = 0 }
        .sensoryFeedback(.selection, trigger: index)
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
            .frame(width: target.isVideoOnly ? 200 : 110, alignment: .leading)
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
                .disabled(camera.focusMode != .mf)
            }
            ZoomButtons()
        }
        .sensoryFeedback(.selection, trigger: camera.focusPosition)
    }

    private var settingButtons: some View {
        HStack(spacing: 5) {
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
            ZoomButtons()
        }
    }

    // MARK: Values of the selected setting

    private var options: [String] {
        switch target {
        case .focus: return []
        case .lutLevel: return LiveLUT.levels.map { "\($0)%" }
        case .movie(let s): return camera.movieOptions[s] ?? []
        case .setting(let s): return camera.options(s)
        case .peaking: return ["Off"] + CameraModel.PeakingColor.allCases.map(\.rawValue)
        }
    }

    private var index: Int {
        switch target {
        case .focus: return 0
        case .lutLevel: return LiveLUT.levels.firstIndex { $0 >= camera.lut.level } ?? 0
        case .movie(let s): return camera.movieValues[s].flatMap { options.firstIndex(of: $0) } ?? 0
        case .setting(let s): return camera.settings[s] ?? 0
        case .peaking:
            guard camera.peaking else { return 0 }
            return (CameraModel.PeakingColor.allCases.firstIndex(of: camera.peakingColor) ?? 0) + 1
        }
    }

    private var current: String {
        if case .setting(let s) = target { return camera.value(s) }
        return options.indices.contains(index) ? options[index] : "--"
    }

    private func move(_ n: Int, roll: Bool) {
        let new = min(max(index + n, 0), max(options.count - 1, 0))
        guard new != index else { return }
        if roll { settingKick += Double(new - index) * Self.stepTravel }
        switch target {
        case .focus:
            break
        case .lutLevel:
            camera.lut.setLevel(LiveLUT.levels[new])
        case .movie(let s):
            camera.setMovieSoon(s, value: options[new])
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

/// Zoom −/+ of the live picture (1×, 2×, 5×, 10×); the level shows on the picture.
struct ZoomButtons: View {
    @Environment(CameraModel.self) private var camera
    var tint: Color = .primary
    var height: CGFloat = 30

    var body: some View {
        Button { camera.zoom(-1) } label: {
            Image(systemName: "minus.magnifyingglass").font(.footnote.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: height)
        }
        .buttonStyle(.bordered)
        .tint(camera.magnification > 1 ? .accentColor : tint)
        .disabled(camera.magnification <= 1)
        .accessibilityLabel("Zoom out")
        Button { camera.zoom(1) } label: {
            Image(systemName: "plus.magnifyingglass").font(.footnote.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: height)
        }
        .buttonStyle(.bordered)
        .tint(camera.magnification > 1 ? .accentColor : tint)
        .disabled(camera.magnification >= (CameraModel.zoomLevels.last ?? 10))
        .accessibilityLabel("Zoom in, now \(Int(camera.magnification)) times")
    }
}

/// Neighbouring values above the ring, the current one large in the middle.
private struct ValueStrip: View {
    let options: [String]
    let index: Int
    /// Values shown on each side (long names get one).
    var neighbours = 2

    var body: some View {
        HStack(spacing: neighbours == 1 ? 8 : 0) {
            ForEach(Array(-neighbours...neighbours), id: \.self) { offset in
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
    // `-demoBoxSheet A` opens that box's sheet (screenshots).
    @State private var detail: String? = UserDefaults.standard.string(forKey: "demoBoxSheet")

    private var labels: [String] {
        let all = Set(["A", "B", "C"]).union(store.knownLabels).union(slot.boxes)
        return Array(all).sorted().prefix(4).map { $0 }
    }

    var body: some View {
        let assigned = slot.boxes.filter { labels.contains($0) }
        let free = labels.filter { !assigned.contains($0) }
        VStack(alignment: .leading, spacing: 4) {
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
                    Label("Tap to assign", systemImage: "plus").font(.caption2).foregroundStyle(.secondary)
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
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(status.text).font(.headline.weight(.heavy)).foregroundStyle(status.color)
                                .lineLimit(1).minimumScaleFactor(0.7)
                            Text("\(box.shots) shots")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(width: 160, alignment: .leading)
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
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .topLeading)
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
        .frame(maxWidth: .infinity, minHeight: 40)
        .accessibilityHidden(true)
    }
}

/// A box mode that can be started from Live View.
enum LiveBoxMode: String, CaseIterable, Identifiable {
    case autoShoot = "Auto Shoot", trail = "Trail", timelapse = "Timelapse"
    var id: String { rawValue }
    /// `open` launch number and the mode name the box reports.
    var launch: Int { switch self { case .autoShoot: 0; case .trail: 8; case .timelapse: 2 } }
    var boxMode: String { switch self { case .autoShoot: "AUTO SHOOT"; case .trail: "TRAIL MODE"; case .timelapse: "TIMELAPSE" } }

    init?(boxMode: String) {
        guard let m = Self.allCases.first(where: { $0.boxMode == boxMode }) else { return nil }
        self = m
    }
}

/// Sensor chart and one-tap Start for one box assigned to a camera: Auto Shoot is chosen by default,
/// and Start switches the box to the chosen mode itself (no need to open it in Control first).
private struct BoxDetailSheet: View {
    @Environment(CameraRig.self) private var rig
    @Environment(BoxStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let label: String
    let slot: CameraSlot
    @State private var mode: LiveBoxMode = .autoShoot
    @State private var starting = false

    var body: some View {
        let index = store.index(ofLabel: label)
        let box = index.map { store.state($0) } ?? BoxState()
        let online = index.map { store.isOnline($0) } ?? false
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    BoxTile(label: label, assigned: true)
                    if let index {
                        Picker("Mode", selection: $mode) {
                            ForEach(LiveBoxMode.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .disabled(box.running || starting)
                        if box.running {
                            HStack(alignment: .firstTextBaseline) {
                                Text("\(box.shots)").font(.system(size: 34, weight: .bold).monospacedDigit())
                                    .contentTransition(.numericText())
                                Text("shots").foregroundStyle(.secondary)
                                Spacer()
                                Label("Running", systemImage: "circle.fill").font(.caption.weight(.bold)).foregroundStyle(.green)
                            }
                        }
                        SensorChart(detectCm: Self.detectCm(box), box: index)
                        if box.running {
                            TwoTapStopButton(disabled: !online) { store.act("stop", box: index) }
                        } else {
                            StartButton(title: starting ? "Starting…" : "Start \(mode.rawValue)", disabled: !online || starting) {
                                start(index)
                            }
                        }
                        if box.mode != mode.boxMode && !box.running {
                            Text("The box is in \(BoxTile.modeTitle(box.mode)). Start switches it to \(mode.rawValue) first.")
                                .font(.footnote).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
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
        .onAppear {
            if let index, let current = LiveBoxMode(boxMode: store.state(index).mode) { mode = current }
        }
    }

    /// Opens the chosen mode on the box if needed, waits for it (up to 4 s), then starts it.
    private func start(_ index: Int) {
        let target = mode
        starting = true
        Task {
            if store.state(index).mode != target.boxMode {
                store.open(launch: target.launch, box: index)
                for _ in 0..<20 where store.state(index).mode != target.boxMode {
                    try? await Task.sleep(for: .milliseconds(200))
                }
                try? await Task.sleep(for: .milliseconds(300))
            }
            store.act("start", box: index)
            starting = false
        }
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
