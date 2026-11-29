#if os(iOS)
import RifloCore
import RifloMedia
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// iPhone/iPad oturumu: görüntü ekranın tamamında. Kontroller köşedeki küçük
/// tutamaktan açılır; klavye açıkken tuş çubuğu (Esc, Tab, ⌃⌥⌘⇧, oklar) üstünde durur.
public struct SessionScreen: View {
    @AppStorage(L10n.defaultsKey) private var appLanguage = "system"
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
    @State private var browsing = false
    @State private var typing = false
    @State private var viewport = SessionViewport()
    // GestureState self-resets on end/cancel — a menu opening mid-touch cannot
    // wedge this true and disable auto-hide for good
    @GestureState private var panelTouching = false
    @Bindable private var preferences = Preferences.shared
    @State private var hint: String?
    /// Menü açıkken okuma süresi — bu anı geçene kadar panel idle ile kapanmaz.
    /// SwiftUI Menu açık/kapalı durumunu expose etmez; menüye dokunma süreli tutma başlatır.
    @State private var menuHoldUntil = Date.distantPast

    public init(session: RemoteSession, onClose: @escaping () -> Void) {
        self.session = session
        self.onClose = onClose
    }

    public var body: some View {
        let _ = appLanguage
        ZStack {
            Color.black.ignoresSafeArea()
            RemoteCanvas(session: session, viewport: viewport, keyboardVisible: keyboard, directTouch: preferences.directTouch)
                .ignoresSafeArea()
                .opacity(session.hasVideo ? 1 : 0)
                .animation(.smooth(duration: 0.28), value: session.hasVideo)
                .accessibilityIdentifier("riflo-session-surface")
            RemoteCursorOverlay(session: session, viewport: viewport)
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
            .animation(.snappy, value: session.transfers)
            .animation(.snappy, value: hint)
        }
        .persistentSystemOverlays(.hidden)
        .statusBarHidden()
        .fileOfferAlert(session)
        .sheet(isPresented: $typing) { TypeTextSheet(session: session) }
        .sheet(isPresented: $chatOpen) {
            NavigationStack {
                ChatPanel(messages: session.chatMessages.map { ChatMessageItem(id: $0.id, text: $0.text, fromMe: $0.fromMe) }, onSend: { session.sendChat($0) }, onAppearAction: { session.markChatRead() })
                    .navigationTitle(L10n.s("Sohbet"))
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
        .sheet(isPresented: $browsing) { FileBrowser(session: session) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): urls.forEach { session.sendFile(url: $0) }
            case .failure(let error):
                if !isUserCancellation(error) { hint = L10n.s("Dosya seçilemedi. Tekrar deneyin.") }
            }
        }
        .onAppear {
            if !controlsHintShown {
                hintSticky = true
                hint = L10n.s("Tutamaç: kontrolleri açıp kapatır")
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
                            .accessibilityLabel(session.audioMuted ? L10n.s("Sesi aç") : L10n.s("Sesi kapat"))
                        }
                        round("chevron.up", label: L10n.s("Kontrolleri gizle"), hint: L10n.s("Kontrolleri gizler; geri getirmek için ekranın sağ üst köşesine dokunun")) { controlsOpen = false }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 44, maximum: 44), spacing: 8)], alignment: .trailing, spacing: 8) {
                        round("keyboard", label: keyboard ? L10n.s("Klavyeyi gizle") : L10n.s("Klavyeyi göster"), active: keyboard, hint: L10n.s("Yazılım klavyesini açar; yazdıklarınız uzak bilgisayara gider")) { keyboard.toggle() }
                            .accessibilityIdentifier("riflo-keyboard-toggle")
                        round("mic", label: session.microphoneOn ? L10n.s("Mikrofonu kapat") : L10n.s("Mikrofonu aç"), active: session.microphoneOn, hint: L10n.s("Sesiniz karşı bilgisayarın hoparlöründen duyulur")) { session.toggleMicrophone() }
                        round("folder", label: L10n.s("Dosyalar"), hint: L10n.s("Uzak klasörlere bakın, indirin veya seçilen klasöre yükleyin")) { browsing = true }
                        round("arrow.up.doc", label: L10n.s("Dosya gönder"), hint: L10n.s("Bu cihazdan uzak bilgisayara dosya aktarır")) { importing = true }
                            .accessibilityIdentifier("riflo-send-file-button")
                        round("bubble.left.and.bubble.right", label: L10n.s("Sohbet")) { chatOpen = true }
                            .overlay(alignment: .topTrailing) { ChatBadge(count: session.unreadChat).offset(x: 6, y: -6) }
                            .accessibilityIdentifier("riflo-chat-button")
                        ShortcutsMenu(session: session, onTypeText: { typing = true }, onInteract: noteMenuInteract)
                            .font(.body)
                            .frame(width: 44, height: 44)
                            .glassEffect(.regular.interactive(), in: .circle)
                            .simultaneousGesture(TapGesture().onEnded { noteMenuOpen() })
                        round("arrow.down.right.and.arrow.up.left", label: L10n.s("Ekrana sığdır")) { viewport.setMode(.fit) }
                        ViewportMenu(viewport: viewport, onInteract: noteMenuInteract)
                            .font(.body)
                            .frame(width: 44, height: 44)
                            .glassEffect(.regular.interactive(), in: .circle)
                            .simultaneousGesture(TapGesture().onEnded { noteMenuOpen() })
                        round(preferences.directTouch ? "hand.tap" : "rectangle.and.hand.point.up.left",
                              label: preferences.directTouch ? L10n.s("Dokunmatik mod (trackpad'e geç)") : L10n.s("Trackpad modu (dokunmatiğe geç)"),
                              active: preferences.directTouch) {
                            preferences.directTouch.toggle()
                            hintSticky = false
                            hint = preferences.directTouch ? L10n.s("Dokunmatik: dokunduğunuz yere tıklanır") : L10n.s("Trackpad: parmağınızla imleci kaydırın")
                        }
                        .accessibilityIdentifier("riflo-pointer-mode")
                        SessionOptionsMenu(session: session, onInteract: noteMenuInteract)
                            .font(.body)
                            .frame(width: 44, height: 44)
                            .glassEffect(.regular.interactive(), in: .circle)
                            .simultaneousGesture(TapGesture().onEnded { noteMenuOpen() })
                        round("xmark", label: L10n.s("Bağlantıyı kes"), tint: Riflo.danger, action: onClose)
                            .accessibilityIdentifier("riflo-disconnect-button")
                    }
                    .frame(width: 220)
                }
                // every touch inside the panel counts as activity — menu-opening
                // taps included — and an ongoing touch holds the panel open, so the
                // idle collapse cannot fire mid-interaction and swallow touches
                .simultaneousGesture(
                    DragGesture(minimumDistance: 0)
                        .updating($panelTouching) { _, state, _ in state = true }
                        .onChanged { _ in noteActivity() }
                )
                .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .topTrailing)))
            } else {
                round("ellipsis", label: L10n.s("Kontrolleri göster")) { controlsOpen = true }
                    .accessibilityIdentifier("riflo-controls-handle")
            }
        }
    }

    private var controlsHold: Bool {
        keyboard || chatOpen || typing || importing || browsing || panelTouching || Date() < menuHoldUntil
    }

    /// Menü açma dokunuşu: menü başka bir sunum katmanında açıldığı için panel
    /// jestleri oraya ulaşmaz — okuma süresince idle çöküşü menüyü öldürmesin diye
    /// süreli tutma başlatılır. Süre dolunca aktivite sayacı bir kez oynar; etkileşim
    /// olmadıysa panel beş saniye içinde yine kapanır.
    private func noteMenuOpen() {
        noteActivity()
        menuHoldUntil = Date().addingTimeInterval(8)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            idleTick &+= 1
        }
    }

    /// Menü öğesi seçildi — menü kapandı, okuma tutmasına gerek kalmadı.
    private func noteMenuInteract() {
        noteActivity()
        menuHoldUntil = .distantPast
    }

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
        ("esc", "Escape", 0x29), ("tab", "Tab", 0x2B), ("←", L10n.s("Sol ok"), 0x50), ("↑", L10n.s("Yukarı ok"), 0x52),
        ("↓", L10n.s("Aşağı ok"), 0x51), ("→", L10n.s("Sağ ok"), 0x4F), ("⏎", "Enter", 0x28)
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
        // modifiers stay held across taps: they are sticky toggles released
        // only by tapping them again (or on disappear/background)
        session.send([.key(usageId: usage, down: true), .key(usageId: usage, down: false)])
    }

    private func releaseHeld() {
        guard !held.isEmpty else { return }
        session.send(held.map { .key(usageId: $0, down: false) })
        held.removeAll()
    }
}
#endif
