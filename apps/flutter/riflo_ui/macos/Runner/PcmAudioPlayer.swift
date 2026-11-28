import AudioToolbox
import Cocoa
import FlutterMacOS

/// PCM ses render katmani — `riflo/audio` kanalinin macOS tarafi.
/// Video bridge (HevcVideoRenderer) ile ayni mimari: dart method channel'dan
/// iter, native halka tampon + donanim saatiyle ceker.
///
/// Format sozlesmesi sabit: 48kHz stereo interleaved int16 little-endian,
/// 20ms frame = 3840 byte. Jitter buffer + opus decode + 20ms pacing rust
/// tarafinda (riflo-net ClientSession) yapilir; bu katman yalnizca kisa bir
/// halka tamponla kalan jitter'i (dart/channel/scheduler) yutar.
///
/// Secim gerekcesi AudioQueue: AVAudioEngine+PlayerNode push-modelinde
/// schedule derinligi olculemez ve underrun'da buffer arasi bosluk click
/// uretir; AudioQueue'nun yeniden-doldur callback'i tampon bosalma aninda
/// kontrolu bize verir — underrun'da fade'li sessizlik, tasmada en-eski-drop
/// politikasi tek yerdedir. i16 interleaved wire formati queue formatina
/// birebir oturur: ornek donusumu YOK, kopya disinda maliyet sifir.
final class PcmAudioPlayer: NSObject {
  static let sampleRate = 48000
  static let channels = 2
  static let bytesPerFrame = 4 // stereo int16 interleaved
  static let frameBytes = 3840 // 20ms

  /// Halka tampon parametreleri: 500ms kapasite, 120ms yuksek-su.
  /// Uretici (rust playout) gercek-zamanli oldugundan derinlik nominalde
  /// 0-40ms arasi gezinir; burst/stall sonrasi latency birikmesin diye
  /// yuksek-su ustu en eski ornekler dusurulur (kisa glitch, sinirli latency —
  /// remote-desktop sesi icin dogru tradeoff).
  private static let ringCapacitySamples = 48000 // 0.5sn interleaved ornek
  private static let highWaterSamples = 11520 // 120ms
  private static let targetSamples = 5760 // 60ms — drop sonrasi seviye
  private static let fadeSamples = 96 // 2ms @48k — click onleme rampasi

  private var queue: AudioQueueRef?
  private let lock = NSLock()

  // Int16 interleaved halka tampon.
  private var ring = [Int16](repeating: 0, count: ringCapacitySamples)
  private var readPos = 0
  private var writePos = 0
  private var count = 0

  // Click onleme durumu: acliga girerken son ornek genliginden 2ms lineer
  // sonum (fade-out); veri geri gelince ilk 2ms lineer fade-in.
  private var starving = true // veri gelene kadar aclik sayilir — ilk veri fade-in'li girsin
  private var tailLeft = 0.0
  private var tailRight = 0.0

  // Kumulatif sayaclar — dart stats overlay'i/dogrulama.
  private var written = 0
  private var played = 0
  private var underruns = 0
  private var droppedOverflow = 0

  // MARK: kurulum

  /// Idempotent kurulum — queue yoksa yaratir ve baslatir.
  func ensureStarted() {
    if queue != nil { return }
    var desc = AudioStreamBasicDescription(
      mSampleRate: Float64(PcmAudioPlayer.sampleRate),
      mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: UInt32(kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked),
      mBytesPerPacket: UInt32(PcmAudioPlayer.bytesPerFrame),
      mFramesPerPacket: 1,
      mBytesPerFrame: UInt32(PcmAudioPlayer.bytesPerFrame),
      mChannelsPerFrame: UInt32(PcmAudioPlayer.channels),
      mBitsPerChannel: 16,
      mReserved: 0
    )
    var created: AudioQueueRef?
    let status = AudioQueueNewOutput(
      &desc,
      pcmOutputCallback,
      Unmanaged.passUnretained(self).toOpaque(),
      nil,
      nil,
      0,
      &created
    )
    guard status == noErr, let created else {
      print("riflo-audio: AudioQueueNewOutput hata \(status)")
      return
    }
    queue = created
    // 4x20ms donanim tarafi derinlik — queue'nun kendisi son katman jitter
    // tamponudur. Ilk doldurma sessizlik; veri geldikce halkadan beslenir.
    for _ in 0..<4 {
      var buffer: AudioQueueBufferRef?
      guard AudioQueueAllocateBuffer(created, UInt32(PcmAudioPlayer.frameBytes), &buffer) == noErr,
            let buffer else { continue }
      memset(buffer.pointee.mAudioData, 0, PcmAudioPlayer.frameBytes)
      buffer.pointee.mAudioDataByteSize = UInt32(PcmAudioPlayer.frameBytes)
      AudioQueueEnqueueBuffer(created, buffer, 0, nil)
    }
    let startStatus = AudioQueueStart(created, nil)
    if startStatus != noErr {
      print("riflo-audio: AudioQueueStart hata \(startStatus)")
    }
  }

  // MARK: yazma (main thread — method channel)

  /// 20ms stereo chunk(lar)i halkaya yazar. Tasima durumunda en eski
  /// ornekler yuksek-su/target politikasiyla dusurulur.
  func writePcm(_ data: Data) {
    lock.lock()
    written += 1
    data.withUnsafeBytes { raw in
      guard let base = raw.baseAddress else { return }
      let sampleCount = raw.count / 2
      let src = base.assumingMemoryBound(to: Int16.self)
      for i in 0..<sampleCount {
        if count == PcmAudioPlayer.ringCapacitySamples {
          // tam dolu — en eski tek ornek dusurulur (tasma sigortasi; normal
          // akista yuksek-su politikasi cok daha once devreye girer)
          readPos = (readPos + 1) % PcmAudioPlayer.ringCapacitySamples
          count -= 1
          droppedOverflow += 1
        }
        ring[writePos] = src[i]
        writePos = (writePos + 1) % PcmAudioPlayer.ringCapacitySamples
        count += 1
      }
    }
    // Latency sinirlama: burst/stall sonrasi biriken fazlalik en eskiden
    // dusurulur — canli ses guncel kalir (eski sesi calmak hatali davranis).
    if count > PcmAudioPlayer.highWaterSamples {
      let excess = count - PcmAudioPlayer.targetSamples
      readPos = (readPos + excess) % PcmAudioPlayer.ringCapacitySamples
      count -= excess
      droppedOverflow += excess / 2
    }
    lock.unlock()
  }

  // MARK: okuma (audio queue thread)

  /// Buffer'i halkadan doldurur; yetmeyen kisim click'siz sessizlige gecer.
  /// Tum click-onleme durum makinesi tek yerdedir:
  /// - veri varken: duz kopya; acliktan cikis aninda ilk 2ms fade-in.
  /// - aclikta: son ornek genliginden 2ms sonum (tail), sonrasi sifir.
  fileprivate func fillBuffer(_ out: UnsafeMutablePointer<Int16>, frames: Int) {
    lock.lock()
    defer { lock.unlock() }
    let needSamples = frames * PcmAudioPlayer.channels
    var produced = 0

    let dataAvailable = count > 0
    let resuming = starving && dataAvailable
    while produced < needSamples && count > 0 {
      out[produced] = ring[readPos]
      readPos = (readPos + 1) % PcmAudioPlayer.ringCapacitySamples
      count -= 1
      produced += 1
    }
    if resuming && produced > 0 {
      // Sessizlikten cikis: frame baslangic genligi sifir degil — click'i
      // 2ms lineer fade-in ile bastir.
      let fadeInFrames = min(PcmAudioPlayer.fadeSamples, produced / PcmAudioPlayer.channels)
      if fadeInFrames > 0 {
        for frame in 0..<fadeInFrames {
          let scale = Double(frame + 1) / Double(PcmAudioPlayer.fadeSamples)
          for ch in 0..<PcmAudioPlayer.channels {
            let s = frame * PcmAudioPlayer.channels + ch
            out[s] = Int16((Double(out[s]) * scale).clampedToInt16)
          }
        }
      }
    }
    if produced == needSamples {
      starving = false
      return
    }

    // Aclik: kismi/tam bosluk. Once tail (2ms sonum), sonra sifir.
    if !starving {
      starving = true
      underruns += 1
      if produced >= 2 {
        tailLeft = Double(out[produced - 2])
        tailRight = Double(out[produced - 1])
      } else {
        tailLeft = 0
        tailRight = 0
      }
    }
    while produced < needSamples {
      let frame = produced / PcmAudioPlayer.channels
      if frame < PcmAudioPlayer.fadeSamples {
        let scale = Double(PcmAudioPlayer.fadeSamples - frame) / Double(PcmAudioPlayer.fadeSamples)
        let value = (produced % 2 == 0 ? tailLeft : tailRight) * scale
        out[produced] = Int16(value.clampedToInt16)
      } else {
        out[produced] = 0
      }
      produced += 1
    }
    // Tail rampasi bu buffer icinde tamamlanir (96 < 960 frame) — sonuclanmis
    // genligi sonraki aclik buffer'ina tasimak tekrarli blip uretirdi.
    tailLeft = 0
    tailRight = 0
  }

  /// Queue callback entry — buffer'i halkadan doldurup yeniden siralar.
  fileprivate func refillAndEnqueue(_ buffer: AudioQueueBufferRef) {
    let frames = PcmAudioPlayer.frameBytes / PcmAudioPlayer.bytesPerFrame
    let ptr = buffer.pointee.mAudioData.assumingMemoryBound(to: Int16.self)
    fillBuffer(ptr, frames: frames)
    played += 1
    buffer.pointee.mAudioDataByteSize = UInt32(PcmAudioPlayer.frameBytes)
    if let queue {
      AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
    }
  }

  // MARK: stats / shutdown

  var stats: [String: Int] {
    lock.lock()
    defer { lock.unlock() }
    // ringMs: interleaved ornek -> stereo frame -> ms
    let ringMs = count / PcmAudioPlayer.channels * 1000 / PcmAudioPlayer.sampleRate
    return [
      "written": written,
      "played": played,
      "underruns": underruns,
      "droppedOverflow": droppedOverflow,
      "ringMs": ringMs,
    ]
  }

  /// Oturum kapanisi — queue durur ve yikilir, halka temizlenir. Sayaclar
  /// video parity'si geregi kumulatif kalir; yeniden init taze queue kurar.
  func shutdown() {
    if let queue {
      AudioQueueStop(queue, true)
      AudioQueueDispose(queue, true)
    }
    queue = nil
    lock.lock()
    readPos = 0
    writePos = 0
    count = 0
    starving = true
    tailLeft = 0
    tailRight = 0
    lock.unlock()
  }
}

private let pcmOutputCallback: AudioQueueOutputCallback = { userData, _, buffer in
  guard let userData else { return }
  let player = Unmanaged<PcmAudioPlayer>.fromOpaque(userData).takeUnretainedValue()
  player.refillAndEnqueue(buffer)
}

private extension Double {
  var clampedToInt16: Double {
    min(32767, max(-32768, self))
  }
}
