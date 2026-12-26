import SwiftUI

enum AppTab: String {
    case dashboard, control, live, media, device
}

enum Route: Hashable {
    case section(String)
    case boxes
    case autoRamp
}

/// Shared navigation state so any screen can switch tab or push a section / the Boxes page.
@MainActor
@Observable
final class Navigator {
    var teamLink: String?
    var tab: AppTab = .dashboard
    var path: [Route] = []

    func show(_ route: Route) {
        tab = .control
        if path.last != route { path.append(route) }
    }
}

struct RootView: View {
    @Environment(BoxStore.self) private var store
    @AppStorage("place.tab") private var savedTab = AppTab.dashboard.rawValue
    @AppStorage("place.detail") private var savedDetail = ""
    @State private var nav = Navigator()
    @State private var rig = CameraRig()
    /// Only a stand-in: every camera screen injects its own camera's model.
    @State private var fallbackCamera = CameraModel()
    @State private var restored = false
    @Environment(\.scenePhase) private var scenePhase
    @Namespace private var zoom

    var body: some View {
        TabView(selection: tabBinding) {
            NavigationStack {
                DashboardView()
            }
            .tabItem { Label("Dashboard", systemImage: "gauge.with.dots.needle.67percent") }
            .tag(AppTab.dashboard)

            NavigationStack(path: $nav.path) {
                ControlRoot()
                    .navigationDestination(for: Route.self) { route in
                        switch route {
                        case .section(let id):
                            SectionDetailView(sectionID: id).zoomDestination(id: id, in: zoom)
                        case .boxes:
                            BoxesView()
                        case .autoRamp:
                            AutoRampAIView().zoomDestination(id: "autoRamp", in: zoom)
                        }
                    }
            }
            .tabItem { Label("Control", systemImage: "square.grid.2x2") }
            .tag(AppTab.control)

            NavigationStack {
                LiveTabRoot()
            }
            .tabItem { Label("Live View", systemImage: "camera.viewfinder") }
            .tag(AppTab.live)

            NavigationStack {
                MediaView()
            }
            .tabItem { Label("Media", systemImage: "photo.on.rectangle") }
            .tag(AppTab.media)

            NavigationStack {
                DeviceView()
            }
            .tabItem { Label("Device", systemImage: "info.circle") }
            .tag(AppTab.device)
        }
        .environment(nav)
        .environment(rig)
        .environment(fallbackCamera)
        .environment(\.zoomNamespace, zoom)
        .overlay(alignment: .bottom) { ToastView() }
        .onAppear(perform: restorePlace)
        .onAppear {
            rig.boxShoots = { [store] in
                store.boxes.keys.contains { box in ["TIMELAPSE", "TRAIL MODE", "MULTI BOX"].contains { store.rampRuns($0, box: box) } }
            }
            WorldClock.shared.refresh()
        }
        .onChange(of: rig.resumeKey(store), initial: true) { rig.resumeRamps(store) }
        // Any box, not only the one on screen. A lost link leaves its last state: the box shoots on.
        .onChange(of: timelapse, initial: true) { _, now in TimelapseLog.shared.liveRig = rig; TimelapseLog.shared.boxRuns(now.runs, shots: now.shots) }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await RunOriginals.shared.watch(rig)
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await rig.watch(CameraScanner.shared)
        }
        .onOpenURL { url in
            guard url.absoluteString.hasPrefix(TeamInvite.prefix) || url.absoluteString.hasPrefix(TeamInvite.web) else { return }
            nav.teamLink = url.absoluteString
            nav.tab = .device
        }
        .onChange(of: nav.path) { _, newPath in
            switch newPath.last {
            case .section(let id): savedDetail = id
            case .boxes: savedDetail = "_add"
            case .autoRamp: savedDetail = "_ramp"
            case nil: savedDetail = ""
            }
        }
        .onChange(of: nav.tab) { _, t in savedTab = t.rawValue }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                WorldClock.shared.refresh()
                rig.appBecameActive()
            case .background: rig.appEnteredBackground()
            default: break
            }
        }
    }

    private struct BoxTimelapse: Equatable {
        var runs = false
        var shots: Int?
    }

    private var timelapse: BoxTimelapse {
        let all = store.boxes.sorted { $0.key < $1.key }.compactMap { _, box in box.mode == "TIMELAPSE" ? box.timelapse : nil }
        let running = all.first { $0.flag("run") || $0.flag("pau") }
        return .init(runs: running != nil, shots: (running ?? all.first)?.int("n"))
    }

    /// Tapping Control while already on Control returns to the grid.
    private var tabBinding: Binding<AppTab> {
        Binding(get: { nav.tab }, set: { newTab in
            if newTab == nav.tab, newTab == .control { nav.path = [] }
            nav.tab = newTab
        })
    }

    private func restorePlace() {
        guard !restored else { return }
        restored = true
        nav.tab = nav.teamLink == nil ? (AppTab(rawValue: savedTab) ?? .dashboard) : .device
        if savedDetail == "_add" {
            nav.path = [.boxes]
        } else if savedDetail == "_ramp" {
            nav.path = [.autoRamp]
        } else if !savedDetail.isEmpty {
            nav.path = [.section(savedDetail)]
        }
    }
}

/// Before the first snapshot the Control tab shows how to connect; after that, the mode grid.
struct ControlRoot: View {
    @Environment(BoxStore.self) private var store

    var body: some View {
        if store.hub.hasSnapshot {
            HomeView()
        } else {
            ConnectView()
        }
    }
}

struct ToastView: View {
    @Environment(BoxStore.self) private var store

    var body: some View {
        ZStack {
            if let toast = store.toast {
                Text(toast.text)
                    .font(.subheadline.weight(.medium))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .foregroundStyle(.primary)
                    .floatingGlass(in: Capsule())
                    .padding(.horizontal, 24)
                    .id(toast.id)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .onAppear { UIAccessibility.post(notification: .announcement, argument: toast.text) }
            }
        }
        .padding(.bottom, 64)
        .animation(.snappy, value: store.toast)
        .allowsHitTesting(false)
    }
}
