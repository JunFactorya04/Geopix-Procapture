import SwiftUI

@main
struct GeopixProCaptureApp: App {
    @State private var store = BoxStore()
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
