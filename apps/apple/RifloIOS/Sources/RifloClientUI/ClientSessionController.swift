import CoreVideo
import Foundation
import RifloCore

#if os(iOS)
import RifloMedia
import RifloTouch

/// iOS istemci oturum denetleyicisi — discovery, bağlantı, decode/render zinciri.
/// Gesture motorundan gelen input event'leri wire formatına çevirip gönderir.
@MainActor
public final class ClientSessionController: ObservableObject {
    @Published public private(set) var devices: [DiscoveredDevice] = []
    @Published public private(set) var state: SessionState = .idle
    @Published public private(set) var errorMessage: String?

    public enum SessionState: Equatable {
        case idle
        case connecting
        case connected
        case failed(String)
    }

    private let client: RifloClientHandle
    private var discovery: RifloDiscoveryService?
    private var session: RifloSession?
    private let decodeEngine = DecodeEngine()
    public let metalRenderer: MetalRenderer

    public init() throws {
        do {
            client = try RifloClientHandle()
        } catch {
            print("riflo-ios: client init hatası: \(error)")
            throw error
        }
        do {
            metalRenderer = try MetalRenderer()
        } catch {
            print("riflo-ios: metal init hatası: \(error)")
            throw error
        }
    }

    public func startDiscovery() {
        let service = RifloDiscoveryService()
        do {
            try service.start { [weak self] device in
                Task { @MainActor in
                    guard let self, !self.devices.contains(where: { $0.peerId == device.peerId }) else { return }
                    self.devices.append(device)
                }
            }
            discovery = service
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func connect(to device: DiscoveredDevice) {
        state = .connecting
        errorMessage = nil
        let decoder = decodeEngine
        Task.detached { [weak self] in
            do {
                let session = try self?.client.connect(
                    to: device,
                    onFrame: { pts, codec, keyframe, buffer in
                        guard let base = buffer.baseAddress, buffer.count > 0 else { return }
                        let data = Data(bytes: base, count: buffer.count)
                        // keyframe'de parametre setlerini wire'dan çıkarıp decoder'ı kur —
                        // bu olmadan decoder hiç hazır olmaz
                        if keyframe,
                           let videoCodec = VideoCodec(wireValue: codec),
                           let sets = HevcWireFormat.extractParameterSets(data: data, codec: videoCodec) {
                            try? decoder.updateParameterSets(sets)
                        }
                        if decoder.isReady {
                            decoder.decode(accessUnit: data, presentationTimeNs: pts)
                        }
                    },
                    onCursor: { _ in },
                    onClipboard: { _ in },
                    onAudio: { _ in }
                )
                if let self { self.decodeEngine.output = self }
                await MainActor.run {
                    self?.session = session
                    self?.state = .connected
                }
            } catch {
                await MainActor.run {
                    self?.state = .failed(error.localizedDescription)
                    self?.errorMessage = error.localizedDescription
                }
            }
        }
    }

    /// Gesture motoru event'ini wire input mesajına çevirip gönderir.
    public func sendGestureInput(_ event: InputEvent) {
        try? session?.sendInput(event)
    }

    public func disconnect() {
        session = nil
        state = .idle
    }
}


extension ClientSessionController: DecodeOutput {
    nonisolated public func decodeEngine(_ engine: DecodeEngine, didDecode pixelBuffer: CVPixelBuffer, presentationTimeNs: UInt64) {
        metalRenderer.render(pixelBuffer: pixelBuffer)
    }

    nonisolated public func decodeEngineDidDropFrame(_ engine: DecodeEngine) {
        Task.detached { [weak self] in
            try? await self?.session?.requestKeyframe()
        }
    }
}
#endif
