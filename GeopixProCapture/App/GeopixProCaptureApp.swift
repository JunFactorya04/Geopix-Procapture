import SwiftUI

@main
struct GeopixProCaptureApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store: BoxStore
    @AppStorage(Appearance.storageKey) private var appearance: Appearance = .system

    init() {
        // Started here, not in onAppear: iOS may relaunch the app in the background for Bluetooth
        // state restoration, without showing any window.
        let store = BoxStore()
        store.start()
        _store = State(initialValue: store)
    }
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .preferredColorScheme(appearance.colorScheme)
                .onAppear { store.start() }
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .active: store.appBecameActive()
                    case .background: store.appEnteredBackground()
                    default: break
                    }
                }
        }
    }
}
