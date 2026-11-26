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
    @State private var idleTick = 0
    @State private var hintSticky = false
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
                .opacity(session.hasVideo ? 1 : 0)
                .animation(.smooth(duration: 0.28), value: session.hasVideo)
                .accessibilityIdentifier("riflo-session-surface")
            RemoteCursorOverlay(session: session)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            SessionStatusOverlay(session: session, onClose: onClose)
        }
        .padding(.bottom, keyboard ? keyboardHeight : 0)
        .animation(.snappy(duration: 0.25), value: keyboardHeight)
        .overlay(alignment: .topTrailing) {
            Group {
                if session.state == .connected {
                    controls.padding(10).frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .animation(.snappy(duration: 0.22), value: controlsOpen)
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
                            guard !hintSticky else { return }
                            try? await Task.sleep(for: .seconds(2))
                            withAnimation { self.hint = nil }
                        }
                }
                TransferToast(session: session)
                if keyboard { KeyBar(session: session) }
            }
            .padding(.bottom, 8)
            .animation(.snappy, value: session.transferText)
            .animation(.snappy, value: hint)
        }
        .persistentSystemOverlays(.hidden)
        .statusBarHidden()
        .fileOfferAlert(session)
        .sheet(isPresented: $typing) { TypeTextSheet(session: session) }
        .sheet(isPresented: $chatOpen) {
            NavigationStack {
                ChatPanel(messages: session.chatMessages.map { ChatMessageItem(id: $0.id, text: $0.text, fromMe: $0.fromMe) }, onSend: { session.sendChat($0) }, onAppearAction: { session.markChatRead() })
                    .navigationTitle("Sohbet")
                    #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                    #endif
            }
            .presentationDetents([.medium, .large])
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            let overlap = keyboardOverlap(frame)
            if keyboard, overlap == 0, keyboardHeight > 0 { keyboard = false }
            keyboardHeight = overlap
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { result in
            switch result {
            case .success(let url): session.sendFile(url: url)
            case .failure(let error):
                if !isUserCancellation(error) { hint = "Dosya seçilemedi. Tekrar deneyin." }
            }
        }
        .onAppear {
            if !controlsHintShown {
                hintSticky = true
                hint = "Tutamaç: kontrolleri açıp kapatır"
            }
        }
        .task(id: ControlIdle(open: controlsOpen, tick: idleTick, hold: controlsHold)) {
            guard controlsOpen, !controlsHold else { return }
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, !controlsHold else { return }
            if hintSticky {
                controlsHintShown = true
                hintSticky = false
                hint = nil
            }
            controlsOpen = false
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
                    QualitySwitch(session: session, onPick: noteActivity)
                        .frame(width: 220)
                    HStack(spacing: 8) {
                        SessionStatsLabel(session: session)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .glassEffect(.regular, in: .capsule)
                        if session.receivingAudio {
                            Button { noteActivity(); session.audioMuted.toggle() } label: {
                                Image(systemName: session.audioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                    .font(.caption)
                                    .frame(width: 44, height: 44)
                                    .accessibilityIdentifier("riflo-audio-active")
                            }
                            .buttonStyle(.plain)
                            .glassEffect(.regular.interactive(), in: .circle)
                            .accessibilityLabel(session.audioMuted ? "Sesi aç" : "Sesi kapat")
                        }
                        round("chevron.up", label: "Kontrolleri gizle", hint: "Kontrolleri gizler; geri getirmek için ekranın sağ üst köşesine dokunun") { controlsOpen = false }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 44, maximum: 44), spacing: 8)], alignment: .trailing, spacing: 8) {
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
                              active: preferences.directTouch) {
                            preferences.directTouch.toggle()
                            hintSticky = false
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
                    .frame(width: 220)
                    .simultaneousGesture(TapGesture().onEnded { noteActivity() })
                }
                .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .topTrailing)))
            } else {
                round("ellipsis", label: "Kontrolleri göster") { controlsOpen = true }
                    .accessibilityIdentifier("riflo-controls-handle")
            }
        }
    }

    private var controlsHold: Bool { keyboard || chatOpen || typing || importing }

    /// Klavye çerçevesi ekran koordinatında. Aktif pencereyle kesişimi, Stage Manager'da UIScreen.main'den doğru.
    private func keyboardOverlap(_ frame: CGRect) -> CGFloat {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        let windowFrame = scene?.windows.first(where: \.isKeyWindow)?.frame ?? scene?.screen.bounds ?? frame
        let overlap = windowFrame.intersection(frame)
        guard !overlap.isNull, overlap.height > 1 else { return 0 }
        return max(0, overlap.height - 12)
    }

    private func noteActivity() { idleTick &+= 1 }

    private func round(_ symbol: String, label: String, active: Bool = false, tint: Color? = nil, hint: String = "", action: @escaping () -> Void) -> some View {
        Button {
            noteActivity()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .frame(width: 44, height: 44)
                .foregroundStyle(active ? Riflo.accent : (tint ?? .primary))
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: active)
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
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black, radius: 0, x: 1, y: 1)
                    .shadow(color: .black.opacity(0.85), radius: 1.5, y: 1)
                    .position(x: fit.minX + cursor.x * fit.width + 6, y: fit.minY + cursor.y * fit.height + 8)
                    .accessibilityIdentifier("riflo-remote-cursor")
            }
        }
    }
}

/// Yazılım klavyesinde olmayan tuşlar. Modifier'lar yapışkandır: bir kez dokunup
/// sonraki tuşla birleşir, tekrar dokununca bırakılır.
private struct ControlIdle: Equatable {
    var open: Bool
    var tick: Int
    var hold: Bool
}

private struct KeyBar: View {
    let session: RemoteSession
    @Environment(\.scenePhase) private var scenePhase
    @State private var held: Set<UInt32> = []

    private let modifiers: [(String, String, UInt32)] = [
        ("⌃", "Control", 0xE0), ("⌥", "Option", 0xE2), ("⌘", "Command", 0xE3), ("⇧", "Shift", 0xE1)
    ]
    private let keys: [(String, String, UInt32)] = [
        ("esc", "Escape", 0x29), ("tab", "Tab", 0x2B), ("←", "Sol ok", 0x50), ("↑", "Yukarı ok", 0x52),
        ("↓", "Aşağı ok", 0x51), ("→", "Sağ ok", 0x4F), ("⌦", "Enter", 0x4C)
    ]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(modifiers, id: \.2) { label, name, usage in
                    key(label, name: name, active: held.contains(usage)) { toggle(usage) }
                }
                Divider().frame(height: 22)
                ForEach(keys, id: \.2) { label, name, usage in
                    key(label, name: name) { tap(usage) }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal, 10)
        .onDisappear { releaseHeld() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { releaseHeld() }
        }
    }

    private func key(_ label: String, name: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.callout.weight(.medium))
                .frame(minWidth: 44, minHeight: 44)
                .padding(.horizontal, 4)
        }
        .buttonStyle(.plain)
        .glassEffect(active ? .regular.tint(Riflo.accent.opacity(0.55)).interactive() : .regular.interactive(), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityLabel(name)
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
