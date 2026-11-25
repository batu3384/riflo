import AppKit
import CoreImage
import CoreVideo

/// Son oturum önizleme cache'i — küçük, yerel JPEG thumbnail'ler.
/// Video frame içeriği loglanmaz veya ağa gönderilmez; kullanıcı ayarı kapalıysa yazılmaz.
enum SessionPreviewStore {
    private static let key = "riflo.storeSessionPreviews"

    static var enabled: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    static func image(peerId: String) -> NSImage? {
        guard enabled, !peerId.isEmpty else { return nil }
        guard let data = try? Data(contentsOf: fileUrl(peerId: peerId)) else { return nil }
        return NSImage(data: data)
    }

    static func save(pixelBuffer: CVPixelBuffer, peerId: String) {
        guard enabled, !peerId.isEmpty else { return }
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return }
        let scale = min(1.0, 320.0 / extent.width)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.56]) else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: fileUrl(peerId: peerId), options: .atomic)
        } catch {}
    }

    static func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }

    private static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Riflo/SessionPreviews", isDirectory: true)
    }

    private static func fileUrl(peerId: String) -> URL {
        let safe = peerId.filter { $0.isHexDigit }
        return directory.appendingPathComponent("\(safe).jpg")
    }
}
