#if os(iOS)
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import QuartzCore
import RifloCore
import RifloMedia
import RifloTouch

/// Uzak masaüstü oturum görünümü — Metal yüzeyi + trackpad gesture katmanı.
public struct SessionView: View {
    @ObservedObject var controller: ClientSessionController
    @Environment(\.scenePhase) private var scenePhase
    @State private var showFilePicker = false
    @State private var softwareKeyboardVisible = false

    public init(controller: ClientSessionController) {
        self.controller = controller
    }

    public var body: some View {
        GestureCaptureView(controller: controller, softwareKeyboardVisible: softwareKeyboardVisible)
            .accessibilityIdentifier("riflo-session-surface")
            .ignoresSafeArea()
            .overlay(alignment: .bottom) {
                HStack(spacing: 8) {
                    if controller.decodedFrameCount > 0 {
                        Text("\(controller.decodedFrameCount) kare")
                            .font(.caption2)
                            .padding(6)
                            .background(.ultraThinMaterial, in: Capsule())
                            .accessibilityIdentifier("riflo-video-frames")
                    }
                    if controller.receivedAudioFrames > 0 {
                        Text("ses")
                            .font(.caption2)
                            .padding(6)
                            .background(.ultraThinMaterial, in: Capsule())
                            .accessibilityIdentifier("riflo-audio-active")
                    }
                }
                .padding(.bottom, 8)
            }
            .overlay {
                if controller.cursorVisible {
                    GeometryReader { geometry in
                        Image(systemName: "arrow.up.left.circle.fill")
                            .foregroundStyle(.white)
                            .shadow(radius: 2)
                            .accessibilityIdentifier("riflo-remote-cursor")
                            .position(
                                x: controller.cursorX * geometry.size.width,
                                y: controller.cursorY * geometry.size.height
                            )
                    }
                    .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topLeading) {
                if controller.state == .connected {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(networkColor)
                            .frame(width: 6, height: 6)
                        Text("ağ \(controller.rttText ?? "—")")
                        Text("ekran \(controller.latencyText ?? "—")")
                        if let fps = controller.fpsText {
                            Text(fps)
                        }
                        Text(controller.connectionKind)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .font(.system(size: 10, design: .monospaced).monospacedDigit())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 8)
                    .padding(.leading, 10)
                    .accessibilityIdentifier("riflo-session-metrics")
                }
            }
            .overlay(alignment: .top) {
                if controller.state != .connected {
                    Text(statusText)
                        .font(.caption)
                        .padding(8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.top, 8)
                }
            }
            .overlay(alignment: .topTrailing) {
                if controller.state == .connected {
                    VStack(spacing: 8) {
                        if let progress = controller.transferProgressText {
                            Text(progress)
                                .font(.caption2)
                                .padding(6)
                                .background(.ultraThinMaterial, in: Capsule())
                                .accessibilityIdentifier("riflo-transfer-progress")
                        }
                        if controller.monitors.count > 1 {
                            Menu {
                                Picker("Monitör", selection: Binding(
                                    get: { controller.activeMonitor },
                                    set: { controller.selectMonitor($0) }
                                )) {
                                    ForEach(controller.monitors, id: \.monitor_id) { monitor in
                                        Text("Monitör \(monitor.monitor_id + 1)").tag(monitor.monitor_id)
                                    }
                                }
                            } label: {
                                Image(systemName: "rectangle.on.rectangle")
                                    .padding(8)
                                    .background(.ultraThinMaterial, in: Circle())
                            }
                            .accessibilityIdentifier("riflo-monitor-menu")
                        }
                        Menu {
                            Picker("Kalite", selection: $controller.quality) {
                                Text("Akıcı").tag(UInt8(0))
                                Text("Dengeli").tag(UInt8(1))
                                Text("Keskin").tag(UInt8(2))
                            }
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                                .padding(8)
                                .background(.ultraThinMaterial, in: Circle())
                        }
                        .accessibilityIdentifier("riflo-quality-menu")
                        Button {
                            controller.disconnect()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 12, weight: .semibold))
                                .padding(8)
                                .background(.ultraThinMaterial, in: Circle())
                        }
                        .accessibilityLabel("Bağlantıyı kes")
                        .accessibilityIdentifier("riflo-disconnect-button")
                        Button {
                            controller.setAudioMuted(!controller.audioMuted)
                        } label: {
                            Image(systemName: controller.audioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .padding(8)
                                .background(.ultraThinMaterial, in: Circle())
                        }
                        .accessibilityLabel(controller.audioMuted ? "Sesi aç" : "Sesi kapat")
                        .accessibilityIdentifier("riflo-audio-toggle")
                        Button {
                            softwareKeyboardVisible.toggle()
                        } label: {
                            Image(systemName: "keyboard")
                                .padding(8)
                                .background(.ultraThinMaterial, in: Circle())
                                .foregroundStyle(softwareKeyboardVisible ? RifloTheme.accent : .primary)
                        }
                        .accessibilityLabel(softwareKeyboardVisible ? "Klavyeyi gizle" : "Klavyeyi göster")
                        .accessibilityIdentifier("riflo-keyboard-toggle")
                        Button {
                            showFilePicker = true
                        } label: {
                            Image(systemName: "doc.badge.arrow.up")
                                .padding(8)
                                .background(.ultraThinMaterial, in: Circle())
                        }
                        .accessibilityIdentifier("riflo-send-file-button")
                    }
                    .padding(.top, 8)
                    .padding(.trailing, 10)
                }
            }
            .alert("Dosya alınsın mı?", isPresented: offerPresented) {
                Button("Kabul") { controller.acceptIncomingOffer() }
                Button("Reddet", role: .cancel) { controller.rejectIncomingOffer() }
            } message: {
                if let offer = controller.incomingOffer {
                    Text("\(offer.name) — \(String(format: "%.1f", Double(offer.size) / 1_048_576.0)) MB")
                }
            }
            .fileImporter(isPresented: $showFilePicker, allowedContentTypes: [.item]) { result in
                if case .success(let url) = result {
                    controller.sendFile(url: url)
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    controller.syncClipboardToHost()
                }
            }
    }

    private var networkColor: Color {
        guard let rtt = controller.rttMs else { return .secondary }
        if rtt < 40 { return RifloTheme.online }
        if rtt < 100 { return RifloTheme.warning }
        return RifloTheme.danger
    }

    private var offerPresented: Binding<Bool> {
        Binding(
            get: { controller.incomingOffer != nil },
            set: { if !$0 { controller.incomingOffer = nil } }
        )
    }

    private var statusText: String {
        switch controller.state {
        case .idle: return "Bağlantı yok"
        case .connecting: return "Bağlanıyor…"
        case .connected: return ""
        case .failed(let message): return "Hata: \(message)"
        }
    }
}

/// Gesture motoru çıkışını wire input event'ine çevirir.
func inputEvent(from output: GestureOutput) -> InputEvent? {
    switch output {
    case .cursorRelative(let dx, let dy):
        return .mouseMoveRelative(dx: dx, dy: dy)
    case .cursorAbsolute(let xNorm, let yNorm):
        return .mouseMoveAbsolute(x: Int32(xNorm * 65535), y: Int32(yNorm * 65535))
    case .buttonDown(let button):
        return .mouseButton(button: button, down: true)
    case .buttonUp(let button):
        return .mouseButton(button: button, down: false)
    case .click(let button):
        // click down+up çifti — host tarafı tekil event bekler; down gönder, up gesture akışında gelir
        return .mouseButton(button: button, down: true)
    case .doubleClick(let button):
        return .mouseButton(button: button, down: true)
    case .scroll(let deltaX, let deltaY):
        return .scroll(dx: Int16(clamping: Int(deltaX)), dy: Int16(clamping: Int(deltaY)))
    }
}

/// UIKit dokunma yakalama + Metal yüzeyi — SwiftUI'dan daha düşük gecikmeli yol.
struct GestureCaptureView: UIViewRepresentable {
    let controller: ClientSessionController

    /// yazılım klavyesi görünürlüğü — toolbar toggle'ı dışarıdan bağlanır
    var softwareKeyboardVisible: Bool = false

    func makeUIView(context: Context) -> TouchCaptureView {
        let view = TouchCaptureView()
        view.isMultipleTouchEnabled = true
        view.attachRenderer(controller.metalRenderer)
        view.onOutputs = { outputs in
            for output in outputs {
                if let event = inputEvent(from: output) {
                    controller.sendGestureInput(event)
                }
            }
        }
        view.onKey = { usage, down in
            controller.sendGestureInput(.key(usageId: usage, down: down))
        }
        return view
    }

    func updateUIView(_ uiView: TouchCaptureView, context: Context) {
        if softwareKeyboardVisible {
            // yazılım klavye isteniyor — gizli alan odağı alınca klavye açılır;
            // dokunma yüzeyi hardware-key odağını korur, çakışmazlar
            uiView.keyboardField?.becomeFirstResponder()
        } else {
            uiView.keyboardField?.resignFirstResponder()
            if uiView.window != nil, !uiView.isFirstResponder {
                uiView.becomeFirstResponder()
            }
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
            ensureKeyboardField()
            becomeFirstResponder()
        }
    }

    func attachRenderer(_ renderer: MetalRenderer) {
        guard let metalLayer = layer as? CAMetalLayer else { return }
        // renderer kendi layer'ını yönetir — view layer'ına boyut/ölçek delege edilir
        renderer.attachExternalLayer(metalLayer)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.width > 0, bounds.height > 0 {
            engine.setViewSize(width: bounds.width, height: bounds.height)
        }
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
        if let (usage, shift) = SoftwareKeyboardField.hidUsage(for: char) {
            emitKey(usage, shift: shift)
        }
    }

    static func hidUsage(for char: Character) -> (UInt32, Bool)? {
        switch char {
        case "a"..."z":
            return (0x04 + UInt32(char.asciiValue! - Character("a").asciiValue!), false)
        case "A"..."Z":
            return (0x04 + UInt32(char.asciiValue! - Character("A").asciiValue!), true)
        case "1"..."9":
            return (0x1E + UInt32(char.asciiValue! - Character("1").asciiValue!), false)
        case "0": return (0x27, false)
        case "\n": return (0x28, false)  // return
        case "\t": return (0x2B, false)  // tab
        case " ": return (0x2C, false)    // space
        case "-": return (0x2D, false)
        case "=": return (0x2E, false)
        case "[": return (0x2F, false)
        case "]": return (0x30, false)
        case "\\": return (0x31, false)
        case ";": return (0x33, false)
        case "'": return (0x34, false)
        case "`": return (0x35, false)
        case ",": return (0x36, false)
        case ".": return (0x37, false)
        case "/": return (0x38, false)
        // shift'li semboller — US layout
        case "!": return (0x1E, true)
        case "@": return (0x1F, true)
        case "#": return (0x20, true)
        case "$": return (0x21, true)
        case "%": return (0x22, true)
        case "^": return (0x23, true)
        case "&": return (0x24, true)
        case "*": return (0x25, true)
        case "(": return (0x26, true)
        case ")": return (0x27, true)
        case "_": return (0x2D, true)
        case "+": return (0x2E, true)
        case "{": return (0x2F, true)
        case "}": return (0x30, true)
        case "|": return (0x31, true)
        case ":": return (0x33, true)
        case "\"": return (0x34, true)
        case "~": return (0x35, true)
        case "<": return (0x36, true)
        case ">": return (0x37, true)
        case "?": return (0x38, true)
        default: return nil
        }
    }
}


#endif
