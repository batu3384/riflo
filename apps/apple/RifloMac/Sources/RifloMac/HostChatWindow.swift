import RifloKit
import SwiftUI

/// store'u gözlemleyen sarmalayıcı — @Observable sayesinde yeni mesajda tazelenir.
private struct HostChatView: View {
    let store: HostService.ChatStore

    var body: some View {
        ChatPanel(
            messages: store.messages,
            onSend: { text in store.send?(text) },
            onAppearAction: { store.markRead() }
        )
    }
}

/// Host tarafı sohbet penceresi — menü çubuğundan açılan yüzen panel.
/// Uzak istemciyle aynı ChatPanel'i kullanır; veri HostService.ChatStore'dan gelir.
@MainActor
final class HostChatWindow {
    static let shared = HostChatWindow()
    private var panel: NSPanel?

    func show(store: HostService.ChatStore) {
        store.markRead()
        if let panel, panel.isVisible {
            panel.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return
        }
        let host = NSHostingController(rootView: HostChatView(store: store))
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 420),
            styleMask: [.titled, .closable, .resizable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = L10n.s("Sohbet")
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.contentViewController = host
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate()
        self.panel = panel
    }
}
