#if os(macOS)
import AppKit
import Foundation
import RifloCore

/// macOS pano senkronu: 0,5 sn'de bir değişiklik kontrolü; uzaktan gelen içerik geri yankılanmaz.
/// Metin ve PNG görsel desteklenir — görsel varsa önceliklidir (kullanıcının gördüğü budur).

public final class ClipboardSync: @unchecked Sendable {
    /// 12 MB üzeri PNG'ler gönderilmez — pano akışı kilitlememeli (8K ekran görüntüsü sınırda).
    private static let maxPngBytes = 12 * 1024 * 1024

    private let pasteboard = NSPasteboard.general
    private var timer: Timer?
    private var lastChangeCount: Int = 0
    private var lastAppliedRemoteText: String?
    private var lastAppliedRemotePng: Data?
    private let lock = NSLock()
    private let send: @Sendable (ClipboardContent) -> Void

    public init(send: @escaping @Sendable (ClipboardContent) -> Void) {
        self.send = send
    }

    public func start() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lastChangeCount = self.pasteboard.changeCount
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                self?.poll()
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    private func poll() {
        let changeCount = pasteboard.changeCount
        guard changeCount != lastChangeCount else { return }
        lastChangeCount = changeCount

        // görsel önce: hem görsel hem metin taşıyan panolarda kullanıcının kopyaladığı görseldir
        if let png = readImage() {
            lock.lock()
            let isEcho = png == lastAppliedRemotePng
            lock.unlock()
            if !isEcho {
                send(.png(png))
                return
            }
        }
        guard let text = pasteboard.string(forType: .string), !text.isEmpty else { return }
        lock.lock()
        let lastRemote = lastAppliedRemoteText
        lock.unlock()
        if text == lastRemote {
            return
        }
        send(.text(text))
    }

    private func readImage() -> Data? {
        if let png = pasteboard.data(forType: .png), png.count <= Self.maxPngBytes {
            return png
        }
        // tiff yaygın macOS pano formatıdır — PNG'ye çevrilir
        if let tiff = pasteboard.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]),
           png.count <= Self.maxPngBytes {
            return png
        }
        return nil
    }

    public func applyRemote(_ content: ClipboardContent) {
        lock.lock()
        switch content {
        case .text(let text): lastAppliedRemoteText = text
        case .png(let data): lastAppliedRemotePng = data
        }
        lock.unlock()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            switch content {
            case .text(let text):
                if self.pasteboard.string(forType: .string) != text {
                    self.pasteboard.clearContents()
                    self.pasteboard.setString(text, forType: .string)
                }
            case .png(let data):
                self.pasteboard.clearContents()
                self.pasteboard.setData(data, forType: .png)
            }
            self.lastChangeCount = self.pasteboard.changeCount
        }
    }

    public func stop() {
        DispatchQueue.main.async { [weak self] in
            self?.timer?.invalidate()
            self?.timer = nil
        }
    }
}
#endif
