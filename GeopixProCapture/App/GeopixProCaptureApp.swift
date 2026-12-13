import SwiftUI

@main
struct GeopixProCaptureApp: App {
    @State private var store: BoxStore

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
