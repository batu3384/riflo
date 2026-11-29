import CoreGraphics
import Foundation

/// Uzak videonun görünüm üzerindeki sunum modu.
public enum ViewportMode: Equatable, Sendable {
    /// En-boy oranını koruyan contain-fit; varsayılan davranış.
    case fit
    /// Bir video pikseli bir mantıksal görünüm noktası (%100).
    case actualSize
}

/// Renderer, girdi eşlemesi ve imleç katmanının paylaştığı kanonik viewport
/// dönüşümü. Koordinat uzayı sol-üst köşeli mantıksal görünüm noktasıdır:
/// `viewPoint = viewportOrigin + pan + videoPoint × scale`.
///
/// `zoom` seçili modun taban ölçeğini çarpar (%100 = 1). `pan`, videonun
/// merkezlenmiş konumuna göre taşmadır ve hiçbir eksende videonun dışına
/// boş alan açılmayacak şekilde clamp'lenir.
public struct ViewportTransform: Equatable, Sendable {
    public static let minimumZoom: CGFloat = 0.25
    public static let maximumZoom: CGFloat = 8

    public private(set) var videoSize: CGSize
    public private(set) var viewSize: CGSize
    public private(set) var mode: ViewportMode
    public private(set) var zoom: CGFloat
    public private(set) var pan: CGPoint

    public init(videoSize: CGSize = .zero, viewSize: CGSize = .zero, mode: ViewportMode = .fit) {
        self.videoSize = videoSize
        self.viewSize = viewSize
        self.mode = mode
        self.zoom = 1
        self.pan = .zero
        self.pan = clampedPan(self.pan)
    }

    public var isValid: Bool {
        videoSize.width > 0 && videoSize.height > 0 && viewSize.width > 0 && viewSize.height > 0
    }

    /// Modun zoom çarpanı öncesi ölçeği (görünüm noktası / video pikseli).
    public var baseScale: CGFloat {
        guard isValid else { return 0 }
        switch mode {
        case .fit:
            return min(viewSize.width / videoSize.width, viewSize.height / videoSize.height)
        case .actualSize:
            return 1
        }
    }

    /// Efektif ölçek — viewport formülündeki `scale`.
    public var scale: CGFloat { baseScale * zoom }

    public var contentSize: CGSize {
        CGSize(width: videoSize.width * scale, height: videoSize.height * scale)
    }

    /// Pan öncesi merkezlenmiş video orijini.
    public var viewportOrigin: CGPoint {
        let content = contentSize
        return CGPoint(x: (viewSize.width - content.width) / 2, y: (viewSize.height - content.height) / 2)
    }

    /// Videonun görünümdeki eksen-hizalı çerçevesi. Büyükse taşan kısım
    /// renderer tarafından kırpılır; küçükse kalan alan letterbox'tır.
    public var videoRect: CGRect {
        guard isValid, scale > 0 else { return .zero }
        let origin = viewportOrigin
        let content = contentSize
        return CGRect(x: origin.x + pan.x, y: origin.y + pan.y, width: content.width, height: content.height)
    }

    /// Gerçekten kaydırılabilir viewport — içerik en az bir eksende görünümü aşıyor.
    public var canPan: Bool {
        guard isValid else { return false }
        let content = contentSize
        return content.width > viewSize.width + 0.001 || content.height > viewSize.height + 0.001
    }

    /// Video/görünüm geometrisi değiştiğinde çağrılır. Kullanıcı seçimleri
    /// korunur; pan yeni sınırlara göre yeniden clamp'lenir.
    public mutating func updateGeometry(video: CGSize, view: CGSize) {
        videoSize = video
        viewSize = view
        pan = clampedPan(pan)
    }

    /// `updateGeometry`nin değer-döndüren biçimi — SwiftUI result builder'larında
    /// mutation expression kullanmadan resolved kopya üretir.
    public func updatingGeometry(video: CGSize, view: CGSize) -> ViewportTransform {
        var copy = self
        copy.updateGeometry(video: video, view: view)
        return copy
    }

    /// Mod seçimi kanonik başlangıca döner: zoom 1, pan merkez. Böylece
    /// fit düğmesi her zaman güvenilir reset aksiyonudur.
    public mutating func setMode(_ mode: ViewportMode) {
        self.mode = mode
        zoom = 1
        pan = .zero
    }

    /// `factor` kadar sürekli zoom; `focalPoint` altındaki video noktası
    /// clamp engellemedikçe görünümde sabit kalır.
    public mutating func zoomAt(_ factor: CGFloat, focalPoint: CGPoint) {
        guard isValid, factor.isFinite, factor > 0 else { return }
        let nextZoom = min(max(zoom * factor, Self.minimumZoom), Self.maximumZoom)
        applyZoom(nextZoom, focalPoint: focalPoint)
    }

    /// Zoom çarpanını doğrudan hedef değere taşır. Menu/reset adımları incremental
    /// bölen hataları biriktirmeden tam 1× değerine dönebilsin diye ayrıdır.
    public mutating func setZoom(_ targetZoom: CGFloat, focalPoint: CGPoint) {
        guard isValid, targetZoom.isFinite, targetZoom > 0 else { return }
        applyZoom(min(max(targetZoom, Self.minimumZoom), Self.maximumZoom), focalPoint: focalPoint)
    }

    private mutating func applyZoom(_ nextZoom: CGFloat, focalPoint: CGPoint) {
        guard abs(nextZoom - zoom) > 0.000001 else { return }
        let oldRect = videoRect
        let ratio = nextZoom / zoom
        let desiredLeft = focalPoint.x - (focalPoint.x - oldRect.minX) * ratio
        let desiredTop = focalPoint.y - (focalPoint.y - oldRect.minY) * ratio

        zoom = nextZoom
        let origin = viewportOrigin
        pan = clampedPan(CGPoint(x: desiredLeft - origin.x, y: desiredTop - origin.y))
    }

    /// Görünüm delta'sı kadar pan. Parmağın/farenin hareket yönüyle aynı
    /// yönde içerik taşar; sınırlar videonun dışında boş alan açmaz.
    public mutating func panBy(_ delta: CGPoint) {
        guard isValid, delta != .zero else { return }
        pan = clampedPan(CGPoint(x: pan.x + delta.x, y: pan.y + delta.y))
    }

    /// Video piksel noktasını görünüm noktasına taşır.
    public func viewPoint(forVideoPoint point: CGPoint) -> CGPoint {
        let rect = videoRect
        return CGPoint(x: rect.minX + point.x * scale, y: rect.minY + point.y * scale)
    }

    /// Normalize 0…1 video noktasını görünüm noktasına taşır.
    public func viewPoint(forUnitPoint unit: CGPoint) -> CGPoint {
        let rect = videoRect
        return CGPoint(x: rect.minX + unit.x * rect.width, y: rect.minY + unit.y * rect.height)
    }

    /// Görünüm noktasını normalize 0…1 video koordinatına çevirir.
    /// Rect dışı noktalar varsayılan olarak en yakın kenara clamp'lenir
    /// (mevcut Apple input davranışı); `clampToEdges` kapalıysa nil döner.
    public func unitPoint(forViewPoint point: CGPoint, clampToEdges: Bool = true) -> CGPoint? {
        guard isValid, scale > 0 else { return nil }
        let rect = videoRect
        guard rect.width > 0, rect.height > 0 else { return nil }
        var x = point.x
        var y = point.y
        if !rect.contains(point) {
            guard clampToEdges else { return nil }
            x = min(max(x, rect.minX), rect.maxX)
            y = min(max(y, rect.minY), rect.maxY)
        }
        return CGPoint(
            x: min(max((x - rect.minX) / rect.width, 0), 1),
            y: min(max((y - rect.minY) / rect.height, 0), 1)
        )
    }

    /// Görünüm noktasını video piksel koordinatına çevirir.
    public func videoPoint(forViewPoint point: CGPoint, clampToEdges: Bool = true) -> CGPoint? {
        guard let unit = unitPoint(forViewPoint: point, clampToEdges: clampToEdges) else { return nil }
        return CGPoint(x: unit.x * videoSize.width, y: unit.y * videoSize.height)
    }

    private func clampedPan(_ proposed: CGPoint) -> CGPoint {
        guard isValid else { return .zero }
        let content = contentSize
        return CGPoint(
            x: Self.clampedPanAxis(proposed.x, contentExtent: content.width, viewExtent: viewSize.width),
            y: Self.clampedPanAxis(proposed.y, contentExtent: content.height, viewExtent: viewSize.height)
        )
    }

    private static func clampedPanAxis(_ pan: CGFloat, contentExtent: CGFloat, viewExtent: CGFloat) -> CGFloat {
        guard contentExtent > viewExtent else { return 0 }
        let centeredOrigin = (viewExtent - contentExtent) / 2
        let minimumOrigin = viewExtent - contentExtent
        let desiredOrigin = centeredOrigin + pan
        let clampedOrigin = min(max(desiredOrigin, minimumOrigin), 0)
        return clampedOrigin - centeredOrigin
    }

    /// Ctrl+scroll zoom çarpanı — AppKit sözleşmesinde pozitif delta yukarı
    /// scroll'dur: yukarı zoom-in, aşağı zoom-out.
    public static func zoomFactor(forScrollDelta deltaY: CGFloat) -> CGFloat {
        CGFloat(exp(Double(deltaY) * 0.0015))
    }
}
