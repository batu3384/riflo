import CoreGraphics
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif
import RifloMedia

/// Host imlecinin biçimi. Konum oturumun imleç noktası; uç, görüntünün sıcak noktasıdır.
struct RemoteCursorOverlay: View {
    let session: RemoteSession

    var body: some View {
        GeometryReader { geometry in
            if let cursor = session.cursor {
                let fit = MetalRenderer.fittedRect(video: session.stats.videoSize, in: geometry.size)
                let scale = Self.screenScale
                cursorBody(scale: scale)
                    .position(Self.center(cursor: cursor, fit: fit, image: session.cursorImage, hotspot: session.cursorHotspot, scale: scale))
                    .accessibilityIdentifier("riflo-remote-cursor")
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

    private static func center(cursor: CGPoint, fit: CGRect, image: CGImage?, hotspot: CGPoint, scale: CGFloat) -> CGPoint {
        let originX = fit.minX + cursor.x * fit.width
        let originY = fit.minY + cursor.y * fit.height
        guard let image else {
            return CGPoint(x: originX + 6, y: originY + 8)
        }
        let width = CGFloat(image.width) / scale
        let height = CGFloat(image.height) / scale
        return CGPoint(
            x: originX - hotspot.x / scale + width / 2,
            y: originY - hotspot.y / scale + height / 2
        )
    }
}
