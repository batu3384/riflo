import CoreImage
import CoreVideo
import Foundation
#if os(macOS)
import AppKit
public typealias PlatformImage = NSImage
#else
import UIKit
public typealias PlatformImage = UIImage
#endif

/// Son oturum önizlemeleri — küçük, yalnızca yerel JPEG. Ağa gönderilmez, loglanmaz;
/// iOS'ta yedeğe girmez ve dosya koruması altındadır.
public enum PreviewStore {
    private static let key = "riflo.storeSessionPreviews"
    private static let context = CIContext()

    static var enabled: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    public static func image(peerId: String) -> PlatformImage? {
        guard enabled, !peerId.isEmpty,
              let data = try? Data(contentsOf: fileUrl(peerId: peerId)) else { return nil }
        return PlatformImage(data: data)
    }

    static func save(pixelBuffer: CVPixelBuffer, peerId: String) {
        guard enabled, !peerId.isEmpty else { return }
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        guard image.extent.width > 0 else { return }
        let scale = min(1.0, 640.0 / image.extent.width)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let data = context.jpegRepresentation(of: scaled, colorSpace: colorSpace,
                                                    options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.7])
        else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var url = fileUrl(peerId: peerId)
            #if os(iOS)
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
            #else
            try data.write(to: url, options: .atomic)
            #endif
            _ = url
        } catch {}
        NotificationCenter.default.post(name: .rifloPreviewUpdated, object: peerId)
    }

    public static func remove(peerId: String) {
        try? FileManager.default.removeItem(at: fileUrl(peerId: peerId))
    }

    public static func removeAll() {
        try? FileManager.default.removeItem(at: directory)
        NotificationCenter.default.post(name: .rifloPreviewUpdated, object: nil)
    }

    private static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Riflo/SessionPreviews", isDirectory: true)
    }

    private static func fileUrl(peerId: String) -> URL {
        directory.appendingPathComponent("\(peerId.filter(\.isHexDigit)).jpg")
    }
}

public extension Notification.Name {
    static let rifloPreviewUpdated = Notification.Name("riflo.previewUpdated")
}
