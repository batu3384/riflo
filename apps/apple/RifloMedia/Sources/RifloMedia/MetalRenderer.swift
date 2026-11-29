import CoreGraphics
import CoreVideo
import Foundation
import Metal
import QuartzCore

public final class MetalRenderer: @unchecked Sendable {
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipelineState: MTLRenderPipelineState
    private var textureCache: CVMetalTextureCache?
    private let sizeLock = NSLock()
    private var lastVideoSize: CGSize = .zero
    private var lastPixelBuffer: CVPixelBuffer?
    /// UI katmanının mantıksal-nokta uzayındaki kanonik viewport kopyası.
    /// Render sırasında güncel kare boyutuyla yeniden çözülür; mode/zoom/pan aynı kalır.
    private var viewportTransform = ViewportTransform()
    private var hasViewportTransform = false

    /// Son çözülen karenin piksel boyutu — girdi koordinatları letterbox'a göre eşlenir.
    public var videoSize: CGSize {
        sizeLock.lock(); defer { sizeLock.unlock() }
        return lastVideoSize
    }

    /// Video, görünüm içinde en-boy oranı korunarak yerleştirildiği dikdörtgen.
    public static func fittedRect(video: CGSize, in bounds: CGSize) -> CGRect {
        guard video.width > 0, video.height > 0, bounds.width > 0, bounds.height > 0 else {
            return CGRect(origin: .zero, size: bounds)
        }
        let scale = min(bounds.width / video.width, bounds.height / video.height)
        let size = CGSize(width: video.width * scale, height: video.height * scale)
        return CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    /// Kanonik viewport durumunu günceller ve son kareyi yeni dönüşümle yeniden çizer.
    /// Transform'un görünüm boyutu mantıksal nokta birimindedir; renderer drawable
    /// piksel oranını kendi target boyutundan çıkarır. Video boyutu burada güncel
    /// kareyle eşleşmezse kare boyutu authoritative kabul edilir (dinamik çözünürlük).
    public func setViewport(_ transform: ViewportTransform) {
        sizeLock.lock()
        let changed = !hasViewportTransform || viewportTransform != transform
        viewportTransform = transform
        hasViewportTransform = true
        let buffer = changed ? lastPixelBuffer : nil
        sizeLock.unlock()
        if let buffer { submit(pixelBuffer: buffer) }
    }

    /// Transformun mantıksal video çerçevesini drawable piksel uzayına taşır.
    /// Transform henüz bağlanmadıysa ya da layout geçerli değilse eski contain-fit
    /// davranışı korunur — ilk kare layout'tan önce gelirse siyah/boş kalmaz.
    private func viewportRect(video: CGSize, in target: CGSize) -> CGRect {
        sizeLock.lock()
        let configured = hasViewportTransform ? viewportTransform : nil
        sizeLock.unlock()
        guard var transform = configured,
              transform.viewSize.width > 0, transform.viewSize.height > 0,
              target.width > 0, target.height > 0 else {
            return Self.fittedRect(video: video, in: target)
        }
        transform.updateGeometry(video: video, view: transform.viewSize)
        let logical = transform.videoRect
        guard logical.width > 0, logical.height > 0 else {
            return Self.fittedRect(video: video, in: target)
        }
        let scaleX = target.width / transform.viewSize.width
        let scaleY = target.height / transform.viewSize.height
        return CGRect(
            x: logical.minX * scaleX,
            y: logical.minY * scaleY,
            width: logical.width * scaleX,
            height: logical.height * scaleY
        )
    }

    /// Görünüm boyutu değişince çağrılır; son kare yeni boyutta yeniden çizilir
    /// (pencere büyütülünce bir sonraki kareye kadar bozuk görüntü kalmaz).
    public func updateDrawableSize(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        if targetLayer.drawableSize != size {
            targetLayer.drawableSize = size
            sizeLock.lock(); let buffer = lastPixelBuffer; sizeLock.unlock()
            if let buffer { submit(pixelBuffer: buffer) }
        }
    }
    /// render hedefi — varsayılan dahili layer; iOS'ta view layer'ı external olarak bağlanır
    private var targetLayer: CAMetalLayer
    public var layer: CAMetalLayer { targetLayer }

    /// iOS SwiftUI köprüsü: view'ın CAMetalLayer'ını render hedefi yapar.
    public func attachExternalLayer(_ externalLayer: CAMetalLayer) {
        externalLayer.device = device
        externalLayer.pixelFormat = .bgra8Unorm
        externalLayer.framebufferOnly = true
        externalLayer.maximumDrawableCount = 2
        targetLayer = externalLayer
    }

    public init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw MediaError.metalUnavailable("no system Metal device")
        }
        guard let queue = device.makeCommandQueue() else {
            throw MediaError.metalUnavailable("command queue creation failed")
        }
        self.device = device
        self.commandQueue = queue
        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.maximumDrawableCount = 2
        #if os(macOS)
        // vsync açık: yırtılma çizgisi olmasın. Kuyruk 2 karede kalır, submit yalnızca son kareyi tutar.
        layer.displaySyncEnabled = true
        #endif
        self.targetLayer = layer

        let source = Self.shaderSource
        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: source, options: nil)
        } catch {
            throw MediaError.metalUnavailable("shader compile failed: \(error.localizedDescription)")
        }
        guard let vertexFunction = library.makeFunction(name: "rifloVertex"),
              let fragmentFunction = library.makeFunction(name: "rifloNV12Fragment") else {
            throw MediaError.metalUnavailable("shader functions missing")
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        descriptor.colorAttachments[0].pixelFormat = layer.pixelFormat
        do {
            pipelineState = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            throw MediaError.metalUnavailable("pipeline creation failed: \(error.localizedDescription)")
        }
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache) == kCVReturnSuccess, let cache else {
            throw MediaError.metalUnavailable("texture cache creation failed")
        }
        self.textureCache = cache
    }

    private let renderQueue = DispatchQueue(label: "ai.riflo.render", qos: .userInteractive)
    private var pendingBuffer: CVPixelBuffer?
    private var renderScheduled = false

    /// Decoder thread'inden çağrılır, beklemez. Çizim ayrı kuyrukta yapılır ve
    /// çizim sürerken gelen kareler birikmez: yalnızca en yenisi çizilir. Eskiden
    /// her kare decode thread'inde `nextDrawable()` beklemesine takılıyor, ekran
    /// yenilemesinden hızlı gelen karelerde kuyruk büyüyüp gecikme/takılma yapıyordu.
    public func submit(pixelBuffer: CVPixelBuffer) {
        sizeLock.lock()
        pendingBuffer = pixelBuffer
        let schedule = !renderScheduled
        renderScheduled = true
        sizeLock.unlock()
        guard schedule else { return }
        renderQueue.async { [weak self] in self?.drainPending() }
    }

    private func drainPending() {
        while true {
            sizeLock.lock()
            guard let buffer = pendingBuffer else {
                renderScheduled = false
                sizeLock.unlock()
                return
            }
            pendingBuffer = nil
            sizeLock.unlock()
            render(pixelBuffer: buffer)
        }
    }

    public func render(pixelBuffer: CVPixelBuffer) {
        guard textureCache != nil,
              let drawable = targetLayer.nextDrawable() else { return }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        sizeLock.lock()
        lastVideoSize = CGSize(width: width, height: height)
        lastPixelBuffer = pixelBuffer
        sizeLock.unlock()
        let uvWidth = CVPixelBufferGetWidthOfPlane(pixelBuffer, 1)
        let uvHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)
        guard uvWidth > 0, uvHeight > 0,
              let yTexture = makeTexture(pixelBuffer: pixelBuffer, plane: 0, width: width, height: height, format: .r8Unorm),
              let uvTexture = makeTexture(pixelBuffer: pixelBuffer, plane: 1, width: uvWidth, height: uvHeight, format: .rg8Unorm) else {
            return
        }
        guard let commandBuffer = commandQueue.makeCommandBuffer() else { return }
        let passDescriptor = MTLRenderPassDescriptor()
        passDescriptor.colorAttachments[0].texture = drawable.texture
        passDescriptor.colorAttachments[0].loadAction = .clear
        passDescriptor.colorAttachments[0].storeAction = .store
        passDescriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) else { return }
        encoder.setRenderPipelineState(pipelineState)
        let target = CGSize(width: drawable.texture.width, height: drawable.texture.height)
        let frame = viewportRect(video: CGSize(width: width, height: height), in: target)
        // Büyütülmüş/pan'lenmiş frame bilinçli olarak drawable sınırlarını taşabilir;
        // Metal rasterizer render target dışını kırpar. UIView post-scale yoktur —
        // zoom gerçekten video geometrisinin büyütülmüş destination rect'iyle yapılır.
        encoder.setViewport(MTLViewport(originX: frame.minX, originY: frame.minY, width: frame.width, height: frame.height, znear: 0, zfar: 1))
        encoder.setFragmentTexture(yTexture, index: 0)
        encoder.setFragmentTexture(uvTexture, index: 1)
        var videoRange: Float = Self.isVideoRange(pixelBuffer) ? 1 : 0
        encoder.setFragmentBytes(&videoRange, length: MemoryLayout<Float>.size, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    private func makeTexture(pixelBuffer: CVPixelBuffer, plane: Int, width: Int, height: Int, format: MTLPixelFormat) -> MTLTexture? {
        var cvTexture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            textureCache!,
            pixelBuffer,
            nil,
            format,
            width,
            height,
            plane,
            &cvTexture
        )
        guard status == kCVReturnSuccess, let cvTexture else { return nil }
        return CVMetalTextureGetTexture(cvTexture)
    }

    /// Ekin video aralığı dediği kareler 16–235'ten açılır. Ek yoksa tam aralık kabul edilir.
    private static func isVideoRange(_ buffer: CVPixelBuffer) -> Bool {
        guard let range = CVBufferGetAttachment(buffer, "ColorRange" as CFString, nil)?.takeUnretainedValue() else {
            return false
        }
        return CFEqual(range, "Video" as CFString)
    }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexOut {
        float4 position [[position]];
        float2 texCoord;
    };

    vertex VertexOut rifloVertex(uint vertexID [[vertex_id]]) {
        float2 positions[4] = {
            float2(-1.0, -1.0), float2(1.0, -1.0),
            float2(-1.0,  1.0), float2(1.0,  1.0)
        };
        float2 texCoords[4] = {
            float2(0.0, 1.0), float2(1.0, 1.0),
            float2(0.0, 0.0), float2(1.0, 0.0)
        };
        VertexOut out;
        out.position = float4(positions[vertexID], 0.0, 1.0);
        out.texCoord = texCoords[vertexID];
        return out;
    }

    fragment float4 rifloNV12Fragment(VertexOut in [[stage_in]],
                                      texture2d<float> yTexture [[texture(0)]],
                                      texture2d<float> uvTexture [[texture(1)]],
                                      constant float &videoRange [[buffer(0)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float y = yTexture.sample(s, in.texCoord).r;
        float2 uv = uvTexture.sample(s, in.texCoord).rg - float2(0.5, 0.5);
        if (videoRange > 0.5) {
            y = (y - 16.0 / 255.0) * (255.0 / 219.0);
            uv *= 255.0 / 224.0;
        }
        // BT.709 — ekran yakalama HD içeriği. Tam aralık ekine bakılmazsa genişletme yok.
        float r = y + 1.5748 * uv.y;
        float g = y - 0.187324 * uv.x - 0.468124 * uv.y;
        float b = y + 1.8556 * uv.x;
        return float4(saturate(float3(r, g, b)), 1.0);
    }
    """
}
