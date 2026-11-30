import AppKit
import RifloKit
import SwiftUI

/// Bağlantı onayı ve gelen dosya soruları için yüzen panel. Pencere kapalıyken
/// bile görünür ve öne gelir; kullanıcı yanıt vermeden hiçbir şey kabul edilmez.
@MainActor
final class HostPrompts {
    private var panel: NSPanel?

    func show(host: HostService) {
        if panel == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 190),
                styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
                backing: .buffered, defer: false
            )
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.isMovableByWindowBackground = true
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.contentView = NSHostingView(rootView: PromptView(host: host) { [weak self] in self?.hide() })
            self.panel = panel
        }
        panel?.center()
        panel?.orderFrontRegardless()
        NSApp.requestUserAttention(.criticalRequest)
    }

    func hide() {
        panel?.orderOut(nil)
    }
}

private struct PromptView: View {
    let host: HostService
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let approval = host.pendingApproval {
                header("person.badge.shield.checkmark", title: L10n.s("Bağlantı isteği"),
                       detail: L10n.f("%@ bu Mac'i görmek ve kontrol etmek istiyor.", approval.deviceName))
                buttons(deny: L10n.s("Reddet"), allow: L10n.s("İzin Ver")) {
                    host.resolveApproval($0, requestId: approval.id)
                }
            } else if let file = host.pendingFile {
                header("arrow.down.doc", title: L10n.s("Gelen dosya"),
                       detail: L10n.f("\"%@\" (%@) İndirilenler klasörüne kaydedilsin mi?", file.name, ByteCountFormatter.string(fromByteCount: Int64(file.size), countStyle: .file)))
                buttons(deny: L10n.s("Reddet"), allow: L10n.s("Kaydet")) { host.resolveFile($0) }
            }
        }
        .padding(22)
        .frame(width: 400)
        .onChange(of: host.pendingApproval?.id) { if host.pendingApproval == nil && host.pendingFile == nil { onDone() } }
        .onChange(of: host.pendingFile?.id) { if host.pendingApproval == nil && host.pendingFile == nil { onDone() } }
    }

    private func header(_ symbol: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 28))
                .foregroundStyle(Riflo.accent)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func buttons(deny: String, allow: String, action: @escaping (Bool) -> Void) -> some View {
        HStack {
            Spacer()
            Button(deny) { action(false) }
                .buttonStyle(.glass)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("riflo-approval-deny")
            Button(allow) { action(true) }
                .buttonStyle(.glassProminent)
                .accessibilityIdentifier("riflo-approval-allow")
        }
    }
}
