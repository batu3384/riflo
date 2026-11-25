import CoreVideo
import Metal
import QuartzCore

public final class MetalRenderer: @unchecked Sendable {
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipelineState: MTLRenderPipelineState
    private var textureCache: CVMetalTextureCache?
    /// render hedefi — varsayılan dahili layer; iOS'ta view layer'ı external olarak bağlanır
    private var targetLayer: CAMetalLayer
    public var layer: CAMetalLayer { targetLayer }

    /// iOS SwiftUI köprüsü: view'ın CAMetalLayer'ını render hedefi yapar.
    public func attachExternalLayer(_ externalLayer: CAMetalLayer) {
        externalLayer.device = device
        externalLayer.pixelFormat = .bgra8Unorm
        externalLayer.framebufferOnly = true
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
        #if os(macOS)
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

    public func render(pixelBuffer: CVPixelBuffer) {
        guard textureCache != nil,
              let drawable = targetLayer.nextDrawable() else { return }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard let yTexture = makeTexture(pixelBuffer: pixelBuffer, plane: 0, width: width, height: height, format: .r8Unorm),
              let uvTexture = makeTexture(pixelBuffer: pixelBuffer, plane: 1, width: width / 2, height: height / 2, format: .rg8Unorm) else {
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
        encoder.setFragmentTexture(yTexture, index: 0)
        encoder.setFragmentTexture(uvTexture, index: 1)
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
                                      texture2d<float> uvTexture [[texture(1)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float y = yTexture.sample(s, in.texCoord).r;
        float2 uv = uvTexture.sample(s, in.texCoord).rg - float2(0.5, 0.5);
        float r = y + 1.402 * uv.y;
        float g = y - 0.344136 * uv.x - 0.714136 * uv.y;
        float b = y + 1.772 * uv.x;
        return float4(r, g, b, 1.0);
    }
    """
}
