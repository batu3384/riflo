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
    /// Bir satırlık kaydırma için parmak yolu (pt).
    static let pointsPerLine: Double = 9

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
    var keyboardVisible: Bool
    var zoomResetToken = 0

    func makeUIView(context: Context) -> TouchCaptureView {
        let view = TouchCaptureView()
        view.isMultipleTouchEnabled = true
        view.backgroundColor = .black
        view.attachRenderer(session.renderer)
        var translator = GestureTranslator()
        view.onOutputs = { [weak session] outputs in
            let events = outputs.flatMap { translator.events(for: $0) }
            if !events.isEmpty { session?.send(events) }
        }
        view.onKey = { [weak session] usage, down in
            session?.send(.key(usageId: usage, down: down))
        }
        return view
    }

    func updateUIView(_ view: TouchCaptureView, context: Context) {
        if view.zoomResetToken != zoomResetToken {
            view.zoomResetToken = zoomResetToken
            view.resetZoom()
        }
        if keyboardVisible {
            view.keyboardField?.becomeFirstResponder()
        } else {
            view.keyboardField?.resignFirstResponder()
            if view.window != nil, !view.isFirstResponder { view.becomeFirstResponder() }
        }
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
    var zoomResetToken = 0
    /// İki parmak kıstırma: yakınlaştırma + kaydırma. Bu sırada jest motoru susar;
    /// yoksa kıstırma uzak tarafa kaydırma olarak giderdi.
    private var pinching = false
    private var zoom: CGFloat = 1
    private var offset: CGPoint = .zero
    private var pinchStartZoom: CGFloat = 1
    private var pinchStartOffset: CGPoint = .zero
    private var pinchStartCenter: CGPoint = .zero
    private lazy var pinch: UIPinchGestureRecognizer = {
        let recognizer = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesEnded = false
        return recognizer
    }()

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        guard let container = superview else { return }
        let center = recognizer.location(in: container)
        switch recognizer.state {
        case .began:
            pinching = true
            engine.reset()
            longPressTimer?.invalidate()
            pinchStartZoom = zoom
            pinchStartOffset = offset
            pinchStartCenter = center
        case .changed:
            let newZoom = min(max(pinchStartZoom * recognizer.scale, 1), 5)
            // kıstırma noktası sabit kalsın + parmak hareketi kaydırsın
            let ratio = newZoom / pinchStartZoom
            let mid = CGPoint(x: bounds.midX, y: bounds.midY)
            var next = CGPoint(
                x: (pinchStartOffset.x - (pinchStartCenter.x - mid.x)) * ratio + (pinchStartCenter.x - mid.x) + (center.x - pinchStartCenter.x),
                y: (pinchStartOffset.y - (pinchStartCenter.y - mid.y)) * ratio + (pinchStartCenter.y - mid.y) + (center.y - pinchStartCenter.y)
            )
            let limitX = bounds.width * (newZoom - 1) / 2
            let limitY = bounds.height * (newZoom - 1) / 2
            next.x = min(max(next.x, -limitX), limitX)
            next.y = min(max(next.y, -limitY), limitY)
            zoom = newZoom
            offset = next
            applyTransform()
        default:
            break
        }
    }

    private func applyTransform() {
        transform = CGAffineTransform(translationX: offset.x, y: offset.y).scaledBy(x: zoom, y: zoom)
    }

    func resetZoom() {
        zoom = 1
        offset = .zero
        UIView.animate(withDuration: 0.25) { self.applyTransform() }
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
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }
        engine.setViewSize(width: bounds.width, height: bounds.height)
        let scale = window?.screen.scale ?? traitCollection.displayScale
        renderer?.updateDrawableSize(CGSize(width: bounds.width * scale, height: bounds.height * scale))
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        forward(touches, phase: .began)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        forward(touches, phase: .moved)
        scheduleLongPressCheck()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        forward(touches, phase: .ended)
        longPressTimer?.invalidate()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        forward(touches, phase: .cancelled)
        longPressTimer?.invalidate()
    }

    // hardware keyboard — iPad klavye/trackpad kullanımı için uzak masaüstünde kritik.
    // first responder olmazsak press'ler bize ulaşmaz.
    override var canBecomeFirstResponder: Bool { true }
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            if let key = press.key {
                onKey(UInt32(key.keyCode.rawValue), true)
                handled = true
            }
        }
        if !handled { super.pressesBegan(presses, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            if let key = press.key {
                onKey(UInt32(key.keyCode.rawValue), false)
                handled = true
            }
        }
        if !handled { super.pressesEnded(presses, with: event) }
    }

    private func forward(_ touches: Set<UITouch>, phase: TouchSample.Phase) {
        if pinching {
            // tüm parmaklar kalkınca jest motoru temiz başlar
            if phase == .ended || phase == .cancelled {
                for touch in touches { touchIds.removeValue(forKey: ObjectIdentifier(touch)) }
                if touchIds.isEmpty { pinching = false; engine.reset() }
            }
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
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
            guard let self else { return }
            self.onOutputs(self.engine.longPressFired())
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
        if let (usage, shift) = KeyText.hidUsage(for: char) {
            emitKey(usage, shift: shift)
        }
    }

}
#endif
