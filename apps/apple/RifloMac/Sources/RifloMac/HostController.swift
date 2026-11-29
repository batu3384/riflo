import AVFoundation
import CoreMedia
import CoreVideo
import CRiflo
import Foundation
import OSLog
import RifloCore
import RifloMedia
import RifloKit
import ScreenCaptureKit

private let hostLogger = Logger(subsystem: "ai.riflo", category: "host")

final class HostController: NSObject, @unchecked Sendable {
    private(set) var peerId = ""
    private var handle: RifloHostHandle?
    private var capture: CaptureEngine?
    private var extraCapture: CaptureEngine?
    private var spanning = false
    private let compositor = DisplayCompositor()
    private var spanBuffers: [CVPixelBuffer?] = [nil, nil]
    private var spanPlacements: [SpanPlacement] = []
    private var spanCanvas = CGSize.zero
    private var spanPixelFormat: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
    private var lastSpanEncode = ContinuousClock.now
    private let shield = PrivacyShield()
    /// Monitör pipeline meta durumu displayStateLock ile korunur: seçim callback'leri
    /// her oturumun ayrı Rust control task'inden gelebilir; lock'suz okunan bayat
    /// spanning/active değerleri rebuild yarışı üretiyordu.
    private var availableDisplays: [SCDisplay]?
    /// Yalnızca tek-ekran yakalamada anlamlıdır. nil: span modu ya da rebuild geçişi —
    /// span'da bayat 0 değeri "Ekran 1" seçimini no-op sanma hatasını üretmişti.
    private var activeDisplayIndex: Int?
    private struct MonitorSelection {
        let sequence: UInt64
        let index: Int
        let session: RifloSession?
    }
    /// Pipeline kurulmadan gelen monitör seçimi — reconnect restore yarışında kaybolmasın
    /// diye saklanır; startMediaPipeline ilk hattı doğrudan bu hedefe kurar.
    private var pendingDisplaySelection: MonitorSelection?
    private let displayStateLock = NSLock()
    private var monitorSwitchRunning = false
    private var monitorSwitchQueue: [MonitorSelection] = []
    private var monitorSelectionSequence: UInt64 = 0
    /// Capture/encoder teardown+rebuild üreten tüm yollar (ilk kurulum, monitör seçimi,
    /// kalite profili, oturum kapanışı) bu zincirde FIFO teklemlenir. NSLock yalnızca
    /// kuyruk başını korur; async rebuild'ler zincirin await'leriyle serileşir.
    private let pipelineMutationLock = NSLock()
    private var pipelineMutationTail: Task<Void, Never>?
    private var encoder: EncodeEngine?
    // dinamik cozunurluk: ABR bitrate dusukken capture scale down, yukselince geri.
    // hysteresis: dusme hizli, yukselme uzun stabilite gerektirir — flap onlemi
    private var scaleFactor: Double = 1.0
    private var scaleBaseW = 0
    private var scaleBaseH = 0
    private var lowBitrateSince: ContinuousClock.Instant?
    private var highBitrateSince: ContinuousClock.Instant?
    private var pcmConverter: PcmConverter?
    private var cursorTracker: CursorTracker?
    private let injector = InputInjector()
    private let remoteSpeaker = AudioPlaybackEngine()
    /// Oturum kurulumu (control/input/clipboard stream sırası) peer hızına bağlıdır;
    /// tek thread'de yavaş trusted peer sonrakileri kilitlerdi. FFI receiver kilidi
    /// adayı aldıktan sonra bırakıldığı için küçük worker havuzu güvenli ve paraleldir.
    private var acceptThreads: [Thread] = []
    /// FFI tarafında stream kurulumu paraleldir; HostController'ın paylaşılan pipeline
    /// state'i ise bu serial kuyrukta teklemlenir — çift capture/encoder yarışı olmaz.
    private let sessionSetupQueue = DispatchQueue(label: "riflo-host-session-setup")
    /// P4-22 çoklu oturum: tek capture+encoder pipeline'ı tüm oturumlara yayın yapar.
    /// İlk oturum pipeline'ı kurar (caps'i belirler), sonrakiler aynı akışı paylaşır —
    /// yeni katılan için keyframe zorlanır. Son oturum kapanınca pipeline yıkılır.
    private var sessions: [RifloSession] = []
    private var pipelineStarting = false
    /// Keskin profil x264 4:4:4 kullanır. Dengeli ve Akıcı donanımda kalır.
    private var sharpMode = false
    private var sharpDirty = false
    private var clipboardSync: ClipboardSync?
    private var inputFailureReported = false
    private var screenPermissionRecoveryTask: Task<Void, Never>?
    private var waitingForScreenPermission = false
    private var running = false
    private let lock = NSLock()
    private weak var service: HostService?

    /// Monitör/pipeline zinciri düşük frekanslı ama teşhis açısından kritik:
    /// tüm dinamik alanlar açık işaretlenir — bu zincir log'suzken sessiz ölüyordu.
    private func hostInfo(_ message: String) {
        hostLogger.info("\(message, privacy: .public)")
    }

    private func hostError(_ message: String) {
        hostLogger.error("\(message, privacy: .public)")
    }

    private func pipelineSnapshot() -> (displays: [SCDisplay]?, starting: Bool, spanning: Bool, activeDisplayIndex: Int?) {
        displayStateLock.lock()
        defer { displayStateLock.unlock() }
        return (availableDisplays, pipelineStarting, spanning, activeDisplayIndex)
    }

    private func setPipelineStarting(_ value: Bool) {
        displayStateLock.lock()
        pipelineStarting = value
        displayStateLock.unlock()
    }

    private func setAvailableDisplays(_ displays: [SCDisplay]) {
        displayStateLock.lock()
        availableDisplays = displays
        displayStateLock.unlock()
    }

    private func setCaptureLayout(spanning newSpanning: Bool, activeDisplayIndex newIndex: Int?) {
        displayStateLock.lock()
        spanning = newSpanning
        activeDisplayIndex = newIndex
        displayStateLock.unlock()
    }

    private func isSpanning() -> Bool {
        displayStateLock.lock()
        defer { displayStateLock.unlock() }
        return spanning
    }

    private func takePendingDisplaySelection() -> MonitorSelection? {
        displayStateLock.lock()
        let pending = pendingDisplaySelection
        pendingDisplaySelection = nil
        displayStateLock.unlock()
        return pending
    }

    /// Kapanan oturumun seçimleri gelecek oturuma sızmasın. Çalışan drain varsa
    /// mevcut rebuild'i bitirip boş kuyrukta kendini kapatır; burada flag sıfırlanmaz.
    private func clearMonitorSelections(reason: String) {
        displayStateLock.lock()
        let dropped = monitorSwitchQueue.count + (pendingDisplaySelection == nil ? 0 : 1)
        monitorSwitchQueue.removeAll()
        pendingDisplaySelection = nil
        displayStateLock.unlock()
        if dropped > 0 {
            hostInfo("monitor-switch event=selections-cleared reason=\(reason) dropped=\(dropped)")
        }
    }

    /// Rebuild üreten async işleri FIFO sıraya bağlar. İş bitmeden sonraki başlamaz;
    /// böylece monitör seçimi ile keskin-mod/oturum-kapanışı teardown'u aynı capture
    /// ve encoder nesneleri üzerinde yarışamaz.
    private func enqueuePipelineMutation(_ operation: @escaping @Sendable () async -> Void) {
        pipelineMutationLock.lock()
        let previous = pipelineMutationTail
        let task = Task {
            if let previous {
                _ = await previous.value
            }
            await operation()
        }
        pipelineMutationTail = task
        pipelineMutationLock.unlock()
    }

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
        acceptThreads = (0..<4).map { index in
            let thread = Thread { [weak self] in
                self?.acceptLoop()
            }
            thread.name = "riflo-host-accept-\(index)"
            thread.qualityOfService = .userInitiated
            thread.start()
            return thread
        }
        watchScreenLock()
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
        guard let handle else { throw RifloError.operationFailed(L10n.s("host başlatılmadı")) }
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
        guard let handle else { throw RifloError.operationFailed(L10n.s("host başlatılmadı")) }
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
        // handle her turda yeniden çözülür — loop dışında tek kez strong tutulursa
        // stop() sonrası handle hiç bırakılmaz ve endpoint/mDNS sızar
        while true {
            lock.lock()
            let loopRunning = running
            let handle = self.handle
            lock.unlock()
            guard loopRunning, let handle else { return }
            do {
                let session = try handle.acceptSession(
                    onKeyframeRequest: { [weak self] in
                        self?.encoder?.requestKeyframe()
                    },
                    onBitrate: { [weak self] bitrate in
                        self?.encoder?.setBitrate(Int(bitrate))
                        self?.evaluateResolutionScale(bitrate: Int(bitrate))
                    },
                    onFps: { [weak self] fps in
                        guard let capture = self?.capture else { return }
                        let capped = self?.sharpMode == true ? min(Int(fps), 30) : Int(fps)
                        Task {
                            await capture.updateFrameRate(fps: capped)
                        }
                    },
                    onQuality: { [weak self] profile in
                        self?.setSharp(profile == 2)
                    },
                    onRemoteAudio: { [weak self] pcm in
                        self?.playRemoteMicrophone(pcm)
                    },
                    onInput: { [weak self] event in
                        self?.injectInput(event)
                    },
                    onClipboard: { [weak self] content in
                        self?.clipboardSync?.applyRemote(content)
                    }
                )
                sessionSetupQueue.sync {
                // kullanıcı erişimi accept blokluyken kapattıysa bu oturum kurulup
                // karşıya tam kontrol verirdi — pipeline hiç başlamadan kapat ve çık.
                // kontrol+append tek critical section: stop() her iki yolda da oturumu
                // yakalar (ya burada kapatılır ya stop'un liste süpürmesine yetişir).
                // shutdown primitive'i bloku uyandırır; bu guard yalnızca kapanışla
                // yarışan ilk bağlantıyı yakalar
                lock.lock()
                let stillRunning = running
                if stillRunning {
                    sessions.append(session)
                }
                let isFirst = sessions.count == 1
                lock.unlock()
                guard stillRunning else {
                    session.close()
                    return
                }
                self.startSessionWatch(session)
                // cursor/pano host seviyesinde kaynaklar: ilk oturumda kurulur,
                // yayın tüm oturumlara fan-out edilir
                if isFirst {
                    DisplayWake.wake()
                    DisplayWake.holdDisplay()
                    self.startFrameWatch()
                    let size = self.screenSize()
                    let tracker = CursorTracker(screenWidth: size.width, screenHeight: size.height, send: { [weak self] x, y in
                        guard let self else { return }
                        let targets = self.currentSessions()
                        Task.detached {
                            for target in targets { try? target.sendCursorPosition(x: x, y: y) }
                        }
                    }, sendShape: { [weak self] shape in
                        guard let self else { return }
                        let targets = self.currentSessions()
                        Task.detached {
                            for target in targets {
                                try? target.sendCursorBitmap(
                                    hash: shape.hash,
                                    hotspotX: shape.hotspotX,
                                    hotspotY: shape.hotspotY,
                                    width: shape.width,
                                    height: shape.height,
                                    rgba: shape.rgba
                                )
                            }
                        }
                    })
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
                    cursorTracker?.resend()
                }
                // Gelen dosya sessizce kabul edilmez: kullanıcı menü çubuğundan onaylar.
                session.setFileOfferHandler { [weak self, weak session] offer in
                    guard let session else { return }
                    Task { @MainActor [weak self] in
                        self?.service?.receiveFileOffer(offer, session: session)
                    }
                }
                session.setMonitorSelectHandler { [weak self, weak session] monitorId in
                    self?.switchDisplay(index: Int(monitorId), session: session)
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
                if let displays = self.pipelineSnapshot().displays, !displays.isEmpty {
                    let list = self.monitorInfoList(displays)
                    let result = self.sendMonitorListNow(list, targets: [session], event: "session-initial")
                    self.hostInfo("monitor-list event=session-initial targets=1 sent=\(result.sent) failed=\(result.failed)")
                }
                // capture nil ama kurulumu sürüyor olabilir (async Task) — çift pipeline'ı önle
                if capture == nil && !self.pipelineSnapshot().starting {
                    self.setPipelineStarting(true)
                    self.enqueuePipelineMutation { [weak self] in
                        await self?.startMediaPipeline()
                    }
                } else {
                    encoder?.requestKeyframe()
                }
                applyPrivacyShield()
                }
            } catch {
                lock.lock()
                let errorRunning = running
                lock.unlock()
                if errorRunning {
                    Thread.sleep(forTimeInterval: 0.5)
                }
            }
        }
    }

    private func startMediaPipeline() async {
        defer { self.setPipelineStarting(false) }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard !content.displays.isEmpty else {
                await MainActor.run { [weak self] in
                    self?.service?.reportError(L10n.s("Ekran yakalanamadı. Sistem Ayarları › Gizlilik › Ekran Kaydı iznini kontrol edin."))
                }
                self.startScreenPermissionRecovery()
                return
            }
            let sizes = content.displays.map { "\($0.width)x\($0.height)" }.joined(separator: ",")
            self.hostInfo("capture-pipeline event=enumerated displays=\(content.displays.count) sizes=\(sizes)")
            self.setAvailableDisplays(content.displays)
            self.setCaptureLayout(spanning: false, activeDisplayIndex: nil)
            // reconnect restore: client pipeline kurulmadan monitör seçimini gönderdiyse
            // ilk hat doğrudan o hedefe kurulur — span kurup yıkmak boşuna karartma olur
            let pending = self.takePendingDisplaySelection()
            let pendingSingle: Int? = pending.flatMap { selection in
                selection.index != 255 && selection.index < content.displays.count ? selection.index : nil
            }
            if let pending, pendingSingle == nil, pending.index != 255 {
                self.hostError("monitor-switch seq=\(pending.sequence) event=pending-invalid index=\(pending.index) displays=\(content.displays.count)")
            }
            if content.displays.count > 1, pendingSingle == nil {
                try await self.startSpanPipeline(displays: Array(content.displays.prefix(2)))
            } else {
                let index = pendingSingle ?? 0
                try await self.startCapturePipeline(display: content.displays[index], displayIndex: index)
            }
            // kurulum sürerken stashlenen geç seçim: hat artık tam kuruldu — pipelineStarting
            // burada erken düşürülür ki switch normal yoldan uygulayabilsin (defer yine de
            // hata yolları için durur; false yazmak idempotent). capture/encoder atandığı
            // için teardown çift pipeline yarışı olmadan temiz söker.
            self.setPipelineStarting(false)
            if let late = self.takePendingDisplaySelection() {
                self.enqueueDisplaySelection(late, source: "startup-late")
            }
            if self.sharpDirty || (self.encoder?.isSharp ?? false) != self.sharpMode {
                self.sharpDirty = false
                self.scheduleReplace(notice: nil)
            }
            self.screenCaptureDidStart()
            // oturum varsa monitör listesini gönder
            if content.displays.count > 0 {
                let targets = self.currentSessions()
                let list = self.monitorInfoList(content.displays)
                let result = self.sendMonitorListNow(list, targets: targets, event: "pipeline-ready")
                self.hostInfo("monitor-list event=pipeline-ready targets=\(targets.count) sent=\(result.sent) failed=\(result.failed)")
            }
        } catch {
            self.hostError("capture-pipeline event=start-failed error=\(String(describing: error))")
            if self.sharpMode, let display = self.pipelineSnapshot().displays?.first {
                self.sharpMode = false
                self.encoder?.stop()
                self.capture = nil
                self.encoder = nil
                if (try? await self.startCapturePipeline(display: display)) != nil {
                    self.tellClients(L10n.s("Keskin görüntü açılamadı. Dengeli görüntüye dönüldü."))
                    return
                }
            }
            await MainActor.run { [weak self] in
                self?.service?.reportError(L10n.s("Ekran yakalanamadı. Sistem Ayarları › Gizlilik › Ekran Kaydı iznini kontrol edin."))
            }
            if !CGPreflightScreenCaptureAccess() {
                self.startScreenPermissionRecovery()
            }
        }
    }

    private func isRunning() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    /// Ekran Kaydı izni oturum açıldıktan sonra verilirse capture hiç kurulmuyordu.
    /// Bildirim API'si yok; yalnızca capture'sız aktif oturum varken üstel backoff'lu
    /// ucuz poll yapılır. İzin gelir gelmez pipeline yeniden kurulur, oturum sürer.
    private func startScreenPermissionRecovery() {
        guard screenPermissionRecoveryTask == nil else { return }
        waitingForScreenPermission = true
        screenPermissionRecoveryTask = Task { [weak self] in
            var delay: Duration = .seconds(2)
            while !Task.isCancelled {
                try? await Task.sleep(for: delay)
                guard let self, !Task.isCancelled else { return }
                guard self.isRunning(), !self.currentSessions().isEmpty else { return }
                if self.capture != nil { return }
                if self.pipelineSnapshot().starting { continue }
                if CGPreflightScreenCaptureAccess() {
                    self.sessionSetupQueue.sync {
                        self.setPipelineStarting(true)
                        self.enqueuePipelineMutation { [weak self] in
                            await self?.startMediaPipeline()
                        }
                    }
                }
                delay = min(delay * 2, .seconds(10))
            }
        }
    }

    private func stopScreenPermissionRecovery() {
        screenPermissionRecoveryTask?.cancel()
        screenPermissionRecoveryTask = nil
        waitingForScreenPermission = false
    }

    private func screenCaptureDidStart() {
        let wasWaiting = waitingForScreenPermission
        stopScreenPermissionRecovery()
        guard wasWaiting else { return }
        Task { @MainActor [weak self] in
            self?.service?.clearError()
        }
    }

    /// Monitör listesi gönderimleri protokolün geriye uyumlu ack/yenileme taşıyıcısıdır;
    /// hata burada da görünür olur (eski `try?` zincirin sessiz ölüm noktasıydı).
    private func sendMonitorListNow(_ list: [RifloMonitorInfo], targets: [RifloSession], event: String) -> (sent: Int, failed: Int) {
        var sent = 0
        var failed = 0
        for target in targets {
            do {
                try target.sendMonitors(list)
                sent += 1
            } catch {
                failed += 1
                hostError("monitor-list event=\(event) result=send-failed error=\(String(describing: error))")
            }
        }
        return (sent, failed)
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
                        DisplayWake.releaseDisplay()
                        self.clearMonitorSelections(reason: "last-session-ended")
                        self.enqueuePipelineMutation { [weak self] in
                            guard let self else { return }
                            await self.stopCapturePair()
                            self.encoder?.stop()
                            self.encoder = nil
                        }
                        self.stopScreenPermissionRecovery()
                        self.injector.releaseAll()
                        self.remoteSpeaker.stop()
                        self.pcmConverter = nil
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

    private func startCapturePipeline(display: SCDisplay, displayIndex: Int? = nil) async throws {
        let resolvedDisplayIndex = displayIndex ?? pipelineSnapshot().displays?.firstIndex(where: { $0.displayID == display.displayID })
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
        let useSharp = sharpMode
        let targetFps = useSharp ? min(30, min(120, max(24, fpsCap))) : min(120, max(24, fpsCap))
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
        let displayLabel = resolvedDisplayIndex.map(String.init) ?? "?"
        hostInfo("capture-pipeline event=start mode=single display=\(displayLabel) size=\(encWidth)x\(encHeight) fps=\(targetFps) sharp=\(useSharp)")
        let configuration = CaptureConfiguration(
            width: encWidth,
            height: encHeight,
            fps: targetFps,
            captureAudio: true,
            pixelFormat: useSharp ? kCVPixelFormatType_32BGRA : kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        )
        let capture = CaptureEngine()
        capture.onDisplayStalled = { DisplayWake.wake() }
        let encoder = EncodeEngine()
        encoder.output = self
        encoder.onSharpOverloaded = { [weak self] in
            self?.leaveSharpBecauseOfLoad()
        }
        // codec seçimi: client HEVC decode ilan ettiyse HEVC (daha iyi sıkıştırma),
        // yoksa H264 fallback. caps henüz gelmediyse HEVC varsay — caps control mesajı
        // bağlantının ilk mesajlarından; H264-only client'ta ilk keyframe sonrası restart gerekir
        // shortcut: caps geç gelirse codec değişimi yapılmıyor, monitör değişiminde yeniden seçilir
        if useSharp {
            try encoder.startSharp(width: encWidth, height: encHeight, fps: targetFps, bitrate: 12_000_000)
        } else {
            try encoder.start(configuration: EncodeConfiguration(
                width: encWidth,
                height: encHeight,
                bitrate: 12_000_000,
                expectedFrameRate: targetFps,
                codec: negotiatedCodec()
            ))
        }
        capture.output = self
        capture.audioOutput = self
        try await capture.start(display: display, configuration: configuration)
        injector.setTargetDisplay(display.displayID)
        setCaptureLayout(spanning: false, activeDisplayIndex: resolvedDisplayIndex)
        if resolvedDisplayIndex == nil {
            hostError("capture-pipeline event=active-index-unresolved displayID=\(display.displayID)")
        }
        self.capture = capture
        self.encoder = encoder
        scaleFactor = 1.0
        scaleBaseW = encWidth
        scaleBaseH = encHeight
        lowBitrateSince = nil
        highBitrateSince = nil
        hostInfo("capture-pipeline event=started mode=single display=\(displayLabel) size=\(encWidth)x\(encHeight)")
        noteFrame()
    }

    /// İki ekranı tek karede yan yana yollar. Tek kodlayıcı kalır; tıklama yarıya göre ekrana gider.
    private func startSpanPipeline(displays: [SCDisplay]) async throws {
        guard displays.count >= 2 else {
            if let display = displays.first { try await startCapturePipeline(display: display) }
            return
        }
        var capsWaited = 0
        while currentSessions().first?.peerCapabilities() == nil && capsWaited < 20 {
            try? await Task.sleep(for: .milliseconds(25))
            capsWaited += 1
        }
        let peer = currentSessions().first?.peerCapabilities()
        let fpsCap = peer.map { Int(min($0.maxFps, 120)) } ?? 60
        let useSharp = sharpMode
        let targetFps = useSharp ? min(30, min(120, max(24, fpsCap))) : min(120, max(24, fpsCap))
        var canvasW = max(displays[0].width, displays[1].width)
        var canvasH = max(displays[0].height, displays[1].height)
        if let peer, peer.maxWidth > 0, peer.maxHeight > 0 {
            let scale = min(Double(peer.maxWidth) / Double(canvasW), Double(peer.maxHeight) / Double(canvasH), 1)
            canvasW = max(4, Int(Double(canvasW) * scale) & ~1)
            canvasH = max(4, Int(Double(canvasH) * scale) & ~1)
        }
        let half = max(2, (canvasW / 2) & ~1)
        let format: OSType = useSharp ? kCVPixelFormatType_32BGRA : kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        func fitted(_ display: SCDisplay) -> (Int, Int) {
            let scale = min(Double(half) / Double(display.width), Double(canvasH) / Double(display.height))
            return (max(2, Int(Double(display.width) * scale) & ~1), max(2, Int(Double(display.height) * scale) & ~1))
        }
        let leftSize = fitted(displays[0])
        let rightSize = fitted(displays[1])
        hostInfo("capture-pipeline event=start mode=span canvas=\(canvasW)x\(canvasH) left=\(leftSize.0)x\(leftSize.1) right=\(rightSize.0)x\(rightSize.1) fps=\(targetFps) sharp=\(useSharp)")
        let encoder = EncodeEngine()
        encoder.output = self
        encoder.onSharpOverloaded = { [weak self] in self?.leaveSharpBecauseOfLoad() }
        if useSharp {
            try encoder.startSharp(width: canvasW, height: canvasH, fps: targetFps, bitrate: 12_000_000)
        } else {
            try encoder.start(configuration: EncodeConfiguration(
                width: canvasW, height: canvasH, bitrate: 12_000_000,
                expectedFrameRate: targetFps, codec: negotiatedCodec()
            ))
        }
        let left = CaptureEngine()
        let right = CaptureEngine()
        let leftSink = SpanInput(index: 0, owner: self)
        let rightSink = SpanInput(index: 1, owner: self)
        left.output = leftSink
        right.output = rightSink
        left.audioOutput = self
        left.onDisplayStalled = { DisplayWake.wake() }
        right.onDisplayStalled = { DisplayWake.wake() }
        spanSinks = [leftSink, rightSink]
        try await left.start(display: displays[0], configuration: CaptureConfiguration(
            width: leftSize.0, height: leftSize.1, fps: targetFps, captureAudio: true, pixelFormat: format
        ))
        do {
            try await right.start(display: displays[1], configuration: CaptureConfiguration(
                width: rightSize.0, height: rightSize.1, fps: targetFps, pixelFormat: format
            ))
        } catch {
            // sağ taraf açılamazsa sol akış yetim kalıp ekranı gizlice yakalamaya devam eder
            await left.stop()
            throw error
        }
        spanCanvas = CGSize(width: canvasW, height: canvasH)
        spanPixelFormat = format
        spanBuffers = [nil, nil]
        spanPlacements = [
            SpanPlacement(display: CGDisplayBounds(displays[0].displayID), content: CGRect(x: 0, y: 0, width: 0.5, height: 1)),
            SpanPlacement(display: CGDisplayBounds(displays[1].displayID), content: CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
        ]
        injector.setSpan(spanPlacements)
        setCaptureLayout(spanning: true, activeDisplayIndex: nil)
        capture = left
        extraCapture = right
        self.encoder = encoder
        hostInfo("capture-pipeline event=started mode=span canvas=\(canvasW)x\(canvasH)")
        noteFrame()
    }

    fileprivate func spanFrame(_ index: Int, _ frame: CapturedFrame) {
        guard isSpanning(), index >= 0, index < 2 else { return }
        spanBuffers[index] = frame.pixelBuffer
        guard let left = spanBuffers[0], let right = spanBuffers[1] else { return }
        let now = ContinuousClock.now
        if lastSpanEncode.duration(to: now) < .milliseconds(30) { return }
        lastSpanEncode = now
        guard let composited = compositor.composite(
            left: left, right: right,
            width: Int(spanCanvas.width), height: Int(spanCanvas.height),
            pixelFormat: spanPixelFormat
        ), composited.placements.count == spanPlacements.count else { return }
        var changed = false
        for index in composited.placements.indices where composited.placements[index] != spanPlacements[index].content {
            spanPlacements[index].content = composited.placements[index]
            changed = true
        }
        if changed { injector.setSpan(spanPlacements) }
        noteFrame()
        encoder?.encode(frame: CapturedFrame(pixelBuffer: composited.buffer, presentationTimeNs: frame.presentationTimeNs))
    }

    private var spanSinks: [SpanInput] = []

    private func stopCapturePair() async {
        let primary = capture
        let extra = extraCapture
        capture = nil
        extraCapture = nil
        setCaptureLayout(spanning: false, activeDisplayIndex: nil)
        await primary?.stop()
        await extra?.stop()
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
            if DisplayWake.screenIsLocked {
                self.shield.hide()
                await self.capture?.updateExclusions([])
                return
            }
            guard Preferences.shared.privacyBlanking else { return }
            let box = WindowBox(windows: await self.shield.show())
            await self.capture?.updateExclusions(box.windows)
        }
    }

    private var lockObservers: [NSObjectProtocol] = []
    private var frameWatch: Task<Void, Never>?
    private var lastFrameAt = ContinuousClock.now
    private var stallCount = 0
    private var recoveringCapture = false

    private func watchScreenLock() {
        let center = DistributedNotificationCenter.default()
        lockObservers = ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"].map { name in
            center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] note in
                self?.screenLockChanged(locked: note.name.rawValue == "com.apple.screenIsLocked")
            }
        }
    }

    private func screenLockChanged(locked: Bool) {
        DisplayWake.wake()
        if locked {
            Task { @MainActor in
                self.shield.hide()
                await self.capture?.updateExclusions([])
            }
        } else {
            applyPrivacyShield()
        }
    }

    private func noteFrame() {
        lock.lock()
        lastFrameAt = .now
        stallCount = 0
        lock.unlock()
    }

    private func startFrameWatch() {
        frameWatch?.cancel()
        noteFrame()
        frameWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !self.currentSessions().isEmpty, self.capture != nil else { continue }
                if self.noteStall() {
                    await self.recoverCapture()
                }
            }
        }
    }

    /// Kare 1,5 sn kesildiyse ekranı uyandırır. Üç kesinti üst üste gelirse yakalamayı kur.
    private func noteStall() -> Bool {
        lock.lock()
        let age = lastFrameAt.duration(to: .now)
        guard age > .milliseconds(1500) else {
            lock.unlock()
            return false
        }
        stallCount += 1
        let recover = stallCount >= 3
        if recover { stallCount = 0 }
        lock.unlock()
        DisplayWake.wake()
        return recover
    }

    /// Uyandırma yetmezse yakalama akışını yeniden kurar. Kodlayıcı aynı kalır.
    private func recoverCapture() async {
        guard !replacingPipeline, !recoveringCapture else { return }
        recoveringCapture = true
        await capture?.resume()
        recoveringCapture = false
        noteFrame()
        applyPrivacyShield()
        encoder?.requestKeyframe()
        if replaceAgain {
            scheduleReplace(notice: nil)
        }
    }

    private var replacingPipeline = false
    private var replaceAgain = false
    private var pendingNotice: String?

    /// 0 akıcı, 1 dengeli, 2 keskin. Yalnızca keskin yazılım kodlayıcıya geçer.
    private func setSharp(_ enabled: Bool) {
        guard enabled != sharpMode else { return }
        sharpMode = enabled
        guard capture != nil else {
            sharpDirty = true
            return
        }
        scheduleReplace(notice: nil)
    }

    private func leaveSharpBecauseOfLoad() {
        guard sharpMode else { return }
        sharpMode = false
        scheduleReplace(notice: L10n.s("Keskin mod işlemciyi aştı. Dengeli görüntüye dönüldü."))
    }

    private func scheduleReplace(notice: String?) {
        if let notice { pendingNotice = notice }
        if replacingPipeline || recoveringCapture {
            replaceAgain = true
            return
        }
        replacingPipeline = true
        enqueuePipelineMutation { [weak self] in
            guard let self else { return }
            let snapshot = self.pipelineSnapshot()
            guard let displays = snapshot.displays, !displays.isEmpty else {
                self.replacingPipeline = false
                return
            }
            let display: SCDisplay
            if snapshot.spanning {
                // span rebuild'i display argümanını kullanmaz; yalnızca tek-ekran dalı kullanır
                display = displays[0]
            } else {
                guard let active = snapshot.activeDisplayIndex, active < displays.count else {
                    self.replacingPipeline = false
                    return
                }
                display = displays[active]
            }
            let text = self.pendingNotice
            self.pendingNotice = nil
            await self.replacePipeline(display: display, notice: text)
            self.replacingPipeline = false
            if self.replaceAgain || (self.encoder?.isSharp ?? false) != self.sharpMode {
                self.replaceAgain = false
                self.scheduleReplace(notice: nil)
            }
        }
    }

    private func replacePipeline(display: SCDisplay, notice: String?) async {
        let snapshot = pipelineSnapshot()
        let wasSpanning = snapshot.spanning
        await stopCapturePair()
        encoder?.stop()
        encoder = nil
        do {
            if wasSpanning, let displays = snapshot.displays, displays.count > 1 {
                try await startSpanPipeline(displays: Array(displays.prefix(2)))
            } else {
                try await startCapturePipeline(display: display, displayIndex: snapshot.activeDisplayIndex)
            }
            encoder?.requestKeyframe()
            applyPrivacyShield()
            if let notice {
                tellClients(notice)
            }
        } catch {
            if sharpMode {
                sharpMode = false
                encoder?.stop()
                capture = nil
                encoder = nil
                if (try? await startCapturePipeline(display: display)) != nil {
                    tellClients(L10n.s("Keskin görüntü açılamadı. Dengeli görüntüye dönüldü."))
                }
            }
        }
    }

    private func tellClients(_ text: String) {
        for session in currentSessions() {
            try? session.sendChat(text)
        }
    }

    private func displayModeDescription(spanning: Bool, activeDisplayIndex: Int?) -> String {
        if spanning { return "span" }
        if let activeDisplayIndex { return "single(\(activeDisplayIndex))" }
        return "none"
    }

    /// Client monitör seçtiğinde yakalama hattını yeni display'e taşır.
    /// Seçimler tek async drain üzerinden seri uygulanır; rebuild sırasında gelenler
    /// sıralanır ve mutlak hedef oldukları için aradaki bayatlar en yeniye birleştirilir.
    private func switchDisplay(index: Int, session: RifloSession?) {
        displayStateLock.lock()
        monitorSelectionSequence += 1
        let selection = MonitorSelection(sequence: monitorSelectionSequence, index: index, session: session)
        let deferSelection = availableDisplays == nil || pipelineStarting
        if deferSelection {
            pendingDisplaySelection = selection
        }
        let mode = displayModeDescription(spanning: spanning, activeDisplayIndex: activeDisplayIndex)
        let starting = pipelineStarting
        let ready = availableDisplays != nil
        displayStateLock.unlock()

        hostInfo("monitor-switch seq=\(selection.sequence) event=received index=\(index) current=\(mode) deferred=\(deferSelection) starting=\(starting) displaysReady=\(ready)")
        guard !deferSelection else { return }
        enqueueDisplaySelection(selection, source: "wire")
    }

    private func enqueueDisplaySelection(_ selection: MonitorSelection, source: String) {
        displayStateLock.lock()
        let insertion = monitorSwitchQueue.firstIndex(where: { $0.sequence > selection.sequence }) ?? monitorSwitchQueue.count
        monitorSwitchQueue.insert(selection, at: insertion)
        let shouldStart = !monitorSwitchRunning
        if shouldStart { monitorSwitchRunning = true }
        let depth = monitorSwitchQueue.count
        displayStateLock.unlock()

        hostInfo("monitor-switch seq=\(selection.sequence) event=queued source=\(source) depth=\(depth) busy=\(!shouldStart)")
        guard shouldStart else { return }
        enqueuePipelineMutation { [weak self] in
            guard let self else { return }
            await self.drainMonitorSwitchQueue()
        }
    }

    private func dequeueLatestMonitorSelection() -> (selection: MonitorSelection?, dropped: Int) {
        displayStateLock.lock()
        defer { displayStateLock.unlock() }
        guard !monitorSwitchQueue.isEmpty else {
            monitorSwitchRunning = false
            return (nil, 0)
        }
        // Hedefler mutlak durumdur: rebuild sırasında biriken ara seçimleri uygulamak
        // yalnızca gereksiz karartma yaratır; en yeni hedef kazanır.
        let selection = monitorSwitchQueue[monitorSwitchQueue.count - 1]
        let dropped = monitorSwitchQueue.count - 1
        monitorSwitchQueue.removeAll()
        return (selection, dropped)
    }

    private func drainMonitorSwitchQueue() async {
        while true {
            let next = dequeueLatestMonitorSelection()
            guard let selection = next.selection else {
                hostInfo("monitor-switch event=drained")
                return
            }
            if next.dropped > 0 {
                hostInfo("monitor-switch seq=\(selection.sequence) event=coalesced dropped=\(next.dropped)")
            }
            await performDisplaySwitch(selection)
        }
    }

    private func performDisplaySwitch(_ selection: MonitorSelection) async {
        let startedAt = Date()
        let snapshot = pipelineSnapshot()
        let currentMode = displayModeDescription(spanning: snapshot.spanning, activeDisplayIndex: snapshot.activeDisplayIndex)
        let wantsSpan = selection.index == 255
        hostInfo("monitor-switch seq=\(selection.sequence) event=begin target=\(selection.index) current=\(currentMode)")

        guard isRunning() else {
            hostInfo("monitor-switch seq=\(selection.sequence) event=aborted reason=host-stopped")
            return
        }
        if let session = selection.session, session.isClosed {
            hostInfo("monitor-switch seq=\(selection.sequence) event=aborted reason=session-closed")
            return
        }
        guard !currentSessions().isEmpty else {
            hostInfo("monitor-switch seq=\(selection.sequence) event=aborted reason=no-sessions")
            return
        }
        guard let displays = snapshot.displays, !displays.isEmpty else {
            hostError("monitor-switch seq=\(selection.sequence) event=invalid reason=no-displays")
            return
        }
        guard wantsSpan ? displays.count > 1 : selection.index < displays.count else {
            hostError("monitor-switch seq=\(selection.sequence) event=invalid index=\(selection.index) displays=\(displays.count)")
            return
        }

        let alreadyActive = wantsSpan ? snapshot.spanning : (!snapshot.spanning && snapshot.activeDisplayIndex == selection.index)
        if alreadyActive {
            hostInfo("monitor-switch seq=\(selection.sequence) event=noop target=\(selection.index)")
            sendMonitorListRefresh(selection: selection, reason: "noop-ack")
            return
        }

        let wasSpanning = snapshot.spanning
        let previousActive = snapshot.activeDisplayIndex
        hostInfo("monitor-switch seq=\(selection.sequence) event=stop-begin from=\(currentMode)")
        await stopCapturePair()
        encoder?.stop()
        encoder = nil
        hostInfo("monitor-switch seq=\(selection.sequence) event=stop-complete")

        do {
            if wantsSpan {
                try await startSpanPipeline(displays: Array(displays.prefix(2)))
            } else {
                try await startCapturePipeline(display: displays[selection.index], displayIndex: selection.index)
            }
            // Yeni encoder/codec parametre setleri ilk keyframe ile wire'a gömülür;
            // client decoder'ın eski boyut/parametrelerle delta kareleri yutmasını önler.
            encoder?.requestKeyframe()
            hostInfo("monitor-switch seq=\(selection.sequence) event=keyframe-requested")
            // capture yeniden kuruldu — kalkan exclude listesi sıfırlandı, tekrar uygula
            applyPrivacyShield()
            sendMonitorListRefresh(selection: selection, reason: "switch-ack")
            let elapsedMs = Int(Date().timeIntervalSince(startedAt) * 1000)
            hostInfo("monitor-switch seq=\(selection.sequence) event=success target=\(selection.index) elapsedMs=\(elapsedMs)")
        } catch {
            hostError("monitor-switch seq=\(selection.sequence) event=failed target=\(selection.index) error=\(String(describing: error))")
            reportMonitorSwitchFailure(error, selection: selection)
            await restoreDisplayLayout(spanning: wasSpanning, activeDisplayIndex: previousActive, displays: displays, selection: selection)
        }
    }

    private func restoreDisplayLayout(spanning wasSpanning: Bool, activeDisplayIndex previousActive: Int?, displays: [SCDisplay], selection: MonitorSelection) async {
        hostInfo("monitor-switch seq=\(selection.sequence) event=rollback-begin")
        do {
            if wasSpanning, displays.count > 1 {
                try await startSpanPipeline(displays: Array(displays.prefix(2)))
            } else if let previousActive, previousActive < displays.count {
                try await startCapturePipeline(display: displays[previousActive], displayIndex: previousActive)
            } else {
                hostError("monitor-switch seq=\(selection.sequence) event=rollback-unavailable")
                return
            }
            encoder?.requestKeyframe()
            applyPrivacyShield()
            hostInfo("monitor-switch seq=\(selection.sequence) event=rollback-success")
        } catch {
            hostError("monitor-switch seq=\(selection.sequence) event=rollback-failed error=\(String(describing: error))")
        }
    }

    /// CONTROL_MONITOR_LIST aktif monitör alanı taşımaz; mevcut geriye uyumlu ack,
    /// seçim uygulandıktan SONRA aynı sıralı control stream'inden listenin yeniden
    /// gönderilmesidir. Gönderim hatası artık sessizce yutulmaz.
    private func sendMonitorListRefresh(selection: MonitorSelection, reason: String) {
        guard let displays = pipelineSnapshot().displays, !displays.isEmpty else {
            hostError("monitor-switch seq=\(selection.sequence) event=ack-skipped reason=no-displays")
            return
        }
        let list = monitorInfoList(displays)
        let targets = currentSessions()
        let result = sendMonitorListNow(list, targets: targets, event: "switch-ack")
        hostInfo("monitor-switch seq=\(selection.sequence) event=ack-complete reason=\(reason) targets=\(targets.count) sent=\(result.sent) failed=\(result.failed)")
    }

    /// HostService hatası yalnızca host UI'sında görünür; istemcinin de sessiz kalmaması
    /// için aynı mesaj mevcut chat kontrol mesajıyla seçimi yapan oturuma iletilir.
    private func reportMonitorSwitchFailure(_ error: Error, selection: MonitorSelection) {
        let message = L10n.f("Ekran değiştirilemedi: %@", error.localizedDescription)
        Task { @MainActor [weak self] in
            self?.service?.reportError(message)
        }
        let targets = selection.session.map { [$0] } ?? currentSessions()
        for target in targets {
            do {
                try target.sendChat(message)
            } catch {
                hostError("monitor-switch seq=\(selection.sequence) event=error-send-failed error=\(String(describing: error))")
            }
        }
    }

    private func playRemoteMicrophone(_ pcm: [Int16]) {
        remoteSpeaker.start()
        remoteSpeaker.enqueuePcm(pcm)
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
        } catch {
            reportInputInjectionFailure(error)
        }
    }

    /// Uzak input yüksek frekanslıdır: izin yoksa her fare paketinde log/UI spam'i
    /// yerine host ömründe bir kez görünür hata bırakılır. İzin verilince enjeksiyon
    /// kendiliğinden çalışmaya başlar; kullanıcının ayrıca reconnect etmesi gerekmez.
    private func reportInputInjectionFailure(_ error: Error) {
        lock.lock()
        guard !inputFailureReported else {
            lock.unlock()
            return
        }
        inputFailureReported = true
        lock.unlock()
        let message = switch error {
        case InputInjectionError.accessibilityPermissionMissing:
            L10n.s("Uzak kontrol çalışmıyor. Sistem Ayarları › Gizlilik › Erişilebilirlik iznini verin.")
        case InputInjectionError.postEventPermissionMissing:
            L10n.s("Uzak kontrol çalışmıyor. macOS olay gönderme iznini verin.")
        default:
            L10n.s("Uzak kontrol olayı sisteme uygulanamadı.")
        }
        hostLogger.error("input injection failed once: \(String(describing: error), privacy: .public)")
        Task { @MainActor [weak self] in
            self?.service?.reportError(message)
        }
    }

    private func screenSize() -> CGSize {
        NSScreen.main?.frame.size ?? CGSize(width: 1920, height: 1080)
    }


    func stop() {
        lock.lock()
        running = false
        lock.unlock()
        frameWatch?.cancel()
        frameWatch = nil
        stopScreenPermissionRecovery()
        clearMonitorSelections(reason: "host-stop")
        let center = DistributedNotificationCenter.default()
        lockObservers.forEach { center.removeObserver($0) }
        lockObservers = []
        DisplayWake.releaseDisplay()
        cursorTracker?.stop()
        cursorTracker = nil
        clipboardSync?.stop()
        clipboardSync = nil
        // accept döngüsü running kontrolü+append'i tek critical section'da yapar —
        // liste süpürmesi de lock altında olmalı ki yarışta hiçbir oturum açık kalmasın
        lock.lock()
        let openSessions = sessions
        sessions = []
        lock.unlock()
        for session in openSessions { session.close() }
        let capture = self.capture
        let extra = self.extraCapture
        self.capture = nil
        self.extraCapture = nil
        Task {
            await capture?.stop()
            await extra?.stop()
        }
        encoder?.stop()
        encoder = nil
        remoteSpeaker.stop()
        pcmConverter = nil
        // shutdown endpoint+mDNS'i hemen kapatır ve bloklu accept'i uyandırır;
        // accept thread'i handle'ı strong tuttuğu için destroy ancak çıkış sonrası güvenle olur
        if let hostHandle = handle {
            hostHandle.shutdown()
        }
        handle = nil
        acceptThreads = []
    }
}

private final class SpanInput: CaptureOutput, @unchecked Sendable {
    let index: Int
    weak var owner: HostController?
    init(index: Int, owner: HostController) {
        self.index = index
        self.owner = owner
    }
    func captureEngine(_ engine: CaptureEngine, didCapture frame: CapturedFrame) {
        owner?.spanFrame(index, frame)
    }
    func captureEngine(_ engine: CaptureEngine, didFail error: MediaError) {}
}

extension HostController: CaptureOutput {
    func captureEngine(_ engine: CaptureEngine, didCapture frame: CapturedFrame) {
        noteFrame()
        encoder?.encode(frame: frame)
    }

    /// ABR bitrate'a bagli cozunurluk olcegi: <2.5Mbps'de 3sn sonra %66'ya, orada
    /// kalirsa %50'ye; >6Mbps 20sn stabilse kademeli geri yukari. Dusus hizli
    /// (tek karar), yukselis temkinli (flap onlemi). SCK scaler encode input'unu
    /// boyutlandirir, EncodeEngine boyut degisiminde kendini restart eder.
    func evaluateResolutionScale(bitrate: Int) {
        guard scaleBaseW > 0, let capture else { return }
        let now = ContinuousClock.now
        let steps: [Double] = [1.0, 0.66, 0.5]
        let current = scaleFactor
        if bitrate < 2_500_000 {
            highBitrateSince = nil
            if lowBitrateSince == nil { lowBitrateSince = now }
            guard now - lowBitrateSince! >= .seconds(3) else { return }
            let idx = steps.firstIndex(of: current) ?? 0
            guard idx + 1 < steps.count else { return }
            applyScale(steps[idx + 1], capture: capture)
            lowBitrateSince = now
        } else if bitrate > 6_000_000 {
            lowBitrateSince = nil
            guard current < 1.0 else { return }
            if highBitrateSince == nil { highBitrateSince = now }
            guard now - highBitrateSince! >= .seconds(20) else { return }
            let idx = steps.firstIndex(of: current) ?? 0
            applyScale(steps[max(0, idx - 1)], capture: capture)
            highBitrateSince = now
        } else {
            lowBitrateSince = nil
            highBitrateSince = nil
        }
    }

    private func applyScale(_ factor: Double, capture: CaptureEngine) {
        scaleFactor = factor
        let w = max(2, Int(Double(scaleBaseW) * factor) & ~1)
        let h = max(2, Int(Double(scaleBaseH) * factor) & ~1)
        Task {
            await capture.updateResolution(width: w, height: h)
        }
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
