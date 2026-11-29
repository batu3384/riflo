// ignore_for_file: prefer_initializing_formals — cross-library
// constructor injection; private named param cagiran tarafta erisilemez.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'pcm_audio_bridge.dart';

/// Decode edilmis uzak ses akisini (rust playout stream'i) native render
/// hattina baglar. Yasam dongusu oturum sayfasinindaki video zinciriyle
/// simetrik:
///
/// - [start] oturum kurulurken bir kez cagrilir; bridge init + stream
///   subscription kurulur. Tekrarli cagri no-op (reconnect'te akis ayni
///   dinleyiciyle devam eder — native halka bosalir, sessizlik cikar,
///   yeni oturumun frameleri gelince ses kendiliginden geri gelir).
/// - [stop] sayfa kapanisinda: subscription iptal + native shutdown.
///
/// Anti-bug sozlesmeleri:
/// - Bos frame'ler (FRB keepalive) native'e iletilmez — sifir-ornekli
///   chunk render hattinda gurultu sayaclarini bozardi.
/// - Stream/kanal hatalari yutulur: ses hicbir zaman video oturumunu
///   kirmamali (macOS webui ses-loopback crash sinifi).
/// - Endianness: tum hedefler little-endian; Int16List bayt gorunumu
///   native tarafta LE i16 olarak okunur (kanal sozlesmesi).
class AudioPlaybackController {
  AudioPlaybackController({
    required PcmAudioBridge bridge,
    required Stream<Int16List> Function() pcmStreamFactory,
  }) : _bridge = bridge,
       _pcmStreamFactory = pcmStreamFactory;

  final PcmAudioBridge _bridge;
  final Stream<Int16List> Function() _pcmStreamFactory;

  StreamSubscription<Int16List>? _sub;
  bool _started = false;
  bool _disposed = false;
  bool _muted = false;
  final ValueNotifier<bool> mutedListenable = ValueNotifier<bool>(false);

  bool get muted => _muted;

  /// Yerel playout mute'u — uzak host'a kontrol mesaji degil, client tarafi
  /// render gate'idir. Stream dinlenmeye devam eder; unmute aninda geri gelir.
  void setMuted(bool muted) {
    if (_muted == muted) return;
    _muted = muted;
    mutedListenable.value = muted;
  }

  void toggleMuted() => setMuted(!_muted);

  // Teshis sayaclari — stats overlay/raporlama icin.
  int framesReceived = 0;
  int framesForwarded = 0;
  int keepaliveSkipped = 0;
  int bridgeErrors = 0;

  bool get isRunning => _started;

  void start() {
    if (_started || _disposed) return;
    _started = true;
    unawaited(
      _bridge.initialize().catchError((_) {
        // Native plugin olmayan target'ta (test) ya da cikis aygiti
        // yoksa ses sessizce devre disi kalir; video akisi etkilenmez.
      }),
    );
    _sub = _pcmStreamFactory().listen(
      _onPcm,
      onError: (Object _) {
        // rust stream'i oturum kopmalarinda hata uretebilir — yeniden
        // baglanma akisi sayfaya aittir; ses katmani tetiklemez.
      },
    );
  }

  void _onPcm(Int16List samples) {
    if (_disposed) return;
    if (samples.isEmpty) {
      keepaliveSkipped++;
      return;
    }
    framesReceived++;
    if (_muted) return;
    // Host-endian bellek gorunumu: tum hedefler LE — native taraf LE i16
    // okur. offsetInBytes bilincli: FRB zero-copy view'larinda offset
    // sifir olsa da dart view semantigi bunu gerektirir.
    final bytes = samples.buffer.asUint8List(
      samples.offsetInBytes,
      samples.lengthInBytes,
    );
    framesForwarded++;
    unawaited(
      _bridge.pushPcm(bytes).catchError((_) {
        bridgeErrors++;
      }),
    );
  }

  Future<AudioCounters?> readCounters() async {
    try {
      return await _bridge.readCounters();
    } catch (_) {
      return null;
    }
  }

  Future<void> stop() async {
    if (!_started) return;
    _started = false;
    await _sub?.cancel();
    _sub = null;
    try {
      await _bridge.shutdown();
    } catch (_) {}
  }

  /// Sayfa yikimi — stop sonrasi yeniden start'a izin vermez.
  Future<void> dispose() async {
    _disposed = true;
    await stop();
    mutedListenable.dispose();
  }
}
