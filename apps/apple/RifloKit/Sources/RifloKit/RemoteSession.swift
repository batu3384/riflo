import CoreVideo
import Foundation
import Observation
import RifloCore
import RifloMedia
#if os(iOS)
import UIKit
#endif

/// Tek bir uzak masaüstü oturumu — iki platformda ortak motor.
///
/// Performans sözleşmesi: video kareleri hiçbir zaman ana thread'e uğramaz.
/// Ağ → decode → Metal yolu FFI/VideoToolbox thread'lerinde kalır; arayüz
/// istatistikleri saniyede iki kez örnekler. (Eski kontrolcüler kare başına ana
/// thread'e atlayıp SwiftUI'ı saniyede 60 kez yeniden çizdiriyordu.)
@Observable
@MainActor
public final class RemoteSession: Identifiable {
    public enum State: Equatable {
        case connecting
        case connected
        /// bağlantı koptu, kendiliğinden yeniden kuruluyor (deneme sayısı)
        case reconnecting(Int)
        /// untrusted: host bu cihazı tanımıyor — yeniden denemek boşuna, re-pair gerekli
        case failed(String, untrusted: Bool)
        case ended
    }

    public struct Stats: Equatable {
        public var fps = 0
        public var rttMs: Double?
        public var latencyMs: Double?
        public var codec = "HEVC"
        public var videoSize: CGSize = .zero
    }

    public enum Quality: UInt8, CaseIterable, Identifiable {
        case smooth = 0, balanced = 1, sharp = 2
        public var id: UInt8 { rawValue }
        public var label: String {
            switch self {
            case .smooth: L10n.s("Akıcı")
            case .balanced: L10n.s("Dengeli")
            case .sharp: L10n.s("Keskin")
            }
        }

        public var hint: String {
            switch self {
            case .smooth: L10n.s("En fazla 8 Mb/s")
            case .balanced: L10n.s("En fazla 20 Mb/s · 60 kare")
            case .sharp: L10n.s("Bit hızı serbest · 30 kare")
            }
        }
    }

    public nonisolated let id: String
    public let device: Device
    public let renderer: MetalRenderer?
    private var videoPause: VideoPause?
    public struct ChatMessage: Equatable, Identifiable {
        public let id = UUID()
        public let text: String
        public let fromMe: Bool
        public static func == (a: ChatMessage, b: ChatMessage) -> Bool { a.id == b.id }
    }

    public private(set) var state: State = .connecting
    public private(set) var stats = Stats()
    public private(set) var hasVideo = false
    public private(set) var receivingAudio = false
    public private(set) var monitors: [RifloMonitorInfo] = []
    public private(set) var activeMonitor: UInt8 = 0
    /// Kullanıcı picker'dan seçim yaptı mı — host liste kopyaları seçimi ezmesin diye.
    private var userDidSelectMonitor = false
    /// Varsayılan yalnızca ilk çok-ekranlı listeye yazılır: macOS host "Tümü" (span),
    /// Windows host span desteklemediği için ilk monitör. Sonraki liste kopyaları seçimi ezmez.
    private var monitorDefaultApplied = false
    public private(set) var cursor: CGPoint?
    public private(set) var cursorImage: CGImage?
    public private(set) var cursorHotspot = CGPoint.zero
    /// Yerel dokunuş imleci, host yankısı gelene kadar ekranda kalır.
    private var localCursorUntil = Date.distantPast
    public private(set) var chatMessages: [ChatMessage] = []
    /// panel kapalıyken gelen mesaj sayısı — rozet
    public private(set) var unreadChat = 0
    public struct RemoteFile: Identifiable, Equatable {
        public var id: String { path }
        public let name: String
        public let path: String
        public let isDirectory: Bool
        public let size: UInt64
    }

    /// Bekleyen gelen dosya teklifleri — transfer id sıralı kuyruk. Tekli slot
    /// olsaydı ardışık iki teklifte ilki yanıtsız kalırdı; uyarı birinci teklifi
    /// gösterir, karar verilince sıradaki belirir.
    public private(set) var incomingOffers: [RifloSession.IncomingFileOffer] = []
    public var incomingOffer: RifloSession.IncomingFileOffer? { incomingOffers.first }
    public private(set) var remotePath = ""
    public private(set) var remoteFiles: [RemoteFile] = []
    public private(set) var remoteListError: String?
    /// Pull ile istenip teklifi beklenen dosya adları (multiset) — aynı anda
    /// birden çok indirme istenebilir; teklif gelince ada göre otomatik kabul edilir.
    private var expectedDownloads: [String: Int] = [:]

    /// Aktarım satırı — her aktarım kendi ilerlemesini raporlar; eşzamanlı
    /// aktarımlar tekil transferText slot'unda birbirini eziyordu.
    public struct TransferItem: Equatable, Identifiable {
        public enum Direction: Equatable { case sending, receiving, notice }
        public enum Status: Equatable { case active, success, failed, cancelled }
        /// Satır kimliği — wire transfer id değil (göndermelerde wire id client'a hiç gelmez).
        public let id: UInt32
        public var name: String
        public var direction: Direction
        public var fraction: Double?
        public var status: Status
        public var text: String
    }

    public private(set) var transfers: [TransferItem] = []
    private var nextTransferRow: UInt32 = 1
    /// wire transfer id → satır id (yalnız alım yönü; gönderme satırları closure'da row id taşır)
    private var recvRows: [UInt32: UInt32] = [:]
    /// dosya adı → pull sırasında açılmış satır kuyruğu (teklif gelip kabul edilince
    /// wire id'ye bağlanır; aynı adlı eşzamanlı indirmeler geliş sırasıyla eşleşir)
    private var pendingPullRows: [String: [UInt32]] = [:]
    private var progressPaint: [UInt32: Date] = [:]

    private func pushPendingPull(_ name: String, row: UInt32) {
        pendingPullRows[name, default: []].append(row)
    }

    private func popPendingPull(_ name: String) -> UInt32? {
        guard var queue = pendingPullRows[name], !queue.isEmpty else { return nil }
        let row = queue.removeFirst()
        pendingPullRows[name] = queue.isEmpty ? nil : queue
        return row
    }

    private func dropPendingPull(_ name: String, row: UInt32) {
        guard var queue = pendingPullRows[name], let index = queue.firstIndex(of: row) else { return }
        queue.remove(at: index)
        pendingPullRows[name] = queue.isEmpty ? nil : queue
    }
    public var audioMuted = false {
        didSet { audio.setMuted(audioMuted) }
    }
    public var quality: Quality = .balanced {
        didSet {
            let value = quality.rawValue
            post { try? $0.setQuality(value) }
        }
    }

    public var isAlive: Bool {
        switch state {
        case .connecting, .connected, .reconnecting: true
        default: false
        }
    }

    /// Karşı cihazın platformuna uygun sistem kısayolları.
    public var shortcuts: [RemoteShortcut] {
        device.platform == .windows ? RemoteShortcut.windows : RemoteShortcut.mac
    }

    public func send(_ shortcut: RemoteShortcut) {
        send(shortcut.events)
    }

    /// Metni tuş vuruşları olarak yazar (parola alanları, uzun metin).
    public func typeText(_ text: String) {
        send(KeyText.events(for: text))
    }

    /// iOS: uygulama arka plana geçince video çözümü duraklatılır (arka planda
    /// Metal çizimi uygulamayı öldürür); ses ve bağlantı canlı kalır. Öne gelince
    /// anahtar kare istenip görüntü hızla toparlanır.
    public func setVideoPaused(_ paused: Bool) {
        videoPause?.set(paused)
        videoPaused = paused
        if !paused {
            sink.requestKeyframeNow()
        }
    }

    /// iOS arka planda görüntü durur; bağlantı ve ses sürer.
    public private(set) var videoPaused = false
    public var path: String { device.isOnline ? L10n.s("Yerel ağ") : L10n.s("İnternet") }

    private let client: RifloClientHandle
    private let onClose: (String) -> Void
    private let box = SessionBox()
    private let decoder = DecodeEngine()
    /// Arka plan video duraklatması — ağ thread'inden okunur, kilitli.
    final class VideoPause: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        private var active = true
        var isActive: Bool {
            lock.lock(); defer { lock.unlock() }; return active
        }
        var isPaused: Bool {
            lock.lock(); defer { lock.unlock() }
            return value
        }
        func set(_ newValue: Bool) {
            lock.lock(); value = newValue; lock.unlock()
        }
        func invalidate() {
            lock.lock(); active = false; lock.unlock()
        }
    }
    private let audio = AudioPlaybackEngine()
    private let sink: FrameSink
    /// Girdi sırası korunur: olay başına `Task.detached` tuş/tık sırasını karıştırabiliyordu.
    private let inputQueue = DispatchQueue(label: "riflo.input", qos: .userInteractive)
    private var loops: [Task<Void, Never>] = []
    #if os(macOS)
    private var clipboard: ClipboardSync?
    #else
    private var lastClipboardText: String?
    private var lastClipboardPng: Data?
    private var lastPasteboardChange = 0
    #endif

    init(device: Device, client: RifloClientHandle, onClose: @escaping (String) -> Void) {
        id = device.id
        self.device = device
        self.client = client
        self.onClose = onClose
        let renderer = try? MetalRenderer()
        self.renderer = renderer
        sink = FrameSink(renderer: renderer, peerId: device.id)
        sink.session = box
        decoder.output = sink
    }

    // MARK: Yaşam döngüsü

    /// Bağlantı denemesinin üst sınırı. Ulaşılamayan cihazda çekirdek uzun süre
    /// bekleyebiliyor; kullanıcı sonsuz dönen gösterge yerine net bir hata görmeli.
    // The host can legitimately wait 30 seconds for consent before sending Hello.
    static let connectTimeout: Duration = .seconds(45)
    static let firstVideoTimeout: Duration = .seconds(12)
    private var attemptId = 0

    func start() {
        attemptId += 1
        let attempt = attemptId
        loops.append(Task { [weak self] in
            try? await Task.sleep(for: Self.connectTimeout)
            guard let self, !Task.isCancelled, self.attemptId == attempt else { return }
            switch self.state {
            case .connecting, .reconnecting:
                self.didFail(self.device.isOnline
                    ? L10n.s("Cihaz yanıt vermedi. Karşı tarafta Riflo'nun açık ve uzaktan erişimin etkin olduğundan emin olun.")
                    : L10n.s("Cihaza internet üzerinden ulaşılamadı. Karşı cihaz açık, uyanık ve çevrimiçi olmalı."))
            default:
                break
            }
        })
        state = .connecting
        let target = device.connectTarget
        let client = client
        let decoder = decoder
        let audio = audio
        let box = box
        let sink = sink
        let pause = VideoPause()
        pause.set(videoPaused)
        self.videoPause = pause
        let cursors = CursorCoalescer { [weak self] point in
            Task { @MainActor in
                guard let self else { return }
                if Date() < self.localCursorUntil, let point, let current = self.cursor {
                    let dx = point.x - current.x
                    let dy = point.y - current.y
                    // parmak basılıyken eski yankı imleci geri zıplatmasın; aynı nokta kabul
                    if dx * dx + dy * dy > 0.0009 { return }
                }
                self.cursor = point
            }
        }
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let session = try client.connect(
                    to: target,
                    onFrame: { pts, codec, keyframe, buffer in
                        guard pause.isActive, let base = buffer.baseAddress, buffer.count > 0 else { return }
                        let data = Data(bytes: base, count: buffer.count)
                        if keyframe, let videoCodec = VideoCodec(wireValue: codec),
                           let sets = HevcWireFormat.extractParameterSets(data: data, codec: videoCodec) {
                            try? decoder.updateParameterSets(sets)
                            sink.codec = videoCodec == .hevc ? "HEVC" : "H.264"
                        }
                        if decoder.isReady {
                            // arka planda Metal'e çizmek iOS'un uygulamayı öldürmesine yol açar:
                            // çözme atlanır ama akış canlı kalır; öne dönünce keyframe ile toparlanır
                            if !pause.isPaused {
                                decoder.decode(accessUnit: data, presentationTimeNs: pts)
                            }
                        } else {
                            // ilk anahtar kare kaçtıysa decoder hiç hazır olmaz: yenisini iste
                            sink.requestKeyframeThrottled()
                        }
                    },
                    onCursor: { event in
                        guard case .cursorPosition(let x, let y) = event else { return }
                        let point: CGPoint? = x >= 0 && y >= 0 ? CGPoint(x: Double(x) / 65535, y: Double(y) / 65535) : nil
                        cursors.push(point)
                    },
                    onCursorBitmap: { hash, hotspotX, hotspotY, width, height, rgba in
                        Task { @MainActor [weak self] in
                            self?.applyCursorBitmap(
                                hash: hash, hotspotX: hotspotX, hotspotY: hotspotY,
                                width: width, height: height, rgba: rgba
                            )
                        }
                    },
                    onClipboard: { text in
                        Task { @MainActor [weak self] in self?.applyRemoteClipboard(text) }
                    },
                    onAudio: { pcm in
                        audio.enqueuePcm(pcm)
                        sink.audioFrames.increment()
                    }
                )
                guard let self else { session.close(); return }
                await self.didConnect(session, attempt: attempt)
            } catch {
                // asimetrik trust self-heal: host bizi tanımıyorsa stale trust kaydını
                // düşür — sonraki deneme doğrudan connect yerine eşleştirme akışı açar.
                // reconnect döngüsüne girmek boşuna: karşı taraf bizi tanımadıkça her
                // deneme aynı redle biter.
                await self?.didFailConnect(error as? RifloError, attempt: attempt)
            }
        }
    }

    private func didConnect(_ session: RifloSession, attempt: Int) {
        guard attemptId == attempt, isAlive, state != .connected else {
            session.close()
            return
        }
        box.set(session)
        reconnectAttempt = 0
        state = .connected
        audio.start()
        audio.setMuted(audioMuted)
        session.setMonitorListHandler { list in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.monitors = list
                // host listeyi birden çok gönderebilir — varsayılan yalnızca ilk
                // çok-ekranlı listeye ve yalnızca kullanıcı hiç seçim yapmadıysa yazılır;
                // sonraki kopyalar kullanıcının monitör seçimini sessizce eziyordu
                if list.count > 1, !self.userDidSelectMonitor, !self.monitorDefaultApplied {
                    self.monitorDefaultApplied = true
                    if self.device.platform == .windows {
                        self.activeMonitor = list.contains(where: { $0.monitor_id == 0 }) ? 0 : list[0].monitor_id
                    } else {
                        self.activeMonitor = 255
                    }
                }
            }
        }
        session.setFileOfferHandler { offer in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.consumeExpectedDownload(offer.name) {
                    self.acceptDownload(offer)
                } else if !self.incomingOffers.contains(where: { $0.transferId == offer.transferId }) {
                    self.incomingOffers.append(offer)
                }
            }
        }
        session.setChatHandler { text in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.chatMessages.append(ChatMessage(text: text, fromMe: false))
                self.unreadChat += 1
                if self.chatMessages.count > 200 { self.chatMessages.removeFirst(self.chatMessages.count - 200) }
            }
        }
        session.setRecvProgressHandler { transferId, done, total, status in
            Task { @MainActor [weak self] in self?.receiveProgress(transferId: transferId, done: done, total: total, status: status) }
        }
        // auto-reconnect sonrası host varsayılana döner (monitör span, kalite dengeli)
        // ama picker eskiyi gösterir — kullanıcı seçimleri her bağlantıda yeniden gönderilir
        if userDidSelectMonitor {
            let monitor = activeMonitor
            post { try? $0.selectMonitor(monitor) }
        }
        let qualityValue = quality.rawValue
        post { try? $0.setQuality(qualityValue) }
        post { try? $0.requestKeyframe() }
        startClipboard(session)
        loops.append(Task { [weak self] in await self?.telemetryLoop() })
    }

    /// Sohbet mesajı gönderir ve yerel listeye ekler.
    public func sendChat(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        chatMessages.append(ChatMessage(text: trimmed, fromMe: true))
        post { try? $0.sendChat(trimmed) }
    }

    public func markChatRead() {
        unreadChat = 0
    }

    private func didFail(_ message: String) {
        if case .reconnecting = state {
            scheduleReconnect(message)
            return
        }
        guard state == .connecting else { return }
        state = .failed(message, untrusted: false)
        teardown()
    }

    private func didFailConnect(_ error: RifloError?, attempt: Int) {
        guard attemptId == attempt, isAlive else { return }
        switch error {
        case .untrustedByHost:
            failUntrusted()
        case .approvalNotGranted:
            state = .failed(RifloError.approvalNotGranted.localizedMessage, untrusted: false)
            teardown()
        default:
            didFail(error?.localizedMessage ?? L10n.s("Bağlantı kurulamadı."))
        }
    }

    /// Host bu cihazı tanımıyor (asimetrik trust ya da pairing-armed red): stale trust
    /// kaydı düşürülür, dizin cihazı eşleşmemişe çeker — kullanıcı dokununca pairing
    /// sheet açılır. Yeniden bağlanmayı denemek boşuna olduğu için reconnect atlanır.
    private func failUntrusted() {
        guard isAlive else { return }
        try? client.revokePeer(device.id)
        NotificationCenter.default.post(name: .rifloTrustDidChange, object: nil)
        state = .failed(RifloError.untrustedByHost.localizedMessage, untrusted: true)
        teardown()
    }

    private var reconnectAttempt = 0

    /// Wi-Fi geçişi, uyku ya da kısa kesintide oturum kendiliğinden geri gelir:
    /// 1, 2, 4, 8 sn aralıklarla dört deneme, sonra kullanıcıya bırakılır.
    private func scheduleReconnect(_ message: String) {
        teardown()
        guard reconnectAttempt < 4 else {
            state = .failed(message, untrusted: false)
            return
        }
        reconnectAttempt += 1
        state = .reconnecting(reconnectAttempt)
        let generation = attemptId
        let delay = Double(1 << (reconnectAttempt - 1))
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, self.attemptId == generation, case .reconnecting = self.state else { return }
            self.restartConnection()
        }
    }

    /// Oturumu kapatır ve dizinden çıkarır.
    public func disconnect() {
        guard state != .ended else { return }
        state = .ended
        teardown()
        onClose(id)
    }

    /// Kopan oturumu aynı cihaza yeniden kurar.
    public func reconnect() {
        reconnectAttempt = 0
        teardown()
        stats = Stats()
        hasVideo = false
        start()
    }

    private func restartConnection() {
        let previous = state
        start()
        state = previous
    }

    private func teardown() {
        attemptId += 1
        videoPause?.invalidate()
        videoPause = nil
        hasVideo = false
        loops.forEach { $0.cancel() }
        loops.removeAll()
        #if os(macOS)
        clipboard?.stop()
        clipboard = nil
        #endif
        microphone?.stop()
        microphone = nil
        microphoneOn = false
        audio.stop()
        // decode session invalidate edilmezse uçuşan async callback'ler unretained
        // refcon üzerinden motora döner — use-after-free riski; reconnect'te
        // parametreler zaten ilk keyframe ile yeniden kurulur
        decoder.stop()
        // bağlantıyla birlikte wire stream'leri de ölür: aktif aktarım satırlarının
        // done callback'i bir daha gelmez — sonsuza dek dönen spinner kalmasın diye
        // hepsi terminal duruma çekilir (linger sonrası listeden düşerler)
        let activeRows = transfers.filter { $0.status == .active }
        for item in activeRows {
            finishTransfer(row: item.id, text: L10n.f("%@ — bağlantı koptu", item.name), status: .failed)
        }
        recvRows.removeAll()
        pendingPullRows.removeAll()
        expectedDownloads.removeAll()
        incomingOffers.removeAll()
        if let session = box.take() {
            Task.detached { session.close() }
        }
        _ = sink.frames.take()
    }

    private static let probeQueue = DispatchQueue(label: "riflo.telemetry", qos: .utility, attributes: .concurrent)

    private func telemetryLoop() async {
        let clock = ContinuousClock()
        var videoDeadline = clock.now + Self.firstVideoTimeout
        // QUIC, kopmayı ancak boşta kalma zaman aşımıyla (~30 sn) fark eder; bu sürede
        // görüntü donuk kalırdı. Ardışık yanıtsız ping'ler kopma sayılır.
        var everAnswered = false
        var missedPings = 0
        while !Task.isCancelled, state == .connected {
            try? await Task.sleep(for: .milliseconds(500))
            let box = box
            let pts = sink.lastPts
            // ölçüm FFI'de 800 ms'ye kadar bloklar: Swift'in sınırlı ortak havuzunu
            // değil kendi kuyruğunu meşgul etsin
            let probe = await withCheckedContinuation { (continuation: CheckedContinuation<(closed: Bool, untrusted: Bool, rtt: UInt32?, latency: Int64?), Never>) in
                Self.probeQueue.async {
                    guard let session = box.session else { return continuation.resume(returning: (true, false, nil, nil)) }
                    var latency: Int64?
                    let last = pts.get()
                    if let offset = session.hostClockOffsetNs(), last > 0 {
                        latency = Int64(RifloSession.monotonicTimeNs()) + offset - Int64(last)
                    }
                    continuation.resume(returning: (session.isClosed, session.closedAsUntrusted, session.measureRtt(), latency))
                }
            }
            guard !Task.isCancelled else { return }
            if probe.rtt != nil { everAnswered = true; missedPings = 0 } else if everAnswered { missedPings += 1 }
            // pairing-armed ya da trust'i silmiş host bağlantıyı kurulumdan SONRA
            // auth-failure ile kapatabilir — reconnect boşuna olur, re-pair gerekir
            if probe.closed, probe.untrusted {
                failUntrusted()
                return
            }
            if probe.closed || missedPings >= 4 {
                scheduleReconnect(L10n.s("Bağlantı koptu."))
                return
            }
            let frames = sink.frames.take()
            var next = stats
            next.fps = frames * 2
            next.codec = sink.codec
            next.videoSize = renderer?.videoSize ?? .zero
            if let rtt = probe.rtt { next.rttMs = Double(rtt) / 1000 }
            if let latency = probe.latency { next.latencyMs = max(0, Double(latency) / 1_000_000) }
            if next != stats { stats = next }
            if frames > 0, renderer != nil, !hasVideo { hasVideo = true }
            if videoPaused {
                videoDeadline = clock.now + Self.firstVideoTimeout
            } else if !hasVideo, clock.now >= videoDeadline {
                state = .failed(
                    L10n.s("Görüntü alınamadı. Karşı cihazda ekran paylaşımını ve ekran kaydı izinlerini kontrol edin."),
                    untrusted: false
                )
                teardown()
                return
            }
            let audioActive = sink.audioFrames.take() > 0
            if audioActive != receivingAudio { receivingAudio = audioActive }
        }
    }

    // MARK: Girdi

    /// Dokunulan noktayı host yankısını beklemeden çizer. Yalnızca izlemede çizilmez.
    /// Yakın yankı kabul edilir; uzak eski yankı parmak kalkana kadar yok sayılır.
    private var cursorShapes: [UInt64: (CGImage, CGPoint)] = [:]

    func applyCursorBitmap(hash: UInt64, hotspotX: Int16, hotspotY: Int16, width: Int, height: Int, rgba: Data) {
        let hotspot = CGPoint(x: CGFloat(hotspotX), y: CGFloat(hotspotY))
        if let known = cursorShapes[hash] {
            cursorImage = known.0
            cursorHotspot = known.1
            return
        }
        guard width > 0, height > 0, rgba.count == width * height * 4,
              let provider = CGDataProvider(data: rgba as CFData),
              let image = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
              ) else { return }
        if cursorShapes.count > 16 { cursorShapes.removeAll() }
        cursorShapes[hash] = (image, hotspot)
        cursorImage = image
        cursorHotspot = hotspot
    }

    public func predictCursor(from events: [InputEvent]) {
        guard !viewOnly else { return }
        guard let move = events.last(where: { if case .mouseMoveAbsolute = $0 { return true } else { return false } }),
              case .mouseMoveAbsolute(let x, let y) = move, x >= 0, y >= 0 else { return }
        cursor = CGPoint(x: Double(x) / 65535, y: Double(y) / 65535)
        localCursorUntil = Date().addingTimeInterval(0.2)
    }

    /// Sıralı, ana thread'i bekletmeyen girdi gönderimi.
    ///
    /// Fare hareketleri birleştirilir: ağ yavaşken saniyede 120 hareket olayı kuyrukta
    /// birikip imleci saniyelerce geride bırakıyordu. Bekleyen hareket varsa yalnızca
    /// en sonuncusu gönderilir; tık/tuş olayları sırayı korumak için önce bekleyen
    /// hareketi yollar.

    public nonisolated func send(_ event: InputEvent) {
        send([event])
    }

    public nonisolated func send(_ events: [InputEvent]) {
        // yalnızca izle: karşı tarafa hiçbir girdi gitmez (sunum, destek izleme)
        guard !viewOnlyFlag.value else { return }
        let box = box
        let mailbox = moveMailbox
        for event in events {
            switch event {
            case .mouseMoveAbsolute:
                if mailbox.setAbsolute(event) {
                    inputQueue.async { if let move = mailbox.take() { try? box.session?.sendInput(move) } }
                }
            case .mouseMoveRelative(let dx, let dy):
                if mailbox.addRelative(dx: dx, dy: dy) {
                    inputQueue.async { if let move = mailbox.take() { try? box.session?.sendInput(move) } }
                }
            default:
                inputQueue.async {
                    if let move = mailbox.take() { try? box.session?.sendInput(move) }
                    try? box.session?.sendInput(event)
                }
            }
        }
    }

    private nonisolated let moveMailbox = MoveMailbox()
    private nonisolated let viewOnlyFlag = AtomicFlag()

    /// Yalnızca izle modu — girdi gönderilmez.
    public var viewOnly = false {
        didSet { viewOnlyFlag.value = viewOnly }
    }

    private func post(_ work: @escaping @Sendable (RifloSession) -> Void) {
        let box = box
        inputQueue.async { if let session = box.session { work(session) } }
    }

    public func selectMonitor(_ id: UInt8) {
        activeMonitor = id
        userDidSelectMonitor = true
        post { try? $0.selectMonitor(id) }
    }

    // MARK: Pano

    private func startClipboard(_ session: RifloSession) {
        guard Preferences.shared.clipboardSync else { return }
        #if os(macOS)
        let box = box
        let sync = ClipboardSync { content in
            DispatchQueue.global(qos: .utility).async {
                switch content {
                case .text(let text): try? box.session?.sendClipboardText(text)
                case .png(let data): try? box.session?.sendClipboardPng(data)
                }
            }
        }
        clipboard = sync
        sync.start()
        #else
        lastPasteboardChange = UIPasteboard.general.changeCount
        #endif
    }

    private func applyRemoteClipboard(_ content: ClipboardContent) {
        guard Preferences.shared.clipboardSync else { return }
        #if os(macOS)
        clipboard?.applyRemote(content)
        #else
        switch content {
        case .text(let text):
            lastClipboardText = text
            lastClipboardPng = nil
            UIPasteboard.general.string = text
        case .png(let data):
            lastClipboardPng = data
            lastClipboardText = nil
            if let image = UIImage(data: data) {
                UIPasteboard.general.image = image
            }
        }
        lastPasteboardChange = UIPasteboard.general.changeCount
        #endif
    }

    #if os(iOS)
    /// iOS panoyu sürekli okumaya izin vermez (her okumada uyarı çıkar); uygulamaya
    /// dönüşte bir kez kontrol edilir.
    public func syncClipboardToHost() {
        guard state == .connected, Preferences.shared.clipboardSync else { return }
        let count = UIPasteboard.general.changeCount
        guard count != lastPasteboardChange else { return }
        lastPasteboardChange = count
        // görsel önce — kullanıcının kopyaladığı görseldir; 12 MB üzeri atlanır
        if let image = UIPasteboard.general.image, let png = image.pngData(), png.count <= 12 * 1024 * 1024, png != lastClipboardPng {
            lastClipboardPng = png
            lastClipboardText = nil
            post { try? $0.sendClipboardPng(png) }
            return
        }
        guard let text = UIPasteboard.general.string, !text.isEmpty, text != lastClipboardText else { return }
        lastClipboardText = text
        lastClipboardPng = nil
        post { try? $0.sendClipboardText(text) }
    }
    #endif

    // MARK: Dosya

    public func acceptIncomingOffer() {
        guard let offer = incomingOffers.first, let session = box.session else { return }
        incomingOffers.removeFirst()
        accept(offer, verb: .receiving, session: session)
    }

    public func rejectIncomingOffer() {
        guard let offer = incomingOffers.first, let session = box.session else { return }
        incomingOffers.removeFirst()
        try? session.rejectFile(transferId: offer.transferId)
    }

    /// Teklifi kabul edip aktarım satırını wire transfer id'ye bağlar — bu id ile
    /// gelen ilerleme olayları doğru satıra yazılır (eşzamanlı alımlar karışmaz).
    private func accept(_ offer: RifloSession.IncomingFileOffer, verb: TransferVerb, session: RifloSession) {
        #if os(macOS)
        let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        #else
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        #endif
        guard let folder else { return }
        let dest = Self.uniqueDestination(in: folder, name: offer.name)
        // pull sırasında açılmış bekleme satırı varsa onu devral — kullanıcı
        // indirmeye dokunduğu anda gördüğü satır ilerlemeyi sürdürsün
        let pendingRow = popPendingPull(offer.name)
        do {
            try session.acceptFile(transferId: offer.transferId, destPath: dest.path)
            let row = pendingRow
                ?? beginTransfer(name: dest.lastPathComponent, direction: .receiving, text: verb.activeText(dest.lastPathComponent))
            recvRows[offer.transferId] = row
        } catch {
            finishTransfer(row: pendingRow, text: L10n.s("Dosya alınamadı"), status: .failed)
        }
    }

    public var remoteFolderTitle: String {
        let name = (remotePath as NSString).lastPathComponent
        return name.isEmpty ? L10n.s("Ev") : name
    }

    public var canLeaveRemoteFolder: Bool {
        let parent = (remotePath as NSString).deletingLastPathComponent
        return !remotePath.isEmpty && parent != remotePath && parent != "/"
    }

    public func refreshRemote(path: String = "") {
        guard let session = box.session else { return }
        let requested = path.isEmpty ? remotePath : path
        let collected = RemoteListBox()
        remoteListError = nil
        do {
            try session.listDirectory(path: requested, entry: { name, flag, size in
                if flag == 2 {
                    collected.path = name
                    return
                }
                let full = (collected.path as NSString).appendingPathComponent(name)
                collected.files.append(RemoteFile(name: name, path: full, isDirectory: flag == 1, size: size))
            }, done: { status in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if status == 0 {
                        self.remotePath = collected.path
                        self.remoteFiles = collected.files
                        self.remoteListError = nil
                    } else {
                        self.remoteListError = L10n.s("Klasör açılamadı")
                    }
                }
            })
        } catch {
            remoteListError = L10n.s("Klasör açılamadı")
        }
    }

    public func openRemote(_ file: RemoteFile) {
        guard file.isDirectory else { return }
        refreshRemote(path: file.path)
    }

    public func leaveRemoteFolder() {
        guard canLeaveRemoteFolder else { return }
        refreshRemote(path: (remotePath as NSString).deletingLastPathComponent)
    }

    public func downloadRemote(_ file: RemoteFile) {
        guard !file.isDirectory, let session = box.session else { return }
        expectDownload(file.name)
        // satır dokunuş anında görünür; teklif gelip kabul edilince wire id'ye bağlanır
        let row = beginTransfer(name: file.name, direction: .receiving, text: TransferVerb.downloading.activeText(file.name))
        pushPendingPull(file.name, row: row)
        do {
            try session.pullFile(path: file.path) { status in
                Task { @MainActor [weak self] in
                    guard let self, status != 0 else { return }
                    self.cancelExpectedDownload(file.name)
                    self.dropPendingPull(file.name, row: row)
                    self.finishTransfer(row: row, text: L10n.f("İndirilemedi: %@", file.name), status: .failed)
                }
            }
        } catch {
            cancelExpectedDownload(file.name)
            dropPendingPull(file.name, row: row)
            finishTransfer(row: row, text: L10n.f("İndirilemedi: %@", file.name), status: .failed)
        }
    }

    public func uploadIntoRemote(url: URL) {
        guard let session = box.session else { return }
        let directory = remotePath
        let scoped = url.startAccessingSecurityScopedResource()
        let name = url.lastPathComponent
        let row = beginTransfer(name: name, direction: .sending, text: TransferVerb.uploading.activeText(name))
        Task.detached { [weak self] in
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                try session.sendFile(into: directory, path: url.path) { done, total in
                    Task { @MainActor [weak self] in self?.progress(row: row, done: done, total: total, verb: .uploading) }
                } done: { status in
                    Task { @MainActor [weak self] in
                        self?.finishTransfer(row: row, text: status == 0 ? L10n.f("%@ klasöre kondu", name) : L10n.f("Yüklenemedi: %@", name), status: status == 0 ? .success : .failed)
                        if status == 0 { self?.refreshRemote(path: directory) }
                    }
                }
            } catch {
                await self?.finishTransfer(row: row, text: L10n.f("Yüklenemedi: %@", name), status: .failed)
            }
        }
    }

    private func acceptDownload(_ offer: RifloSession.IncomingFileOffer) {
        guard let session = box.session else { return }
        accept(offer, verb: .downloading, session: session)
    }

    public private(set) var microphoneOn = false
    private var microphone: MicrophoneCapture?

    public func toggleMicrophone() {
        if microphoneOn {
            microphone?.stop()
            microphone = nil
            microphoneOn = false
            return
        }
        guard let session = box.session else { return }
        let mic = MicrophoneCapture()
        mic.onFrames = { frames in
            for frame in frames {
                try? session.sendAudioPcm(frame)
            }
        }
        microphone = mic
        microphoneOn = true
        Task { [weak self] in
            do {
                try await mic.start()
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    self.microphone?.stop()
                    self.microphone = nil
                    self.microphoneOn = false
                    self.postNotice(L10n.s("Mikrofon açılamadı"))
                }
            }
        }
    }

    public func sendFile(url: URL) {
        guard let session = box.session else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        let path = url.path
        let name = url.lastPathComponent
        let row = beginTransfer(name: name, direction: .sending, text: TransferVerb.sending.activeText(name))
        Task.detached { [weak self] in
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                try session.sendFile(path: path) { done, total in
                    Task { @MainActor [weak self] in self?.progress(row: row, done: done, total: total, verb: .sending) }
                } done: { status in
                    Task { @MainActor [weak self] in
                        self?.finishTransfer(row: row, text: status == 0 ? L10n.f("%@ gönderildi", name) : L10n.f("Gönderilemedi: %@", name), status: status == 0 ? .success : .failed)
                    }
                }
            } catch {
                await self?.finishTransfer(row: row, text: L10n.f("Gönderilemedi: %@", name), status: .failed)
            }
        }
    }

    private func receiveProgress(transferId: UInt32, done: UInt64, total: UInt64, status: Int32) {
        if status == 0 {
            let row = recvRows[transferId] ?? bindOrphanReceive(transferId: transferId)
            progress(row: row, done: done, total: total, verb: .receiving)
            return
        }
        guard let row = recvRows[transferId] else { return }
        let name = transfers.first { $0.id == row }?.name ?? L10n.s("Dosya")
        switch status {
        case 1: finishTransfer(row: row, text: "\(name) — \(downloadsLabel)", status: .success)
        case -2: finishTransfer(row: row, text: L10n.f("%@ aktarımı iptal edildi", name), status: .cancelled)
        default: finishTransfer(row: row, text: L10n.f("%@ alınamadı", name), status: .failed)
        }
    }

    /// Kabulü atlanmış ya da satır bağlantısı kurulamamış alım — yine de kendi
    /// transfer id'siyle izlenir, başka aktarımın satırına yazılmaz.
    private func bindOrphanReceive(transferId: UInt32) -> UInt32 {
        let row = beginTransfer(name: L10n.s("Dosya"), direction: .receiving, text: TransferVerb.receiving.activeText(L10n.s("Dosya")))
        recvRows[transferId] = row
        return row
    }

    private var downloadsLabel: String {
        #if os(macOS)
        L10n.s("İndirilenler klasörüne kaydedildi")
        #else
        L10n.s("Dosyalar › Riflo klasörüne kaydedildi")
        #endif
    }

    enum TransferVerb {
        case receiving, downloading, uploading, sending
        /// Tam cümle formatı — tablo İngilizce'de söz dizimini doğal sıraya çevirir
        /// ("file.txt indiriliyor…" → "Downloading file.txt…"); parça birleştirme
        /// yapılsaydı İngilizce "file.txt downloading…" gibi bozuk çıkıyordu.
        func activeText(_ name: String) -> String {
            switch self {
            case .receiving: L10n.f("%@ alınıyor…", name)
            case .downloading: L10n.f("%@ indiriliyor…", name)
            case .uploading: L10n.f("%@ yükleniyor…", name)
            case .sending: L10n.f("%@ gönderiliyor…", name)
            }
        }
    }

    private func expectDownload(_ name: String) {
        expectedDownloads[name, default: 0] += 1
    }

    private func consumeExpectedDownload(_ name: String) -> Bool {
        guard let count = expectedDownloads[name], count > 0 else { return false }
        if count == 1 { expectedDownloads.removeValue(forKey: name) } else { expectedDownloads[name] = count - 1 }
        return true
    }

    private func cancelExpectedDownload(_ name: String) {
        _ = consumeExpectedDownload(name)
    }

    @discardableResult
    private func beginTransfer(name: String, direction: TransferItem.Direction, text: String) -> UInt32 {
        let row = nextTransferRow
        nextTransferRow += 1
        transfers.append(TransferItem(id: row, name: name, direction: direction, fraction: nil, status: .active, text: text))
        return row
    }

    private func progress(row: UInt32, done: UInt64, total: UInt64, verb: TransferVerb) {
        // terminal duruma çekilmiş satıra geç gelen ilerleme (iptal/bitiş yarışı)
        // satırı aktife döndürüp sonsuza dek ekranda tutmasın
        guard total > 0, let index = transfers.firstIndex(where: { $0.id == row }),
              transfers[index].status == .active else { return }
        let fraction = min(1, Double(done) / Double(total))
        let now = Date()
        // Parça başına çizim video karesini böler; satır başına saniyede en fazla on güncelleme.
        if let last = progressPaint[row], fraction < 1, now.timeIntervalSince(last) < 0.1 { return }
        progressPaint[row] = now
        let percent = Int((fraction * 100).rounded())
        transfers[index].fraction = fraction
        // yüzde yerleşimi tablodan gelir: tr "%42", en "42%"
        transfers[index].text = L10n.f("%@ · %%%d", verb.activeText(transfers[index].name), percent)
    }

    /// Aktarımı terminal duruma çeker; satır dört saniye görünür kalıp silinir.
    /// `row == nil` çağrıya özel satırı olmayan hatalar için tek kullanımlık
    /// notice satırı açar (ör. kabul daha başlamadan başarısız oldu).
    private func finishTransfer(row: UInt32?, text: String, status: TransferItem.Status = .success) {
        guard let row else {
            postNotice(text, status: status)
            return
        }
        guard let index = transfers.firstIndex(where: { $0.id == row }) else { return }
        transfers[index].status = status
        transfers[index].fraction = nil
        transfers[index].text = text
        progressPaint.removeValue(forKey: row)
        recvRows = recvRows.filter { $0.value != row }
        scheduleTransferLinger(row: row)
    }

    /// Aktarım dışı kısa bildirim (mikrofon hatası vb.) — toast'ta dört saniye kalır.
    private func postNotice(_ text: String, status: TransferItem.Status = .failed) {
        let row = nextTransferRow
        nextTransferRow += 1
        transfers.append(TransferItem(id: row, name: "", direction: .notice, fraction: nil, status: status, text: text))
        scheduleTransferLinger(row: row)
    }

    private func scheduleTransferLinger(row: UInt32) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, let index = self.transfers.firstIndex(where: { $0.id == row }),
                  self.transfers[index].status != .active else { return }
            self.transfers.remove(at: index)
            self.progressPaint.removeValue(forKey: row)
        }
    }

    static func uniqueDestination(in folder: URL, name: String) -> URL {
        let safe = FileNames.sanitized(name)
        var url = folder.appendingPathComponent(safe)
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var counter = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent(ext.isEmpty ? "\(stem) \(counter)" : "\(stem) \(counter).\(ext)")
            counter += 1
        }
        return url
    }
}

/// Karşı taraftan gelen dosya adı güvenilmez: yol parçaları, "..", gizli dosya
/// önekleri ve kontrol karakterleri temizlenir; boş kalırsa varsayılan ad.
public enum FileNames {
    public static func sanitized(_ raw: String) -> String {
        var name = raw.replacingOccurrences(of: "\\", with: "/").components(separatedBy: "/").last ?? ""
        name = String(name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && $0 != ":" })
        while name.hasPrefix(".") { name.removeFirst() }
        name = name.trimmingCharacters(in: .whitespaces)
        if name.count > 200 { name = String(name.suffix(200)) }
        return name.isEmpty ? L10n.s("riflo-dosya") : name
    }
}

// MARK: - Thread güvenli yardımcılar

final class SessionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: RifloSession?

    var session: RifloSession? {
        lock.lock(); defer { lock.unlock() }
        return stored
    }

    func set(_ session: RifloSession?) {
        lock.lock(); stored = session; lock.unlock()
    }

    func take() -> RifloSession? {
        lock.lock(); let session = stored; stored = nil; lock.unlock()
        return session
    }
}

/// Gönderilmeyi bekleyen tek fare hareketi (mutlak) ya da birikmiş göreli delta.
/// İmleç paketlerini tek ana-thread çizimine indirger; aradaki konumlar düşmez, sonuncusu kalır.
final class CursorCoalescer: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: CGPoint?
    private var fresh = false
    private var scheduled = false
    private let apply: @Sendable (CGPoint?) -> Void

    init(apply: @escaping @Sendable (CGPoint?) -> Void) {
        self.apply = apply
    }

    func push(_ point: CGPoint?) {
        lock.lock()
        latest = point
        fresh = true
        if scheduled {
            lock.unlock()
            return
        }
        scheduled = true
        lock.unlock()
        DispatchQueue.main.async { [self] in
            self.lock.lock()
            let point = self.latest
            let fresh = self.fresh
            self.fresh = false
            self.scheduled = false
            self.lock.unlock()
            if fresh { self.apply(point) }
        }
    }
}

final class MoveMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: InputEvent?

    /// true: kuyrukta bu hareketi taşıyacak iş yok, yeni iş planlanmalı.
    func setAbsolute(_ event: InputEvent) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let schedule = pending == nil
        pending = event
        return schedule
    }

    func addRelative(dx: Int32, dy: Int32) -> Bool {
        lock.lock(); defer { lock.unlock() }
        switch pending {
        case .mouseMoveRelative(let x, let y)?:
            pending = .mouseMoveRelative(dx: x &+ dx, dy: y &+ dy)
            return false
        case nil:
            pending = .mouseMoveRelative(dx: dx, dy: dy)
            return true
        default:
            // bekleyen mutlak hareketin yerini göreli alır (iki modun karışması nadirdir);
            // o hareketi taşıyacak iş zaten kuyrukta
            pending = .mouseMoveRelative(dx: dx, dy: dy)
            return false
        }
    }

    func take() -> InputEvent? {
        lock.lock(); defer { lock.unlock() }
        let event = pending
        pending = nil
        return event
    }
}

final class AtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

final class AtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() { lock.lock(); value += 1; lock.unlock() }
    func take() -> Int { lock.lock(); defer { value = 0; lock.unlock() }; return value }
}

final class AtomicPts: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt64 = 0
    func set(_ new: UInt64) { lock.lock(); value = new; lock.unlock() }
    func get() -> UInt64 { lock.lock(); defer { lock.unlock() }; return value }
}

/// Decode çıktısını doğrudan Metal'e verir; ana thread'e dokunmaz.
final class FrameSink: DecodeOutput, @unchecked Sendable {
    let renderer: MetalRenderer?
    let peerId: String
    let frames = AtomicCounter()
    let audioFrames = AtomicCounter()
    let lastPts = AtomicPts()
    weak var session: SessionBox?
    private let lock = NSLock()
    private var total = 0
    private var _codec = "HEVC"

    var codec: String {
        get { lock.lock(); defer { lock.unlock() }; return _codec }
        set { lock.lock(); _codec = newValue; lock.unlock() }
    }

    init(renderer: MetalRenderer?, peerId: String) {
        self.renderer = renderer
        self.peerId = peerId
    }

    func decodeEngine(_ engine: DecodeEngine, didDecode pixelBuffer: CVPixelBuffer, presentationTimeNs: UInt64) {
        lastPts.set(presentationTimeNs)
        renderer?.submit(pixelBuffer: pixelBuffer)
        frames.increment()
    }

    func decodeEngineDidDropFrame(_ engine: DecodeEngine) {
        requestKeyframeThrottled()
    }

    private var lastKeyframeRequest: TimeInterval = 0

    /// Bozuk/eksik akışta saniyede en fazla iki anahtar kare isteği.
    func requestKeyframeThrottled() {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        guard now - lastKeyframeRequest > 0.5 else { lock.unlock(); return }
        lastKeyframeRequest = now
        lock.unlock()
        let box = session
        DispatchQueue.global(qos: .userInitiated).async { try? box?.session?.requestKeyframe() }
    }

    /// Throttle sayacını atlayan zorunlu istek — duraklatmadan dönüşte
    /// P-kare zinciri kırık olduğu için toparlanma anahtar kareye bağlı.
    func requestKeyframeNow() {
        lock.lock()
        lastKeyframeRequest = 0
        lock.unlock()
        requestKeyframeThrottled()
    }
}

private final class RemoteListBox: @unchecked Sendable {
    var path = ""
    var files: [RemoteSession.RemoteFile] = []
}
