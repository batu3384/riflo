import AVFoundation
import CoreMedia
import CoreVideo
import CRiflo
import Foundation
import RifloCore
import RifloMedia
import RifloKit
import ScreenCaptureKit

final class HostController: NSObject, @unchecked Sendable {
    private(set) var peerId = ""
    private var handle: RifloHostHandle?
    private var capture: CaptureEngine?
    private let shield = PrivacyShield()
    private var availableDisplays: [SCDisplay]?
    private var activeDisplayIndex = 0
    private var encoder: EncodeEngine?
    private var pcmConverter: PcmConverter?
    private var cursorTracker: CursorTracker?
    private let injector = InputInjector()
    private var acceptThread: Thread?
    /// P4-22 çoklu oturum: tek capture+encoder pipeline'ı tüm oturumlara yayın yapar.
    /// İlk oturum pipeline'ı kurar (caps'i belirler), sonrakiler aynı akışı paylaşır —
    /// yeni katılan için keyframe zorlanır. Son oturum kapanınca pipeline yıkılır.
    private var sessions: [RifloSession] = []
    private var pipelineStarting = false
    private var clipboardSync: ClipboardSync?
    private var running = false
    private let lock = NSLock()
    private weak var service: HostService?

    /// Host trust store yalnızca bu Mac'e bağlanmak için eşleşmiş cihazları içerir.
    /// Eskiden client store'daki her peer buraya kopyalanıyordu: bu Mac'in bağlandığı
    /// her cihaz, sorulmadan bu Mac'i kontrol etme yetkisi de kazanıyordu.
    @MainActor func start(service: HostService) throws {
        self.service = service
        let handle = try RifloHostHandle()
        self.handle = handle
        peerId = (try? handle.peerId) ?? ""

        let deviceName = Host.current().localizedName ?? "Riflo Mac"
        // pairing yanıtında karşıya ilan edilir — spec: kullanıcı cihaz adını görebilmeli
        try? handle.setDeviceName(deviceName)
        try handle.advertise(deviceName: deviceName)

        running = true
        let thread = Thread { [weak self] in
            self?.acceptLoop()
        }
        thread.name = "riflo-host-accept"
        thread.qualityOfService = .userInitiated
        acceptThread = thread
        thread.start()
    }

    /// SECURITY.md §5.2 QR payload: protokol sürümü, endpoint id, tek kullanımlık
    /// pairing jetonu (PIN), LAN uç adresi. Gizli anahtar/oturum sırrı İÇERMEZ —
    /// PIN yalnızca pairing transcript'inin parçası, oturum anahtarı değildir.
    func pairingQrPayload(pin: String) -> String? {
        guard let handle else { return nil }
        let port = handle.primaryPort
        guard port > 0, let ip = Self.lanIpv4Address() else { return nil }
        let id = peerId
        guard !id.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "riflo"
        components.host = "pair"
        components.queryItems = [
            URLQueryItem(name: "v", value: "1"),
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "pin", value: pin),
            URLQueryItem(name: "ip", value: ip),
            URLQueryItem(name: "port", value: String(port)),
        ]
        return components.string
    }

    /// Birincil LAN IPv4 adresi — en0/en1 öncelikli, private range.
    static func lanIpv4Address() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = ptr.pointee
            let family = interface.ifa_addr.pointee.sa_family
            guard family == UInt8(AF_INET) else { continue }
            let name = String(cString: interface.ifa_name)
            guard name == "en0" || name == "en1" else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let saLen = socklen_t(interface.ifa_addr.pointee.sa_len)
            if getnameinfo(interface.ifa_addr, saLen, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let candidate = String(cString: host)
                if candidate.hasPrefix("192.168.") || candidate.hasPrefix("10.") || candidate.hasPrefix("172.") {
                    address = candidate
                    break
                }
            }
        }
        return address
    }

    /// Ağ değişiminde iroh migration tetikler — AppState path monitor'dan çağrılır.
    func notifyNetworkChange() {
        handle?.notifyNetworkChange()
    }

    func beginPairing() throws -> String {
        guard let handle else { throw RifloError.operationFailed("host başlatılmadı") }
        return try handle.beginPairing(ttl: 120)
    }

    func endPairing() {
        handle?.endPairing()
    }

    /// PIN yaşam durumu — bayat PIN göstermemek için AppState watch'u kullanır.
    func pairingPinStatus() -> RifloHostHandle.PairingPinStatus {
        handle?.pairingPinStatus() ?? .disarmed
    }

    var handleTrustedPeerIds: [String] {
        handle?.trustedPeerIds ?? []
    }

    var handleTrustedPeers: [TrustedPeer] {
        handle?.trustedPeers ?? []
    }

    func revokePeer(_ peerId: String) throws {
        guard let handle else { throw RifloError.operationFailed("host başlatılmadı") }
        try handle.revokePeer(peerId)
    }

    /// SECURITY.md §7 acil kesme — tüm aktif oturumları sonlandırır.
    func terminateAllSessions() -> Int {
        handle?.terminateAllSessions() ?? 0
    }

    /// Yalnızca verilen cihazın oturumunu sonlandırır.
    func terminatePeer(_ peerId: String) -> Int {
        handle?.terminatePeer(peerId) ?? 0
    }

    var activeSessionCount: Int {
        handle?.activeSessionCount ?? 0
    }

    func resolveApproval(_ requestId: UInt32, approved: Bool) {
        handle?.resolveApproval(requestId, approved: approved)
    }

    /// SECURITY.md §7: onay politikası kurulumu — handler ana aktöre iletilir.
    func setupApprovalPolicy(require: Bool, handler: @escaping @Sendable (String, UInt32) -> Void) {
        guard let handle else { return }
        handle.setRequireApproval(require)
        if require {
            handle.setApprovalHandler(handler)
        }
    }

    private func acceptLoop() {
        guard let handle else { return }
        while running {
            do {
                let session = try handle.acceptSession(
                    onKeyframeRequest: { [weak self] in
                        self?.encoder?.requestKeyframe()
                    },
                    onBitrate: { [weak self] bitrate in
                        self?.encoder?.setBitrate(Int(bitrate))
                    },
                    onFps: { [weak self] fps in
                        guard let capture = self?.capture else { return }
                        Task {
                            await capture.updateFrameRate(fps: Int(fps))
                        }
                    },
                    onInput: { [weak self] event in
                        self?.injectInput(event)
                    },
                    onClipboard: { [weak self] content in
                        self?.clipboardSync?.applyRemote(content)
                    }
                )
                lock.lock()
                sessions.append(session)
                let isFirst = sessions.count == 1
                lock.unlock()
                self.startSessionWatch(session)
                // cursor/pano host seviyesinde kaynaklar: ilk oturumda kurulur,
                // yayın tüm oturumlara fan-out edilir
                if isFirst {
                    let size = self.screenSize()
                    let tracker = CursorTracker(screenWidth: size.width, screenHeight: size.height) { [weak self] x, y in
                        guard let self else { return }
                        let targets = self.currentSessions()
                        Task.detached {
                            for target in targets { try? target.sendCursorPosition(x: x, y: y) }
                        }
                    }
                    self.cursorTracker = tracker
                    tracker.start()
                    let sync = ClipboardSync { [weak self] content in
                        guard let self else { return }
                        let targets = self.currentSessions()
                        Task.detached {
                            for target in targets {
                                switch content {
                                case .text(let text): try? target.sendClipboardText(text)
                                case .png(let data): try? target.sendClipboardPng(data)
                                }
                            }
                        }
                    }
                    self.clipboardSync = sync
                    sync.start()
                } else {
                    // paylaşılan akışa yeni katılan decode'a hemen başlayabilsin
                    encoder?.requestKeyframe()
                }
                // Gelen dosya sessizce kabul edilmez: kullanıcı menü çubuğundan onaylar.
                session.setFileOfferHandler { [weak self, weak session] offer in
                    guard let session else { return }
                    Task { @MainActor [weak self] in
                        self?.service?.receiveFileOffer(offer, session: session)
                    }
                }
                session.setMonitorSelectHandler { [weak self] monitorId in
                    self?.switchDisplay(index: Int(monitorId))
                }
                session.setChatHandler { [weak self] text in
                    Task { @MainActor [weak self] in
                        self?.service?.receiveChat(text)
                    }
                }
                // gönderme yolu: store panelden çağırır; oturum bitince sıfırlanır
                Task { @MainActor [weak self] in
                    self?.service?.chat.send = { text in
                        guard let self else { return }
                        let targets = self.currentSessions()
                        Task.detached {
                            for target in targets { try? target.sendChat(text) }
                        }
                        Task { @MainActor [weak self] in self?.service?.chat.appendSent(text) }
                    }
                    self?.service?.chat.markRead()
                }
                if let displays = self.availableDisplays, !displays.isEmpty {
                    let list = self.monitorInfoList(displays)
                    Task.detached { try? session.sendMonitors(list) }
                }
                // capture nil ama kurulumu sürüyor olabilir (async Task) — çift pipeline'ı önle
                if capture == nil && !pipelineStarting {
                    pipelineStarting = true
                    startMediaPipeline()
                } else {
                    encoder?.requestKeyframe()
                }
                applyPrivacyShield()
            } catch {
                if running {
                    Thread.sleep(forTimeInterval: 0.5)
                }
            }
        }
    }

    private func startMediaPipeline() {
        Task { [weak self] in
            guard let self else { return }
            defer { self.pipelineStarting = false }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard let display = content.displays.first else { return }
                self.availableDisplays = content.displays
                self.activeDisplayIndex = 0
                try await self.startCapturePipeline(display: display)
                // oturum varsa monitör listesini gönder
                for session in self.currentSessions() where content.displays.count > 0 {
                    let list = self.monitorInfoList(content.displays)
                    Task.detached { try? session.sendMonitors(list) }
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.service?.reportError("Ekran yakalanamadı. Sistem Ayarları › Gizlilik › Ekran Kaydı iznini kontrol edin.")
                }
            }
        }
    }

    private func monitorInfoList(_ displays: [SCDisplay]) -> [RifloMonitorInfo] {
        displays.enumerated().map { index, display in
            // CoreGraphics gerçek değerleri: SCDisplay yalnızca piksel boyutu verir —
            // ölçek/yenileme/pozisyon displayID üzerinden CG'den çözülür
            let displayId = display.displayID
            let bounds = CGDisplayBounds(displayId)
            let mode = CGDisplayCopyDisplayMode(displayId)
            let refreshHz = mode?.refreshRate ?? 0
            // scale: piksel/puan oranı — Retina'da 2.0, mode çözünürlüğü point bazlı
            let pointWidth = mode.map { Int($0.width) } ?? display.width
            let scale = pointWidth > 0 ? Double(display.width) / Double(pointWidth) : 1.0
            return RifloMonitorInfo(
                monitor_id: UInt8(clamping: index),
                width: UInt32(display.width),
                height: UInt32(display.height),
                refresh_mhz: UInt32((refreshHz * 1000).rounded()),
                scale_x100: UInt16((scale * 100).rounded()),
                position_x: Int32(bounds.origin.x),
                position_y: Int32(bounds.origin.y),
                primary: displayId == CGMainDisplayID() ? 1 : 0
            )
        }
    }

    /// Lock altında oturum listesinin kopyası — fan-out noktaları bunu kullanır.
    func currentSessions() -> [RifloSession] {
        lock.lock()
        let copy = sessions
        lock.unlock()
        return copy
    }

    /// Oturum koptuğunda listeden düşer; son oturum koptuğunda medya hattı yıkılır —
    /// bağlantısız host'un capture+encode ile CPU/pil yakmasını önler.
    /// Pipeline yeni ilk-oturumda acceptLoop'un capture==nil dalıyla yeniden kurulur.
    private func startSessionWatch(_ session: RifloSession) {
        // watch task oturum kapanınca kendiliğinden çıkar — ayrıca iptal/takip gerekmez
        Task.detached { [weak self] in
            while !Task.isCancelled {
                if session.isClosed {
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        self.lock.lock()
                        self.sessions.removeAll { $0 === session }
                        let remaining = self.sessions.count
                        self.lock.unlock()
                        // başka oturumlar akışı kullanmaya devam ediyor — pipeline'a dokunma
                        guard remaining == 0 else {
                            self.service?.sessionEnded()
                            return
                        }
                        Task {
                            await self.capture?.stop()
                            self.capture = nil
                            self.encoder?.stop()
                            self.encoder = nil
                        }
                        self.injector.releaseAll()
                        self.cursorTracker?.stop()
                        self.cursorTracker = nil
                        self.clipboardSync?.stop()
                        self.clipboardSync = nil
                        Task { @MainActor in
                            self.shield.hide()
                        }
                        Task {
                            await self.capture?.updateExclusions([])
                        }
                        Task { @MainActor in self.service?.chat.reset() }
                        self.service?.sessionEnded()
                    }
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private func startCapturePipeline(display: SCDisplay) async throws {
        // caps enforcement: client connect'te ilk kontrol mesajı olarak capabilities
        // gönderiyor — kısa bekleme çoğu durumda caps'in gelmesini sağlar. Client'ın
        // ilan ettiği fps/çözünürlük tavanları encode yapılandırmasını sınırlar:
        // 5K host → 1440p client senaryosunda bant/CPU israfı önlenir.
        var capsWaited = 0
        while currentSessions().first?.peerCapabilities() == nil && capsWaited < 20 {
            try? await Task.sleep(for: .milliseconds(25))
            capsWaited += 1
        }
        let peer = currentSessions().first?.peerCapabilities()
        let fpsCap = peer.map { Int(min($0.maxFps, 120)) } ?? 60
        // tavan 120: kalite profili çalışma zamanında fps'i kısar (Dengeli=60);
        // Akıcı profilde ProMotion/144Hz istemciler tam akışkanlık alır
        let targetFps = min(120, max(24, fpsCap))
        // en-boy oranını koruyarak client tavanına küçült
        var encWidth = display.width
        var encHeight = display.height
        if let peer, peer.maxWidth > 0, peer.maxHeight > 0 {
            let maxW = Int(peer.maxWidth), maxH = Int(peer.maxHeight)
            if encWidth > maxW || encHeight > maxH {
                let scale = min(Double(maxW) / Double(encWidth), Double(maxH) / Double(encHeight))
                encWidth = Int(Double(encWidth) * scale) & ~1
                encHeight = Int(Double(encHeight) * scale) & ~1
            }
        }
        // capture çıkışı encode boyutunda: SCK streamConfig width/height kaynağı
        // donanımda scale eder — VT session kaynak/encode boyutu eşleşmesi sağlanır
        let configuration = CaptureConfiguration(
            width: encWidth,
            height: encHeight,
            fps: targetFps,
            captureAudio: true
        )
        let capture = CaptureEngine()
        let encoder = EncodeEngine()
        encoder.output = self
        // codec seçimi: client HEVC decode ilan ettiyse HEVC (daha iyi sıkıştırma),
        // yoksa H264 fallback. caps henüz gelmediyse HEVC varsay — caps control mesajı
        // bağlantının ilk mesajlarından; H264-only client'ta ilk keyframe sonrası restart gerekir
        // shortcut: caps geç gelirse codec değişimi yapılmıyor, monitör değişiminde yeniden seçilir
        let codec = self.negotiatedCodec()
        try encoder.start(configuration: EncodeConfiguration(
            width: encWidth,
            height: encHeight,
            bitrate: 12_000_000,
            expectedFrameRate: targetFps,
            codec: codec
        ))
        capture.output = self
        capture.audioOutput = self
        try await capture.start(display: display, configuration: configuration)
        injector.setTargetDisplay(display.displayID)
        self.capture = capture
        self.encoder = encoder
    }

    /// Peer capabilities'e göre codec seçimi — caps bitleri riflo-protocol ile aynı:
    /// HEVC_DECODE=1<<0, H264_DECODE=1<<4.
    private func negotiatedCodec() -> VideoCodec {
        guard let session = currentSessions().first, let peer = session.peerCapabilities() else { return .hevc }
        let hevcDecode: UInt32 = 1 << 0
        let h264Decode: UInt32 = 1 << 4
        if peer.caps & hevcDecode != 0 { return .hevc }
        if peer.caps & h264Decode != 0 { return .h264 }
        return .hevc
    }

    /// Gizlilik kalkanı: tercih açıksa fiziksel ekranı karartır, kalkan pencereleri
    /// yakalama filtresinden hariç tutulur — uzak istemci gerçek masaüstünü görmeye devam eder.
    /// SCWindow Sendable değil; SCStream API'si thread-safe olduğu için opak taşıma kutusu yeterli.
    private struct WindowBox: @unchecked Sendable {
        let windows: [SCWindow]
    }

    private func applyPrivacyShield() {
        Task { @MainActor in
            guard Preferences.shared.privacyBlanking else { return }
            let box = WindowBox(windows: await self.shield.show())
            await self.capture?.updateExclusions(box.windows)
        }
    }

    /// Client monitör seçtiğinde yakalama hattını yeni display'e taşır.
    private func switchDisplay(index: Int) {
        Task { [weak self] in
            guard let self, let displays = self.availableDisplays, index < displays.count, index != self.activeDisplayIndex else { return }
            let display = displays[index]
            self.activeDisplayIndex = index
            if let oldCapture = self.capture {
                try? await oldCapture.stop()
            }
            self.capture = nil
            self.encoder = nil
            do {
                try await self.startCapturePipeline(display: display)
                self.encoder?.requestKeyframe()
                // capture yeniden kuruldu — kalkan exclude listesi sıfırlandı, tekrar uygula
                self.applyPrivacyShield()
            } catch {
                await MainActor.run { [weak self] in
                    self?.service?.reportError("Ekran değiştirilemedi: \(error.localizedDescription)")
                }
            }
        }
    }

    private func injectInput(_ event: InputEvent) {
        do {
            switch event {
            case .key(let usageId, let down):
                try injector.injectKey(hidUsage: usageId, down: down)
            case .mouseMoveAbsolute(let x, let y):
                try injector.injectMouseMoveAbsolute(x: x, y: y)
            case .mouseMoveRelative(let dx, let dy):
                try injector.injectMouseMoveRelative(dx: dx, dy: dy)
            case .mouseButton(let button, let down):
                try injector.injectMouseButton(button: button, down: down)
            case .scroll(let dx, let dy):
                try injector.injectScroll(dx: dx, dy: dy)
            case .cursorPosition, .cursorShape:
                break
            }
        } catch {}
    }

    private func screenSize() -> CGSize {
        NSScreen.main?.frame.size ?? CGSize(width: 1920, height: 1080)
    }


    func stop() {
        running = false
        cursorTracker?.stop()
        cursorTracker = nil
        clipboardSync?.stop()
        clipboardSync = nil
        for session in sessions { session.close() }
        sessions = []
        let capture = self.capture
        self.capture = nil
        Task {
            await capture?.stop()
        }
        encoder?.stop()
        encoder = nil
        handle = nil
    }
}

extension HostController: CaptureOutput {
    func captureEngine(_ engine: CaptureEngine, didCapture frame: CapturedFrame) {
        encoder?.encode(frame: frame)
    }

    func captureEngine(_ engine: CaptureEngine, didFail error: MediaError) {}
}

extension HostController: CaptureAudioOutput {
    func captureEngine(_ engine: CaptureEngine, didCaptureAudio sampleBuffer: CMSampleBuffer) {
        if pcmConverter == nil {
            guard let description = CMSampleBufferGetFormatDescription(sampleBuffer),
                  let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)
            else { return }
            let channels = Int(asbd.pointee.mChannelsPerFrame)
            guard let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: asbd.pointee.mSampleRate,
                channels: AVAudioChannelCount(max(channels, 1)),
                interleaved: channels == 1 ? true : (asbd.pointee.mFormatFlags & kAudioFormatFlagIsNonInterleaved) == 0
            ) else { return }
            pcmConverter = PcmConverter(inputFormat: format)
        }
        guard let converter = pcmConverter else { return }
        let frames = converter.convert(sampleBuffer: sampleBuffer)
        guard !frames.isEmpty else { return }
        let targets = currentSessions()
        guard !targets.isEmpty else { return }
        for frame in frames {
            for target in targets {
                try? target.sendAudioPcm(frame)
            }
        }
    }
}

extension HostController: EncodeOutput {
    func encodeEngine(_ engine: EncodeEngine, didProduce accessUnit: EncodedAccessUnit) {
        let targets = currentSessions()
        guard !targets.isEmpty else { return }
        // VideoToolbox AVCC/hvcC üretir; parametre setleri örnek verisinde bulunmaz.
        // Wire formatı kendi kendine yeterli olmalı: keyframe başına VPS/SPS/PPS
        // 4 bayt big-endian uzunluk önekli NAL olarak gömülür.
        let wireData = HevcWireFormat.embedParameterSets(accessUnit: accessUnit)
        wireData.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            for target in targets {
                try? target.sendVideo(
                    data: base,
                    length: buffer.count,
                    ptsNs: RifloSession.wireDomainPts(accessUnit.presentationTimeNs),
                    codec: accessUnit.codecWireValue,
                    keyframe: accessUnit.isKeyframe
                )
            }
        }
    }
}
