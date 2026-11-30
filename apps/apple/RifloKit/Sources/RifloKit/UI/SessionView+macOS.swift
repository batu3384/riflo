#if os(macOS)
import AppKit
import RifloCore
import RifloMedia
import SwiftUI
import UniformTypeIdentifiers

/// macOS oturum penceresi: görüntü pencerenin tamamında; araç çubuğu üst kenara
/// yaklaşınca belirir, birkaç saniye hareketsizlikte kaybolur.
public struct SessionWindowView: View {
    @AppStorage(L10n.defaultsKey) private var appLanguage = "system"
    @Bindable var session: RemoteSession
    let onClose: () -> Void
    @State private var chromeVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var dropTargeted = false
    @State private var chatOpen = false
    @State private var importing = false
    @State private var browsing = false
    @State private var typing = false
    @State private var fileError: String?
    @State private var viewport = SessionViewport()

    public init(session: RemoteSession, onClose: @escaping () -> Void) {
        self.session = session
        self.onClose = onClose
    }

    public var body: some View {
        let _ = appLanguage
        ZStack(alignment: .top) {
            Color.black
            RemoteCanvasMac(session: session, viewport: viewport) { location in
                pointerMoved(location)
            }
            .opacity(session.hasVideo ? 1 : 0)
            .allowsHitTesting(session.state == .connected && session.hasVideo)
            .animation(.smooth(duration: 0.28), value: session.hasVideo)
            .accessibilityIdentifier("riflo-session-surface")
            .onDrop(of: [.fileURL], isTargeted: $dropTargeted, perform: drop)
            .overlay {
                if dropTargeted {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Riflo.accent, lineWidth: 3)
                        .padding(6)
                        .overlay {
                            Text(L10n.s("Bırakınca karşıya gönderilir"))
                                .font(.title3.weight(.medium))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 18).padding(.vertical, 10)
                                .glassEffect(.regular.tint(Riflo.accent.opacity(0.6)), in: .capsule)
                        }
                        .allowsHitTesting(false)
                }
            }
            RemoteCursorOverlay(session: session, viewport: viewport)

            SessionStatusOverlay(session: session, onClose: onClose)

            Group {
                if session.state == .connected && session.hasVideo && (chromeVisible || typing) {
                    toolbar
                        .padding(.top, 10)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.22), value: chromeVisible)
            .animation(.snappy(duration: 0.22), value: typing)

            VStack {
                Spacer()
                TransferToast(session: session).padding(.bottom, 18)
            }
            .animation(.snappy, value: session.transfers)
        }
        .ignoresSafeArea()
        .navigationTitle(session.device.displayName)
        .fileOfferAlert(session)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): urls.forEach(session.sendFile)
            case .failure(let error):
                if !isUserCancellation(error) { fileError = L10n.s("Dosya seçilemedi. Tekrar deneyin.") }
            }
        }
        .alert("\(L10n.s("Dosya gönderilemedi"))", isPresented: Binding(
            get: { fileError != nil },
            set: { if !$0 { fileError = nil } }
        )) {
            Button("\(L10n.s("Tamam"))", role: .cancel) { fileError = nil }
        } message: {
            Text(fileError ?? "")
        }
        .sheet(isPresented: $typing) { TypeTextSheet(session: session) }
        .sheet(isPresented: $browsing) { FileBrowser(session: session).frame(minWidth: 420, minHeight: 480) }
        .onAppear { scheduleHide() }
        .onDisappear { hideTask?.cancel() }
    }

    private var toolbar: some View {
        GlassEffectContainer {
            HStack(spacing: 14) {
                Image(systemName: session.device.symbol).foregroundStyle(.secondary)
                Text(session.device.displayName).font(.callout.weight(.semibold))
                if !session.device.isOnline {
                    Label("\(L10n.s("İnternet"))", systemImage: "globe")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Riflo.cyan)
                        .help(L10n.s("Farklı ağ üzerinden uçtan uca şifreli bağlantı"))
                }
                SessionStatsLabel(session: session)
                QualitySwitch(session: session, embedded: true)
                ViewportMenu(viewport: viewport)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Zoom")
                if session.monitors.count > 1 {
                    MonitorSegments(session: session)
                        .accessibilityLabel(L10n.s("Ekran"))
                }
                Button { session.toggleMicrophone() } label: {
                    Image(systemName: session.microphoneOn ? "mic.fill" : "mic")
                        .foregroundStyle(session.microphoneOn ? Riflo.accent : .primary)
                }
                .accessibilityLabel(session.microphoneOn ? L10n.s("Mikrofonu kapat") : L10n.s("Mikrofonu aç"))
                .help(L10n.s("Sesiniz karşı bilgisayarın hoparlöründen duyulur"))
                if session.receivingAudio {
                    Button { session.audioMuted.toggle() } label: {
                        Image(systemName: session.audioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .accessibilityIdentifier("riflo-audio-active")
                    }
                    .accessibilityLabel(session.audioMuted ? L10n.s("Sesi aç") : L10n.s("Sesi kapat"))
                    .help(session.audioMuted ? L10n.s("Sesi aç") : L10n.s("Sesi kapat"))
                }
                Divider().frame(height: 16)
                Button { browsing = true } label: { Image(systemName: "folder") }
                    .accessibilityLabel(L10n.s("Dosyalar"))
                    .help(L10n.s("Uzak klasörlere bak, indir veya bu klasöre yükle"))
                Button { importing = true } label: { Image(systemName: "arrow.up.doc") }
                    .accessibilityLabel(L10n.s("Dosya gönder"))
                    .help(L10n.s("Dosya gönder (ya da dosyayı görüntünün üstüne bırakın)"))
                Button { chatOpen = true } label: {
                    Image(systemName: "bubble.left.and.bubble.right")
                        .overlay(alignment: .topTrailing) { ChatBadge(count: session.unreadChat).offset(x: 8, y: -6) }
                }
                .accessibilityLabel(L10n.s("Sohbet"))
                .help(L10n.s("Sohbet"))
                .accessibilityIdentifier("riflo-chat-button")
                .popover(isPresented: $chatOpen, arrowEdge: .bottom) {
                    ChatPanel(messages: session.chatMessages.map { ChatMessageItem(id: $0.id, text: $0.text, fromMe: $0.fromMe) }, onSend: { session.sendChat($0) }, onAppearAction: { session.markChatRead() })
                }
                ShortcutsMenu(session: session) { typing = true }
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(L10n.s("Sistem kısayolları ve metin gönderme"))
                SessionOptionsMenu(session: session, showsMonitorPicker: false)
                    .menuIndicator(.hidden)
                    .fixedSize()
                Button {
                    NSApp.keyWindow?.toggleFullScreen(nil)
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                .accessibilityLabel(L10n.s("Tam ekran"))
                .help(L10n.s("Tam ekran (⌃⌘F)"))
                Button(role: .destructive, action: onClose) {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel(L10n.s("Bağlantıyı kes"))
                .help(L10n.s("Bağlantıyı kes"))
                .accessibilityIdentifier("riflo-disconnect-button")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .glassEffect(.regular, in: .capsule)
            .onHover { inside in
                if inside { hideTask?.cancel() } else { scheduleHide() }
            }
        }
    }

    private func pointerMoved(_ location: CGPoint) {
        if location.y < 64 {
            if !chromeVisible { chromeVisible = true }
            hideTask?.cancel()
        } else if chromeVisible {
            scheduleHide()
        }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            chromeVisible = false
        }
    }

    private func drop(_ providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in session.sendFile(url: url) }
            }
        }
        return true
    }
}

/// AppKit girdi yüzeyi: fare/klavye olaylarını doğrudan protokole çevirir.
struct RemoteCanvasMac: NSViewRepresentable {
    let session: RemoteSession
    let viewport: SessionViewport
    let onPointer: (CGPoint) -> Void

    func makeNSView(context: Context) -> RemoteInputView {
        let view = RemoteInputView()
        view.session = session
        view.viewport = viewport
        view.onPointer = onPointer
        viewport.onTransformChange = { [weak view] _ in
            view?.applyViewportToRenderer()
        }
        view.attach(renderer: session.renderer)
        return view
    }

    func updateNSView(_ view: RemoteInputView, context: Context) {
        view.onPointer = onPointer
        view.viewport = viewport
        viewport.onTransformChange = { [weak view] _ in
            view?.applyViewportToRenderer()
        }
        // SwiftUI update turu içinde observable write re-entrant olmasın.
        DispatchQueue.main.async { [weak view] in view?.syncViewportGeometry() }
        view.window?.isRestorable = false
        view.window?.invalidateCursorRects(for: view)
    }
}

final class RemoteInputView: NSView {
    weak var session: RemoteSession?
    var viewport: SessionViewport?
    var onPointer: (CGPoint) -> Void = { _ in }
    private weak var renderer: MetalRenderer?
    private var trackingArea: NSTrackingArea?
    private var scrollRemainder = CGPoint.zero
    private var pressedModifiers: Set<UInt16> = []
    private var viewportPanning = false
    private var lastPanPoint: CGPoint?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    func attach(renderer: MetalRenderer?) {
        guard let renderer else { return }
        self.renderer = renderer
        let metal = renderer.layer
        metal.frame = bounds
        metal.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer?.addSublayer(metal)
        applyViewportToRenderer()
    }

    /// Controller'daki kullanıcı seçimini güncel renderer video boyutu ve view
    /// geometry ile çözer. Dinamik çözünürlükte renderer authoritative'dir.
    private func resolvedViewport() -> ViewportTransform {
        var transform = viewport?.transform ?? ViewportTransform()
        transform.updateGeometry(video: renderer?.videoSize ?? transform.videoSize, view: bounds.size)
        return transform
    }

    /// Imperative MetalRenderer köprüsü — controller değişince ve layout'ta çağrılır.
    func applyViewportToRenderer() {
        renderer?.setViewport(resolvedViewport())
    }

    /// Canonical controller geometry'sini günceller; renderer köprüsü idempotent tazelenir.
    func syncViewportGeometry() {
        let resolved = resolvedViewport()
        if let viewport, resolved != viewport.transform {
            viewport.transform = resolved
        } else {
            renderer?.setViewport(resolved)
        }
    }

    /// AppKit'in sol-alt köşeli event noktasını canonical viewport'un sol-üst
    /// koordinatına çevirir. Fit simetrik olduğunda eski mapping ile aynı sonuçtur;
    /// pan/actual-size'ta y ekseninin doğru yönü için zorunludur.
    private func topLeftPoint(for event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: point.x, y: bounds.height - point.y)
    }

    private static let blankCursor: NSCursor = {
        NSCursor(image: NSImage(size: NSSize(width: 1, height: 1)), hotSpot: .zero)
    }()

    override func resetCursorRects() {
        super.resetCursorRects()
        if session?.cursorImage != nil {
            addCursorRect(bounds, cursor: Self.blankCursor)
        }
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
        window?.acceptsMouseMovedEvents = true
        updateDrawable()
    }

    override func layout() {
        super.layout()
        updateDrawable()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawable()
    }

    private func updateDrawable() {
        guard let renderer else { return }
        let scale = window?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        renderer.layer.frame = bounds
        renderer.layer.contentsScale = scale
        CATransaction.commit()
        renderer.updateDrawableSize(CGSize(width: bounds.width * scale, height: bounds.height * scale))
        syncViewportGeometry()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.activeInKeyWindow, .mouseMoved, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    // MARK: Fare

    /// Görünüm noktasını renderer/cursor ile aynı canonical viewport transform'unun
    /// tersiyle uzak ekranın 0…65535 alanına eşler. Letterbox kenarları mevcut
    /// davranışla uyumlu olarak en yakın video kenarına clamp'lenir.
    private func sendPosition(_ event: NSEvent) {
        let point = topLeftPoint(for: event)
        onPointer(point)
        guard let unit = resolvedViewport().unitPoint(forViewPoint: point, clampToEdges: true) else { return }
        session?.send(.mouseMoveAbsolute(x: Int32(unit.x * 65535), y: Int32(unit.y * 65535)))
    }

    override func mouseMoved(with event: NSEvent) { sendPosition(event) }
    override func mouseDragged(with event: NSEvent) {
        if viewportPanning {
            let point = topLeftPoint(for: event)
            if let last = lastPanPoint {
                panViewport(by: CGPoint(x: point.x - last.x, y: point.y - last.y))
            }
            lastPanPoint = point
            return
        }
        sendPosition(event)
    }
    override func rightMouseDragged(with event: NSEvent) { sendPosition(event) }
    override func otherMouseDragged(with event: NSEvent) {
        if viewportPanning {
            let point = topLeftPoint(for: event)
            if let last = lastPanPoint {
                panViewport(by: CGPoint(x: point.x - last.x, y: point.y - last.y))
            }
            lastPanPoint = point
            return
        }
        sendPosition(event)
    }

    private func zoomViewport(by factor: CGFloat, at point: CGPoint) {
        guard let viewport else { return }
        var transform = resolvedViewport()
        transform.zoomAt(factor, focalPoint: point)
        viewport.transform = transform
    }

    private func panViewport(by delta: CGPoint) {
        guard let viewport, delta != .zero else { return }
        var transform = resolvedViewport()
        transform.panBy(delta)
        viewport.transform = transform
    }

    /// Trackpad pinch — Apple sözleşmesinde magnification mevcut ölçeğe eklenir.
    override func magnify(with event: NSEvent) {
        guard let viewport else { return }
        var transform = resolvedViewport()
        transform.setZoom(transform.zoom + event.magnification, focalPoint: topLeftPoint(for: event))
        viewport.transform = transform
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        // Trackpad kullanıcıları için erişilebilir pan yolu: zoom'lu viewport'ta
        // ⌥+sol-drag içeriği taşır; normal sol input ve fit moddaki remote click korunur.
        if event.modifierFlags.contains(.option), resolvedViewport().canPan {
            viewportPanning = true
            lastPanPoint = topLeftPoint(for: event)
            return
        }
        sendPosition(event)
        session?.send(.mouseButton(button: 0, down: true))
    }
    override func mouseUp(with event: NSEvent) {
        if viewportPanning {
            viewportPanning = false
            lastPanPoint = nil
            return
        }
        sendPosition(event)
        session?.send(.mouseButton(button: 0, down: false))
    }
    override func rightMouseDown(with event: NSEvent) {
        sendPosition(event)
        session?.send(.mouseButton(button: 1, down: true))
    }
    override func rightMouseUp(with event: NSEvent) {
        sendPosition(event)
        session?.send(.mouseButton(button: 1, down: false))
    }
    override func otherMouseDown(with event: NSEvent) {
        // Pan gerçekten mümkünse middle-drag viewport'u taşır; fit letterbox'ta
        // middle-click uzak host'a gitmeye devam eder. Flutter session parity'si.
        if resolvedViewport().canPan {
            viewportPanning = true
            lastPanPoint = topLeftPoint(for: event)
            return
        }
        sendPosition(event)
        session?.send(.mouseButton(button: 2, down: true))
    }
    override func otherMouseUp(with event: NSEvent) {
        if viewportPanning {
            viewportPanning = false
            lastPanPoint = nil
            return
        }
        sendPosition(event)
        session?.send(.mouseButton(button: 2, down: false))
    }

    override func scrollWheel(with event: NSEvent) {
        // Ctrl+scroll viewport zoom'udur (flutter parity); normal scroll uzak host'a gider.
        if event.modifierFlags.contains(.control) {
            // Trackpad delta zaten piksel; mekanik tekerlek ±1 satır sayar —
            // bir notch yaklaşık 100px scroll ile aynı zoom adımını üretir.
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 100
            zoomViewport(
                by: ViewportTransform.zoomFactor(forScrollDelta: delta),
                at: topLeftPoint(for: event)
            )
            return
        }
        // protokol birimi satırın 1/10'u ≈ 1 pt: trackpad pikselleri doğrudan, tekerlek ×10
        let precise = event.hasPreciseScrollingDeltas
        var scale: CGFloat = precise ? 1 : 10
        if precise {
            let speed = hypot(event.scrollingDeltaX, event.scrollingDeltaY)
            if speed > 12 { scale = 1 + min((speed - 12) / 40, 1.1) }
        }
        scrollRemainder.x += event.scrollingDeltaX * scale
        scrollRemainder.y += event.scrollingDeltaY * scale
        let dx = Int(scrollRemainder.x.rounded(.towardZero))
        let dy = Int(scrollRemainder.y.rounded(.towardZero))
        guard dx != 0 || dy != 0 else { return }
        scrollRemainder.x -= CGFloat(dx)
        scrollRemainder.y -= CGFloat(dy)
        session?.send(.scroll(dx: Int16(clamping: dx), dy: Int16(clamping: dy)))
    }

    // MARK: Klavye

    /// Unicode olarak gönderilen tuşların bırakma olayı ayrıca gönderilmez.
    private var textKeys: Set<UInt16> = []
    /// HID olarak basılı tutulan tuşlar. Tekrar olayında yeniden "bas" gönderilmez;
    /// uzak sistem kendi tekrarını üretir. Odak düşünce hepsi bırakılır.
    private var heldKeys: Set<UInt16> = []

    /// Kısayol değilse (⌘/⌃ yok) yazılan karakter Unicode gider: iki Mac'in klavye
    /// düzeni farklı olsa da ⌥ ile yazılan @ # { } ve ı ş ğ doğru çıkar. Ölü tuşlar
    /// (^ ¨) karakter üretmez; birleşik harf bir sonraki tuşla gelir.
    override func keyDown(with event: NSEvent) {
        let shortcut = !event.modifierFlags.intersection([.command, .control]).isEmpty
        if !shortcut, let text = event.characters, !text.isEmpty,
           text.allSatisfy({ KeyText.unicodeUsage(for: $0) != nil }) {
            textKeys.insert(event.keyCode)
            session?.send(KeyText.events(for: text))
            return
        }
        if !shortcut, event.characters?.isEmpty == true {
            textKeys.insert(event.keyCode) // ölü tuş
            return
        }
        if event.isARepeat { return }
        heldKeys.insert(event.keyCode)
        sendKey(event.keyCode, down: true)
    }

    override func keyUp(with event: NSEvent) {
        if textKeys.remove(event.keyCode) != nil { return }
        heldKeys.remove(event.keyCode)
        sendKey(event.keyCode, down: false)
    }

    /// Cmd+Q / Cmd+W gibi yerel kısayollar dışında her şey uzağa gider.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        // ⌃⌘F macOS'in tam ekran kısayolu — yutulursa sistem eline ulaşmaz;
        // uzağa da gönderilmez, pencere tam ekrana geçsin (araç çubuğu düğmesi de var)
        if event.modifierFlags.intersection([.command, .control]) == [.command, .control], event.keyCode == 0x03 {
            return super.performKeyEquivalent(with: event)
        }
        let local: Set<String> = ["q", "w", "m", "h"]
        if event.modifierFlags.contains(.command), let key = event.charactersIgnoringModifiers?.lowercased(), local.contains(key) {
            return super.performKeyEquivalent(with: event)
        }
        if event.type == .keyDown {
            sendKey(event.keyCode, down: true)
            sendKey(event.keyCode, down: false)
        }
        return true
    }

    override func flagsChanged(with event: NSEvent) {
        let code = event.keyCode
        let flag: NSEvent.ModifierFlags? = switch code {
        case 0x37, 0x36: .command
        case 0x3B, 0x3E: .control
        case 0x3A, 0x3D: .option
        case 0x38, 0x3C: .shift
        case 0x39: .capsLock
        default: nil
        }
        guard let flag else { return }
        let down = event.modifierFlags.contains(flag) && !pressedModifiers.contains(code)
        if down { pressedModifiers.insert(code) } else { pressedModifiers.remove(code) }
        sendKey(code, down: down)
    }

    override func resignFirstResponder() -> Bool {
        for code in pressedModifiers { sendKey(code, down: false) }
        pressedModifiers.removeAll()
        for code in heldKeys { sendKey(code, down: false) }
        heldKeys.removeAll()
        return super.resignFirstResponder()
    }

    private func sendKey(_ keyCode: UInt16, down: Bool) {
        let usage = InputMapping.usageId(forMacKeyCode: keyCode)
        guard usage != 0 else { return }
        session?.send(.key(usageId: usage, down: down))
    }
}
#endif
