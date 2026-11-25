import SwiftUI

@main
struct RifloMacApp: App {
    @State private var appState = AppState()

    var body: some Scene {
        WindowGroup("Riflo", id: "main") {
            DeviceCenterView()
                .environment(appState)

        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 780, height: 520)

        WindowGroup(id: "session", for: String.self) { $peerId in
            if let peerId,
               let controller = appState.sessionControllers[peerId] {
                SessionView(controller: controller)
            }
        }
        .defaultSize(width: 1440, height: 900)
    }
}
