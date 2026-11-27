import AppKit
import CoreGraphics
import Foundation
import RifloCore

struct CursorShape: Sendable {
    var hash: UInt64
    var hotspotX: Int16
    var hotspotY: Int16
    var width: Int
    var height: Int
    var rgba: Data
}

final class CursorTracker: @unchecked Sendable {
    private var timer: Timer?
    private var lastX: Int32 = -1
    private var lastY: Int32 = -1
    private var lastHash: UInt64 = 0
    private var shapeTick = 0
    private var latest: CursorShape?
    private let lock = NSLock()
    private let send: @Sendable (Int32, Int32) -> Void
    private let sendShape: @Sendable (CursorShape) -> Void

    init(screenWidth: CGFloat, screenHeight: CGFloat, send: @escaping @Sendable (Int32, Int32) -> Void, sendShape: @escaping @Sendable (CursorShape) -> Void) {
        self.screenWidth = screenWidth
        self.screenHeight = screenHeight
        self.send = send
        self.sendShape = sendShape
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

    /// Yeni oturum son biçimi kaçırmasın.
    func resend() {
        lock.lock()
        let shape = latest
        lock.unlock()
        if let shape { sendShape(shape) }
    }

    private func poll() {
        let location = NSEvent.mouseLocation
        guard screenWidth > 0, screenHeight > 0 else { return }
        let normalizedX = Int32((location.x / screenWidth) * 65535.0)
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
        shapeTick += 1
        if shapeTick % 4 == 0 {
            sampleShape()
        }
    }

    private func sampleShape() {
        guard let cursor = NSCursor.currentSystem else { return }
        let image = cursor.image
        var proposed = NSRect(origin: .zero, size: image.size)
        guard let cg = image.cgImage(forProposedRect: &proposed, context: nil, hints: nil) else { return }
        let width = cg.width
        let height = cg.height
        guard width > 0, height > 0, width <= 256, height <= 256 else { return }
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = rgba.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return }
        let scale = image.size.width > 0 ? CGFloat(width) / image.size.width : 1
        let hotspotX = Int16(clamping: Int((cursor.hotSpot.x * scale).rounded()))
        let hotspotY = Int16(clamping: Int((cursor.hotSpot.y * scale).rounded()))
        let hash = Self.fnv(rgba, width: width, height: height, hotspotX: hotspotX, hotspotY: hotspotY)
        lock.lock()
        let same = hash == lastHash
        if !same { lastHash = hash }
        lock.unlock()
        guard !same else { return }
        let shape = CursorShape(hash: hash, hotspotX: hotspotX, hotspotY: hotspotY, width: width, height: height, rgba: Data(rgba))
        lock.lock()
        latest = shape
        lock.unlock()
        sendShape(shape)
    }

    private static func fnv(_ bytes: [UInt8], width: Int, height: Int, hotspotX: Int16, hotspotY: Int16) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        func mix(_ byte: UInt8) {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        mix(UInt8(width >> 8))
        mix(UInt8(width & 0xff))
        mix(UInt8(height >> 8))
        mix(UInt8(height & 0xff))
        for byte in bytes { mix(byte) }
        mix(UInt8(bitPattern: Int8(truncatingIfNeeded: hotspotX >> 8)))
        mix(UInt8(bitPattern: Int8(truncatingIfNeeded: hotspotX)))
        mix(UInt8(bitPattern: Int8(truncatingIfNeeded: hotspotY >> 8)))
        mix(UInt8(bitPattern: Int8(truncatingIfNeeded: hotspotY)))
        return hash
    }

    func stop() {
        DispatchQueue.main.async { [weak self] in
            self?.timer?.invalidate()
            self?.timer = nil
        }
    }
}
