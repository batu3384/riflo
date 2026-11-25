#if os(iOS)
import SwiftUI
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

    public init(controller: ClientSessionController) {
        self.controller = controller
    }

    public var body: some View {
        GestureCaptureView(controller: controller)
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
                    HStack(spacing: 8) {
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
        if uiView.window != nil, !uiView.isFirstResponder {
            uiView.becomeFirstResponder()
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

    override class var layerClass: AnyClass { CAMetalLayer.self }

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

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // updateUIView timing'i güvenilmez — window'a eklenir eklenmez klavye odağı alınır.
        if window != nil {
            becomeFirstResponder()
        }
    }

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
#endif
