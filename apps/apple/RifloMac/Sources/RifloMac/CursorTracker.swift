import AppKit
import Foundation
import RifloCore

final class CursorTracker: @unchecked Sendable {
    private var timer: Timer?
    private var lastX: Int32 = -1
    private var lastY: Int32 = -1
    private let lock = NSLock()
    private let send: @Sendable (Int32, Int32) -> Void

    init(screenWidth: CGFloat, screenHeight: CGFloat, send: @escaping @Sendable (Int32, Int32) -> Void) {
        self.screenWidth = screenWidth
        self.screenHeight = screenHeight
        self.send = send
    }

    private let screenWidth: CGFloat
    private let screenHeight: CGFloat

    func start() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                self?.poll()
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    private func poll() {
        let location = NSEvent.mouseLocation
        guard screenWidth > 0, screenHeight > 0 else { return }
        let normalizedX = Int32((location.x / screenWidth) * 65535.0)
        // wire format is top-left origin (CGEvent/Windows); NSEvent is bottom-left
        let normalizedY = Int32(((screenHeight - location.y) / screenHeight) * 65535.0)
        lock.lock()
        let changed = normalizedX != lastX || normalizedY != lastY
        if changed {
            lastX = normalizedX
            lastY = normalizedY
        }
        lock.unlock()
        if changed {
            send(normalizedX, normalizedY)
        }
    }

    func stop() {
        DispatchQueue.main.async { [weak self] in
            self?.timer?.invalidate()
            self?.timer = nil
        }
    }
}
