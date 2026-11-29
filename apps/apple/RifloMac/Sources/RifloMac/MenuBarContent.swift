import RifloKit
import SwiftUI

/// Menü çubuğu: uzaktan erişim durumu ve hızlı eylemler. Pencere kapalıyken
/// bu Mac'in kontrol edildiği her zaman buradan görünür.
struct MenuBarContent: View {
    @AppStorage(L10n.defaultsKey) private var appLanguage = "system"
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let _ = appLanguage
        Text(model.host.statusText)
        if model.host.activeSessions > 0 {
            Button("\(L10n.s("Tüm bağlantıları kes"))") { model.host.disconnectAll() }
        }
        if model.host.activeSessions > 0 {
            let unread = model.host.chat.unread
            Button(unread > 0 ? L10n.f("Sohbet… (%d yeni)", unread) : L10n.s("Sohbet…")) {
                HostChatWindow.shared.show(store: model.host.chat)
            }
        }
        Toggle(L10n.s("Uzaktan erişim"), isOn: Binding(get: { model.host.running }, set: { model.host.setEnabled($0) }))
        Button("\(L10n.s("Yeni cihaz ekle…"))") {
            model.host.setEnabled(true)
            model.host.beginPairing()
            showMain(thisMac: true)
        }
        Divider()
        let paired = model.directory.pairedDevices
        if !paired.isEmpty {
            Section(L10n.s("Bağlan")) {
                ForEach(paired.prefix(8)) { device in
                    Button {
                        if let session = model.directory.connect(device) {
                            openWindow(id: "session", value: session.id)
                            NSApp.activate()
                        }
                    } label: {
                        Label(device.displayName, systemImage: device.symbol)
                    }
                }
            }
            Divider()
        }
        Button("\(L10n.s("Riflo'yu aç"))") { showMain(thisMac: false) }
            .keyboardShortcut("o")
        Button("\(L10n.s("Çıkış"))") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private func showMain(thisMac: Bool) {
        openWindow(id: "main")
        NSApp.activate()
        if thisMac { NotificationCenter.default.post(name: .rifloShowThisMac, object: nil) }
    }
}
