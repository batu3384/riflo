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
/// Eski sürümler son oturumun küçük ekran görüntüsünü kaydediyordu. Kartlarda artık
/// ekran içeriği gösterilmiyor; açılışta kalıntılar silinir.
public enum PreviewStore {
    public static func removeAll() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        guard let directory = base?.appendingPathComponent("Riflo/SessionPreviews", isDirectory: true) else { return }
        try? FileManager.default.removeItem(at: directory)
    }
}
