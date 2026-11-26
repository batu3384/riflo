import CoreVideo
import Foundation
import RifloCore

#if os(iOS)
import RifloMedia
import RifloTouch
import UIKit
import Network
import CoreVideo

private final class LastFramePtsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var pts: UInt64 = 0

    func set(_ value: UInt64) {
        lock.lock()
        pts = value
        lock.unlock()
    }

    func get() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return pts
    }
}

private final class PixelBufferBox: @unchecked Sendable {
    let buffer: CVPixelBuffer

    init(_ buffer: CVPixelBuffer) {
        self.buffer = buffer
    }
}

private final class PreviewCaptureCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func shouldCapture(every interval: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count == 15 || count % interval == 0
    }
}

private final class PreviewPeerIdBox: @unchecked Sendable {
    private let lock = NSLock()
    private var peerId = ""

    func set(_ value: String) {
        lock.lock()
        peerId = value
        lock.unlock()
    }

    func get() -> String {
        lock.lock()
        defer { lock.unlock() }
        return peerId
    }
}

/// iOS istemci oturum denetleyicisi — discovery, bağlantı, decode/render zinciri.
/// Gesture motorundan gelen input event'leri wire formatına çevirip gönderir.
@MainActor
public final class ClientSessionController: ObservableObject {
    @Published public private(set) var devices: [DiscoveredDevice] = []
    @Published public private(set) var localPeerId = ""
    @Published public private(set) var state: SessionState = .idle
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var decodedFrameCount = 0
    @Published public private(set) var receivedAudioFrames = 0
    @Published public private(set) var rttText: String?
    @Published public private(set) var rttMs: Double?
    @Published public private(set) var latencyText: String?
    @Published public private(set) var fpsText: String?
    @Published public private(set) var codecText = "HEVC"
    @Published public private(set) var connectionKind = "LAN"
    @Published public private(set) var audioMuted = false
    @Published public private(set) var previewRevision = 0
    @Published public var storeSessionPreviews: Bool = UserDefaults.standard.object(forKey: "riflo.storeSessionPreviews") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(storeSessionPreviews, forKey: "riflo.storeSessionPreviews")
            if !storeSessionPreviews {
                SessionPreviewStore.removeAll()
                previewRevision += 1
            }
        }
    }
    @Published public var incomingOffer: RifloSession.IncomingFileOffer?
    @Published public private(set) var transferProgressText: String?
    @Published public private(set) var transferActive = false
    @Published public private(set) var cursorX: Double = -1
    @Published public private(set) var cursorY: Double = -1
    @Published public private(set) var cursorVisible = false
    @Published public private(set) var monitors: [RifloMonitorInfo] = []
    @Published public private(set) var activeMonitor: UInt8 = 0
    @Published public var quality: UInt8 = 1 {
        didSet {
            let value = quality
            let session = session
            Task.detached(priority: .userInitiated) {
                try? session?.setQuality(value)
            }
        }
    }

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
    private let audioPlayback = AudioPlaybackEngine()
    private var lastClipboardText: String?
    private var lastPasteboardChangeCount = 0
    private var telemetryTask: Task<Void, Never>?
    private var telemetryLastFrameCount = 0
    private let lastFramePts = LastFramePtsBox()
    private let previewCounter = PreviewCaptureCounter()
    private let previewPeerId = PreviewPeerIdBox()
    public let metalRenderer: MetalRenderer

    public init() throws {
        do {
            client = try RifloClientHandle()
            try? client.setDeviceName(UIDevice.current.name)
            localPeerId = (try? client.peerId) ?? ""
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

    /// §5.2 QR payload parse — riflo://pair?v=1&id=...&pin=...&ip=...&port=...
    /// Geçersiz payload nil döner; zorunlu alanlar id+pin.
    public struct PairingQrPayload {
        public let peerId: String
        public let pin: String
        public let ip: String?
        public let port: UInt16?
    }

    public static func parsePairingQr(_ text: String) -> PairingQrPayload? {
        guard let components = URLComponents(string: text),
              components.scheme == "riflo",
              components.host == "pair" else { return nil }
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        guard items["v"] == "1",
              let peerId = items["id"], !peerId.isEmpty,
              let pin = items["pin"], pin.count == 6 else { return nil }
        return PairingQrPayload(
            peerId: peerId,
            pin: pin,
            ip: items["ip"],
            port: items["port"].flatMap { UInt16($0) }
        )
    }

    /// QR ile pairing + connect zinciri — payload'daki PIN ile eşleşip bağlanır.
    /// LAN adresi varsa direct, yoksa remote path kullanılır.
    public func pairAndConnect(qr payload: PairingQrPayload) {
        let device = DiscoveredDevice(
            peerId: payload.peerId,
            name: "QR cihazı",
            ip: payload.ip ?? "0.0.0.0",
            port: payload.port ?? 0
        )
        pair(to: device, pin: payload.pin) { [weak self] _ in
            // trust önceden varsa pair fail edebilir — connect yine de denenir
            self?.connect(to: device)
        }
    }

    private var pathMonitor: NWPathMonitor?

    /// WiFi↔hücresel/VPN geçişlerinde iroh'u besle — QUIC connection migration
    /// oturumun ağ geçişinde hayatta kalmasını sağlar. iroh masaüstünde otomatik
    /// algılasa da iOS native tarafında bu sinyal güvenilir değil.
    public func startNetworkMonitoring() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            self?.client.notifyNetworkChange()
        }
        monitor.start(queue: DispatchQueue(label: "riflo-path-monitor"))
        pathMonitor = monitor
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
            errorMessage = (error as? RifloError)?.userFacingMessage ?? error.localizedDescription
        }
    }

    public func connect(to device: DiscoveredDevice) {
        state = .connecting
        errorMessage = nil
        connectionKind = device.ip == "0.0.0.0" ? "WAN" : "LAN"
        previewPeerId.set(device.peerId)
        rttText = nil
        rttMs = nil
        latencyText = nil
        fpsText = nil
        telemetryLastFrameCount = decodedFrameCount
        audioPlayback.start()
        audioPlayback.setMuted(audioMuted)
        let decoder = decodeEngine
        let playback = audioPlayback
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
                            Task { @MainActor [weak self] in
                                self?.codecText = videoCodec == .hevc ? "HEVC" : "H.264"
                            }
                        }
                        if decoder.isReady {
                            decoder.decode(accessUnit: data, presentationTimeNs: pts)
                        }
                    },
                    onCursor: { event in
                        // host imleç pozisyonu — 0-65535 normalize, UI ölçekler
                        if case .cursorPosition(let x, let y) = event {
                            Task { @MainActor [weak self] in
                                self?.cursorX = Double(x) / 65535.0
                                self?.cursorY = Double(y) / 65535.0
                                self?.cursorVisible = true
                            }
                        }
                    },
                    onClipboard: { text in
                        // host'tan gelen metin panoya uygulanır; lastClipboardText'e yazılması
                        // polling döngüsünün aynı metni host'a geri göndermesini engeller
                        Task { @MainActor [weak self] in
                            // metin bazlı loop prevention yeterli — changeCount tahmini kırılgan
                            self?.lastClipboardText = text
                            UIPasteboard.general.string = text
                        }
                    },
                    onAudio: { pcm in
                        playback.enqueuePcm(pcm)
                        Task { @MainActor [weak self] in
                            self?.receivedAudioFrames += 1
                        }
                    }
                )
                if let self { self.decodeEngine.output = self }
                guard let session else { return }
                session.setFileOfferHandler { offer in
                    Task { @MainActor [weak self] in
                        self?.incomingOffer = offer
                    }
                }
                session.setRecvProgressHandler { [weak self] _, done, total, status in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        switch status {
                        case 0:
                            self.transferActive = true
                            let mb = Double(done) / 1_048_576.0
                            let totalMb = Double(total) / 1_048_576.0
                            self.transferProgressText = String(format: "%.1f / %.1f MB", mb, totalMb)
                        case 1:
                            self.transferActive = false
                            self.setTerminalTransferText("Alındı")
                        case -2:
                            self.transferActive = false
                            self.setTerminalTransferText("İptal edildi")
                        default:
                            self.transferActive = false
                            self.setTerminalTransferText("Alım başarısız")
                        }
                    }
                }
                session.setMonitorListHandler { monitors in
                    Task { @MainActor [weak self] in
                        self?.monitors = monitors
                    }
                }
                await MainActor.run {
                    self?.session = session
                    self?.state = .connected
                    self?.startClipboardPolling()
                    self?.startDisconnectWatch()
                    self?.startTelemetry()
                }
            } catch {
                await MainActor.run {
                    let message = (error as? RifloError)?.userFacingMessage ?? error.localizedDescription
                    self?.state = .failed(message)
                    self?.errorMessage = message
                }
            }
        }
    }

    /// Host'a pairing PIN'i ile güven kur — başarılıysa connect edilebilir hale gelir.
    /// Arka planda çalışır; sonuç completion'a MainActor'da düşer.
    public func pair(to device: DiscoveredDevice, pin: String, completion: @escaping @MainActor (Bool) -> Void) {
        let client = client
        Task.detached {
            do {
                try client.pair(ip: device.ip, port: device.port, peerId: device.peerId, pin: pin)
                await MainActor.run {
                    // trust kaydı pairing'de yazılır — liste canlı güncellenmezse
                    // Güvenilen bölümü ve rozetler ancak yeniden açılışta dolardı
                    self.refreshTrustedPeers()
                    completion(true)
                }
            } catch {
                print("riflo-ios: pair hatası: \(error)")
                await MainActor.run { completion(false) }
            }
        }
    }

    private var disconnectWatchTask: Task<Void, Never>?

    /// Bağlantı kaybı izleme — kopma anında video donar; kullanıcı bilgilendirilip
    /// discovery'ye dönüş imkânı verilir (yeniden bağlanma discovery listesinden).
    private func startDisconnectWatch() {
        disconnectWatchTask?.cancel()
        disconnectWatchTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.state == .connected else { return }
                // isClosed non-blocking FFI okuması — MainActor'da çağrı güvenli
                if self.session?.isClosed ?? true {
                    self.state = .failed("Bağlantı koptu — yeniden bağlanabilirsiniz")
                    self.errorMessage = "Bağlantı koptu"
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private func startTelemetry() {
        telemetryTask?.cancel()
        telemetryTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                guard let session = self.session, self.state == .connected else { return }
                let rtt = await Task.detached(priority: .utility) {
                    session.measureRtt()
                }.value
                if let rtt {
                    let ms = Double(rtt) / 1000.0
                    self.rttMs = ms
                    self.rttText = String(format: "%.1f ms", ms)
                }
                let ptsBox = self.lastFramePts
                let latency = await Task.detached(priority: .utility) { () -> Int64? in
                    guard let offset = session.hostClockOffsetNs() else { return nil }
                    let pts = ptsBox.get()
                    guard pts > 0 else { return nil }
                    let hostNow = Int64(RifloSession.monotonicTimeNs()) + offset
                    return hostNow - Int64(pts)
                }.value
                if let latency {
                    self.latencyText = String(format: "%.1f ms", max(0.0, Double(latency) / 1_000_000.0))
                }
                let frameCount = self.decodedFrameCount
                let delta = max(0, frameCount - self.telemetryLastFrameCount)
                self.telemetryLastFrameCount = frameCount
                self.fpsText = "\(delta * 2) fps"
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    public func setAudioMuted(_ muted: Bool) {
        audioMuted = muted
        audioPlayback.setMuted(muted)
    }

    /// Gelen dosya teklifini kabul et — iOS Documents dizinine indirilir.
    /// terminal transfer mesajları kalıcı badge'e dönüşmesin — birkaç saniye sonra temizlenir.
    /// aynı mesaj hâlâ duruyorsa temizlenir; arada yeni aktivite başladıysa dokunulmaz
    private func setTerminalTransferText(_ text: String) {
        transferProgressText = text
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            await MainActor.run {
                guard let self, !self.transferActive, self.transferProgressText == text else { return }
                self.transferProgressText = nil
            }
        }
    }

    public func acceptIncomingOffer() {
        guard let offer = incomingOffer, let session else { return }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        guard let docs else { return }
        let safeName = offer.name.components(separatedBy: "/").last ?? "riflo-dosya"
        let dest = docs.appendingPathComponent(safeName)
        do {
            try session.acceptFile(transferId: offer.transferId, destPath: dest.path)
            incomingOffer = nil
            transferActive = true
            transferProgressText = "Alınıyor…"
        } catch {
            // teklif çoktan ölmüş olabilir — hata sessizce yutulursa kullanıcı
            // sonsuza kadar "Alınıyor…" görür
            incomingOffer = nil
            transferProgressText = "Alım başarısız"
        }
    }

    public func rejectIncomingOffer() {
        guard let offer = incomingOffer, let session else { return }
        try? session.rejectFile(transferId: offer.transferId)
        incomingOffer = nil
    }

    /// Dosya gönder — UIDocumentPicker'dan gelen security-scoped URL ile çağrılır.
    public func sendFile(url: URL) {
        guard let session else { return }
        // security-scoped resource: picker dışından gelen URL'lerde erişim için gerekli
        let scoped = url.startAccessingSecurityScopedResource()
        transferActive = true
        transferProgressText = "Hazırlanıyor…"
        let path = url.path
        Task.detached { [weak self] in
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            try? session.sendFile(path: path) { done, total in
                Task { @MainActor in
                    guard let self else { return }
                    let mb = Double(done) / 1_048_576.0
                    let totalMb = Double(total) / 1_048_576.0
                    self.transferProgressText = String(format: "%.1f / %.1f MB", mb, totalMb)
                }
            } done: { status in
                Task { @MainActor in
                    guard let self else { return }
                    self.transferActive = false
                    self.setTerminalTransferText(status == 0 ? "Gönderildi" : "Gönderim başarısız")
                }
            }
        }
    }

    /// SECURITY.md §6: kullanıcı güvendiği cihazları görebilmeli ve erişimi kaldırabilmeli.
    /// iOS client'ın trusted kayıtları pairing yaptığı host'lardır.
    @Published public private(set) var trustedPeers: [TrustedPeer] = []

    public func refreshTrustedPeers() {
        trustedPeers = client.trustedPeers
    }

    public func revokeTrustedPeer(_ peerId: String) {
        try? client.revokePeer(peerId)
        refreshTrustedPeers()
    }

    /// Uzak monitör değiştirme — host tarafında display switch tetiklenir.
    public func selectMonitor(_ monitorId: UInt8) {
        activeMonitor = monitorId
        let session = session
        Task.detached(priority: .userInitiated) {
            try? session?.selectMonitor(monitorId)
        }
    }

    /// Gesture motoru event'ini wire input mesajına çevirip gönderir.
    public func sendGestureInput(_ event: InputEvent) {
        try? session?.sendInput(event)
    }

    /// client→host pano senkronu — kullanıcı başka uygulamada kopyalayıp Riflo'ya
    /// döndüğünde çağrılır. Oturum sırasında panoya yazmanın tek yolu uygulama
    /// değiştirmek olduğundan foreground dönüşü yeterli tetikleyicidir; sürekli
    /// polling pasteboard banner flood'u ürettiği için bilinçli olarak yok.
    public func syncClipboardToHost() {
        guard state == .connected else { return }
        let count = UIPasteboard.general.changeCount
        guard count != lastPasteboardChangeCount else { return }
        lastPasteboardChangeCount = count
        guard let text = UIPasteboard.general.string, !text.isEmpty,
              text != lastClipboardText else { return }
        lastClipboardText = text
        try? session?.sendClipboardText(text)
    }

    /// session açılınca mevcut değişiklik sayısı baseline alınır — foreground
    /// senkronu yalnızca oturum sırasındaki değişiklikleri yakalar
    private func startClipboardPolling() {
        lastPasteboardChangeCount = UIPasteboard.general.changeCount
    }

    public func disconnect() {
        telemetryTask?.cancel()
        disconnectWatchTask?.cancel()
        session = nil
        state = .idle
        previewRevision += 1
    }
}


extension ClientSessionController: DecodeOutput {
    nonisolated public func decodeEngine(_ engine: DecodeEngine, didDecode pixelBuffer: CVPixelBuffer, presentationTimeNs: UInt64) {
        lastFramePts.set(presentationTimeNs)
        metalRenderer.render(pixelBuffer: pixelBuffer)
        if previewCounter.shouldCapture(every: 90) {
            let peerId = previewPeerId.get()
            let bufferBox = PixelBufferBox(pixelBuffer)
            DispatchQueue.global(qos: .utility).async {
                SessionPreviewStore.save(pixelBuffer: bufferBox.buffer, peerId: peerId)
            }
        }
        Task { @MainActor [weak self] in
            self?.decodedFrameCount += 1
        }
    }

    nonisolated public func decodeEngineDidDropFrame(_ engine: DecodeEngine) {
        Task.detached { [weak self] in
            try? await self?.session?.requestKeyframe()
        }
    }
}
#endif
