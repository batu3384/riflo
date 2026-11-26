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
        }
    }
}

struct RootView: View {
    let directory: DeviceDirectory
    @State private var active: RemoteSession?
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            LibraryView(directory: directory) { active = $0 }
                .navigationTitle("Cihazlar")
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Ayarlar", systemImage: "gearshape") { showSettings = true }
                    }
                }
        }
        .fullScreenCover(item: $active) { session in
            SessionScreen(session: session) {
                session.disconnect()
                active = nil
            }
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                ClientSettingsForm(directory: directory)
                    .navigationTitle("Ayarlar")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Bitti") { showSettings = false }
                        }
                    }
            }
        }
        .task {
            directory.start()
            #if DEBUG
            DebugAutomation.run(directory: directory) { active = $0 }
            #endif
        }
    }
}
