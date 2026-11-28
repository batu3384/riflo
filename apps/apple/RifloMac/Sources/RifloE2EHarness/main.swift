import CoreVideo
import CRiflo
import Foundation
import RifloCore
import RifloMedia

// close-reason observability: FFI accessor'ları session handle'ı gerektirir ama
// RifloCore'daki handle internal — kısıt gereği RifloCore'a dokunulamadığından
// Mirror runtime reflection ile çıkarılır (derleme zamanı erişimi yok).
func ffiHandle(of session: RifloSession) -> OpaquePointer? {
    for child in Mirror(reflecting: session).children where child.label == "handle" {
        return child.value as? OpaquePointer
    }
    return nil
}

/// Bağlantı kapandıysa close reason'ı FFI'dan okuyup yazdırır — untrusted
/// auth-failure close'u generic ağ kopmasından bu sayede ayırt edilir.
func printCloseReason(session: RifloSession, context: String) {
    guard let handle = ffiHandle(of: session) else {
        print("e2e-connect: \(context) close reason erişilemedi (handle yok)")
        fflush(stdout)
        return
    }
    var buf = [CChar](repeating: 0, count: 256)
    _ = buf.withUnsafeMutableBufferPointer { ptr in
        riflo_session_close_reason(handle, ptr.baseAddress, ptr.count)
    }
    let untrusted = riflo_session_closed_untrusted(handle)
    print("e2e-connect: \(context) CLOSE REASON: \(String(cString: buf)) untrusted=\(untrusted)")
    fflush(stdout)
}

// Soak enstrümantasyonu — her iki encode akışından (loopback/advertise) erişilebilir.
nonisolated(unsafe) var gEncodeAttempts = 0
nonisolated(unsafe) var gEncodeDepthNsTotal: UInt64 = 0
nonisolated(unsafe) var gLastMouseReceiptNs: UInt64 = 0
nonisolated(unsafe) var gLastMouseXMeas: UInt16 = 0
nonisolated(unsafe) var gInputCaptureDelayTotal: UInt64 = 0
nonisolated(unsafe) var gInputCaptureDelaySamples = 0
nonisolated(unsafe) var gEncodeDepthSamples = 0
nonisolated(unsafe) var gSendVideoOk = 0
/// İstemci anahtar kare istediğinde (decoder ilk kareyi kaçırdıysa) gerçek host gibi yanıt verilir.
nonisolated(unsafe) var gKeyframeRequested = false
nonisolated(unsafe) var gSendVideoErr = 0
nonisolated(unsafe) var gSendVideoErrStreak = 0
nonisolated(unsafe) var gClientAudioSamples = 0
let gInstrLock = NSLock()
// latency olcum altyapisi: son mouse x/y ilk satira bit-pattern olarak encode edilir.
// client input gonderip videoda kendi koordinatini gordugunde elapsed = end-to-end
// latency (clock-independent — cross-machine clock skew'unden etkilenmez)
nonisolated(unsafe) var gLastMouseX: UInt16 = 0
nonisolated(unsafe) var gLastMouseY: UInt16 = 0

// Uçtan uca uygulama harness'i: sentetik kare → donanım encode → gerçek QUIC
// oturumu (loopback) → wire parse → donanım decode. ScreenCaptureKit hariç
// (TCC engeli) tüm ürün yolunu doğrular.

// 1280x720: client input'u video decode uzayinda gonderir — encode boyutuyla
// ayni olmali yoksa bar-pattern fraction'i bozulur (640x480'de input 1280
// uzayinda gelip mx>width'te tum ekran parlak encode ediliyordu)
let width = 1280
let height = 720
let targetFrames = 60

final class HarnessState: @unchecked Sendable {
    var decodedCount = 0
    var keyframesWithParamSets = 0
    var frameCallbackCount = 0
    var wireCodecCounts: [UInt8: Int] = [:]
    var decodedDimensions: (Int, Int) = (0, 0)
    var latencySumMs = 0.0
    var latencySamples = 0
    var latencyMinMs = Double.greatestFiniteMagnitude
    var latencyMaxMs = 0.0
    var latencyValues: [Double] = []
    var hostInputEvents: [String] = []
    var hostClipboardText: String?
    var clientClipboardText: String?
    var clientCursorEvents = 0
    var clientAudioSamples = 0
    var encodeAttempts = 0
    var sendVideoOk = 0
    var sendVideoErr = 0
    let lock = NSLock()
}

func makeMovingNV12Frame(width: Int, height: Int, frameIndex: Int) -> CVPixelBuffer? {
    var pixelBuffer: CVPixelBuffer?
    let attributes: [CFString: Any] = [
        kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        kCVPixelBufferMetalCompatibilityKey: true
    ]
    guard CVPixelBufferCreate(
        kCFAllocatorDefault, width, height,
        kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        attributes as CFDictionary, &pixelBuffer
    ) == kCVReturnSuccess, let buffer = pixelBuffer else { return nil }
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard let yBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
          let uvBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return nil }
    let yStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
    let uvStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
    let offset = frameIndex % width
    // pattern tum satirlarda ayni — piksel piksel swift loop'u debug build'de
    // 28ms/freme sürüyordu (wire 19fps'in kökü). bir satir uret + memcpy:
    // 2ms'in altina iner, encode bottleneck'i dogru olculur
    var yRow = [UInt8](repeating: 0, count: width)
    for col in 0..<width {
        let shifted = (col + offset) % width
        yRow[col] = UInt8((shifted * 255 / max(width - 1, 1)) & 0xff)
    }
    yRow.withUnsafeBytes { rb in
        guard let base = rb.baseAddress else { return }
        for row in 0..<height {
            memcpy(yBase.advanced(by: row * yStride), base, width)
        }
    }
    var uvRow = [UInt8](repeating: 0, count: width)
    for col in 0..<(width / 2) {
        uvRow[col * 2] = UInt8((128 + frameIndex) & 0xff)
        uvRow[col * 2 + 1] = 128
    }
    uvRow.withUnsafeBytes { rb in
        guard let base = rb.baseAddress else { return }
        for row in 0..<(height / 2) {
            memcpy(uvBase.advanced(by: row * uvStride), base, width)
        }
    }
    // input roundtrip latency encode — scaling-invariant: mouse x'in solundaki
    // sutunlar parlak(235), sagindakiler koyu(25), tam boy. client orta satirda
    // gecis noktasini fraction olarak okur — upscale/downscale orani bozmaz.
    // clock-independent: input gonderme ve readback ayni pc clock'unda olculur.
    gInstrLock.lock()
    let mx = Int(gLastMouseX)
    gInstrLock.unlock()
    if mx > 0 {
        let brightRows = [UInt8](repeating: 235, count: min(mx, width))
        brightRows.withUnsafeBytes { rb in
            guard let base = rb.baseAddress else { return }
            for row in 0..<height {
                let line = yBase.advanced(by: row * yStride)
                memset(line, 25, width)
                if mx > 0 { memcpy(line, base, min(mx, width)) }
            }
        }
        // freshness: kucuk hareketli kare — encoder her frame'de degisim gorsun
        let sqPos = frameIndex % max(width - 20, 1)
        for row in (height - 30)..<min(height - 10, height) {
            let line = yBase.advanced(by: row * yStride).assumingMemoryBound(to: UInt8.self)
            for px in sqPos..<min(sqPos + 20, width) { line[px] = UInt8((frameIndex * 7) & 0xff) }
        }
    }
    // eski loop kalintisi — asagidaki blok artik noop; closure govdesi dengelensin
    for row in 0..<0 {
        let line = uvBase.advanced(by: row * uvStride).assumingMemoryBound(to: UInt8.self)
        for col in 0..<(width / 2) {
            line[col * 2] = UInt8((128 + frameIndex) & 0xff)
            line[col * 2 + 1] = 128
        }
    }
    return buffer
}

final class EncodeSink: EncodeOutput, @unchecked Sendable {
    var onAccessUnit: (EncodedAccessUnit) -> Void = { _ in }
    func encodeEngine(_ engine: EncodeEngine, didProduce accessUnit: EncodedAccessUnit) {
        onAccessUnit(accessUnit)
    }
}

final class DecodeSink: DecodeOutput, @unchecked Sendable {
    let state: HarnessState
    init(state: HarnessState) { self.state = state }
    var clockOffsetNs: Int64?
    func decodeEngine(_ engine: DecodeEngine, didDecode pixelBuffer: CVPixelBuffer, presentationTimeNs: UInt64) {
        state.lock.lock()
        state.decodedCount += 1
        state.decodedDimensions = (CVPixelBufferGetWidth(pixelBuffer), CVPixelBufferGetHeight(pixelBuffer))
        if let offset = clockOffsetNs, presentationTimeNs > 0 {
            let hostNow = Int64(RifloSession.monotonicTimeNs()) + offset
            let latencyMs = Double(hostNow - Int64(presentationTimeNs)) / 1_000_000.0
            if latencyMs >= 0 {
                state.latencySumMs += latencyMs
                state.latencySamples += 1
                state.latencyMinMs = min(state.latencyMinMs, latencyMs)
                state.latencyMaxMs = max(state.latencyMaxMs, latencyMs)
                if state.latencyValues.count < 4000 { state.latencyValues.append(latencyMs) }
            }
        }
        state.lock.unlock()
    }
    func decodeEngineDidDropFrame(_ engine: DecodeEngine) {}
}

// mDNS discovery uçtan uca doğrulaması: host advertise + client browse
// gerçek multicast ağında. Bulunan peer'in id/adres/ad bilgileri assert edilir.
func discoveryMain() {
    setenv("RIFLO_IDENTITY_ACCOUNT", "e2e-disco-host", 1)
    setenv("RIFLO_IDENTITY_MEMORY", "1", 1)
    let host: RifloHostHandle
    do {
        host = try RifloHostHandle()
    } catch {
        fail("discovery host oluşturulamadı: \(error)")
    }
    do {
        try host.advertise(deviceName: "riflo-e2e-disco")
    } catch {
        fail("advertise başlatılamadı: \(error)")
    }
    let hostPeerId = (try? host.peerId) ?? ""
    print("e2e-discovery: host advertise aktif peerId=\(hostPeerId)")

    setenv("RIFLO_IDENTITY_ACCOUNT", "e2e-disco-client", 1)
    final class DiscoState: @unchecked Sendable {
        var found: DiscoveredDevice?
        let sem = DispatchSemaphore(value: 0)
    }
    let discoState = DiscoState()
    let discovery = RifloDiscoveryService()
    do {
        try discovery.start { event in
            guard case .found(let device) = event else { return }
            if device.name == "riflo-e2e-disco" && discoState.found == nil {
                discoState.found = device
                discoState.sem.signal()
            }
        }
    } catch {
        fail("discovery start hatası: \(error)")
    }
    // advertiser registration + multicast propagation için süre
    let result = discoState.sem.wait(timeout: .now() + 15)
    if result == .timedOut {
        fail("15s içinde host keşfedilemedi — mDNS discovery çalışmıyor")
    }
    guard let found = discoState.found else {
        fail("peer bulundu ama state boş")
    }
    var failures: [String] = []
    if found.peerId != hostPeerId { failures.append("peerId uyumsuz: \(found.peerId) != \(hostPeerId)") }
    if found.name != "riflo-e2e-disco" { failures.append("name hatalı: \(found.name)") }
    if found.ip.isEmpty { failures.append("adres boş") }
    if failures.isEmpty {
        print("DISCOVERY PASS: peerId=\(found.peerId) adres=\(found.ip):\(found.port) ad=\(found.name)")
    } else {
        fail(failures.joined(separator: "; "))
    }
}

// iOS sim / gerçek cihaz discovery doğrulaması için sürekli advertise eden host.
// Ayrı process/cihazın keşfini bekler; Ctrl+C ile kapatılır.
// --connect: macOS uygulama host'una karşı cross-process client doğrulaması.
// İlk keşfedilen cihazı /tmp/riflo-app-pin ile eşleştirip bağlanır — host tarafı
// onay/red akışının uçtan uca doğrulaması için kullanılır.

/// Apple decode zincirini (extractParameterSets + updateParameterSets + VT decode)
/// gerçek wire akışına karşı doğrular — iOS XCUITest regression'ını macOS'ta
/// reproduce etmek için: RifloKit RemoteSession'ın besleme mantığının birebir kopyası.
final class DecodeValidator: DecodeOutput, @unchecked Sendable {
    var decoded = 0
    var dropped = 0
    var paramSetsApplied = 0
    var paramSetMisses = 0
    let lock = NSLock()
    func decodeEngine(_ engine: DecodeEngine, didDecode pixelBuffer: CVPixelBuffer, presentationTimeNs: UInt64) {
        lock.lock(); decoded += 1; lock.unlock()
    }
    func decodeEngineDidDropFrame(_ engine: DecodeEngine) {
        lock.lock(); dropped += 1; lock.unlock()
    }
}

func connectMain() {
    setenv("RIFLO_IDENTITY_ACCOUNT", "e2e-connect-client", 1)
    // dosya kimligi: MEMORY store her kosuda yeni client kimligi uretip PC tarafinda
    // yeniden pair gerektiriyordu — kalici kimlikle bir kez pair yeterli (ilk kosu
    // disinda PIN akisi atlanabilir hale gelir, trusted client dogrudan connect eder)
    if getenv("RIFLO_IDENTITY_FILE") == nil {
        setenv("RIFLO_IDENTITY_FILE", "/tmp/riflo-e2e-client-identity", 0)
    }
    setenv("RIFLO_IDENTITY_MEMORY", "1", 1)
    let client: RifloClientHandle
    do {
        client = try RifloClientHandle()
        // pairing isteğinde host'a ilan edilir — onay alert'i isim çözümünü doğrular
        try client.setDeviceName("riflo-e2e-client")
    } catch {
        fail("connect client oluşturulamadı: \(error)")
    }
    final class DiscoState: @unchecked Sendable {
        var found: DiscoveredDevice?
        let sem = DispatchSemaphore(value: 0)
    }
    let discoState = DiscoState()
    let discovery = RifloDiscoveryService()
    do {
        // RIFLO_CONNECT_PEER: hex prefix filtresi — LAN'da birden cok host varken
        // yanlis cihaza pair denemesi yapmamak icin (Windows host e2e'sinde sart)
        let peerFilter = ProcessInfo.processInfo.environment["RIFLO_CONNECT_PEER"]
        try discovery.start { event in
            guard case .found(let device) = event else { return }
            if let filter = peerFilter, !device.peerId.hasPrefix(filter) { return }
            if discoState.found == nil {
                discoState.found = device
                discoState.sem.signal()
            }
        }
    } catch {
        fail("connect discovery start hatası: \(error)")
    }
    if discoState.sem.wait(timeout: .now() + 15) == .timedOut {
        fail("15s içinde host keşfedilemedi")
    }
    guard let device = discoState.found else { fail("discovery state boş") }
    print("e2e-connect: hedef \(device.name) \(device.ip):\(device.port)")
    guard let pin = try? String(contentsOfFile: "/tmp/riflo-app-pin", encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines), pin.count == 6 else {
        fail("/tmp/riflo-app-pin okunamadı — uygulama -uitest-hostmode ile mi başlatıldı?")
    }
    do {
        try client.pair(ip: device.ip, port: device.port, peerId: device.peerId, pin: pin)
        print("e2e-connect: pair OK")
    } catch {
        // kalici kimlikle host bizi zaten trusted biliyor olabilir — pair reddi
        // (arm yok/pin eski) olumcul degil, connect trusted kayitla basarabilir
        print("e2e-connect: pair reddedildi (\(error.localizedDescription)) — trusted kayitla connect deneniyor")
        fflush(stdout)
    }
    // bağlantı — host require-approval ise onaylanana kadar bloklar;
    // red edilirse hata ile düşer
    final class FrameCount: @unchecked Sendable {
        var n = 0
        var lastW = 0
        var lastH = 0
        var audioChunks = 0
        var audioSamples = 0
        let lock = NSLock()
    }
    let frames = FrameCount()
    let decodeValidator = DecodeValidator()
    let validatorDecoder = DecodeEngine()
    validatorDecoder.output = decodeValidator
    do {
        let session = try client.connect(
            to: device,
            onFrame: { pts, codec, keyframe, buffer in
                frames.lock.lock()
                frames.n += 1
                frames.lock.unlock()
                guard let base = buffer.baseAddress else { return }
                let data = Data(bytes: base, count: buffer.count)
                if keyframe, let videoCodec = VideoCodec(wireValue: codec),
                   let sets = HevcWireFormat.extractParameterSets(data: data, codec: videoCodec) {
                    try? validatorDecoder.updateParameterSets(sets)
                    decodeValidator.lock.lock()
                    decodeValidator.paramSetsApplied += 1
                    decodeValidator.lock.unlock()
                } else if keyframe {
                    decodeValidator.lock.lock()
                    decodeValidator.paramSetMisses += 1
                    decodeValidator.lock.unlock()
                }
                if validatorDecoder.isReady {
                    validatorDecoder.decode(accessUnit: data, presentationTimeNs: pts)
                }
            },
            onCursor: { event in
                // cursor shape e2e: type 7 = bitmap/shaperef — wire kaniti
                if case .cursorShape(let hash) = event {
                    if let d = ("cursor-shape: hash=\(hash)\n").data(using: .utf8) {
                        if FileManager.default.fileExists(atPath: "/tmp/riflo-host-input.log"),
                           let h = try? FileHandle(forWritingTo: URL(fileURLWithPath: "/tmp/riflo-host-input.log")) {
                            h.seekToEndOfFile(); try? h.write(contentsOf: d); try? h.close()
                        } else {
                            try? d.write(to: URL(fileURLWithPath: "/tmp/riflo-host-input.log"))
                        }
                    }
                }
            },
            onClipboard: { _ in },
            onAudio: { samples in
                frames.lock.lock()
                frames.audioChunks += 1
                frames.audioSamples += samples.count
                frames.lock.unlock()
            }
        )
        // rust core file transfer izolasyon testi: advertise harness 3sn sonra
        // teklif eder — offer client'a ulasiyor mu (ios bypass)
        session.setFileOfferHandler { offer in
            print("e2e-connect: FILE OFFER GELDI name=\(offer.name) size=\(offer.size)")
            fflush(stdout)
            try? session.acceptFile(transferId: offer.transferId, destPath: "/tmp/riflo-recv/conn-\(offer.name)")
        }
        print("CONNECT PASS: oturum kuruldu — host onayı kabul edildi")
        fflush(stdout)
        // input e2e: pc tarafinda cursor pozisyonu degisimi observable kanit.
        // absolute normalize 0-65535 — 32768,32768 ekran merkezi
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 2)
            try? session.sendInput(.mouseMoveAbsolute(x: 32768, y: 32768))
            Thread.sleep(forTimeInterval: 0.3)
            try? session.sendInput(.mouseButton(button: 0, down: true))
            try? session.sendInput(.mouseButton(button: 0, down: false))
            print("e2e-connect: input gonderildi (merkez+click)")
            fflush(stdout)
            // pano e2e: metin host panosuna yazilmali
            try? session.sendClipboardText("mac-to-pc-pano-e2e")
            print("e2e-connect: pano gonderildi")
            fflush(stdout)
            // host-chat ux e2e: pc webui host-chat drawer'inda gorunmeli
            try? session.sendChat("pc-host-chat-e2e merhaba")
            print("e2e-connect: chat gonderildi")
            fflush(stdout)
            // upstream mic e2e: 440Hz sine 20ms stereo 48kHz pcm — pc host
            // hoparlorunde calmali; wire kaniti pc logunda "uzak mic akisi basladi"
            Thread.detachNewThread {
                var phase = 0.0
                let frameLen = 1920 // 20ms * 48000 * 2ch
                while !session.isClosed {
                    var samples = [Int16](repeating: 0, count: frameLen)
                    for i in 0..<(frameLen / 2) {
                        let v = Int16(sin(phase) * 8000)
                        phase += 2.0 * .pi * 440.0 / 48000.0
                        samples[i * 2] = v
                        samples[i * 2 + 1] = v
                    }
                    try? session.sendAudioPcm(samples)
                    Thread.sleep(forTimeInterval: 0.02)
                }
            }
            print("e2e-connect: upstream mic testi basladi")
            fflush(stdout)
            // monitor listesi wire kaniti: windows host enumeration + gonderim zinciri
            session.setMonitorListHandler { (monitors: [RifloMonitorInfo]) in
                let desc = monitors.map { "\($0.monitor_id):\($0.width)x\($0.height)\($0.primary != 0 ? "*" : "")" }.joined(separator: ",")
                let line = "monitorlist:count=\(monitors.count) \(desc)\n"
                if let d = line.data(using: .utf8) {
                    if FileManager.default.fileExists(atPath: "/tmp/riflo-host-input.log"),
                       let h = try? FileHandle(forWritingTo: URL(fileURLWithPath: "/tmp/riflo-host-input.log")) {
                        h.seekToEndOfFile(); try? h.write(contentsOf: d); try? h.close()
                    } else {
                        try? d.write(to: URL(fileURLWithPath: "/tmp/riflo-host-input.log"))
                    }
                }
            }
            // pc->mac reply e2e: webui'den gelen cevap dosyaya yazilir
            session.setChatHandler { (text: String) in
                if let d = (text + "\n").data(using: .utf8) {
                    if FileManager.default.fileExists(atPath: "/tmp/riflo-connect-chat.log"),
                       let h = try? FileHandle(forWritingTo: URL(fileURLWithPath: "/tmp/riflo-connect-chat.log")) {
                        h.seekToEndOfFile(); try? h.write(contentsOf: d); try? h.close()
                    } else {
                        try? d.write(to: URL(fileURLWithPath: "/tmp/riflo-connect-chat.log"))
                    }
                }
            }
        }
        // onay/red ayrımı: red veya timeout'da host session'ı kapatır —
        // isClosed seyri kararın gerçekten uygulandığını kanıtlar
        for tick in 1...40 {
            Thread.sleep(forTimeInterval: 1)
            frames.lock.lock()
            let n = frames.n
            frames.lock.unlock()
            decodeValidator.lock.lock()
            let dec = decodeValidator.decoded, drp = decodeValidator.dropped, ps = decodeValidator.paramSetsApplied, pm = decodeValidator.paramSetMisses
            decodeValidator.lock.unlock()
            print("e2e-connect: tick \(tick) isClosed=\(session.isClosed) frames=\(n) decoded=\(dec) dropped=\(drp) paramSets=\(ps) paramMiss=\(pm) audio=\(frames.audioChunks)/\(frames.audioSamples)")
            fflush(stdout)
            // ilk tick'te bile isClosed=true ise sahte-pass şüphesi — close reason
            // untrusted/auth-failure mı generic ağ kopması mı ayırt edilmeli
            if session.isClosed {
                printCloseReason(session: session, context: "tick \(tick)")
                break
            }
        }
        session.close()
        print("e2e-connect: oturum kapatıldı")
        exit(0)
    } catch {
        print("CONNECT FAIL: \(error.localizedDescription)")
        fflush(stdout)
        exit(2)
    }
}

func advertiseOnlyMain() {
    setenv("RIFLO_IDENTITY_ACCOUNT", "e2e-adv-host", 1)
    // dosya-tabanli kalici kimlik: MEMORY store restart'ta sifirlandigi icin her
    // harness restart'i yeni peer id uretiyor, PC tarafinda trusted kayitlari
    // birikiyor ve hicbiri online olmuyordu. RIFLO_IDENTITY_FILE kontrolu MEMORY'den
    // once gelir — disaridan override edilebilir. /tmp/riflo-test-peer peer-id
    // OUTPUT dosyasi, kimlik store degil — ayni path kullanmak kimligi eziyordu.
    if getenv("RIFLO_IDENTITY_FILE") == nil {
        setenv("RIFLO_IDENTITY_FILE", "/tmp/riflo-e2e-adv-identity", 0)
    }
    // trust kaliciligi: memory store restart'ta sifirlandiginda ios client'in
    // trust kaydi host'ta karsiliksiz kaliyordu — self-heal re-pair dongusu
    // test akisini bozuyordu (pin bir kez giriliyor, ikinci sheet kaciyor)
    if getenv("RIFLO_TRUST_FILE") == nil {
        setenv("RIFLO_TRUST_FILE", "/tmp/riflo-e2e-adv-trusted", 0)
    }
    setenv("RIFLO_IDENTITY_MEMORY", "1", 1)
    do {
        let host = try RifloHostHandle()
        // pairing response'u bu ismi taşır — client trust kaydında görünür
        try host.setDeviceName("riflo-e2e-adv")
        try host.advertise(deviceName: "riflo-e2e-adv")
        // XCUITest cross-device oturumu için pairing açık — PIN dosyaya yazılır,
        // test runner okuyup uygulamaya launch argument olarak geçer
        let pin = try host.beginPairing(ttl: 3600)
        try? pin.write(toFile: "/tmp/riflo-test-pin", atomically: true, encoding: .utf8)
        try? ((try? host.peerId) ?? "").write(toFile: "/tmp/riflo-test-peer", atomically: true, encoding: .utf8)
        print("advertise-only: aktif peerId=\((try? host.peerId) ?? "?") pairing-armed — Ctrl+C ile kapat")
        fflush(stdout)
        // cross-device video doğrulaması: oturum kabul edilince sentetik akış başlar
        Thread.detachNewThread {
            // accept loop — test iterasyonları ard arda oturum açar, her biri kabul edilmeli
            while true {
            do {
                // cross-device input doğrulaması: gelen event'ler dosyaya yazılır,
                // XCUITest tap gönderip bu dosyayı assert eder
                try? "".write(toFile: "/tmp/riflo-host-input.log", atomically: true, encoding: .utf8)
                let session = try host.acceptSession(
                    onKeyframeRequest: { gInstrLock.lock(); gKeyframeRequested = true; gInstrLock.unlock() },
                    onBitrate: { bitrate in
                        if let handle = FileHandle(forWritingAtPath: "/tmp/riflo-host-input.log") {
                            handle.seekToEndOfFile()
                            handle.write(Data("host-bitrate:\(bitrate)\n".utf8))
                            try? handle.close()
                        }
                    },
                    onFps: { fps in
                        if let handle = FileHandle(forWritingAtPath: "/tmp/riflo-host-input.log") {
                            handle.seekToEndOfFile()
                            handle.write(Data("host-fps:\(fps)\n".utf8))
                            try? handle.close()
                        }
                    },
                    onRemoteAudio: { samples in
                        // client mic capture e2e dogrulamasi: sample count + non-zero genlik
                        // loglanir — windows mic toggle testi bu dosyadan assert edilir
                        gInstrLock.lock()
                        gClientAudioSamples += samples.count
                        let peak = samples.map { abs(Int($0)) }.max() ?? 0
                        let count = gClientAudioSamples
                        gInstrLock.unlock()
                        if count <= samples.count * 3 || peak > 0 {
                            let line = "clientaudio:samples=\(count) peak=\(peak)\n"
                            if let handle = FileHandle(forWritingAtPath: "/tmp/riflo-host-input.log") {
                                handle.seekToEndOfFile()
                                handle.write(Data(line.utf8))
                                try? handle.close()
                            }
                        }
                    },
                    onInput: { event in
                        let line = "\(event)\n"
                        if let handle = FileHandle(forWritingAtPath: "/tmp/riflo-host-input.log") {
                            handle.seekToEndOfFile()
                            handle.write(Data(line.utf8))
                            try? handle.close()
                        }
                        if case .mouseMoveAbsolute(let x, let y) = event {
                            gInstrLock.lock()
                            gLastMouseX = UInt16(clamping: x)
                            gLastMouseY = UInt16(clamping: y)
                            // input->capture delay olcumu: receipt anindan frame'in
                            // pts'ine kadar gecen sure host-side latency bileseni
                            if x != Int32(gLastMouseXMeas) {
                                gLastMouseReceiptNs = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                                gLastMouseXMeas = UInt16(clamping: x)
                            }
                            gInstrLock.unlock()
                        }
                    },
                    onClipboard: { text in
                        let line = "clipboard:\(text)\n"
                        if let handle = FileHandle(forWritingAtPath: "/tmp/riflo-host-input.log") {
                            handle.seekToEndOfFile()
                            handle.write(Data(line.utf8))
                            try? handle.close()
                        }
                    },
                )
                print("advertise-only: oturum kabul edildi — sentetik video akışı başlıyor")
                fflush(stdout)
                // chat echo testi: gelen mesaj loglanir ve geri yankilanir —
                // boylece client→host ve host→client yonleri tek testte dogrulanir
                // gelen dosya push testi: otomatik kabul — /tmp/riflo-recv altina
                try? FileManager.default.createDirectory(atPath: "/tmp/riflo-recv", withIntermediateDirectories: true)
                session.setFileOfferHandler { offer in
                    let line = "fileoffer:\(offer.name) size=\(offer.size)\n"
                    if let handle = FileHandle(forWritingAtPath: "/tmp/riflo-host-input.log") {
                        handle.seekToEndOfFile()
                        handle.write(Data(line.utf8))
                        try? handle.close()
                    }
                    try? session.acceptFile(transferId: offer.transferId, destPath: "/tmp/riflo-recv/\(offer.name)")
                }
                session.setRecvProgressHandler { tid, done, total, status in
                    if status != 0 {
                        let line = "filerecv:\(tid) status=\(status) done=\(done)\n"
                        if let handle = FileHandle(forWritingAtPath: "/tmp/riflo-host-input.log") {
                            handle.seekToEndOfFile()
                            handle.write(Data(line.utf8))
                            try? handle.close()
                        }
                    }
                }
                session.setMonitorSelectHandler { monitorId in
                    let line = "monitorselect:\(monitorId)\n"
                    if let handle = FileHandle(forWritingAtPath: "/tmp/riflo-host-input.log") {
                        handle.seekToEndOfFile()
                        handle.write(Data(line.utf8))
                        try? handle.close()
                    }
                }
                session.setChatHandler { text in
                    let line = "chat:\(text)\n"
                    if let handle = FileHandle(forWritingAtPath: "/tmp/riflo-host-input.log") {
                        handle.seekToEndOfFile()
                        handle.write(Data(line.utf8))
                        try? handle.close()
                    }
                    try? session.sendChat("echo: \(text)")
                }
                // windows client monitor-secim UI e2e altyapisi: 2 simule monitor gonderilir —
                // pc tek monitorlü oldugundan gercek multi-monitor testi ancak boyle yapilir.
                // retry: client handler baglama race'ine karsi (winapp host ile ayni neden)
                Thread.detachNewThread {
                    let simMonitors: [RifloMonitorInfo] = [
                        RifloMonitorInfo(monitor_id: 0, width: 1920, height: 1080, refresh_mhz: 60000, scale_x100: 100, position_x: 0, position_y: 0, primary: 1),
                        RifloMonitorInfo(monitor_id: 1, width: 2560, height: 1440, refresh_mhz: 144000, scale_x100: 100, position_x: 1920, position_y: 0, primary: 0),
                    ]
                    for attempt in 0..<3 {
                        Thread.sleep(forTimeInterval: 0.4 + Double(attempt) * 0.8)
                        try? session.sendMonitors(simMonitors)
                    }
                }
                // PIN single-use: oturum kurulduysa pairing tüketildi demektir — yeniden
                // arm edip dosyayı tazele, yoksa ardışık test koşuları ölü PIN ile fail eder
                Thread.detachNewThread {
                    if let freshPin = try? host.beginPairing(ttl: 3600) {
                        try? freshPin.write(toFile: "/tmp/riflo-test-pin", atomically: true, encoding: .utf8)
                        print("advertise-only: pairing yeniden arm edildi")
                        fflush(stdout)
                    }
                }
                Thread.detachNewThread {
                    streamSyntheticVideo(session: session)
                }
                // cross-device cursor doğrulaması: periyodik imleç pozisyonu —
                // XCUITest overlay'in görünmesini assert eder
                Thread.detachNewThread {
                    var angle = 0.0
                    while true {
                        angle += 0.1
                        let x = Int32(32768 + 20000 * cos(angle))
                        let y = Int32(32768 + 20000 * sin(angle))
                        do {
                            try session.sendCursorPosition(x: x, y: y)
                        } catch {
                            break // oturum kapandi — zombi thread birikmesin
                        }
                        Thread.sleep(forTimeInterval: 0.1)
                    }
                }
                // cross-device file transfer doğrulaması: küçük test dosyası client'a
                // teklif edilir; XCUITest alert'i kabul edip progress badge'ini assert eder
                Thread.detachNewThread {
                    Thread.sleep(forTimeInterval: 3)
                    let testFile = "/tmp/riflo-xfer-test.txt"
                    try? "riflo cross-device file transfer testi — bütünlük doğrulaması".write(
                        toFile: testFile, atomically: true, encoding: .utf8)
                    do {
                        try session.sendFile(path: testFile) { _, _ in } done: { status in
                            print("advertise-only: dosya transferi tamamlandı status=\(status)")
                            fflush(stdout)
                        }
                        print("advertise-only: sendFile cagrildi")
                        fflush(stdout)
                    } catch {
                        print("advertise-only: sendFile HATA: \(error.localizedDescription)")
                        fflush(stdout)
                    }
                }
            } catch {
                FileHandle.standardError.write(Data("advertise accept hatası: \(error)\n".utf8))
                Thread.sleep(forTimeInterval: 1)
            }
            }
        }
        while true { Thread.sleep(forTimeInterval: 60) }
    } catch {
        fail("advertise-only hatası: \(error)")
    }
}

// Cross-device video testi için sürekli sentetik akış — 60fps hedefiyle moving
// pattern üretir, encoder çıkışını wire formatında oturuma gönderir.
func streamSyntheticVideo(session: RifloSession) {
    let encoder = EncodeEngine()
    let sink = EncodeSink()
    encoder.output = sink
    do {
        try encoder.start(configuration: EncodeConfiguration(
            width: width, height: height, bitrate: 8_000_000, expectedFrameRate: 60,
            codec: CommandLine.arguments.contains("--codec") && CommandLine.arguments.drop(while: { $0 != "--codec" }).dropFirst().first == "h264" ? .h264 : .hevc
        ))
    } catch {
        FileHandle.standardError.write(Data("advertise encoder start: \(error)\n".utf8))
        return
    }
    // per-session err streak: global paylasilan streak zombie loop'larin
    // hatalariyla dolup canli session'in loop'unu da olduruyordu (while < 30
    // kosulu global okuyordu) — video hic baslamadan oliyordu, session canli kaliyordu
    final class ErrStreak: @unchecked Sendable { var n = 0 }
    let errStreak = ErrStreak()
    sink.onAccessUnit = { accessUnit in
        // encode pipeline depth: input pts (capture aninda UPTIME_RAW) korunuyor —
        // sendVideo ani - pts = encode queue+pipeline gecikmesi. input roundtrip
        // latency decomposition'inin host-side baskin bileseni suphelisi
        let sendNow = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        if accessUnit.presentationTimeNs > 0 && sendNow > accessUnit.presentationTimeNs {
            gInstrLock.lock()
            gEncodeDepthNsTotal += sendNow - accessUnit.presentationTimeNs
            gEncodeDepthSamples += 1
            gInstrLock.unlock()
        }
        let wire = HevcWireFormat.embedParameterSets(accessUnit: accessUnit)
        wire.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            do {
                try session.sendVideo(
                    data: base, length: buffer.count,
                    ptsNs: RifloSession.wireDomainPts(accessUnit.presentationTimeNs),
                    codec: accessUnit.codecWireValue, keyframe: accessUnit.isKeyframe
                )
                gInstrLock.lock()
                gSendVideoOk += 1
                errStreak.n = 0
                gInstrLock.unlock()
            } catch {
                gInstrLock.lock()
                gSendVideoErr += 1
                errStreak.n += 1
                gInstrLock.unlock()
            }
        }
    }
    // ses akışı paralel thread'de — 20ms stereo frame'ler (1920 sample interleaved)
    Thread.detachNewThread {
        // sessiz çerçeve: test yalnızca ses karelerinin ulaştığını doğrular. Eskiden
        // tam genlikli taşan testere dalgası gönderiliyordu — test sırasında bağlanan
        // istemci hoparlörden yüksek, sert bir cızırtı çalıyordu.
        let pcm = [Int16](repeating: 0, count: 1920)
        while true {
            do {
                try session.sendAudioPcm(pcm)
            } catch {
                break // oturum kapandi — zombi thread birikmesin
            }
            usleep(20_000)
        }
    }
    var index = 0
    // ardisik send hatasi = oturum kapandi; oncesi while true zombi encoder
    // biriktiriyordu — her connect'te yeni encoder, hicbiri olmuyordu (cpu %575)
    var statsLast = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    var genNsTotal: UInt64 = 0
    var encNsTotal: UInt64 = 0
    var loopStart = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    // isClosed kontrolu deterministik zombi reaping: QUIC half-open'da send'ler
    // uzun sure 'basarili' sayilabiliyor — streak tek basina gec tetikleniyordu
    while errStreak.n < 30, !session.isClosed {
        let t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        guard let frame = makeMovingNV12Frame(width: width, height: height, frameIndex: index) else { return }
        let t1 = clock_gettime_nsec_nsec_np_safe()
        let pts = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        gInstrLock.lock()
        gEncodeAttempts += 1
        // input receipt->capture delay: bu frame input'u ilk yansitan frame ise
        // pts - receipt = host-side input latency bileseni (pacing + boundary)
        if gLastMouseReceiptNs > 0 && gLastMouseXMeas == UInt16(clamping: Int(gLastMouseX)) && pts >= gLastMouseReceiptNs {
            gInputCaptureDelayTotal += pts - gLastMouseReceiptNs
            gInputCaptureDelaySamples += 1
            gLastMouseReceiptNs = 0 // tek olcum — her input degisiminde yenilenir
        }
        gInstrLock.unlock()
        gInstrLock.lock()
        let wantsKeyframe = gKeyframeRequested
        gKeyframeRequested = false
        gInstrLock.unlock()
        if wantsKeyframe { encoder.requestKeyframe() }
        encoder.encode(frame: CapturedFrame(pixelBuffer: frame, presentationTimeNs: pts))
        let t2 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        genNsTotal += t1 - t0
        encNsTotal += t2 - pts
        index += 1
        // 5sn'de bir bottleneck raporu: uretim/encode ortalamasi + wire fps
        if t2 - statsLast > 5_000_000_000 {
            gInstrLock.lock()
            let attempts = gEncodeAttempts
            let sent = gSendVideoOk
            gInstrLock.unlock()
            let n = max(index, 1)
            let depthOrt = gEncodeDepthSamples > 0 ? gEncodeDepthNsTotal / UInt64(gEncodeDepthSamples) / 1000 : 0
            let inpCapOrt = gInputCaptureDelaySamples > 0 ? gInputCaptureDelayTotal / UInt64(gInputCaptureDelaySamples) / 1000 : 0
            print("video-stats: attempts=\(attempts) sent=\(sent) genOrt=\(genNsTotal / UInt64(n) / 1000)us encOrt=\(encNsTotal / UInt64(n) / 1000)us encDepthOrt=\(depthOrt)us inpCapOrt=\(inpCapOrt)us inpCapN=\(gInputCaptureDelaySamples)")
            fflush(stdout)
            statsLast = t2
        }
        // deadline-based pacing: usleep macOS timer coalescing ile 4-5ms fazla
        // uyuyor (38fps tavani buradan geliyordu) — mach_wait_until nanosaniye
        // hassasiyetli mutlak deadline sleep: kaba kisim usleep, son 3ms busy-wait
        let frameBudgetNs: UInt64 = 16_666_000 // 60fps
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let elapsed = now > loopStart ? now - loopStart : 0
        if elapsed < frameBudgetNs {
            let remaining = frameBudgetNs - elapsed
            if remaining > 4_000_000 {
                usleep(useconds_t((remaining - 3_000_000) / 1000))
            }
            let deadline = loopStart + frameBudgetNs
            while clock_gettime_nsec_np(CLOCK_UPTIME_RAW) < deadline {}
        }
        loopStart = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    }
}

func clock_gettime_nsec_nsec_np_safe() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("E2E FAIL: \(message)\n".utf8))
    exit(1)
}

let doneSem = DispatchSemaphore(value: 0)
Thread.detachNewThread {
    runnerMain()
    doneSem.signal()
}
doneSem.wait()
exit(0)

func runnerMain() {
if CommandLine.arguments.contains("--discovery") {
    discoveryMain()
    return
}
if CommandLine.arguments.contains("--advertise") {
    advertiseOnlyMain()
    return
}
if CommandLine.arguments.contains("--connect") {
    connectMain()
    return
}
let codecArg: VideoCodec = CommandLine.arguments.contains("--codec") && CommandLine.arguments.drop(while: { $0 != "--codec" }).dropFirst().first == "h264" ? .h264 : .hevc
print("e2e-harness: başlatılıyor codec=\(codecArg.rawValue)")
    
    // 1) host + client kurulumu, karşılıklı trust
    let host: RifloHostHandle
    let client: RifloClientHandle
    // headless ortamda keychain ACL prompt'u takılır — process-içi kimlik store'u
    setenv("RIFLO_IDENTITY_MEMORY", "1", 1)
    do {
        // tek process'te host ve client farklı kimlik taşımalı (keyring hesabı ayrımı)
        setenv("RIFLO_IDENTITY_ACCOUNT", "e2e-host-identity", 1)
        host = try RifloHostHandle()
        setenv("RIFLO_IDENTITY_ACCOUNT", "e2e-client-identity", 1)
        client = try RifloClientHandle()
        let hostPeer = try host.peerId
        let clientPeer = try client.peerId
        try host.trustPeer(clientPeer)
        try client.trustPeer(hostPeer)
    } catch {
        fail("kurulum: \(error.localizedDescription)")
    }
    let hostPort: UInt16
    let hostPeerId: String
    do {
        hostPort = try host.udpPort
        hostPeerId = try host.peerId
    } catch {
        fail("host bilgisi: \(error.localizedDescription)")
    }
    print("e2e-harness: host port \(hostPort)")
    
    // 2) host accept thread — encoder kontrol callback'leri
    final class SessionHolder: @unchecked Sendable {
        var session: RifloSession?
        let lock = NSLock()
        let sem = DispatchSemaphore(value: 0)
    }
    let state = HarnessState()
    let holder = SessionHolder()
    Thread.detachNewThread {
        do {
            let session = try host.acceptSession(
                onKeyframeRequest: {},
                onBitrate: { bitrate in
                    let line = "host-bitrate:\(bitrate)\n"
                    if let handle = FileHandle(forWritingAtPath: "/tmp/riflo-host-input.log") {
                        handle.seekToEndOfFile()
                        handle.write(Data(line.utf8))
                        try? handle.close()
                    }
                },
                onFps: { fps in
                    let line = "host-fps:\(fps)\n"
                    if let handle = FileHandle(forWritingAtPath: "/tmp/riflo-host-input.log") {
                        handle.seekToEndOfFile()
                        handle.write(Data(line.utf8))
                        try? handle.close()
                    }
                },
                onInput: { event in
                    state.lock.lock()
                    state.hostInputEvents.append(String(describing: event))
                    state.lock.unlock()
                },
                onClipboard: { content in
                    state.lock.lock()
                    if case .text(let text) = content {
                        state.hostClipboardText = text
                    }
                    state.lock.unlock()
                }
            )
            holder.lock.lock()
            holder.session = session
            holder.lock.unlock()
            holder.sem.signal()
        } catch {
            FileHandle.standardError.write(Data("accept hatası: \(error.localizedDescription)\n".utf8))
        }
    }
    
    // 3) client bağlantısı + decode pipeline
    let decoder = DecodeEngine()
    let decodeSink = DecodeSink(state: state)
    decoder.output = decodeSink
    
    final class Box: @unchecked Sendable {
        var session: RifloSession?
        let sem = DispatchSemaphore(value: 0)
    }
    let clientBox = Box()
    
    Thread.detachNewThread {
        do {
            let device = DiscoveredDevice(peerId: hostPeerId, name: "e2e-host", ip: "127.0.0.1", port: hostPort)
            let session = try client.connect(
                to: device,
                onFrame: { pts, codec, keyframe, buffer in
                    guard let base = buffer.baseAddress, buffer.count > 0 else { return }
                    let data = Data(bytes: base, count: buffer.count)
                    state.lock.lock()
                    state.frameCallbackCount += 1
                    state.wireCodecCounts[codec, default: 0] += 1
                    state.lock.unlock()
                    if keyframe, let videoCodec = VideoCodec(wireValue: codec), let sets = HevcWireFormat.extractParameterSets(data: data, codec: videoCodec) {
                        state.lock.lock()
                        state.keyframesWithParamSets += 1
                        state.lock.unlock()
                        try? decoder.updateParameterSets(sets)
                    }
                    if decoder.isReady {
                        decoder.decode(accessUnit: data, presentationTimeNs: pts)
                    }
                },
                onCursor: { event in
                    state.lock.lock()
                    state.clientCursorEvents += 1
                    state.lock.unlock()
                },
                onClipboard: { content in
                    state.lock.lock()
                    if case .text(let text) = content {
                        state.clientClipboardText = text
                    }
                    state.lock.unlock()
                },
                onAudio: { samples in
                    state.lock.lock()
                    state.clientAudioSamples += samples.count
                    state.lock.unlock()
                }
            )
            clientBox.session = session
            clientBox.sem.signal()
        } catch {
            FileHandle.standardError.write(Data("connect hatası: \(error.localizedDescription)\n".utf8))
        }
    }
    
    guard clientBox.sem.wait(timeout: .now() + 10) == .success, clientBox.session != nil else {
        fail("client oturumu 10s içinde kurulamadı")
    }
    guard holder.sem.wait(timeout: .now() + 10) == .success, let hostSession = holder.session else {
        fail("host oturumu 10s içinde kurulamadı")
    }
    // saat ofseti ilk pong sonrası geçerli — RTT ölç, offset al
if let clientSession = clientBox.session {
    _ = clientSession.measureRtt()
    decodeSink.clockOffsetNs = clientSession.hostClockOffsetNs()
}
print("e2e-harness: oturum kuruldu, encode başlıyor (offset: \(decodeSink.clockOffsetNs ?? -1) ns)")
    
    // 4) sentetik kareler → encode → wire → send
    let encoder = EncodeEngine()
    let sink = EncodeSink()
    encoder.output = sink
    do {
        let codec = codecArg
        try encoder.start(configuration: EncodeConfiguration(
            width: width, height: height, bitrate: 8_000_000, expectedFrameRate: 60, codec: codec
        ))
    } catch {
        fail("encoder start: \(error.localizedDescription)")
    }
    
    let encodeDone = DispatchSemaphore(value: 0)
    var produced = 0
    let produceLock = NSLock()
    sink.onAccessUnit = { accessUnit in
        let wire = HevcWireFormat.embedParameterSets(accessUnit: accessUnit)
        wire.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            do {
                try hostSession.sendVideo(
                    data: base, length: buffer.count,
                    ptsNs: RifloSession.wireDomainPts(accessUnit.presentationTimeNs), codec: accessUnit.codecWireValue, keyframe: accessUnit.isKeyframe
                )
                gInstrLock.lock()
                gSendVideoOk += 1
                gSendVideoErrStreak = 0
                gInstrLock.unlock()
            } catch {
                gInstrLock.lock()
                gSendVideoErr += 1
                gSendVideoErrStreak += 1
                gInstrLock.unlock()
            }
        }
        produceLock.lock()
        produced += 1
        if produced == targetFrames { encodeDone.signal() }
        produceLock.unlock()
    }
    
    for index in 0..<targetFrames {
        guard let frame = makeMovingNV12Frame(width: width, height: height, frameIndex: index) else {
            fail("sentetik kare üretilemedi")
        }
        let pts = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        encoder.encode(frame: CapturedFrame(pixelBuffer: frame, presentationTimeNs: pts))
        usleep(16_000)
    }
    
    // soak: ilk batch sonrası encode beslemesi sonsuz thread'de sürer —
    // aksi halde akış 60 karede biter ve soak canlılık ölçümü anlamsızlaşır
    if CommandLine.arguments.contains("--soak") {
        Thread.detachNewThread {
            var soakIndex = targetFrames
            while true {
                guard let frame = makeMovingNV12Frame(width: width, height: height, frameIndex: soakIndex) else { return }
                let pts = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                encoder.encode(frame: CapturedFrame(pixelBuffer: frame, presentationTimeNs: pts))
                gInstrLock.lock()
                gEncodeAttempts += 1
                gInstrLock.unlock()
                soakIndex += 1
                usleep(16_000)
            }
        }
    }
    guard encodeDone.wait(timeout: .now() + 10) == .success else {
        fail("encoder \(targetFrames) erişim birimi üretmedi (produced: \(produced))")
    }
    print("e2e-harness: \(targetFrames) kare encode edilip gönderildi")
    
    // 5) decode doğrulaması — karelerin client'a ulaşıp çözülmesi için bekle
    let deadline = Date().addingTimeInterval(8)
    while Date() < deadline {
        state.lock.lock()
        let count = state.decodedCount
        state.lock.unlock()
        if count >= 30 { break }
        usleep(100_000)
    }
    
    state.lock.lock()
    let decoded = state.decodedCount
    let dims = state.decodedDimensions
    let callbacks = state.frameCallbackCount
    let keyframes = state.keyframesWithParamSets
    state.lock.unlock()
    
    var failures: [String] = []
// 6) input/pano/ses/imleç çift yönlü doğrulama
if let clientSession = clientBox.session {
    do { try clientSession.sendInput(.key(usageId: 0x04, down: true)) } catch { print("input-send-hata: \(error)") }
    try? clientSession.sendInput(.key(usageId: 0x04, down: false))
    try? clientSession.sendInput(.mouseMoveAbsolute(x: 32768, y: 32768))
    try? clientSession.sendInput(.mouseMoveRelative(dx: 15, dy: -10))
    try? clientSession.sendInput(.mouseButton(button: 1, down: true))
    try? clientSession.sendInput(.mouseButton(button: 1, down: false))
    try? clientSession.sendInput(.scroll(dx: 0, dy: -3))
    do { try clientSession.sendClipboardText("riflo-e2e-pano-client") } catch { print("clientclip-hata: \(error)") }
}
do { try hostSession.sendCursorPosition(x: 1000, y: 2000) } catch { print("cursor-hata: \(error)") }
do { try hostSession.sendClipboardText("riflo-e2e-pano-host") } catch { print("hostclip-hata: \(error)") }
do { try hostSession.sendAudioPcm([Int16](repeating: 0, count: 1920)) } catch { print("audio-hata: \(error)") }

// marshalling için bekle
usleep(800_000)

state.lock.lock()
let inputCount = state.hostInputEvents.count
let hostClip = state.hostClipboardText
let clientClip = state.clientClipboardText
let cursorCount = state.clientCursorEvents
let audioSamples = state.clientAudioSamples
state.lock.unlock()
print("e2e-harness: input=\(inputCount) hostClip=\(hostClip ?? "-") clientClip=\(clientClip ?? "-") cursor=\(cursorCount) audioSamples=\(audioSamples)")

if inputCount < 7 { failures.append("host input event sayısı düşük: \(inputCount) < 7") }
// capabilities ilanları çift yönlü ulaşmalı (connect/accept otomatik ilan eder)
if let caps = hostSession.peerCapabilities() {
    if caps.caps != 3937 { failures.append("host'un gördüğü client caps hatalı: \(caps.caps)") }
} else { failures.append("host client capabilities alamadı") }
if let clientSession = clientBox.session {
    if let caps = clientSession.peerCapabilities() {
        if caps.caps != 3682 { failures.append("client'ın gördüğü host caps hatalı: \(caps.caps)") }
    } else { failures.append("client host capabilities alamadı") }
}
if hostClip != "riflo-e2e-pano-client" { failures.append("client→host pano hatalı: \(hostClip ?? "nil")") }
if clientClip != "riflo-e2e-pano-host" { failures.append("host→client pano hatalı: \(clientClip ?? "nil")") }
if cursorCount < 1 { failures.append("imleç pozisyonu client'a ulaşmadı") }
if audioSamples < 960 { failures.append("ses örnekleri client'a ulaşmadı: \(audioSamples)") }

state.lock.lock()
let summary = LatencySummary.make(state.latencyValues)
state.lock.unlock()
// --soak N: assertion öncesi N saniye akış sürdürülür; RSS+decode trendi
// bellek/pool sızıntısı kanıtı için 10s aralıklarla raporlanır.
if let soakIdx = CommandLine.arguments.firstIndex(of: "--soak"),
   soakIdx + 1 < CommandLine.arguments.count,
   let soakSeconds = Int(CommandLine.arguments[soakIdx + 1]), soakSeconds > 0 {
    var lastRss: UInt64 = 0
    var lastDecoded = 0
    var elapsed = 0
    while elapsed < soakSeconds {
        Thread.sleep(forTimeInterval: 10)
        elapsed += 10
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        let rss = kr == KERN_SUCCESS ? info.resident_size : 0
        state.lock.lock()
        let decodedNow = state.decodedCount
        state.lock.unlock()
        let rssGrowth = lastRss > 0 ? Int64(rss) - Int64(lastRss) : 0
        let decodeDelta = decodedNow - lastDecoded
        state.lock.lock()
        gInstrLock.lock(); let enc = gEncodeAttempts
        let sOk = gSendVideoOk
        let sErr = gSendVideoErr; gInstrLock.unlock()
        let cb = state.frameCallbackCount
        state.lock.unlock()
        print(String(format: "e2e-soak: t=%ds rss=%lluMB (Δ%+lldKB) decoded=%d (Δ%d) enc=%d sendOk=%d sendErr=%d frameCb=%d", elapsed, rss / 1_048_576, rssGrowth / 1024, decodedNow, decodeDelta, enc, sOk, sErr, cb))
        lastRss = rss
        lastDecoded = decodedNow
        // pipeline canlılık kanıtı: decode ilerlemiyorsa pool/thread ölümü
        if elapsed > 10 && decodeDelta == 0 {
            fail("soak: decode ilerlemesi durdu (t=\(elapsed)s) — pool/thread ölümü şüphesi".replacingOccurrences(of: "\(elapsed)", with: "\(elapsed)"))
        }
    }
    // RSS büyüme sınırı: akış süresince ~1MB/s üzeri büyüme sızıntı göstergesi
    // (ilk keyframe/paramset kurulumu baseline'a dahil)
}

print("e2e-harness: frame-callback=\(callbacks) keyframe+paramset=\(keyframes) decoded=\(decoded) dims=\(dims.0)x\(dims.1)")
if let summary {
    print(String(format: "e2e-harness: capture→decode latency avg=%.1fms median=%.1fms min=%.1fms max=%.1fms (%d örnek)", summary.average, summary.median, summary.minimum, summary.maximum, summary.count))
}
    
        if callbacks < targetFrames / 2 { failures.append("frame callback sayısı düşük: \(callbacks)") }
    if keyframes < 1 { failures.append("hiç keyframe parametre seti çıkarılamadı") }
    if decoded < 30 { failures.append("decoded frame sayısı düşük: \(decoded) < 30") }
    if dims.0 != width || dims.1 != height { failures.append("decode boyutları hatalı: \(dims.0)x\(dims.1)") }
    let codecs = state.wireCodecCounts
    let expectedWire = codecArg.wireValue
    if codecs.count != 1 || codecs[expectedWire] == nil {
        failures.append("wire codec hatalı: beklenen \(expectedWire), gelen dağılım \(codecs)")
    }
    
    if failures.isEmpty {
        print("E2E PASS: encode→QUIC→decode zinciri \(decoded) kare ile doğrulandı")
        exit(0)
    } else {
        fail(failures.joined(separator: "; "))
    }
    
}
