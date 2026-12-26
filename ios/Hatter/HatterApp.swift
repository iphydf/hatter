import SwiftUI

@main
struct HatterApp: App {
    @UIApplicationDelegateAdaptor private var delegate: HatterAppDelegate
    @Environment(\.scenePhase) private var scenePhase
    /// Whether we sent Start since the last Stop. iOS has no event for it.
    @State private var started = false

    init() {
        HaskellBridge.initialize()
        HaskellBridge.onLifecycle(HaskellBridge.lifecycleCreate)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .onChange(of: scenePhase) { newPhase in
            switch newPhase {
            case .active:
                start()
                HaskellBridge.onLifecycle(HaskellBridge.lifecycleResume)
            case .inactive:
                start()
                HaskellBridge.onLifecycle(HaskellBridge.lifecyclePause)
            case .background:
                started = false
                HaskellBridge.onLifecycle(HaskellBridge.lifecycleStop)
            @unknown default:
                break
            }
        }
    }

    private func start() {
        if !started {
            started = true
            HaskellBridge.onLifecycle(HaskellBridge.lifecycleStart)
        }
    }
}
