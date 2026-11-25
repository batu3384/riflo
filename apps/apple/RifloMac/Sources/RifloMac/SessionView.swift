import AppKit
import RifloCore
import RifloMedia
import SwiftUI

struct SessionView: View {
    let controller: ClientSessionController
    @Environment(AppState.self) private var appState

    var body: some View {
        ZStack {
            MetalSessionView(controller: controller)
                .background(Color.black)

            if controller.disconnected {
                Color.black.opacity(0.72).ignoresSafeArea()
                VStack(spacing: 16) {
                    Image(systemName: "network.slash")
                        .font(.system(size: 40))
                        .foregroundStyle(.red)
                    Text("Bağlantı koptu")
                        .font(.headline)
                    Text("Ağ değişikliği veya karşı tarafın kapanması bağlantıyı sonlandırdı.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 12) {
                        Button("Yeniden Bağlan") {
                            appState.reconnect(device: controller.device)
                        }
                        .buttonStyle(.borderedProminent)
                        Button("Kapat") {
                            appState.disconnect(peerId: controller.device.peerId)
                        }
                    }
                }
                .padding(28)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }

            if controller.cursorVisible {
                GeometryReader { geometry in
                    RemoteCursorView()
                        .position(
                            x: controller.cursorX * geometry.size.width,
                            y: controller.cursorY * geometry.size.height
                        )
                }
                .allowsHitTesting(false)
            }

            VStack {
                HStack {
                    Spacer()
                    HudPill(controller: controller, onDisconnect: {
                        appState.disconnect(peerId: controller.device.peerId)
                    })
                    .padding(.top, 10)
                    Spacer()
                }
                if let offer = controller.incomingOffer {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.down.doc.fill")
                            .foregroundStyle(.white.opacity(0.85))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(offer.name)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text(String(format: "%.1f MB", Double(offer.size) / 1_048_576.0))
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.6))
                        }
                        Button("Kabul") { controller.acceptIncomingOffer() }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color(red: 0.11, green: 0.44, blue: 0.59), in: Capsule())
                        Button("Reddet") { controller.rejectIncomingOffer() }
                            .buttonStyle(.plain)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.8))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.white.opacity(0.12), in: Capsule())
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
                    .padding(.top, 6)
                }
                if let progress = controller.transferProgressText {
                    Text(progress)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(.top, 6)
                }
                Spacer()
            }
        }
        .background(Color.black)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url {
                        Task { @MainActor in
                            controller.sendFile(url: url)
                        }
                    }
                }
            }
            return true
        }
        .onDisappear {
            controller.stop()
        }
    }
}

struct HudPill: View {
    let controller: ClientSessionController
    let onDisconnect: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 14) {
            Text(controller.device.name.isEmpty ? controller.device.peerId.prefix(8) : controller.device.name.prefix(16))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))

            if let rtt = controller.rttText {
                Text(rtt)
                    .font(.system(size: 11, design: .monospaced).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7))
            }

            if let latency = controller.latencyText {
                Text("cam: \(latency)")
                    .font(.system(size: 11, design: .monospaced).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7))
            }

            if controller.monitors.count > 1 {
                Picker("", selection: Binding(
                    get: { controller.activeMonitor },
                    set: { controller.selectMonitor($0) }
                )) {
                    ForEach(controller.monitors, id: \.monitor_id) { monitor in
                        Text("Ekran \(monitor.monitor_id + 1)").tag(monitor.monitor_id)
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 100)
            }

            Picker("", selection: Binding(
                get: { controller.quality },
                set: { controller.setQuality($0) }
            )) {
                Text("Akıcı").tag(UInt8(0))
                Text("Dengeli").tag(UInt8(1))
                Text("Keskin").tag(UInt8(2))
            }
            .pickerStyle(.segmented)
            .frame(width: 170)

            Text(controller.codecText)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color(red: 0.17, green: 0.56, blue: 0.68))

            Button("Kes") {
                onDisconnect()
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color(red: 0.11, green: 0.44, blue: 0.59), in: Capsule())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(.black.opacity(0.55), in: Capsule())
        .overlay(Capsule().stroke(.white.opacity(0.12), lineWidth: 0.5))
        .opacity(hovering ? 1.0 : 0.0)
        .animation(.easeInOut(duration: 0.2), value: hovering)
        .onHover { hovering = $0 }
    }
}

final class MetalInputView: NSView {
    weak var controller: ClientSessionController?
    private var trackingAreaRef: NSTrackingArea?
    private var scrollRemainderX: Double = 0
    private var scrollRemainderY: Double = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    func attachMetalLayer(_ layer: CALayer) {
        layer.frame = bounds
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        self.layer?.addSublayer(layer)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        sendKey(event, down: true)
    }

    override func keyUp(with event: NSEvent) {
        sendKey(event, down: false)
    }

    override func flagsChanged(with event: NSEvent) {
        let usage = InputMapping.usageId(forMacKeyCode: event.keyCode)
        guard usage != 0 else { return }
        let down: Bool = switch event.keyCode {
        case 0x37, 0x36: event.modifierFlags.contains(.command)
        case 0x3B, 0x3E: event.modifierFlags.contains(.control)
        case 0x3A, 0x3D: event.modifierFlags.contains(.option)
        case 0x38, 0x3C: event.modifierFlags.contains(.shift)
        default: false
        }
        controller?.sendInput(.key(usageId: usage, down: down))
    }

    private func sendKey(_ event: NSEvent, down: Bool) {
        let usage = InputMapping.usageId(forMacKeyCode: event.keyCode)
        guard usage != 0 else { return }
        controller?.sendInput(.key(usageId: usage, down: down))
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        sendAbsolutePosition(point)
    }

    override func mouseDown(with event: NSEvent) {
        controller?.sendInput(.mouseButton(button: 0, down: true))
    }

    override func mouseUp(with event: NSEvent) {
        controller?.sendInput(.mouseButton(button: 0, down: false))
    }

    override func rightMouseDown(with event: NSEvent) {
        controller?.sendInput(.mouseButton(button: 1, down: true))
    }

    override func rightMouseUp(with event: NSEvent) {
        controller?.sendInput(.mouseButton(button: 1, down: false))
    }

    override func otherMouseDown(with event: NSEvent) {
        controller?.sendInput(.mouseButton(button: 2, down: true))
    }

    override func otherMouseUp(with event: NSEvent) {
        controller?.sendInput(.mouseButton(button: 2, down: false))
    }

    override func mouseDragged(with event: NSEvent) {
        mouseMoved(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        // Trackpad kesirli delta üretir; Int() kesimi küçük kaydırmaları sıfırlardı.
        // Kesirler akümüle edilip tam satır eşiğinde gönderilir.
        scrollRemainderX += event.scrollingDeltaX
        scrollRemainderY += event.scrollingDeltaY
        let dx = Int(scrollRemainderX.rounded(.towardZero))
        let dy = Int(scrollRemainderY.rounded(.towardZero))
        guard dx != 0 || dy != 0 else { return }
        scrollRemainderX -= Double(dx)
        scrollRemainderY -= Double(dy)
        controller?.sendInput(.scroll(dx: Int16(clamping: dx), dy: Int16(clamping: dy)))
    }

    private func sendAbsolutePosition(_ point: CGPoint) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let normalizedX = Int32((point.x / bounds.width) * 65535.0)
        let normalizedY = Int32(((bounds.height - point.y) / bounds.height) * 65535.0)
        controller?.sendInput(.mouseMoveAbsolute(x: normalizedX, y: normalizedY))
    }
}

struct MetalSessionView: NSViewRepresentable {
    let controller: ClientSessionController

    func makeNSView(context: Context) -> MetalInputView {
        let view = MetalInputView()
        view.controller = controller
        if let layer = controller.renderer?.layer {
            view.attachMetalLayer(layer)
        }
        DispatchQueue.main.async {
            view.window?.makeFirstResponder(view)
        }
        return view
    }

    func updateNSView(_ nsView: MetalInputView, context: Context) {
        if let layer = controller.renderer?.layer, layer.superlayer == nil {
            nsView.attachMetalLayer(layer)
        }
    }
}

struct RemoteCursorView: View {
    var body: some View {
        Image(systemName: "arrowtriangle.up.fill")
            .font(.system(size: 14))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.8), radius: 1.5, x: 0, y: 0.5)
    }
}
