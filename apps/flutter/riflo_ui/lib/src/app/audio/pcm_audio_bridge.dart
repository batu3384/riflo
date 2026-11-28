import 'package:flutter/services.dart';

/// Native ses render katmanina erisim soyutlamasi — video tarafindaki
/// VideoTextureBridge'in ses esdegeri.
///
/// Wire formati sabit: 48kHz stereo interleaved i16 (little-endian byte
/// dizisi olarak tasir; tum hedef platformlar LE). Jitter buffer + opus
/// decode + 20ms pacing riflo-net ClientSession icindedir — bu katmanin
/// tek sorumlulugu donanima zamaninda beslenmek. Native taraf kisa bir
/// halka tampon (60-100ms hedef) tutar; tasirmada en eski frame duser,
/// acikta sessizlik + kisa fade uretilir (click yok).
///
/// Uretimde [MethodChannelAudioBridge] kullanilir; widget testleri sahte
/// implementasyonla pipeline mantigini native olmadan dogrulayabilir.
abstract interface class PcmAudioBridge {
  /// Native render hattini kurar (AudioQueue/WASAPI). Tekrarli cagri
  /// idempotent — zaten kuruluysa no-op. Native plugin yoksa (test
  /// target'i) hata firlatir — cagiran yakalar.
  Future<void> initialize();

  /// Tek playout chunk'i — 20ms stereo frame'in katlari (1920 ornek =
  /// 3840 byte). Bos chunk'lara izin verilmez; keepalive dart tarafinda
  /// elenir. Fire-and-forget tasarlanmistir: native halka tampon taşma
  /// politikasi uygular, dart tarafinda backpressure yoktur.
  Future<void> pushPcm(Uint8List data);

  /// Kumulatif sayaclar — written/played/underrun/dropped. Render
  /// sagligini dogrulamak icin kullanilir; native raporlamiyorsa null.
  Future<AudioCounters?> readCounters();

  /// Oturum kapanisi: render durur, halka tampon temizlenir. Renderer
  /// nesnesi yasamaya devam eder — yeniden init ayni hatti kullanir.
  Future<void> shutdown();
}

/// `riflo/audio` icin kumulatif native sayaclar.
class AudioCounters {
  const AudioCounters({
    required this.framesWritten,
    required this.framesPlayed,
    required this.underruns,
    required this.droppedOverflow,
    required this.ringMs,
  });

  factory AudioCounters.fromMap(Map<dynamic, dynamic> map) => AudioCounters(
    framesWritten: (map['written'] as num?)?.toInt() ?? 0,
    framesPlayed: (map['played'] as num?)?.toInt() ?? 0,
    underruns: (map['underruns'] as num?)?.toInt() ?? 0,
    droppedOverflow: (map['droppedOverflow'] as num?)?.toInt() ?? 0,
    ringMs: (map['ringMs'] as num?)?.toInt() ?? 0,
  );

  final int framesWritten;
  final int framesPlayed;
  final int underruns;
  final int droppedOverflow;

  /// Native halka tamponun anlik derinligi (ms) — jitter birikiminin
  /// dogrudan olcumu.
  final int ringMs;
}

/// `riflo/audio` method channel uzerinden native implementasyona baglanir.
/// Kanal protokolu macos/Runner/PcmAudioPlayer.swift ve windows/runner
/// wasapi_audio_renderer zinciriyle ayni olmak zorundadir:
///   init     -> null (idempotent kurulum)
///   pcm      -> null (data: Uint8List LE i16 interleaved)
///   stats    -> kumulatif sayac map'i
///   shutdown -> null
class MethodChannelAudioBridge implements PcmAudioBridge {
  MethodChannelAudioBridge([MethodChannel? channel])
    : _channel = channel ?? const MethodChannel('riflo/audio');

  final MethodChannel _channel;

  @override
  Future<void> initialize() async {
    await _channel.invokeMethod<dynamic>('init');
  }

  @override
  Future<void> pushPcm(Uint8List data) async {
    await _channel.invokeMethod<dynamic>('pcm', {'data': data});
  }

  @override
  Future<AudioCounters?> readCounters() async {
    final result = await _channel.invokeMethod<dynamic>('stats');
    if (result is Map) return AudioCounters.fromMap(result);
    return null;
  }

  @override
  Future<void> shutdown() async {
    await _channel.invokeMethod<dynamic>('shutdown');
  }
}
