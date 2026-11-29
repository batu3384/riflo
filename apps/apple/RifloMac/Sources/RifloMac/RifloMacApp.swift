import AppKit
import RifloKit
import SwiftUI

@main
struct RifloMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()
    // kökte açıkça okunur: dil değişimi tüm sahne ağacını tepeden tazeler
    // (iOS tarafındaki RootView kalıbının macOS karşılığı)
    @AppStorage(L10n.defaultsKey) private var appLanguage = "system"

    var body: some Scene {
        let _ = appLanguage
        Window("Riflo", id: "main") {
            MainWindow(model: model)
                .frame(minWidth: 760, minHeight: 500)
                .tint(Riflo.accent)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1080, height: 700)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }

        WindowGroup(L10n.s("Oturum"), id: "session", for: String.self) { $peerId in
            SessionWindowHost(model: model, peerId: peerId)
                .tint(Riflo.accent)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .restorationBehavior(.disabled)

        MenuBarExtra {
            MenuBarContent(model: model)
        } label: {
            // menü çubuğu etiketi açılışta her zaman çizilir: pencere açılmasa da
            // (ör. oturum açılışında arka planda başlatma) servisler buradan başlar
            Image(systemName: model.host.menuBarSymbol)
                .task { model.start() }
        }

        Settings {
            ClientSettingsForm(directory: model.directory)
                .frame(width: 480, height: 520)
        }
    }
}

/// Uygulama durumu: cihaz dizini (bağlanan taraf) + bu Mac'in host servisi.
@Observable
@MainActor
final class AppModel {
    let directory = DeviceDirectory(deviceName: Host.current().localizedName ?? "Mac")
    let host = HostService()
    let prompts = HostPrompts()
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        directory.start()
        host.onPrompt = { [weak self] in
            guard let self else { return }
            self.prompts.show(host: self.host)
        }
        // kendi Mac'imiz listede görünmesin — uzaktan erişim sonradan açılsa da
        // (eskiden yalnızca açılışta bakılıyordu; kullanıcı kendine bağlanmaya çalışıyordu)
        // önceki açılışın kimliği de gizlenir: duyuru kaydı ağda bir süre kalabiliyor
        if let known = UserDefaults.standard.string(forKey: "riflo.ownHostId") { directory.hiddenPeerIds.insert(known) }
        host.onPeerId = { [weak self] id in
            guard let self, !id.isEmpty else { return }
            UserDefaults.standard.set(id, forKey: "riflo.ownHostId")
            self.directory.hiddenPeerIds.insert(id)
        }
        host.bootstrap()
        #if DEBUG
        DebugAutomation.run(model: self)
        #endif
    }
}

/// Pencere kapansa da uygulama menü çubuğunda yaşamaya devam eder — uzaktan erişim
/// bunun sayesinde kesintisizdir.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

private struct SessionWindowHost: View {
    let model: AppModel
    let peerId: String?
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        if let peerId, let session = model.directory.sessions[peerId] {
            SessionWindowView(session: session) {
                session.disconnect()
                dismissWindow(id: "session", value: peerId)
            }
            .onDisappear { session.disconnect() }
        } else {
            Color.clear.onAppear {
                if let peerId { dismissWindow(id: "session", value: peerId) }
            }
        }
    }
}
