#if os(macOS)
import CoreImage
import CoreVideo
import Foundation

public struct SpanPlacement: Equatable, Sendable {
    public var display: CGRect
    public var content: CGRect

    public init(display: CGRect, content: CGRect) {
        self.display = display
        self.content = content
    }
}

public enum SpanMap {
    /// 0…65535 noktasını, tuvaldeki içerik dikdörtgeninden ekranın global noktasına çevirir.
    public static func screenPoint(x: Int32, y: Int32, placements: [SpanPlacement]) -> CGPoint? {
        guard !placements.isEmpty else { return nil }
        let nx = CGFloat(x) / 65535
        let ny = CGFloat(y) / 65535
        let point = CGPoint(x: nx, y: ny)
        let index = placements.firstIndex { $0.content.contains(point) }
            ?? placements.enumerated().min { lhs, rhs in
                distance(lhs.element.content, point) < distance(rhs.element.content, point)
            }?.offset
        guard let index else { return nil }
        let placement = placements[index]
        let rect = placement.content
        let localX = min(max((nx - rect.minX) / max(rect.width, 0.0001), 0), 1)
        let localY = min(max((ny - rect.minY) / max(rect.height, 0.0001), 0), 1)
        return CGPoint(
            x: placement.display.minX + localX * placement.display.width,
            y: placement.display.minY + localY * placement.display.height
        )
    }

    private static func distance(_ rect: CGRect, _ point: CGPoint) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return dx * dx + dy * dy
    }
}

public struct LatencySummary: Equatable, Sendable {
    public var minimum: Double
    public var median: Double
    public var maximum: Double
    public var average: Double
    public var count: Int

    public static func make(_ samples: [Double]) -> LatencySummary? {
        let kept = samples.filter { $0 >= 0 }
        guard !kept.isEmpty else { return nil }
        let sorted = kept.sorted()
        let mid = sorted.count / 2
        let median = sorted.count.isMultiple(of: 2)
            ? (sorted[mid - 1] + sorted[mid]) / 2
            : sorted[mid]
        let average = kept.reduce(0, +) / Double(kept.count)
        return LatencySummary(
            minimum: sorted[0],
            median: median,
            maximum: sorted[sorted.count - 1],
            average: average,
            count: kept.count
        )
    }
}

/// İki ekranı tek karede yan yana yerleştirir. İçerik dikdörtgenleri 0…1, üst-sol orijin.
public final class DisplayCompositor {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var output: CVPixelBuffer?

    public init() {}

    public func composite(
        left: CVPixelBuffer,
        right: CVPixelBuffer,
        width: Int,
        height: Int,
        pixelFormat: OSType
    ) -> (buffer: CVPixelBuffer, placements: [CGRect])? {
        guard width > 4, height > 4 else { return nil }
        if output == nil
            || CVPixelBufferGetWidth(output!) != width
            || CVPixelBufferGetHeight(output!) != height
            || CVPixelBufferGetPixelFormatType(output!) != pixelFormat {
            var buffer: CVPixelBuffer?
            let attrs: [CFString: Any] = [
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
                kCVPixelBufferMetalCompatibilityKey: true
            ]
            CVPixelBufferCreate(kCFAllocatorDefault, width, height, pixelFormat, attrs as CFDictionary, &buffer)
            output = buffer
        }
        guard let output else { return nil }
        let half = CGFloat(width / 2)
        let canvas = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        let leftFit = Self.aspectFit(
            CGSize(width: CVPixelBufferGetWidth(left), height: CVPixelBufferGetHeight(left)),
            in: CGRect(x: 0, y: 0, width: half, height: canvas.height)
        )
        let rightFit = Self.aspectFit(
            CGSize(width: CVPixelBufferGetWidth(right), height: CVPixelBufferGetHeight(right)),
            in: CGRect(x: half, y: 0, width: canvas.width - half, height: canvas.height)
        )
        let leftImage = Self.placed(CIImage(cvPixelBuffer: left), fit: leftFit, canvasHeight: canvas.height)
        let rightImage = Self.placed(CIImage(cvPixelBuffer: right), fit: rightFit, canvasHeight: canvas.height)
        let black = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height))
        let image = rightImage.composited(over: leftImage).composited(over: black)
        context.render(image, to: output, bounds: CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height), colorSpace: CGColorSpaceCreateDeviceRGB())
        let leftNorm = CGRect(
            x: leftFit.minX / canvas.width,
            y: leftFit.minY / canvas.height,
            width: leftFit.width / canvas.width,
            height: leftFit.height / canvas.height
        )
        let rightNorm = CGRect(
            x: rightFit.minX / canvas.width,
            y: rightFit.minY / canvas.height,
            width: rightFit.width / canvas.width,
            height: rightFit.height / canvas.height
        )
        return (output, [leftNorm, rightNorm])
    }

    private static func aspectFit(_ size: CGSize, in bounds: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return bounds }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(
            x: bounds.minX + (bounds.width - fitted.width) / 2,
            y: bounds.minY + (bounds.height - fitted.height) / 2,
            width: fitted.width,
            height: fitted.height
        )
    }

    /// Üst-sol fit dikdörtgenini CI'nin alt-sol tuvaline taşır.
    private static func placed(_ image: CIImage, fit: CGRect, canvasHeight: CGFloat) -> CIImage {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return image }
        let scaleX = fit.width / extent.width
        let scaleY = fit.height / extent.height
        let ciY = canvasHeight - fit.maxY
        return image.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
            .transformed(by: CGAffineTransform(translationX: fit.minX, y: ciY))
    }
}
#endif
