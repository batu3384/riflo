import Cocoa
import FlutterMacOS
import CoreMedia
import CoreVideo
import VideoToolbox

/// HEVC video renderer — length-prefixed wire bitstream'i VideoToolbox ile cozup
/// Flutter texture olarak sunar. Faz 3 sertlestirmesi (spike uzerine):
///
/// - Reconfigure yalniz parametre setleri byte-esitlik degistiginde; dart tarafi
///   reconfigure bayragi gonderir, native esitlik backstop'u uygular — ayni
///   setlerle session KURULMAZ (fresh decoder her zaman keyframe ister; gereksiz
///   reconfigure delta zincirini corrupt eder — DecodeEngine bug sinifi).
/// - Keyframe gate backstop'u: session yenilendiginde ilk keyframe'e kadar
///   delta'lar drop — dart tarafindaki asil gate ile cakismaz, cunku dart hic
///   ihlal eden sira gondermez; bu yalnizca hot-restart/yarim kalmis akis
///   senkronu icin sigorta.
/// - Tek kopya assembly: NAL scan + uzunluk-prefix rewrite tek malloc'a yazilir
///   (spike'taki Data assembly + malloc cift kopyasi teke indi). Kopya sayisi
///   envanteri rapor/TODO'da — pipeline'in geri kalan kopyalari rust/frb/kanal
///   sinirlarinda.
/// - CMBlockBuffer bellek sahipligi: blockAllocator acikca kCFAllocatorDefault —
///   SDK header'i nil'in da default'a dustugunu belgeler ama acik yazim
///   kazanin onune gecer; buffer sample/release zinciriyle free'lenir.
/// - Generation guard: reconfigure oncesi issue edilmis frame'lerin callback'i
///   yeni session'a frame karistirmaz (stale drop). Latency olcumu de ayni
///   frameRefcon bit paketinde tasinir.
final class HevcVideoRenderer: NSObject, FlutterTexture {
    private var session: VTDecompressionSession?
    private var formatDescription: CMFormatDescription?
    private let lock = NSLock()
    private var latestPixelBuffer: CVPixelBuffer?
    private let registry: FlutterTextureRegistry
    private(set) var textureId: Int64 = -1

    /// Uygulanmis parametre setleri — byte-esitlik backstop icin.
    private var appliedVps: Data?
    private var appliedSps: Data?
    private var appliedPps: Data?
    /// Keyframe gate backstop — session kurulumunda true, ilk keyframe decode
    /// issue'da false. Dart gate'i asilmaz; bu yalnizca desync sigortasi.
    private var needsKeyframe = true
    /// Reconfigure'da artar; frameRefcon'un ust 16 biti — stale output drop.
    private var generation: UInt64 = 0
    private let startTime = CACurrentMediaTime()

    // Kumulatif sayaclar — dart overlay'i bunlari oranlara cevirir.
    private var framesDecoded = 0
    private var decodesIssued = 0
    private var configCount = 0
    private var skippedReconfigures = 0
    private var keyframesIn = 0
    private var droppedNoSession = 0
    private var droppedGate = 0
    private var droppedMalformed = 0
    private var droppedStale = 0
    private var decodeErrors = 0
    private var inFlight = 0
    /// Decode-issue -> output-callback EMA (mikrosaniye, alpha 1/8).
    private var latencyEmaUs = 0.0

    init(registry: FlutterTextureRegistry) {
        self.registry = registry
        super.init()
        // engine run etmeden register invalid handle verir — lazy: ilk kullanimda
    }

    /// Engine calistiktan sonra ilk cagrida register eder; texture id'yi dondurur.
    func ensureRegistered() -> Int64 {
        if textureId < 0 {
            textureId = registry.register(self)
        }
        return textureId
    }

    // MARK: FlutterTexture

    func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
        lock.lock()
        defer { lock.unlock() }
        guard let buffer = latestPixelBuffer else { return nil }
        return Unmanaged.passRetained(buffer)
    }

    // MARK: decode

    /// Length-prefixed access unit. Dart tarafi keyframe/reconfigure/seq'i ayri
    /// kanal argumanlarinda tasir — bitstream politikalari dart tarafinda testli;
    /// native mekanik isler + backstop uygular. Donus: decoder inFlight derinligi
    /// (dart backpressure sinyali).
    @discardableResult
    func decodeFrame(_ data: Data, keyframe: Bool, reconfigure: Bool, seq: UInt32) -> Int {
        let nals = splitLengthPrefixed(data)
        guard !nals.isEmpty else {
            lock.lock(); droppedMalformed += 1; lock.unlock()
            return currentInFlight()
        }
        if keyframe { lock.lock(); keyframesIn += 1; lock.unlock() }

        // Parametre seti yonetimi — keyframe'lerde vps/sps/pps gomulu gelir.
        if keyframe {
            var vps: Data?
            var sps: Data?
            var pps: Data?
            for nal in nals {
                guard nal.count > 2 else { continue }
                switch (nal[nal.startIndex] >> 1) & 0x3F {
                case 32: vps = nal
                case 33: sps = nal
                case 34: pps = nal
                default: break
                }
            }
            if let vps, let sps, let pps {
                lock.lock()
                let unchanged = appliedVps == vps && appliedSps == sps && appliedPps == pps
                    && session != nil
                lock.unlock()
                if unchanged {
                    if reconfigure {
                        // Dart hash degisimi sandi ama byte-esit: dart hot-restart
                        // gibi desync senaryolari disinda beklenmez — kanit sayaci.
                        lock.lock(); skippedReconfigures += 1; lock.unlock()
                    }
                } else {
                    recreateSession(vps: vps, sps: sps, pps: pps)
                }
            }
        }

        lock.lock()
        let activeSession = session
        let description = formatDescription
        let gateDrop = needsKeyframe && !keyframe
        lock.unlock()
        guard !gateDrop else {
            lock.lock(); droppedGate += 1; lock.unlock()
            return currentInFlight()
        }
        guard let activeSession, let description else {
            lock.lock(); droppedNoSession += 1; lock.unlock()
            return currentInFlight()
        }
        if keyframe {
            lock.lock(); needsKeyframe = false; lock.unlock()
        }

        // Tek kopya assembly: vps/sps/pps NAL'leri cikarilir (VT onlari format
        // description'dan okur; bitstream'de tekrarlari bazi surumlerde hata
        // verir), kalan NAL'ler 4-byte BE uzunluklari korunarak tek malloc'a
        // yazilir. Wire zaten length-prefixed — rewrite yalniz cikarma
        // yuzunden sifirdan kuruluyor; delta AU'larda cikarilacak nal yoktur
        // ama contiguous tek blok VT'ye vermek icin yine de kopya sart.
        var totalLength = 0
        for nal in nals {
            guard nal.count > 2 else { continue }
            let nalType = (nal[nal.startIndex] >> 1) & 0x3F
            if (32...34).contains(nalType) { continue }
            totalLength += 4 + nal.count
        }
        guard totalLength > 0 else {
            lock.lock(); droppedMalformed += 1; lock.unlock()
            return currentInFlight()
        }
        guard let copied = malloc(totalLength) else {
            return currentInFlight()
        }
        let base = copied.assumingMemoryBound(to: UInt8.self)
        var writePos = 0
        for nal in nals {
            guard nal.count > 2 else { continue }
            let nalType = (nal[nal.startIndex] >> 1) & 0x3F
            if (32...34).contains(nalType) { continue }
            var len = UInt32(nal.count).bigEndian
            _ = withUnsafeBytes(of: &len) { lenBytes in
                memcpy(base.advanced(by: writePos), lenBytes.baseAddress!, 4)
            }
            writePos += 4
            _ = nal.withUnsafeBytes { nalBytes in
                memcpy(base.advanced(by: writePos), nalBytes.baseAddress!, nal.count)
            }
            writePos += nal.count
        }

        var blockBuffer: CMBlockBuffer?
        let blockStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: copied,
            blockLength: totalLength,
            // nil de default'a duser (SDK header'i belgeliyor) ama acik yazim
            // sahipligi netlestirir: blok buffer release zinciriyle free'lenir.
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: totalLength,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard blockStatus == noErr, let blockBuffer else {
            free(copied)
            lock.lock(); droppedMalformed += 1; lock.unlock()
            return currentInFlight()
        }
        // PTS: monotonic duvar saati — display ordering icin kullanilmiyor ama
        // VT ic zamanlayicisinin tutarliligi icin gercek saat verilir.
        let nowMs = UInt64((CACurrentMediaTime() - startTime) * 1000)
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: CMTimeValue(nowMs * 1000), timescale: 1_000_000),
            decodeTimeStamp: .invalid
        )
        var sampleSize = totalLength
        var sampleBuffer: CMSampleBuffer?
        let sampleStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: description,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard sampleStatus == noErr, let sampleBuffer else {
            lock.lock(); droppedMalformed += 1; lock.unlock()
            return currentInFlight()
        }

        // frameRefcon bit paketi: [63:48] generation, [47:0] issue zaman damgasi
        // (ms, renderer baslangicindan). Stale output drop + latency olcumu
        // tek tasinir alandan yapilir — VT refcon'u callback'e degistirmeden verir.
        lock.lock()
        let gen = generation
        decodesIssued += 1
        inFlight += 1
        let depth = inFlight
        lock.unlock()
        let refconBits = (gen << 48) | (nowMs & 0xFFFFFFFFFFFF)
        var flagsOut = VTDecodeInfoFlags()
        let decodeStatus = VTDecompressionSessionDecodeFrame(
            activeSession,
            sampleBuffer: sampleBuffer,
            flags: [._EnableAsynchronousDecompression],
            frameRefcon: UnsafeMutableRawPointer(bitPattern: UInt(refconBits)),
            infoFlagsOut: &flagsOut
        )
        if decodeStatus != noErr {
            // Issue basarisiz — callback gelmeyecek, inFlight geri alinmali.
            lock.lock()
            decodeErrors += 1
            inFlight -= 1
            lock.unlock()
        }
        return depth
    }

    private func currentInFlight() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return inFlight
    }

    private func recreateSession(vps: Data, sps: Data, pps: Data) {
        var description: CMFormatDescription?
        let status = withUnsafeParameterSetPointers([vps, sps, pps]) { pointers, sizes in
            CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                allocator: kCFAllocatorDefault,
                parameterSetCount: 3,
                parameterSetPointers: pointers,
                parameterSetSizes: sizes,
                nalUnitHeaderLength: 4,
                extensions: nil,
                formatDescriptionOut: &description
            )
        }
        guard status == noErr, let description else {
            lock.lock(); decodeErrors += 1; lock.unlock()
            return
        }
        let outputAttributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        var createdSession: VTDecompressionSession?
        var callbackRecord = VTDecompressionOutputCallbackRecord(
            decompressionOutputCallback: hevcDecompressionCallback,
            decompressionOutputRefCon: Unmanaged.passUnretained(self).toOpaque()
        )
        let createStatus = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: description,
            decoderSpecification: nil,
            imageBufferAttributes: outputAttributes as CFDictionary,
            outputCallback: &callbackRecord,
            decompressionSessionOut: &createdSession
        )
        guard createStatus == noErr, let createdSession else {
            lock.lock(); decodeErrors += 1; lock.unlock()
            print("hevc: session create FAIL status=\(createStatus)")
            return
        }
        lock.lock()
        if let session {
            // In-flight async frame'ler invalidate'den sonra da callback
            // verebilir — generation guard onlari stale diye dusurur; refcon
            // unretained self ama renderer nesnesi app omrunde static oldugu
            // icin use-after-free riski yok (MainFlutterWindow birakmaz).
            VTDecompressionSessionInvalidate(session)
        }
        session = createdSession
        formatDescription = description
        appliedVps = vps
        appliedSps = sps
        appliedPps = pps
        generation &+= 1
        needsKeyframe = true
        configCount += 1
        lock.unlock()
    }

    fileprivate func handleDecoded(
        status: OSStatus,
        imageBuffer: CVImageBuffer?,
        refconBits: UInt64
    ) {
        let gen = refconBits >> 48
        let issuedMs = refconBits & 0xFFFFFFFFFFFF
        lock.lock()
        inFlight = max(0, inFlight - 1)
        let stale = gen != generation
        lock.unlock()
        guard !stale else {
            lock.lock(); droppedStale += 1; lock.unlock()
            return
        }
        guard status == noErr, let imageBuffer else {
            lock.lock(); decodeErrors += 1; lock.unlock()
            return
        }
        let latencyUs = (CACurrentMediaTime() - startTime) * 1_000_000 - Double(issuedMs) * 1000
        lock.lock()
        latestPixelBuffer = imageBuffer
        framesDecoded += 1
        if latencyEmaUs == 0 {
            latencyEmaUs = latencyUs
        } else {
            latencyEmaUs += (latencyUs - latencyEmaUs) / 8
        }
        let id = textureId
        lock.unlock()
        if id >= 0 {
            registry.textureFrameAvailable(id)
        }
    }

    /// Kumulatif sayaclar + boyut — dart tarafi fps/oranlari turetilir.
    var stats: [String: Int] {
        lock.lock()
        defer { lock.unlock() }
        var out: [String: Int] = [
            "decoded": framesDecoded,
            "issued": decodesIssued,
            "configures": configCount,
            "skippedReconfigures": skippedReconfigures,
            "keyframes": keyframesIn,
            "drops": droppedNoSession + droppedGate + droppedMalformed + droppedStale,
            "dropsGate": droppedGate,
            "dropsStale": droppedStale,
            "decodeErrors": decodeErrors,
            "inFlight": inFlight,
            "avgLatencyUs": Int(latencyEmaUs),
        ]
        if let buffer = latestPixelBuffer {
            out["width"] = CVPixelBufferGetWidth(buffer)
            out["height"] = CVPixelBufferGetHeight(buffer)
        }
        return out
    }

    /// Oturum kapanisi: decoder session yikilir, son frame birakilir.
    /// Texture kaydi KORUNUR — yeniden baglantida ayni id kullanilir.
    /// In-flight callback'ler generation degismedigi icin stale sayilmaz ama
    /// session nil oldugundan yeni decode issue edilemez; zaten kapanan
    /// oturumdan frame gelmez.
    func shutdownDecoder() {
        lock.lock()
        let old = session
        session = nil
        formatDescription = nil
        appliedVps = nil
        appliedSps = nil
        appliedPps = nil
        needsKeyframe = true
        latestPixelBuffer = nil
        lock.unlock()
        // Invalidate lock disinda: VT callback'leri lock alir — olasi
        // kisa deadlock penceresinden kacinilir.
        if let old {
            VTDecompressionSessionInvalidate(old)
        }
    }

    /// Uygulama kapanisi icin tam yikim — texture unregister dahil.
    func disposeTexture() {
        shutdownDecoder()
        registry.unregisterTexture(textureId)
    }
}

/// wire formati length-prefixed (hvcc tarzi) — annexb degil.
/// [4-byte big-endian len][nal][4-byte len][nal]... nal listesini cikarir.
private func splitLengthPrefixed(_ data: Data) -> [Data] {
    var nals: [Data] = []
    var i = data.startIndex
    let end = data.endIndex
    while i + 4 <= end {
        let len = (Int(data[i]) << 24) | (Int(data[i + 1]) << 16) | (Int(data[i + 2]) << 8) | Int(data[i + 3])
        let nalStart = i + 4
        guard len > 0, nalStart + len <= end else { break }
        nals.append(data[nalStart..<(nalStart + len)])
        i = nalStart + len
    }
    return nals
}

private func withUnsafeParameterSetPointers(
    _ nals: [Data],
    _ body: (UnsafePointer<UnsafePointer<UInt8>>, UnsafePointer<Int>) -> OSStatus
) -> OSStatus {
    guard nals.count == 3 else { return -1 }
    return nals[0].withUnsafeBytes { first in
        guard let firstBase = first.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return -1 }
        return nals[1].withUnsafeBytes { second in
            guard let secondBase = second.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return -1 }
            return nals[2].withUnsafeBytes { third in
                guard let thirdBase = third.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return -1 }
                let bases = [firstBase, secondBase, thirdBase]
                let sizes = [nals[0].count, nals[1].count, nals[2].count]
                return bases.withUnsafeBufferPointer { pointerBuffer in
                    sizes.withUnsafeBufferPointer { sizeBuffer in
                        body(pointerBuffer.baseAddress!, sizeBuffer.baseAddress!)
                    }
                }
            }
        }
    }
}

private let hevcDecompressionCallback: VTDecompressionOutputCallback = { refcon, frameRefcon, status, _, imageBuffer, _, _ in
    guard let refcon else { return }
    let renderer = Unmanaged<HevcVideoRenderer>.fromOpaque(refcon).takeUnretainedValue()
    let bits = frameRefcon.map { UInt64(UInt(bitPattern: $0)) } ?? 0
    renderer.handleDecoded(status: status, imageBuffer: imageBuffer, refconBits: bits)
}
