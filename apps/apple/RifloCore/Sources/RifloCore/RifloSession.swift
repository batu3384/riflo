import CRiflo
import Foundation

public typealias RifloMonitorInfo = CRiflo.RifloMonitorInfo

/// Pano içeriği — metin ya da PNG görsel. kind 1=metin, 2=png (çekirdek FFI sabitleri).
public enum ClipboardContent: Sendable {
    case text(String)
    case png(Data)
}
public final class RifloSession: @unchecked Sendable {
    var handle: OpaquePointer?
    var retainedContext: UnsafeMutableRawPointer?
    var _fileContext: FileTransferContext?
    var _monitorContext: MonitorContext?
    /// FFI user_data context'leri yalnızca bir kez retain edilir; close'da aynı sayıda release.
    private var fileContextOpaqueStorage: UnsafeMutableRawPointer?
    private var monitorContextOpaqueStorage: UnsafeMutableRawPointer?

    init(handle: OpaquePointer?, context: UnsafeMutableRawPointer?) {
        self.handle = handle
        self.retainedContext = context
    }

    public func sendVideo(data: UnsafeRawPointer, length: Int, ptsNs: UInt64, codec: UInt8, keyframe: Bool) throws {
        try require(riflo_session_send_video(handle, data.assumingMemoryBound(to: UInt8.self), UInt(length), ptsNs, codec, keyframe))
    }

    public func sendInput(_ event: InputEvent) throws {
        switch event {
        case .key(let usageId, let down):
            try require(riflo_session_send_key_input(handle, usageId, down))
        case .mouseMoveAbsolute(let x, let y):
            try require(riflo_session_send_mouse_move(handle, false, x, y))
        case .mouseMoveRelative(let dx, let dy):
            try require(riflo_session_send_mouse_move(handle, true, dx, dy))
        case .mouseButton(let button, let down):
            try require(riflo_session_send_mouse_button(handle, button, down))
        case .scroll(let dx, let dy):
            try require(riflo_session_send_scroll(handle, dx, dy))
        case .cursorPosition, .cursorShape:
            break
        }
    }

    public func sendCursorPosition(x: Int32, y: Int32) throws {
        try require(riflo_session_send_cursor_position(handle, x, y))
    }

    public func sendCursorBitmap(hash: UInt64, hotspotX: Int16, hotspotY: Int16, width: Int, height: Int, rgba: Data) throws {
        try rgba.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            try require(riflo_session_send_cursor_bitmap(
                handle, hash, hotspotX, hotspotY, UInt16(width), UInt16(height), base, UInt(rgba.count)
            ))
        }
    }

    func enableCursorBitmap() {
        guard let context = retainedContext else { return }
        _ = riflo_session_set_cursor_bitmap_callback(handle, clientCursorBitmapCallback, context)
    }

    public func sendAudioPcm(_ samples: [Int16]) throws {
        try samples.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            try require(riflo_session_send_audio_pcm(handle, base, UInt(samples.count)))
        }
    }

    public func announceCapabilities(_ caps: UInt64, maxFps: UInt16, maxWidth: UInt32, maxHeight: UInt32) throws {
        try require(riflo_session_announce_capabilities(handle, caps, maxFps, maxWidth, maxHeight))
    }

    /// Karşı tarafın ilan ettiği yetenekler — ilan gelene kadar nil.
    public func peerCapabilities() -> (caps: UInt32, maxFps: UInt32, maxWidth: UInt32, maxHeight: UInt32)? {
        var arr = [UInt32](repeating: 0, count: 4)
        let status = arr.withUnsafeMutableBufferPointer { buf in
            riflo_session_peer_capabilities(handle, buf.baseAddress)
        }
        guard status == 0 else { return nil }
        return (arr[0], arr[1], arr[2], arr[3])
    }

    public func sendChat(_ text: String) throws {
        try text.withCString { cstr in
            try require(riflo_session_send_chat(handle, cstr))
        }
    }

    /// Karşıdan sohbet mesajı gelince çağrılır — metin kopyalanarak iletilir.
    public func setChatHandler(_ handler: @escaping (String) -> Void) {
        let context = ensureFileContext()
        context.onChat = handler
        riflo_session_set_chat_callback(handle, chatCCallback, contextOpaque())
    }

    public func sendClipboardText(_ text: String) throws {
        try text.withCString { cstr in
            try require(riflo_session_send_clipboard_text(handle, cstr))
        }
    }

    /// PNG pano görseli gönderir — 16 MB üzeri çekirdekte reddedilir.
    public func sendClipboardPng(_ data: Data) throws {
        try data.withUnsafeBytes { buf in
            guard let base = buf.baseAddress else { return }
            try require(riflo_session_send_clipboard_png(handle, base.assumingMemoryBound(to: UInt8.self), buf.count))
        }
    }

    private var monitorContextBox: MonitorContext? {
        get { objc_sync_enter(self); defer { objc_sync_exit(self) }; return _monitorContext }
        set { objc_sync_enter(self); defer { objc_sync_exit(self) }; _monitorContext = newValue }
    }

    private func ensureMonitorContext() -> MonitorContext {
        if let existing = monitorContextBox { return existing }
        let context = MonitorContext()
        monitorContextBox = context
        return context
    }

    private func monitorContextOpaque() -> UnsafeMutableRawPointer? {
        objc_sync_enter(self)
        defer { objc_sync_exit(self) }
        if let opaque = monitorContextOpaqueStorage { return opaque }
        guard let context = _monitorContext else { return nil }
        let opaque = Unmanaged.passRetained(context).toOpaque()
        monitorContextOpaqueStorage = opaque
        return opaque
    }

    /// Host: client monitör seçtiğinde çağrılır.
    public func setMonitorSelectHandler(_ handler: @escaping (UInt8) -> Void) {
        let context = ensureMonitorContext()
        context.onSelect = handler
        riflo_session_set_monitor_select_callback(handle, monitorSelectCCallback, monitorContextOpaque())
    }

    /// Client: host monitör listesi gönderdiğinde çağrılır.
    public func setMonitorListHandler(_ handler: @escaping ([RifloMonitorInfo]) -> Void) {
        let context = ensureMonitorContext()
        context.onList = handler
        riflo_session_set_monitor_list_callback(handle, monitorListCCallback, monitorContextOpaque())
    }

    /// Client: monitör seçimi gönderir.
    public func selectMonitor(_ monitorId: UInt8) throws {
        try require(riflo_session_select_monitor(handle, monitorId))
    }

    /// Host: monitör listesini client'a gönderir.
    public func sendMonitors(_ monitors: [RifloMonitorInfo]) throws {
        try monitors.withUnsafeBufferPointer { buffer in
            try require(riflo_host_session_send_monitors(handle, buffer.baseAddress, buffer.count))
        }
    }

    /// Kalite profili: 0=Akıcı, 1=Dengeli, 2=Keskin.
    public func setQuality(_ quality: UInt8) throws {
        try require(riflo_session_set_quality(handle, quality))
    }

    public func requestKeyframe() throws {
        try require(riflo_session_request_keyframe(handle))
    }

    /// Host saat ofseti (host - client), nanosaniye; ilk pong sonrası geçerli.
    public func hostClockOffsetNs() -> Int64? {
        var offset: Int64 = 0
        guard riflo_session_host_clock_offset_ns(handle, &offset) == 0 else { return nil }
        return offset
    }

    /// Wire timestamp domain'i ile aynı makine-geneli monotonik saat.
    public static func monotonicTimeNs() -> UInt64 {
        riflo_monotonic_time_ns()
    }

    /// Capture pts (mach host-time) wire domainine çevirir: CLOCK_MONOTONIC makine saati.
    /// İki saat de boot-bazlı monotonik; delta dönüşümü çağrı anındaki scheduling jitter'i kadar hatalı.
    public static func wireDomainPts(_ capturePtsNs: UInt64) -> UInt64 {
        guard capturePtsNs > 0 else { return 0 }
        let monoNow = riflo_monotonic_time_ns()
        let uptimeNow = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let age = uptimeNow &- capturePtsNs
        if age > monoNow { return monoNow }
        return monoNow &- age
    }

    public func measureRtt() -> UInt32? {
        var rtt: UInt32 = 0
        guard riflo_session_measure_rtt_us(handle, &rtt) == 0 else { return nil }
        return rtt
    }

    public struct IncomingFileOffer: Sendable {
        public let transferId: UInt32
        public let name: String
        public let size: UInt64
    }

    private static func fileContext(from opaque: UnsafeMutableRawPointer?) -> FileTransferContext? {
        guard let opaque else { return nil }
        return Unmanaged<FileTransferContext>.fromOpaque(opaque).takeUnretainedValue()
    }

    public func setFileOfferHandler(_ handler: @escaping (IncomingFileOffer) -> Void) {
        let context = ensureFileContext()
        context.onOffer = handler
        riflo_session_set_file_offer_callback(handle, fileOfferCCallback, contextOpaque())
    }

    /// Alım ilerlemesi — durum 0=devam, 1=tamamlandı, -1=hata, -2=iptal
    public func setRecvProgressHandler(_ handler: @escaping (UInt32, UInt64, UInt64, Int32) -> Void) {
        let context = ensureFileContext()
        context.onRecvProgress = handler
        riflo_session_set_file_recv_progress_callback(handle, recvProgressCCallback, contextOpaque())
    }

    public func acceptFile(transferId: UInt32, destPath: String) throws {
        try destPath.withCString { cstr in
            try require(riflo_session_file_accept(handle, transferId, cstr))
        }
    }

    public func rejectFile(transferId: UInt32) throws {
        try require(riflo_session_file_reject(handle, transferId))
    }

    public func listDirectory(
        path: String,
        entry: @escaping (String, UInt8, UInt64) -> Void,
        done: @escaping (Int32) -> Void
    ) throws {
        let context = ensureFileContext()
        let operation = DirOperationContext()
        operation.onEntry = entry
        operation.onDone = done
        operation.owner = context
        context.retainOperation(operation)
        do {
            try path.withCString { cstr in
                try require(riflo_session_list_dir(handle, cstr, dirEntryCCallback, dirDoneCCallback, Unmanaged.passUnretained(operation).toOpaque()))
            }
        } catch {
            context.releaseOperation(operation)
            throw error
        }
    }

    public func pullFile(path: String, done: @escaping (Int32) -> Void) throws {
        let context = ensureFileContext()
        let operation = DirOperationContext()
        operation.onDone = done
        operation.owner = context
        context.retainOperation(operation)
        do {
            try path.withCString { cstr in
                try require(riflo_session_pull_file(handle, cstr, dirDoneCCallback, Unmanaged.passUnretained(operation).toOpaque()))
            }
        } catch {
            context.releaseOperation(operation)
            throw error
        }
    }

    public func sendFile(
        into directory: String,
        path: String,
        progress: @escaping (UInt64, UInt64) -> Void = { _, _ in },
        done: @escaping (Int32) -> Void = { _ in }
    ) throws {
        let context = ensureFileContext()
        let operation = SendTransferContext(onProgress: progress, onDone: done)
        operation.owner = context
        context.retainOperation(operation)
        do {
            try path.withCString { pathC in
                try directory.withCString { dirC in
                    try require(riflo_session_send_file_into(handle, pathC, dirC, fileProgressCCallback, fileDoneCCallback, Unmanaged.passUnretained(operation).toOpaque()))
                }
            }
        } catch {
            context.releaseOperation(operation)
            throw error
        }
    }

    public func sendFile(
        path: String,
        progress: @escaping (UInt64, UInt64) -> Void = { _, _ in },
        done: @escaping (Int32) -> Void = { _ in }
    ) throws {
        let context = ensureFileContext()
        let operation = SendTransferContext(onProgress: progress, onDone: done)
        operation.owner = context
        context.retainOperation(operation)
        do {
            try path.withCString { cstr in
                try require(riflo_session_send_file(handle, cstr, fileProgressCCallback, fileDoneCCallback, Unmanaged.passUnretained(operation).toOpaque()))
            }
        } catch {
            context.releaseOperation(operation)
            throw error
        }
    }

    private var fileContextBox: FileTransferContext? {
        get { objc_sync_enter(self); defer { objc_sync_exit(self) }; return _fileContext }
        set { objc_sync_enter(self); defer { objc_sync_exit(self) }; _fileContext = newValue }
    }

    private func ensureFileContext() -> FileTransferContext {
        if let existing = fileContextBox { return existing }
        let context = FileTransferContext()
        fileContextBox = context
        return context
    }

    private func contextOpaque() -> UnsafeMutableRawPointer? {
        objc_sync_enter(self)
        defer { objc_sync_exit(self) }
        if let opaque = fileContextOpaqueStorage { return opaque }
        guard let context = _fileContext else { return nil }
        let opaque = Unmanaged.passRetained(context).toOpaque()
        fileContextOpaqueStorage = opaque
        return opaque
    }

    /// Bağlantı kaybı algılama — QUIC bağlantısı kapandıysa true.
    /// UI polling ile kullanılır; kopma anında video donar, kullanıcı bilgilendirilmeli.
    public var isClosed: Bool {
        guard let handle else { return true }
        return riflo_session_is_closed(handle) == 1
    }

    /// Host trust-red close'uyla (untrusted/pairing-armed rejection) kapattıysa true.
    /// Asimetrik trust self-heal: client stale trust kaydını düşürüp re-pair akışı açmalı —
    /// generic reconnect bu durumda boşuna denenir.
    public var closedAsUntrusted: Bool {
        guard let handle else { return false }
        return riflo_session_closed_untrusted(handle) == 1
    }

    public func close() {
        // close hem kullanıcı yolundan hem kopma watchdog'undan gelebilir; handle'ı
        // iki kez FFI'ye vermek double-free olurdu. Context release ancak Rust
        // tarafı task'leri shutdown ettikten sonra yapılır.
        objc_sync_enter(self)
        guard let handle else {
            objc_sync_exit(self)
            return
        }
        self.handle = nil
        let retained = retainedContext
        retainedContext = nil
        let fileOpaque = fileContextOpaqueStorage
        fileContextOpaqueStorage = nil
        let monitorOpaque = monitorContextOpaqueStorage
        monitorContextOpaqueStorage = nil
        _fileContext = nil
        _monitorContext = nil
        objc_sync_exit(self)

        riflo_session_close(handle)
        if let retained {
            Unmanaged<AnyObject>.fromOpaque(retained).release()
        }
        if let fileOpaque {
            Unmanaged<FileTransferContext>.fromOpaque(fileOpaque).release()
        }
        if let monitorOpaque {
            Unmanaged<MonitorContext>.fromOpaque(monitorOpaque).release()
        }
    }

    deinit {
        close()
    }
}

final class HostAcceptContext {
    var onKeyframeRequest: () -> Void = {}
    var onBitrate: (UInt32) -> Void = { _ in }
    var onFps: (UInt16) -> Void = { _ in }
    var onQuality: (UInt8) -> Void = { _ in }
    var onRemoteAudio: ([Int16]) -> Void = { _ in }
    var onInput: (InputEvent) -> Void = { _ in }
    var onClipboard: (ClipboardContent) -> Void = { _ in }
}

final class MonitorContext {
    var onSelect: (UInt8) -> Void = { _ in }
    var onList: ([RifloMonitorInfo]) -> Void = { _ in }
}

private let monitorSelectCCallback: @convention(c) (UnsafeMutableRawPointer?, UInt8) -> Void = { userData, monitorId in
    guard let userData else { return }
    let context = Unmanaged<MonitorContext>.fromOpaque(userData).takeUnretainedValue()
    context.onSelect(monitorId)
}

private let monitorListCCallback: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<RifloMonitorInfo>?, Int) -> Void = { userData, monitors, count in
    guard let userData, let monitors, count > 0 else { return }
    let context = Unmanaged<MonitorContext>.fromOpaque(userData).takeUnretainedValue()
    let list = Array(UnsafeBufferPointer(start: monitors, count: count))
    context.onList(list)
}

private func inputEventFrom(kind: Int32, a: Int32, b: Int32, c: Int64) -> InputEvent? {
    switch kind {
    case 1: return .key(usageId: UInt32(bitPattern: a), down: b != 0)
    case 2: return .mouseMoveAbsolute(x: a, y: b)
    case 3: return .mouseMoveRelative(dx: a, dy: b)
    case 4: return .mouseButton(button: UInt8(clamping: a), down: b != 0)
    case 5: return .scroll(dx: Int16(clamping: a), dy: Int16(clamping: b))
    case 6: return .cursorPosition(x: a, y: b)
    case 7: return .cursorShape(hash: UInt64(bitPattern: c))
    default: return nil
    }
}

private let hostKeyframeCallback: @convention(c) (UnsafeMutableRawPointer?) -> Void = { userData in
    guard let userData else { return }
    let context = Unmanaged<HostAcceptContext>.fromOpaque(userData).takeUnretainedValue()
    context.onKeyframeRequest()
}

private let hostBitrateCallback: @convention(c) (UnsafeMutableRawPointer?, UInt32) -> Void = { userData, bitrate in
    guard let userData else { return }
    let context = Unmanaged<HostAcceptContext>.fromOpaque(userData).takeUnretainedValue()
    context.onBitrate(bitrate)
}

private let hostFpsCallback: @convention(c) (UnsafeMutableRawPointer?, UInt16) -> Void = { userData, fps in
    guard let userData else { return }
    let context = Unmanaged<HostAcceptContext>.fromOpaque(userData).takeUnretainedValue()
    context.onFps(fps)
}

private let hostQualityCallback: @convention(c) (UnsafeMutableRawPointer?, UInt8) -> Void = { userData, profile in
    guard let userData else { return }
    let context = Unmanaged<HostAcceptContext>.fromOpaque(userData).takeUnretainedValue()
    context.onQuality(profile)
}

private let hostRemoteAudioCallback: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<Int16>?, UInt) -> Void = { userData, pcm, samples in
    guard let userData, let pcm, samples > 0 else { return }
    let frame = Array(UnsafeBufferPointer(start: pcm, count: Int(samples)))
    let context = Unmanaged<HostAcceptContext>.fromOpaque(userData).takeUnretainedValue()
    context.onRemoteAudio(frame)
}

private let hostInputCallback: @convention(c) (UnsafeMutableRawPointer?, Int32, Int32, Int32, Int64) -> Void = { userData, kind, a, b, c in
    guard let userData, let event = inputEventFrom(kind: kind, a: a, b: b, c: c) else { return }
    let context = Unmanaged<HostAcceptContext>.fromOpaque(userData).takeUnretainedValue()
    context.onInput(event)
}

private let hostClipboardCallback: @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafePointer<UInt8>?, UInt) -> Void = { userData, kind, data, len in
    guard let userData, let data, len > 0 else { return }
    let context = Unmanaged<HostAcceptContext>.fromOpaque(userData).takeUnretainedValue()
    let bytes = UnsafeBufferPointer(start: data, count: Int(len))
    if kind == 1, let text = String(bytes: bytes, encoding: .utf8) {
        context.onClipboard(.text(text))
    } else if kind == 2 {
        context.onClipboard(.png(Data(bytes)))
    }
}

private let clientAudioCallback: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<Int16>?, UInt) -> Void = { userData, pcm, count in
    guard let userData, let pcm, count > 0 else { return }
    let context = Unmanaged<ClientConnectContext>.fromOpaque(userData).takeUnretainedValue()
    let buffer = UnsafeBufferPointer(start: pcm, count: Int(count))
    context.onAudio(Array(buffer))
}

private let clientClipboardCallback: @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafePointer<UInt8>?, UInt) -> Void = { userData, kind, data, len in
    guard let userData, let data, len > 0 else { return }
    let context = Unmanaged<ClientConnectContext>.fromOpaque(userData).takeUnretainedValue()
    let bytes = UnsafeBufferPointer(start: data, count: Int(len))
    if kind == 1, let text = String(bytes: bytes, encoding: .utf8) {
        context.onClipboard(.text(text))
    } else if kind == 2 {
        context.onClipboard(.png(Data(bytes)))
    }
}

extension RifloHostHandle {
    public func acceptSession(
        onKeyframeRequest: @escaping () -> Void,
        onBitrate: @escaping (UInt32) -> Void,
        onFps: @escaping (UInt16) -> Void,
        onQuality: @escaping (UInt8) -> Void = { _ in },
        onRemoteAudio: @escaping ([Int16]) -> Void = { _ in },
        onInput: @escaping (InputEvent) -> Void,
        onClipboard: @escaping (ClipboardContent) -> Void = { _ in }
    ) throws -> RifloSession {
        let context = HostAcceptContext()
        context.onKeyframeRequest = onKeyframeRequest
        context.onBitrate = onBitrate
        context.onFps = onFps
        context.onQuality = onQuality
        context.onRemoteAudio = onRemoteAudio
        context.onInput = onInput
        context.onClipboard = onClipboard
        let opaque = Unmanaged.passRetained(context).toOpaque()


        var callbacks = RifloEncoderCallbacks()
        callbacks.user_data = opaque
        callbacks.on_keyframe_request = hostKeyframeCallback
        callbacks.on_bitrate = hostBitrateCallback
        callbacks.on_fps = hostFpsCallback
        callbacks.on_quality = hostQualityCallback

        var session: OpaquePointer?
        let status = riflo_host_accept(handle, callbacks, hostInputCallback, opaque, hostClipboardCallback, opaque, &session)
        if status != 0 {
            Unmanaged<HostAcceptContext>.fromOpaque(opaque).release()
            throw RifloError(status: status)
        }
        let rifloSession = RifloSession(handle: session, context: opaque)
        _ = riflo_session_set_remote_audio_callback(rifloSession.handle, hostRemoteAudioCallback, opaque)
        // macOS donanımı HEVC encode destekler — CAP_HEVC_ENCODE(2) | CAP_HOST(64) = 66
        // CAP_HEVC_ENCODE(2) | CAP_H264_ENCODE(32) | CAP_HOST(64) | CAP_OPUS_AUDIO(512)
        // | CAP_CLIPBOARD(1024) | CAP_FILE_TRANSFER(2048) = 3682
        try? rifloSession.announceCapabilities(3682, maxFps: 120, maxWidth: 5120, maxHeight: 2880)
        return rifloSession
    }
}

final class ClientConnectContext {
    var onFrame: (UInt64, UInt8, Bool, UnsafeRawBufferPointer) -> Void = { _, _, _, _ in }
    var onCursor: (InputEvent) -> Void = { _ in }
    var onCursorBitmap: (UInt64, Int16, Int16, Int, Int, Data) -> Void = { _, _, _, _, _, _ in }
    var onClipboard: (ClipboardContent) -> Void = { _ in }
    var onAudio: ([Int16]) -> Void = { _ in }
}

private let clientFrameCallback: @convention(c) (UnsafeMutableRawPointer?, UInt64, UInt8, Bool, UnsafePointer<UInt8>?, UInt) -> Void = { userData, pts, codec, keyframe, data, len in
    guard let userData, let data, len > 0 else { return }
    let context = Unmanaged<ClientConnectContext>.fromOpaque(userData).takeUnretainedValue()
    let buffer = UnsafeRawBufferPointer(start: data, count: Int(len))
    context.onFrame(pts, codec, keyframe, buffer)
}

private let clientCursorCallback: @convention(c) (UnsafeMutableRawPointer?, Int32, Int32, Int32, Int64) -> Void = { userData, kind, a, b, c in
    guard let userData, let event = inputEventFrom(kind: kind, a: a, b: b, c: c) else { return }
    let context = Unmanaged<ClientConnectContext>.fromOpaque(userData).takeUnretainedValue()
    context.onCursor(event)
}

private let clientCursorBitmapCallback: @convention(c) (
    UnsafeMutableRawPointer?, UInt64, Int16, Int16, UInt16, UInt16, UnsafePointer<UInt8>?, UInt
) -> Void = { userData, hash, hotspotX, hotspotY, width, height, bytes, len in
    guard let userData, let bytes, len > 0, width > 0, height > 0 else { return }
    let data = Data(bytes: bytes, count: Int(len))
    let context = Unmanaged<ClientConnectContext>.fromOpaque(userData).takeUnretainedValue()
    context.onCursorBitmap(hash, hotspotX, hotspotY, Int(width), Int(height), data)
}

extension RifloClientHandle {
    public func connect(
        to device: DiscoveredDevice,
        onFrame: @escaping (UInt64, UInt8, Bool, UnsafeRawBufferPointer) -> Void,
        onCursor: @escaping (InputEvent) -> Void,
        onCursorBitmap: @escaping (UInt64, Int16, Int16, Int, Int, Data) -> Void = { _, _, _, _, _, _ in },
        onClipboard: @escaping (ClipboardContent) -> Void = { _ in },
        onAudio: @escaping ([Int16]) -> Void = { _ in }
    ) throws -> RifloSession {
        // WAN placeholder: ip 0.0.0.0 — relay/holepunching yoluna delege et.
        // Böylece platform controller'ları tek connect yolu kullanır.
        if device.ip == "0.0.0.0" {
            return try connectRemote(
                peerId: device.peerId,
                onFrame: onFrame, onCursor: onCursor, onCursorBitmap: onCursorBitmap,
                onClipboard: onClipboard, onAudio: onAudio
            )
        }
        let context = ClientConnectContext()
        context.onFrame = onFrame
        context.onCursor = onCursor
        context.onCursorBitmap = onCursorBitmap
        context.onClipboard = onClipboard
        context.onAudio = onAudio
        let opaque = Unmanaged.passRetained(context).toOpaque()

        var session: OpaquePointer?
        let status = device.ip.withCString { ipC in
            device.peerId.withCString { peerC in
                riflo_client_connect(
                    handle, ipC, device.port, peerC,
                    clientFrameCallback, opaque,
                    clientCursorCallback, opaque,
                    clientClipboardCallback, opaque,
                    clientAudioCallback, opaque,
                    &session
                )
            }
        }
        if status != 0 {
            Unmanaged<ClientConnectContext>.fromOpaque(opaque).release()
            throw RifloError(status: status)
        }
        let rifloSession = RifloSession(handle: session, context: opaque)
        rifloSession.enableCursorBitmap()
        // CAP_HEVC_DECODE(1) | CAP_CLIENT(128) = 129
        // CAP_HEVC_DECODE(1) | CAP_H264_DECODE(16) | CAP_CLIENT(128) | CAP_CURSOR_CACHE(256)
        // | CAP_OPUS_AUDIO(512) | CAP_CLIPBOARD(1024) | CAP_FILE_TRANSFER(2048) = 3937
        // VideoToolbox her iki codec'i de decode eder; eksik bit ilanı host'un codec
        // negotiation'ını bozuyordu (H264 fallback kararı verilemezdi)
        try? rifloSession.announceCapabilities(3937, maxFps: 120, maxWidth: 2560, maxHeight: 1440)
        return rifloSession
    }

    /// WAN bağlantısı — yalnızca peer ID ile; iroh relay+holepunching NodeId'ye ulaşır.
    /// LAN-only modunda relay kapalı olduğundan başarısız olur. Aynı ağda discovery
    /// zaten daha iyi yol; bu uzaktaki cihazlar içindir.
    public func connectRemote(
        peerId: String,
        onFrame: @escaping (UInt64, UInt8, Bool, UnsafeRawBufferPointer) -> Void,
        onCursor: @escaping (InputEvent) -> Void,
        onCursorBitmap: @escaping (UInt64, Int16, Int16, Int, Int, Data) -> Void = { _, _, _, _, _, _ in },
        onClipboard: @escaping (ClipboardContent) -> Void = { _ in },
        onAudio: @escaping ([Int16]) -> Void = { _ in }
    ) throws -> RifloSession {
        let context = ClientConnectContext()
        context.onFrame = onFrame
        context.onCursor = onCursor
        context.onCursorBitmap = onCursorBitmap
        context.onClipboard = onClipboard
        context.onAudio = onAudio
        let opaque = Unmanaged.passRetained(context).toOpaque()

        var session: OpaquePointer?
        let status = peerId.withCString { peerC in
            riflo_client_connect_remote(
                handle, peerC,
                clientFrameCallback, opaque,
                clientCursorCallback, opaque,
                clientClipboardCallback, opaque,
                clientAudioCallback, opaque,
                &session
            )
        }
        if status != 0 {
            Unmanaged<ClientConnectContext>.fromOpaque(opaque).release()
            throw RifloError(status: status)
        }
        let rifloSession = RifloSession(handle: session, context: opaque)
        rifloSession.enableCursorBitmap()
        try? rifloSession.announceCapabilities(3937, maxFps: 60, maxWidth: 2560, maxHeight: 1440)
        return rifloSession
    }
}


final class FileTransferContext {
    var onOffer: (RifloSession.IncomingFileOffer) -> Void = { _ in }
    var onChat: ((String) -> Void)?
    var onRecvProgress: (UInt32, UInt64, UInt64, Int32) -> Void = { _, _, _, _ in }
    /// Eşzamanlı aktarımlar için işlem başına context kaydı. user_data paylaşılan
    /// tekil context olsaydı ikinci gönderme birincinin callback'lerini eziyordu;
    /// FFI her çağrının user_data'sını ayrı taşıdığı için işlem nesnesi doğrudan
    /// oraya konur — kayıt yalnızca nesneyi canlı tutar (done'da düşer, oturum
    /// kapanırsa context ile birlikte yok olur; CallbackGate kapanış sonrası
    /// hiçbir callback'in bu pointer'lara dokunmayacağını garanti eder).
    private let operationsLock = NSLock()
    private var operations: [ObjectIdentifier: AnyObject] = [:]

    func retainOperation(_ operation: AnyObject) {
        operationsLock.lock()
        operations[ObjectIdentifier(operation)] = operation
        operationsLock.unlock()
    }

    func releaseOperation(_ operation: AnyObject) {
        operationsLock.lock()
        operations.removeValue(forKey: ObjectIdentifier(operation))
        operationsLock.unlock()
    }
}

/// Gönderme aktarımının işlem başına callback'leri — eşzamanlı göndermeler
/// birbirinin ilerlemesini ezmez.
final class SendTransferContext {
    let onProgress: (UInt64, UInt64) -> Void
    let onDone: (Int32) -> Void
    weak var owner: FileTransferContext?

    init(onProgress: @escaping (UInt64, UInt64) -> Void, onDone: @escaping (Int32) -> Void) {
        self.onProgress = onProgress
        self.onDone = onDone
    }

    func finish(status: Int32) {
        onDone(status)
        owner?.releaseOperation(self)
    }
}

/// Klasör listeleme / pull isteği — ikisi aynı C callback çiftini paylaşır;
/// işlem başına context sayesinde eşzamanlı istekler karışmaz.
final class DirOperationContext {
    var onEntry: ((String, UInt8, UInt64) -> Void)?
    var onDone: (Int32) -> Void = { _ in }
    weak var owner: FileTransferContext?

    func finish(status: Int32) {
        onDone(status)
        owner?.releaseOperation(self)
    }
}

private let chatCCallback: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Void = { userData, text in
    guard let userData, let text else { return }
    let context = Unmanaged<FileTransferContext>.fromOpaque(userData).takeUnretainedValue()
    let message = String(cString: text)
    context.onChat?(message)
}

private let fileOfferCCallback: @convention(c) (UnsafeMutableRawPointer?, UInt32, UnsafePointer<CChar>?, UInt64) -> Void = { userData, transferId, name, size in
    guard let userData else { return }
    let context = Unmanaged<FileTransferContext>.fromOpaque(userData).takeUnretainedValue()
    let nameString = name.map { String(cString: $0) } ?? "dosya"
    context.onOffer(RifloSession.IncomingFileOffer(transferId: transferId, name: nameString, size: size))
}

private let fileProgressCCallback: @convention(c) (UnsafeMutableRawPointer?, UInt64, UInt64) -> Void = { userData, done, total in
    guard let userData else { return }
    let operation = Unmanaged<SendTransferContext>.fromOpaque(userData).takeUnretainedValue()
    operation.onProgress(done, total)
}

private let recvProgressCCallback: @convention(c) (UnsafeMutableRawPointer?, UInt32, UInt64, UInt64, Int32) -> Void = { userData, transferId, done, total, status in
    guard let userData else { return }
    let context = Unmanaged<FileTransferContext>.fromOpaque(userData).takeUnretainedValue()
    context.onRecvProgress(transferId, done, total, status)
}

private let fileDoneCCallback: @convention(c) (UnsafeMutableRawPointer?, Int32) -> Void = { userData, status in
    guard let userData else { return }
    let operation = Unmanaged<SendTransferContext>.fromOpaque(userData).takeUnretainedValue()
    operation.finish(status: status)
}

private let dirEntryCCallback: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, UInt8, UInt64) -> Void = { userData, name, flag, size in
    guard let userData, let name else { return }
    let operation = Unmanaged<DirOperationContext>.fromOpaque(userData).takeUnretainedValue()
    operation.onEntry?(String(cString: name), flag, size)
}

private let dirDoneCCallback: @convention(c) (UnsafeMutableRawPointer?, Int32) -> Void = { userData, status in
    guard let userData else { return }
    let operation = Unmanaged<DirOperationContext>.fromOpaque(userData).takeUnretainedValue()
    operation.finish(status: status)
}
