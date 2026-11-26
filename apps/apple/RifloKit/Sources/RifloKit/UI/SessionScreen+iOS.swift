#if os(iOS)
import RifloCore
import RifloMedia
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// iPhone/iPad oturumu: görüntü ekranın tamamında. Kontroller köşedeki küçük
/// tutamaktan açılır; klavye açıkken tuş çubuğu (Esc, Tab, ⌃⌥⌘⇧, oklar) üstünde durur.
public struct SessionScreen: View {
    @Bindable var session: RemoteSession
    let onClose: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var controlsOpen = true
    @AppStorage("riflo.controlsHintShown") private var controlsHintShown = false
    @State private var chatOpen = false
    @State private var keyboard = false
    @State private var keyboardHeight: CGFloat = 0
    @State private var importing = false
    @State private var typing = false
    @State private var zoomReset = 0
    @Bindable private var preferences = Preferences.shared
    @State private var hint: String?

    public init(session: RemoteSession, onClose: @escaping () -> Void) {
        self.session = session
        self.onClose = onClose
    }

    public var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            RemoteCanvas(session: session, keyboardVisible: keyboard, zoomResetToken: zoomReset, directTouch: preferences.directTouch)
                .ignoresSafeArea()
                .accessibilityIdentifier("riflo-session-surface")
            RemoteCursorOverlay(session: session)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            SessionStatusOverlay(session: session, onClose: onClose)
        }
        .padding(.bottom, keyboard ? keyboardHeight : 0)
        .animation(.snappy(duration: 0.25), value: keyboardHeight)
        .overlay(alignment: .topTrailing) {
            if session.state == .connected { controls.padding(10) }
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 10) {
                if let hint {
                    Text(hint)
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .glassEffect(.regular, in: .capsule)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                        .task(id: hint) {
                            try? await Task.sleep(for: .seconds(2))
                            withAnimation { self.hint = nil }
                        }
                }
                TransferToast(session: session)
                if keyboard { KeyBar(session: session) }
            }
            .padding(.bottom, 8)
        }
        .animation(.snappy, value: controlsOpen)
        .animation(.snappy, value: session.transferText)
        .persistentSystemOverlays(.hidden)
        .statusBarHidden()
        .fileOfferAlert(session)
        .sheet(isPresented: $typing) { TypeTextSheet(session: session) }
        .sheet(isPresented: $chatOpen) {
            NavigationStack {
                ChatPanel(messages: session.chatMessages.map { ChatMessageItem(text: $0.text, fromMe: $0.fromMe) }, onSend: { session.sendChat($0) }, onAppearAction: { session.markChatRead() })
                    .navigationTitle("Sohbet")
                    #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                    #endif
            }
            .presentationDetents([.medium, .large])
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            let screen = UIScreen.main.bounds
            // klavye ekran dışına kaydıysa yükseklik sıfır
            let visible = max(0, screen.maxY - frame.minY)
            keyboardHeight = visible > 0 ? visible - 12 : 0
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result { session.sendFile(url: url) }
        }
        .onAppear {
            if !controlsHintShown {
                controlsHintShown = true
                hint = "Tutamaç: kontrolleri açıp kapatır"
            }
        }
        .task(id: controlsOpen) {
            // açık kontroller görüntüyü kapatmasın: birkaç saniye sonra tutamağa döner
            guard controlsOpen else { return }
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { controlsOpen = false }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                session.syncClipboardToHost()
                session.setVideoPaused(false)
            } else if phase == .background {
                // arka planda Metal çizimi uygulamayı öldürür — ses ve bağlantı canlı kalır
                session.setVideoPaused(true)
            }
        }
    }

    @ViewBuilder
    private var controls: some View {
        GlassEffectContainer(spacing: 8) {
            if controlsOpen {
                VStack(alignment: .trailing, spacing: 8) {
                    HStack(spacing: 8) {
                        SessionStatsLabel(session: session)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .glassEffect(.regular, in: .capsule)
                        if session.receivingAudio {
                            Image(systemName: session.audioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.caption)
                                .padding(9)
                                .glassEffect(.regular, in: .circle)
                                .accessibilityIdentifier("riflo-audio-active")
                        }
                        round("chevron.up", label: "Kontrolleri gizle", hint: "Kontrolleri gizler; geri getirmek için ekranın sağ üst köşesine dokunun") { controlsOpen = false }
                    }
                    HStack(spacing: 8) {
                        round("keyboard", label: keyboard ? "Klavyeyi gizle" : "Klavyeyi göster", active: keyboard, hint: "Yazılım klavyesini açar; yazdıklarınız uzak bilgisayara gider") { keyboard.toggle() }
                            .accessibilityIdentifier("riflo-keyboard-toggle")
                        round("arrow.up.doc", label: "Dosya gönder", hint: "Bu cihazdan uzak bilgisayara dosya aktarır") { importing = true }
                            .accessibilityIdentifier("riflo-send-file-button")
                        round("bubble.left.and.bubble.right", label: "Sohbet") { chatOpen = true }
                            .overlay(alignment: .topTrailing) { ChatBadge(count: session.unreadChat).offset(x: 6, y: -6) }
                            .accessibilityIdentifier("riflo-chat-button")
                        ShortcutsMenu(session: session) { typing = true }
                            .font(.body)
                            .frame(width: 44, height: 44)
                            .glassEffect(.regular.interactive(), in: .circle)
                        round("arrow.down.right.and.arrow.up.left", label: "Ekrana sığdır") { zoomReset += 1 }
                        round(preferences.directTouch ? "hand.tap" : "rectangle.and.hand.point.up.left",
                              label: preferences.directTouch ? "Dokunmatik mod (trackpad'e geç)" : "Trackpad modu (dokunmatiğe geç)",
                              active: true) {
                            preferences.directTouch.toggle()
                            hint = preferences.directTouch ? "Dokunmatik: dokunduğunuz yere tıklanır" : "Trackpad: parmağınızla imleci kaydırın"
                        }
                        .accessibilityIdentifier("riflo-pointer-mode")
                        SessionOptionsMenu(session: session)
                            .font(.body)
                            .frame(width: 44, height: 44)
                            .glassEffect(.regular.interactive(), in: .circle)
                        round("xmark", label: "Bağlantıyı kes", tint: Riflo.danger, action: onClose)
                            .accessibilityIdentifier("riflo-disconnect-button")
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .topTrailing)))
            } else {
                round("ellipsis", label: "Kontrolleri göster") { controlsOpen = true }
                    .accessibilityIdentifier("riflo-controls-handle")
            }
        }
    }

    private func round(_ symbol: String, label: String, active: Bool = false, tint: Color? = nil, hint: String = "", action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .frame(width: 44, height: 44)
                .foregroundStyle(active ? Riflo.accent : (tint ?? .primary))
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(label)
        .accessibilityHint(hint)
    }
}

/// Uzak imleç — host imleci görüntüye çizmez, konumu ayrı gönderir.
private struct RemoteCursorOverlay: View {
    let session: RemoteSession
    var body: some View {
        GeometryReader { geometry in
            if let cursor = session.cursor {
                let fit = MetalRenderer.fittedRect(video: session.stats.videoSize, in: geometry.size)
                Image(systemName: "cursorarrow")
                    .font(.system(size: 18))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.7), radius: 1.5)
                    .position(x: fit.minX + cursor.x * fit.width + 5, y: fit.minY + cursor.y * fit.height + 8)
                    .accessibilityIdentifier("riflo-remote-cursor")
            }
        }
    }
}

/// Yazılım klavyesinde olmayan tuşlar. Modifier'lar yapışkandır: bir kez dokunup
/// sonraki tuşla birleşir, tekrar dokununca bırakılır.
private struct KeyBar: View {
    let session: RemoteSession
    @State private var held: Set<UInt32> = []

    private let modifiers: [(String, UInt32)] = [("⌃", 0xE0), ("⌥", 0xE2), ("⌘", 0xE3), ("⇧", 0xE1)]
    private let keys: [(String, UInt32)] = [("esc", 0x29), ("tab", 0x2B), ("←", 0x50), ("↑", 0x52), ("↓", 0x51), ("→", 0x4F), ("⌦", 0x4C)]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(modifiers, id: \.1) { label, usage in
                    key(label, active: held.contains(usage)) { toggle(usage) }
                }
                Divider().frame(height: 22)
                ForEach(keys, id: \.1) { label, usage in
                    key(label) { tap(usage) }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal, 10)
    }

    private func key(_ label: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.callout.weight(.medium))
                .frame(minWidth: 34, minHeight: 32)
                .padding(.horizontal, 4)
                .background(active ? Riflo.accent.opacity(0.35) : .white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    private func toggle(_ usage: UInt32) {
        if held.contains(usage) {
            held.remove(usage)
            session.send(.key(usageId: usage, down: false))
        } else {
            held.insert(usage)
            session.send(.key(usageId: usage, down: true))
        }
    }

    private func tap(_ usage: UInt32) {
        session.send([.key(usageId: usage, down: true), .key(usageId: usage, down: false)])
        releaseHeld()
    }

    private func releaseHeld() {
        guard !held.isEmpty else { return }
        session.send(held.map { .key(usageId: $0, down: false) })
        held.removeAll()
    }
}
#endif
