#if os(iOS)
import RifloCore
import RifloMedia
import RifloTouch
import SwiftUI
import UIKit

/// Jest motoru çıktısını protokol olaylarına çevirir.
///
/// Düzeltilen hatalar: motor sol tuşu 1, sağı 2 olarak üretir; protokol 0=sol,
/// 1=sağ, 2=orta bekler. Eski eşleme her dokunuşu sağ tık olarak gönderiyordu ve
/// tık için yalnızca "bas" yolluyor, "bırak"ı hiç yollamıyordu (host'ta tuş basılı
/// kalıyordu). Kaydırma da nokta başına bir satır sayılıp ters yöne gidiyordu.
struct GestureTranslator {
    private var scrollRemainder = CGPoint.zero
    /// Protokol kaydırma birimi (satırın 1/10'u) başına parmak yolu (pt): 1:1 his.
    static let pointsPerLine: Double = 1

    mutating func events(for output: GestureOutput) -> [InputEvent] {
        func button(_ engineButton: UInt8) -> UInt8 { engineButton > 0 ? engineButton - 1 : 0 }
        switch output {
        case .cursorRelative(let dx, let dy):
            return [.mouseMoveRelative(dx: dx, dy: dy)]
        case .cursorAbsolute(let x, let y):
            return [.mouseMoveAbsolute(x: Int32(x * 65535), y: Int32(y * 65535))]
        case .buttonDown(let b):
            return [.mouseButton(button: button(b), down: true)]
        case .buttonUp(let b):
            return [.mouseButton(button: button(b), down: false)]
        case .click(let b), .doubleClick(let b):
            return [.mouseButton(button: button(b), down: true), .mouseButton(button: button(b), down: false)]
        case .scroll(let dx, let dy):
            scrollRemainder.x -= dx / Self.pointsPerLine
            scrollRemainder.y -= dy / Self.pointsPerLine
            let lx = Int(scrollRemainder.x.rounded(.towardZero))
            let ly = Int(scrollRemainder.y.rounded(.towardZero))
            guard lx != 0 || ly != 0 else { return [] }
            scrollRemainder.x -= Double(lx)
            scrollRemainder.y -= Double(ly)
            return [.scroll(dx: Int16(clamping: lx), dy: Int16(clamping: ly))]
        }
    }
}

/// UIKit dokunma yakalama + Metal yüzeyi.
struct RemoteCanvas: UIViewRepresentable {
    let session: RemoteSession
    let viewport: SessionViewport
    var keyboardVisible: Bool
    var directTouch = true

    func makeUIView(context: Context) -> TouchCaptureView {
        let view = TouchCaptureView()
        view.isMultipleTouchEnabled = true
        view.backgroundColor = .black
        view.viewport = viewport
        viewport.onTransformChange = { [weak view] _ in
            view?.applyViewportToRenderer()
        }
        view.attachRenderer(session.renderer)
        var translator = GestureTranslator()
        let haptic = UIImpactFeedbackGenerator(style: .light)
        view.onOutputs = { [weak session, weak view] outputs in
            // doğrudan dokunmada tek parmak jestlerini dokunma işleyicisi yönetir;
            // motordan yalnızca iki parmak (kaydırma, sağ tık) kullanılır
            let direct = view?.directTouch == true
            let filtered = outputs.filter { output in
                guard direct else { return true }
                switch output {
                case .scroll, .click(2), .doubleClick(2): return true
                default: return false
                }
            }
            if filtered.contains(where: { if case .click = $0 { true } else { false } }) { haptic.impactOccurred() }
            let events = filtered.flatMap { translator.events(for: $0) }
            if !events.isEmpty {
                session?.predictCursor(from: events)
                session?.send(events)
            }
        }
        view.onDirect = { [weak session] events, click in
            if click { haptic.impactOccurred() }
            session?.predictCursor(from: events)
            session?.send(events)
        }
        view.onKey = { [weak session] usage, down in
            session?.send(.key(usageId: usage, down: down))
        }
        return view
    }

    func updateUIView(_ view: TouchCaptureView, context: Context) {
        view.directTouch = directTouch
        view.viewport = viewport
        viewport.onTransformChange = { [weak view] _ in
            view?.applyViewportToRenderer()
        }
        // Geometry mutation'ı SwiftUI update turu içinde re-entrant olabilir;
        // canonical write bir sonraki main tick'e ertelenir, renderer zaten imperative güncel.
        DispatchQueue.main.async { [weak view] in view?.syncViewportGeometry() }
        // Focus grabs may only fill a vacuum: this re-evaluates on every stats
        // tick, and stealing first responder from a sheet input (chat, type-text)
        // drops the user's keyboard mid-typing.
        if keyboardVisible {
            if canGrabFocus(view) { view.keyboardField?.becomeFirstResponder() }
        } else {
            view.keyboardField?.resignFirstResponder()
            if view.window != nil, !view.isFirstResponder, canGrabFocus(view) { view.becomeFirstResponder() }
        }
    }

    /// True when nothing outside the canvas hierarchy currently holds focus.
    private func canGrabFocus(_ view: TouchCaptureView) -> Bool {
        guard let window = view.window else { return false }
        guard let current = window.firstResponderView() else { return true }
        return current === view || current === view.keyboardField
    }
}

private extension UIView {
    func firstResponderView() -> UIView? {
        if isFirstResponder { return self }
        for subview in subviews {
            if let found = subview.firstResponderView() { return found }
        }
        return nil
    }
}

final class TouchCaptureView: UIView {
    var onOutputs: ([GestureOutput]) -> Void = { _ in }
    var onKey: (UInt32, Bool) -> Void = { _, _ in }
    private var engine = GestureEngine()
    private var touchIds: [ObjectIdentifier: Int] = [:]
    private var nextId = 1
    private var longPressTimer: Timer?
    /// yazılım klavyesi için gizli giriş alanı — first responder olunca klavye açılır;
    /// karakterler delegate üzerinden HID key event'lerine çevrilir
    private(set) var keyboardField: SoftwareKeyboardField?
    var viewport: SessionViewport?
    var directTouch = true
    var onDirect: ([InputEvent], Bool) -> Void = { _, _ in }
    private var directStart: (id: ObjectIdentifier, point: CGPoint, time: TimeInterval)?
    private var directDragging = false
    private var directPanning = false
    private var directLastPoint: CGPoint?

    /// Controller'daki kullanıcı seçimini güncel renderer video boyutu ve view
    /// geometry ile çözer. Dinamik çözünürlükte renderer authoritative'dir;
    /// controller'ın video boyutu bir istatistik tick'i eski kalabilir.
    private func resolvedViewport() -> ViewportTransform {
        var transform = viewport?.transform ?? ViewportTransform()
        transform.updateGeometry(video: renderer?.videoSize ?? transform.videoSize, view: bounds.size)
        return transform
    }

    /// Imperative MetalRenderer köprüsü — controller değişince ve layout'ta çağrılır.
    func applyViewportToRenderer() {
        renderer?.setViewport(resolvedViewport())
    }

    /// Canonical controller geometry'sini günceller. Değer zaten aynıysa bile
    /// renderer köprüsü idempotent biçimde tazelenir (ilk attach/layout sırası).
    func syncViewportGeometry() {
        let resolved = resolvedViewport()
        if let viewport, resolved != viewport.transform {
            viewport.transform = resolved
        } else {
            renderer?.setViewport(resolved)
        }
    }

    private func prefersViewportPan() -> Bool {
        directTouch && resolvedViewport().canPan
    }

    private func panViewport(by delta: CGPoint) {
        guard let viewport, delta != .zero else { return }
        var transform = resolvedViewport()
        transform.panBy(delta)
        viewport.transform = transform
    }

    /// Görünüm noktası → uzak ekran (0…65535), renderer/cursor ile aynı
    /// viewport transform'unun tersi. Letterbox kenarları mevcut davranışla
    /// uyumlu olarak en yakın video kenarına clamp'lenir.
    private func remotePoint(_ point: CGPoint) -> InputEvent? {
        guard let unit = resolvedViewport().unitPoint(forViewPoint: point, clampToEdges: true) else { return nil }
        return .mouseMoveAbsolute(x: Int32(unit.x * 65535), y: Int32(unit.y * 65535))
    }

    /// Finger travel (pt) before a touch becomes a drag. 6pt fired on resting-finger
    /// micro-slip; 12pt matches the slop iOS itself allows before a tap is cancelled.
    private static let dragThreshold: CGFloat = 12

    /// Doğrudan dokunma: dokun = o noktaya tık, sürükle = basılı sürükleme.
    /// Zoom/pan aktifken tek parmak sürükleme viewport'u taşır; tap yine aynı
    /// canonical inverse ile uzak tıklamaya dönüşür. Trackpad modu dokunulmaz.
    /// İkinci parmak gelince iptal edilir ve jest motoru (kaydırma/sağ tık) devralır.
    private func handleDirect(_ touches: Set<UITouch>, phase: TouchSample.Phase, totalTouches: Int) {
        guard directTouch else { return }
        if totalTouches > 1 {
            if directDragging { onDirect([.mouseButton(button: 0, down: false)], false) }
            directStart = nil
            directDragging = false
            directPanning = false
            directLastPoint = nil
            return
        }
        guard let touch = touches.first else { return }
        let point = touch.location(in: self)
        switch phase {
        case .began:
            directStart = (ObjectIdentifier(touch), point, touch.timestamp)
            directDragging = false
            directPanning = false
            directLastPoint = point
            // Pan yapılabilir viewport'ta ilk hareket tap mı pan mı diye beklenir;
            // aksi halde pan başlarken imleç gereksiz yere dokunma noktasına sıçrar.
            if !prefersViewportPan(), let move = remotePoint(point) { onDirect([move], false) }
        case .moved:
            guard let start = directStart, start.id == ObjectIdentifier(touch) else { return }
            if directPanning {
                if let last = directLastPoint {
                    panViewport(by: CGPoint(x: point.x - last.x, y: point.y - last.y))
                }
                directLastPoint = point
                return
            }
            let travel = hypot(point.x - start.point.x, point.y - start.point.y)
            if travel > Self.dragThreshold { longPressTimer?.invalidate() }
            if prefersViewportPan(), !directDragging {
                // Eşik öncesi hareket viewport'a uygulanmaz; böylece pan başlangıcında
                // içerik sıçramaz. Uzun basma drag'i başlamışsa kullanıcı pan değil
                // uzak sürükleme istiyordur — aşağıdaki input yolu korunur.
                guard travel > Self.dragThreshold else { return }
                directPanning = true
                directLastPoint = point
                engine.reset()
                longPressTimer?.invalidate()
                return
            }
            guard let move = remotePoint(point) else { return }
            if !directDragging, travel > Self.dragThreshold {
                directDragging = true
                // the press must land on the FIRST touch point, not the threshold
                // crossing point — repeat the start move before the button down
                var batch: [InputEvent] = []
                if let startMove = remotePoint(start.point) { batch.append(startMove) }
                batch.append(.mouseButton(button: 0, down: true))
                batch.append(move)
                onDirect(batch, false)
            } else if directDragging {
                onDirect([move], false)
            }
        case .ended:
            guard let start = directStart, start.id == ObjectIdentifier(touch) else { return }
            if directPanning {
                // pan bitişi input değildir — click/flash gönderilmez
            } else if directDragging {
                let elapsed = touch.timestamp - start.time
                let displacement = hypot(point.x - start.point.x, point.y - start.point.y)
                if elapsed < 0.4, displacement <= Self.dragThreshold + 2, let startMove = remotePoint(start.point) {
                    // brief wobble-and-return: not a deliberate drag. Settle the
                    // cursor back at the press point before release so down/up
                    // read as a click there.
                    onDirect([startMove, .mouseButton(button: 0, down: false)], true)
                    flashClick(at: start.point)
                } else {
                    onDirect([.mouseButton(button: 0, down: false)], false)
                }
            } else if let move = remotePoint(point) {
                onDirect([move, .mouseButton(button: 0, down: true), .mouseButton(button: 0, down: false)], true)
                flashClick(at: point)
            }
            directStart = nil
            directDragging = false
            directPanning = false
            directLastPoint = nil
        case .cancelled:
            if directDragging { onDirect([.mouseButton(button: 0, down: false)], false) }
            directStart = nil
            directDragging = false
            directPanning = false
            directLastPoint = nil
        }
    }

    /// Tıklama halkası. Parmak kalkınca bir kez oynar, sonra silinir.
    /// Metal katmanın alt görünümü üstte durur; drawable halkanın üstünü kapatmaz.
    private func flashClick(at point: CGPoint) {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let side: CGFloat = 32
        let ring = UIView(frame: CGRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side))
        ring.isUserInteractionEnabled = false
        ring.backgroundColor = .clear
        ring.layer.borderColor = UIColor.white.cgColor
        ring.layer.borderWidth = 2
        ring.layer.cornerRadius = side / 2
        addSubview(ring)
        UIView.animate(withDuration: 0.22, delay: 0, options: .curveEaseOut) {
            ring.alpha = 0
            ring.transform = CGAffineTransform(scaleX: 1.35, y: 1.35)
        } completion: { _ in
            ring.removeFromSuperview()
        }
    }

    /// İki parmak kıstırma: canonical focal zoom + ortak parmak hareketiyle pan.
    /// Bu sırada jest motoru susar; yoksa kıstırma uzak tarafa kaydırma olarak giderdi.
    private var pinching = false
    private var pinchLastScale: CGFloat = 1
    private var pinchLastCenter: CGPoint = .zero
    private lazy var pinch: UIPinchGestureRecognizer = {
        let recognizer = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesEnded = false
        return recognizer
    }()

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        switch recognizer.state {
        case .began:
            if directDragging { onDirect([.mouseButton(button: 0, down: false)], false) }
            directDragging = false
            directPanning = false
            directStart = nil
            directLastPoint = nil
            pinching = true
            engine.reset()
            longPressTimer?.invalidate()
            syncViewportGeometry()
            pinchLastScale = 1
            pinchLastCenter = recognizer.location(in: self)
        case .changed:
            guard recognizer.scale.isFinite, recognizer.scale > 0, pinchLastScale > 0 else { return }
            let center = recognizer.location(in: self)
            let factor = recognizer.scale / pinchLastScale
            var transform = resolvedViewport()
            // Önce eski merkez etrafında zoom, sonra merkez kayması kadar pan:
            // başlangıçtaki odak video noktası iki parmağın güncel ortasında kalır.
            transform.zoomAt(factor, focalPoint: pinchLastCenter)
            transform.panBy(CGPoint(x: center.x - pinchLastCenter.x, y: center.y - pinchLastCenter.y))
            viewport?.transform = transform
            pinchLastScale = recognizer.scale
            pinchLastCenter = center
        default:
            break
        }
    }

    override class var layerClass: AnyClass { CAMetalLayer.self }

    private func ensureKeyboardField() {
        guard keyboardField == nil else { return }
        let field = SoftwareKeyboardField()
        field.onKey = onKey
        // isHidden yerine alpha — hidden view bazı iOS sürümlerinde first responder olamıyor
        field.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        field.alpha = 0.01
        addSubview(field)
        keyboardField = field
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // updateUIView timing'i güvenilmez — window'a eklenir eklenmez klavye odağı alınır.
        if window != nil {
            if pinch.view == nil { addGestureRecognizer(pinch) }
            ensureKeyboardField()
            becomeFirstResponder()
        }
    }

    private weak var renderer: MetalRenderer?

    func attachRenderer(_ renderer: MetalRenderer?) {
        guard let renderer, let metalLayer = layer as? CAMetalLayer else { return }
        self.renderer = renderer
        renderer.attachExternalLayer(metalLayer)
        metalLayer.contentsScale = traitCollection.displayScale
        applyViewportToRenderer()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }
        engine.setViewSize(width: bounds.width, height: bounds.height)
        let scale = window?.screen.scale ?? traitCollection.displayScale
        renderer?.updateDrawableSize(CGSize(width: bounds.width * scale, height: bounds.height * scale))
        syncViewportGeometry()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        forward(touches, phase: .began, event: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        forward(touches, phase: .moved, event: event)
        scheduleLongPressCheck()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        forward(touches, phase: .ended, event: event)
        longPressTimer?.invalidate()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        forward(touches, phase: .cancelled, event: event)
        longPressTimer?.invalidate()
    }

    // hardware keyboard — iPad klavye/trackpad kullanımı için uzak masaüstünde kritik.
    // first responder olmazsak press'ler bize ulaşmaz.
    private var heldHardwareKeys: Set<UInt32> = []

    override var canBecomeFirstResponder: Bool { true }
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            guard let key = press.key else { continue }
            let code = UInt32(key.keyCode.rawValue)
            if heldHardwareKeys.insert(code).inserted { onKey(code, true) }
            handled = true
        }
        if !handled { super.pressesBegan(presses, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !releaseHardware(presses) { super.pressesEnded(presses, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !releaseHardware(presses) { super.pressesCancelled(presses, with: event) }
    }

    override func resignFirstResponder() -> Bool {
        releaseAllHardwareKeys()
        return super.resignFirstResponder()
    }

    @discardableResult
    private func releaseHardware(_ presses: Set<UIPress>) -> Bool {
        var handled = false
        for press in presses {
            guard let key = press.key else { continue }
            let code = UInt32(key.keyCode.rawValue)
            if heldHardwareKeys.remove(code) != nil { onKey(code, false) }
            handled = true
        }
        return handled
    }

    private func releaseAllHardwareKeys() {
        for code in heldHardwareKeys { onKey(code, false) }
        heldHardwareKeys.removeAll()
    }

    private func forward(_ touches: Set<UITouch>, phase: TouchSample.Phase, event: UIEvent?) {
        if pinching {
            // tüm parmaklar kalkınca jest motoru temiz başlar
            if phase == .ended || phase == .cancelled {
                for touch in touches { touchIds.removeValue(forKey: ObjectIdentifier(touch)) }
                if touchIds.isEmpty { pinching = false; engine.reset() }
            }
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let total = event?.allTouches?.count ?? touches.count
        handleDirect(touches, phase: phase, totalTouches: total)
        // tek parmak dokunmatik modda hareketi handleDirect götürür; motor her karede dönmez
        if directTouch && total <= 1 && phase == .moved { return }
        for touch in touches {
            let key = ObjectIdentifier(touch)
            if phase == .began, touchIds[key] == nil {
                touchIds[key] = nextId
                nextId += 1
            }
            guard let id = touchIds[key] else { continue }
            let point = touch.location(in: self)
            let sample = TouchSample(id: id, phase: phase, x: point.x, y: point.y, time: now)
            onOutputs(engine.handle(sample))
            if phase == .ended || phase == .cancelled {
                touchIds.removeValue(forKey: key)
            }
        }
        if phase == .began {
            scheduleLongPressCheck()
        }
    }

    private func scheduleLongPressCheck() {
        longPressTimer?.invalidate()
        guard let deadline = engine.longPressDeadline else { return }
        let delay = max(0.0, deadline - ProcessInfo.processInfo.systemUptime)
        longPressTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let outputs = self.engine.longPressFired()
                if self.directTouch {
                    let held = outputs.contains { if case .buttonDown = $0 { true } else { false } }
                    if held, !self.directDragging, !self.directPanning {
                        self.directDragging = true
                        var events: [InputEvent] = []
                        // Pan-yapılabilir viewport'ta başlangıç move'u tap/pan kararını
                        // beklemek için ertelenmişti; uzun basma input drag'ine dönüştüyse
                        // tuş basılmadan önce imleç ilk dokunma noktasına konumlanmalı.
                        if self.prefersViewportPan(), let start = self.directStart,
                           let move = self.remotePoint(start.point) {
                            events.append(move)
                        }
                        events.append(.mouseButton(button: 0, down: true))
                        self.onDirect(events, false)
                    }
                } else {
                    self.onOutputs(outputs)
                }
            }
        }
    }
}


// MARK: - Yazılım klavyesi giriş alanı

/// iPhone/iPad yazılım klavyesinden gelen metni HID key event'lerine çeviren
/// gizli text field. Standart teknik: alan hep tek sentinel karakter tutar,
/// insertion/deletion delegate'te yakalanıp key event'e çevrilir — alan boş
/// kalırsa backspace event'i üretilemez.
final class SoftwareKeyboardField: UITextField, UITextFieldDelegate {
    var onKey: (UInt32, Bool) -> Void = { _, _ in }

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        text = " "
        autocorrectionType = .no
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        keyboardType = .asciiCapable
        returnKeyType = .default
    }

    required init?(coder: NSCoder) { fatalError() }

    func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
        if string.isEmpty {
            // silme — backspace HID usage 0x2A
            emitKey(0x2A)
        } else {
            for scalar in string {
                emitChar(scalar)
            }
        }
        // sentinel korunur — bir sonraki backspace'in üretilebilmesi için
        DispatchQueue.main.async { [weak self] in
            if self?.text != " " { self?.text = " " }
        }
        return false
    }

    private func emitKey(_ usage: UInt32, shift: Bool = false) {
        // shift gerektiren karakterlerde sıra: shiftDown keyDown keyUp shiftUp —
        // wire sıra garantili, host aynı sırayla inject eder
        if shift { onKey(0xE1, true) }
        onKey(usage, true)
        onKey(usage, false)
        if shift { onKey(0xE1, false) }
    }

    /// ASCII karakteri US-layout HID usage + shift durumuna çevirir.
    /// Uluslararası karakterler taşınmaz — host kendi layout'unda çözer,
    /// remote-desktop standardı budur.
    private func emitChar(_ char: Character) {
        for event in KeyText.events(for: String(char)) {
            if case .key(let usage, let down) = event { onKey(usage, down) }
        }
    }

}
#endif
