import SwiftUI

@main
struct RifloMacApp: App {
    @State private var appState = AppState()

    var body: some Scene {
        MenuBarExtra("Riflo", systemImage: appState.menuBarIcon) {
            DeviceCenterView()
                .environment(appState)
        }
        .menuBarExtraStyle(.window)

        WindowGroup(id: "session", for: String.self) { $peerId in
            if let peerId,
               let controller = appState.sessionControllers[peerId] {
                SessionView(controller: controller)
            }
        }
        .defaultSize(width: 1440, height: 900)
    }
}
