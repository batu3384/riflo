import RifloKit
import SwiftUI
import UIKit

@main
struct RifloIOSApp: App {
    @State private var directory = DeviceDirectory(deviceName: UIDevice.current.name)

    var body: some Scene {
        WindowGroup {
            RootView(directory: directory)
                .tint(Riflo.accent)
                .preferredColorScheme(.dark)
        }
    }
}

struct RootView: View {
    let directory: DeviceDirectory
    @State private var active: RemoteSession?
    @State private var query = ""

    var body: some View {
        TabView {
            Tab("Cihazlar", systemImage: "rectangle.on.rectangle") {
                NavigationStack {
                    library
                }
            }
            Tab("Ayarlar", systemImage: "gearshape") {
                NavigationStack {
                    ClientSettingsForm(directory: directory)
                        .navigationTitle("Ayarlar")
                }
            }
            Tab(role: .search) {
                NavigationStack {
                    library.searchable(text: $query, prompt: "Cihaz ara")
                }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .fullScreenCover(item: $active) { session in
            SessionScreen(session: session) {
                session.disconnect()
                active = nil
            }
        }
        .task {
            directory.start()
            #if DEBUG
            DebugAutomation.run(directory: directory) { active = $0 }
            #endif
        }
    }

    private var library: some View {
        LibraryView(directory: directory, query: $query) { active = $0 }
            .toolbarTitleDisplayMode(.inline)
    }
}
