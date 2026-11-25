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
        .defaultSize(width: 980, height: 620)

        WindowGroup(id: "session", for: String.self) { $peerId in
            if let peerId,
               let controller = appState.sessionControllers[peerId] {
                SessionView(controller: controller)
                    .environment(appState)
            } else {
                InvalidSessionWindowCloser()
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
    }
}

/// Ölü oturum state'iyle restore edilen pencereleri kapatır; uzak masaüstü oturumu
/// uygulama yeniden başlatıldığında sessizce açık kalmamalı.
private struct InvalidSessionWindowCloser: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .onAppear { dismiss() }
    }
}
