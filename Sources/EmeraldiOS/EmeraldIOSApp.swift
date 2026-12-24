import SwiftUI
import EmeraldCore
import EmeraldUI

@main
struct EmeraldIOSApp: App {
    @State private var appState = AppState()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            IOSRootView()
                .environment(appState)
                .environment(\.emeraldMetalShadersEnabled, appState.settings.enableMetalShaders)
                .tint(Color.emeraldAccent)
                .task {
                    appState.startBackgroundServices()
                    if appState.settings.syncConfig.isEnabled {
                        await appState.syncNow()
                    }
                }
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                appState.startBackgroundServices()
                if appState.settings.syncConfig.isEnabled {
                    Task {
                        await appState.syncNow()
                    }
                }
            case .background:
                appState.saveSettings()
            case .inactive:
                break
            @unknown default:
                break
            }
        }
    }
}
