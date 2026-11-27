import AVFoundation
import CoreMedia
import Foundation

public let rifloAudioSampleRate: Double = 48_000
public let rifloAudioChannels: Int = 2
public let rifloAudioFrameSamples: Int = 960

#if os(macOS)
public protocol CaptureAudioOutput: AnyObject, Sendable {
    func captureEngine(_ engine: CaptureEngine, didCaptureAudio sampleBuffer: CMSampleBuffer)
}
#endif

public final class PcmConverter: @unchecked Sendable {
    private let inputFormat: AVAudioFormat
    private let outputFormat: AVAudioFormat
    private let converter: AVAudioConverter?
    private var accumulated: [Int16] = []
    private let lock = NSLock()

    public init?(inputFormat: AVAudioFormat) {
        guard let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: rifloAudioSampleRate,
            channels: AVAudioChannelCount(rifloAudioChannels),
            interleaved: true
        ) else { return nil }
        self.inputFormat = inputFormat
        self.outputFormat = outputFormat
        self.converter = AVAudioConverter(from: inputFormat, to: outputFormat)
    }

    public func convert(sampleBuffer: CMSampleBuffer) -> [[Int16]] {
        guard let converter else { return [] }
        guard let pcmBuffer = Self.makePcmBuffer(from: sampleBuffer, format: inputFormat) else { return [] }

        let ratio = rifloAudioSampleRate / inputFormat.sampleRate
        let outputCapacity = AVAudioFrameCount(Double(pcmBuffer.frameLength) * ratio + 64)
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: outputCapacity) else { return [] }

        var error: NSError?
        var consumed = false
        let status = converter.convert(to: outputBuffer, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return pcmBuffer
        }
        guard status != .error, error == nil else { return [] }

        let frameLength = Int(outputBuffer.frameLength)
        guard frameLength > 0, let int16Data = outputBuffer.int16ChannelData else { return [] }
        var samples: [Int16] = []
        samples.reserveCapacity(frameLength * rifloAudioChannels)
        for channel in 0..<rifloAudioChannels {
            _ = channel
        }
        let channelCount = Int(outputBuffer.format.channelCount)
        if outputBuffer.format.isInterleaved {
            let base = int16Data[0]
            for i in 0..<(frameLength * channelCount) {
                samples.append(base[i])
            }
        } else {
            for frame in 0..<frameLength {
                for channel in 0..<min(channelCount, rifloAudioChannels) {
                    samples.append(int16Data[channel][frame])
                }
            }
        }

        return takeFrames(from: samples)
    }

    public func convert(buffer: AVAudioPCMBuffer) -> [[Int16]] {
        guard let converter else { return [] }
        let ratio = rifloAudioSampleRate / inputFormat.sampleRate
        let outputCapacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 64)
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: outputCapacity) else { return [] }
        var error: NSError?
        var consumed = false
        let status = converter.convert(to: outputBuffer, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil else { return [] }
        let frameLength = Int(outputBuffer.frameLength)
        guard frameLength > 0, let int16Data = outputBuffer.int16ChannelData else { return [] }
        var samples: [Int16] = []
        let channelCount = Int(outputBuffer.format.channelCount)
        if outputBuffer.format.isInterleaved {
            let base = int16Data[0]
            for index in 0..<(frameLength * channelCount) {
                samples.append(base[index])
            }
        } else {
            for frame in 0..<frameLength {
                for channel in 0..<min(channelCount, rifloAudioChannels) {
                    samples.append(int16Data[channel][frame])
                }
                if channelCount == 1, rifloAudioChannels == 2 {
                    samples.append(int16Data[0][frame])
                }
            }
        }
        return takeFrames(from: samples)
    }

    private func takeFrames(from samples: [Int16]) -> [[Int16]] {
        lock.lock()
        accumulated.append(contentsOf: samples)
        var frames: [[Int16]] = []
        let frameLen = rifloAudioFrameSamples * rifloAudioChannels
        while accumulated.count >= frameLen {
            frames.append(Array(accumulated.prefix(frameLen)))
            accumulated.removeFirst(frameLen)
        }
        lock.unlock()
        return frames
    }

    private static func makePcmBuffer(from sampleBuffer: CMSampleBuffer, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        var size = 0
        var bufferListPointer: UnsafeMutablePointer<AudioBufferList>?
        var blockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &size,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        guard status == noErr else { return nil }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        bufferListPointer = raw.assumingMemoryBound(to: AudioBufferList.self)
        let fillStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: bufferListPointer,
            bufferListSize: size,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard fillStatus == noErr, let abl = bufferListPointer else { return nil }

        let frameCount = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
        guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else { return nil }
        pcmBuffer.frameLength = frameCount

        let buffers = UnsafeMutableAudioBufferListPointer(abl)
        if let floatData = pcmBuffer.floatChannelData, format.commonFormat == .pcmFormatFloat32 {
            if format.isInterleaved {
                if let source = buffers.first?.mData {
                    memcpy(floatData[0], source, Int(buffers.first?.mDataByteSize ?? 0))
                }
            } else {
                for (index, buffer) in buffers.enumerated() where index < Int(format.channelCount) {
                    if let source = buffer.mData {
                        memcpy(floatData[index], source, Int(buffer.mDataByteSize))
                    }
                }
            }
        }
        return pcmBuffer
    }
}

public final class AudioPlaybackEngine: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format: AVAudioFormat?
    private var started = false
    private var muted = false
    private let lock = NSLock()
    private var scheduledAhead: TimeInterval = 0
    /// Çalınmayı bekleyen örnek sayısı (kanal başına).
    private var queuedFrames = 0
    private var playing = false
    /// Ağ titreşimini emmek için çalmaya başlamadan önce ~60 ms biriktirilir; tampon
    /// boşalırsa yeniden biriktirilir (boşluk "tık" sesi yerine kısa sessizlik olur).
    private let prebufferFrames = Int(rifloAudioSampleRate * 0.06)
    /// ~250 ms'den fazla birikirse yeni paketler atılır: ses görüntünün gerisinde kalmaz.
    private let maxQueuedFrames = Int(rifloAudioSampleRate * 0.25)

    public init() {
        format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: rifloAudioSampleRate,
            channels: AVAudioChannelCount(rifloAudioChannels),
            interleaved: false
        )
    }

    public func start() {
        lock.lock()
        defer { lock.unlock() }
        guard !started, let format else { return }
        #if os(iOS)
        // .playback: sessiz anahtarında bile duyulur ve oturum sürerken uygulama
        // arka planda yaşar — Jump Desktop'ın "background sessions" karşılığı.
        // Meşru kullanım: uzak bilgisayarın sesi gerçekten çalınıyor.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        do {
            try engine.start()
            player.volume = muted ? 0 : 1
            started = true
            playing = false
            queuedFrames = 0
        } catch {}
    }

    public func setMuted(_ muted: Bool) {
        lock.lock()
        self.muted = muted
        player.volume = muted ? 0 : 1
        lock.unlock()
    }

    public func enqueuePcm(_ samples: [Int16]) {
        guard let format else { return }
        let frameCount = samples.count / rifloAudioChannels
        lock.lock()
        guard started, queuedFrames + frameCount <= maxQueuedFrames else {
            lock.unlock()
            return
        }
        lock.unlock()
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount))
        else { return }
        buffer.frameLength = AVAudioFrameCount(frameCount)
        guard let channels = buffer.floatChannelData else { return }
        for frame in 0..<frameCount {
            for channel in 0..<rifloAudioChannels {
                channels[channel][frame] = Float(samples[frame * rifloAudioChannels + channel]) / 32768.0
            }
        }
        player.scheduleBuffer(buffer, completionCallbackType: .dataConsumed) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            self.queuedFrames = max(0, self.queuedFrames - frameCount)
            let underrun = self.queuedFrames == 0 && self.playing && self.started
            if underrun { self.playing = false }
            self.lock.unlock()
            if underrun { self.player.pause() }
        }
        lock.lock()
        queuedFrames += frameCount
        let startNow = !playing && queuedFrames >= prebufferFrames
        if startNow { playing = true }
        lock.unlock()
        if startNow { player.play() }
    }

    /// `player.stop()` bekleyen arabelleklerin tamamlanma geri çağrılarını aynı
    /// iş parçacığında çalıştırır ve onlar `lock`'u ister: kilit tutulurken çağrılırsa
    /// kilitlenme (oturumdan çıkarken uygulama donuyordu). Önce durum, sonra durdurma.
    public func stop() {
        lock.lock()
        guard started else { lock.unlock(); return }
        started = false
        playing = false
        queuedFrames = 0
        lock.unlock()
        player.stop()
        engine.stop()
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }
}

/// İstemci mikrofonu. 20 ms stereo 48 kHz kareler üretir; host hoparlöründe çalınır.
public final class MicrophoneCapture: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private var converter: PcmConverter?
    public var onFrames: (@Sendable ([[Int16]]) -> Void)?

    public init() {}

    public func start() async throws {
        let allowed = await Self.requestPermission()
        guard allowed else { throw MediaError.captureUnavailable("mikrofon izni yok") }
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)
        #endif
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard let converter = PcmConverter(inputFormat: format) else {
            throw MediaError.captureUnavailable("mikrofon biçimi yok")
        }
        self.converter = converter
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            guard let self, let frames = self.converter?.convert(buffer: buffer), !frames.isEmpty else { return }
            self.onFrames?(frames)
        }
        engine.prepare()
        try engine.start()
    }

    public func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        converter = nil
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        #endif
    }

    private static func requestPermission() async -> Bool {
        #if os(iOS)
        await withCheckedContinuation { continuation in
            AVAudioSession.sharedInstance().requestRecordPermission { continuation.resume(returning: $0) }
        }
        #else
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) }
        }
        #endif
    }
}
