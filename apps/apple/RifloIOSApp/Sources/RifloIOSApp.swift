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
    // read in body so a language change re-renders the tab labels
    @AppStorage(L10n.defaultsKey) private var appLanguage = "system"

    var body: some View {
        let _ = appLanguage
        TabView {
            Tab(L10n.s("Cihazlar"), systemImage: "rectangle.on.rectangle") {
                NavigationStack {
                    library
                }
            }
            Tab(L10n.s("Ayarlar"), systemImage: "gearshape") {
                NavigationStack {
                    ClientSettingsForm(directory: directory)
                        .navigationTitle(L10n.s("Ayarlar"))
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
        LibraryView(directory: directory) { active = $0 }
            .toolbarTitleDisplayMode(.inline)
    }
}
