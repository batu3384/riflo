import CoreGraphics
import Observation
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif
import RifloMedia

/// Oturum viewport'unun paylaşılan UI tarafı. Değer tipi transform burada
/// tek kaynak olarak tutulur; MetalRenderer'a imperative köprü closure'ı,
/// SwiftUI imleç katmanına ise Observation üzerinden aynı değer akar.
///
/// Mutasyonlar her zaman değerin tamamı değiştirilerek yapılmalı — böylece
/// `didSet` renderer köprüsünü ve Observation bildirimini birlikte çalıştırır.
@Observable
final class SessionViewport {
    var transform = ViewportTransform() {
        didSet { onTransformChange?(transform) }
    }

    /// Canvas tarafından kurulur; renderer imperative olduğu için SwiftUI
    /// observation zincirinin dışında kalır. Controller görünümü değil,
    /// yalnızca zayıf yakalayan köprü closure'ı tutar.
    @ObservationIgnored var onTransformChange: ((ViewportTransform) -> Void)?

    var zoomPercent: Int { Int((transform.zoom * 100).rounded()) }

    func setMode(_ mode: ViewportMode) {
        var next = transform
        next.setMode(mode)
        transform = next
    }

    /// Menü düğmeleri focal-point matematiğini görünüm merkezinden uygular.
    func zoomStep(_ factor: CGFloat) {
        var next = transform
        guard next.isValid else { return }
        let center = CGPoint(x: next.viewSize.width / 2, y: next.viewSize.height / 2)
        next.zoomAt(factor, focalPoint: center)
        transform = next
    }

    func resetZoom() {
        var next = transform
        guard next.isValid else { return }
        let center = CGPoint(x: next.viewSize.width / 2, y: next.viewSize.height / 2)
        next.setZoom(1, focalPoint: center)
        transform = next
    }
}

/// Host imlecinin biçimi. Konum oturumun imleç noktası; uç, görüntünün sıcak noktasıdır.
/// Pozisyon renderer ve input ile aynı ViewportTransform'den çözülür — zoom/pan
/// sırasında imleç videodan ayrışmaz.
struct RemoteCursorOverlay: View {
    let session: RemoteSession
    let viewport: SessionViewport

    var body: some View {
        GeometryReader { geometry in
            if let cursor = session.cursor {
                // Renderer authoritative'dir; stats bir tick geride kalabilir.
                let transform = viewport.transform.updatingGeometry(video: session.renderer?.videoSize ?? session.stats.videoSize, view: geometry.size)
                if transform.isValid {
                    let scale = Self.screenScale
                    let anchor = transform.viewPoint(forUnitPoint: cursor)
                    cursorBody(scale: scale)
                        .position(Self.center(anchor: anchor, image: session.cursorImage, hotspot: session.cursorHotspot, scale: scale))
                        .accessibilityIdentifier("riflo-remote-cursor")
                }
            }
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func cursorBody(scale: CGFloat) -> some View {
        if let image = session.cursorImage {
            Image(decorative: image, scale: scale)
        } else {
            Image(systemName: "cursorarrow")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white)
                .shadow(color: .black, radius: 0, x: 1, y: 1)
                .shadow(color: .black.opacity(0.85), radius: 1.5, y: 1)
        }
    }

    private static var screenScale: CGFloat {
        #if os(iOS)
        UIScreen.main.scale
        #else
        NSScreen.main?.backingScaleFactor ?? 2
        #endif
    }

    private static func center(anchor: CGPoint, image: CGImage?, hotspot: CGPoint, scale: CGFloat) -> CGPoint {
        guard let image else {
            return CGPoint(x: anchor.x + 6, y: anchor.y + 8)
        }
        let width = CGFloat(image.width) / scale
        let height = CGFloat(image.height) / scale
        return CGPoint(
            x: anchor.x - hotspot.x / scale + width / 2,
            y: anchor.y - hotspot.y / scale + height / 2
        )
    }
}
