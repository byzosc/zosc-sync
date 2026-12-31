import SwiftUI

@main
struct OscSyncApp: App {
    @State private var remote: Remote
    @Environment(\.scenePhase) private var phase

    init() {
        SharedStore.adopt()
        #if DEBUG
        TestHooks.prepare()
        #endif
        let r = Remote()
        #if DEBUG
        if let s = Scenes.wanted { let (k, send, mood) = Scenes.make(s); r.pose(k, send, mood: mood) }
        #endif
        _remote = State(initialValue: r)
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if Scenes.wanted == "widgets" { WidgetGallery() } else { RootView().environment(remote) }
            #else
            RootView().environment(remote)
            #endif
        }
        .onChange(of: phase, initial: true) { _, p in
            switch p {
            case .active: remote.appear()
            case .background: remote.disappear()
            default: break // A call, the Control Center or the app switcher: stay connected
            }
        }
    }
}
