import 'package:flutter/services.dart';

import 'video_stats.dart';

/// Native video decode/texture katmanina erisim soyutlamasi.
///
/// Uretimde [MethodChannelVideoBridge] kullanilir; widget testleri sahte
/// implementasyonla decode/texture olmadan pipeline mantigini dogrulayabilir.
abstract interface class VideoTextureBridge {
  /// Native renderer'i kurar ve flutter texture id'sini dondurur.
  /// Native plugin yoksa (test target'i) hata firlatir — cagiran yakalar.
  Future<int?> initialize();

  /// Tek bir access unit'i decode icin iletir. Donus degeri native tarafin
  /// frame'i kabul ettigi andaki ic queue derinligi — backpressure olcmek
  /// icin kullanilir; native raporlamiyorsa null.
  ///
  /// [reconfigure] true ise native bu keyframe'in parametre setleriyle
  /// decoder session'i yeniden kurar (karar dart tarafinda byte-esitlik
  /// hash'iyle verilir; native esitlik backstop'unu korur).
  Future<int?> sendFrame(
    Uint8List data, {
    required bool keyframe,
    required bool reconfigure,
    required int seq,
  });

  /// Kumulatif decode sayaclari — fps/latency/queue overlay'i besler.
  Future<DecodeCounters?> readCounters();

  /// Oturum kapanisi: decoder session yikilir, son pixel buffer birakilir.
  /// Renderer nesnesi texture kaydini KORUR — yeniden oturumda ayni id
  /// kullanilir; uygulama omru boyunca bir kez unregister edilir.
  Future<void> shutdown();
}

/// `riflo/video` method channel uzerinden native implementasyona baglanir.
/// Kanal protokolu macos/Runner/HevcVideoRenderer.swift ve
/// windows/runner/hevc_decoder zinciriyle ayni olmak zorundadir.
class MethodChannelVideoBridge implements VideoTextureBridge {
  MethodChannelVideoBridge([MethodChannel? channel])
      : _channel = channel ?? const MethodChannel('riflo/video');

  final MethodChannel _channel;

  @override
  Future<int?> initialize() async {
    final result = await _channel.invokeMethod<dynamic>('init');
    if (result is Map) return (result['textureId'] as num?)?.toInt();
    return null;
  }

  @override
  Future<int?> sendFrame(
    Uint8List data, {
    required bool keyframe,
    required bool reconfigure,
    required int seq,
  }) async {
    final result = await _channel.invokeMethod<dynamic>('frame', {
      'data': data,
      'keyframe': keyframe,
      'reconfigure': reconfigure,
      'seq': seq,
    });
    return (result as num?)?.toInt();
  }

  @override
  Future<DecodeCounters?> readCounters() async {
    final result = await _channel.invokeMethod<dynamic>('stats');
    if (result is Map) return DecodeCounters.fromMap(result);
    return null;
  }

  @override
  Future<void> shutdown() async {
    await _channel.invokeMethod<dynamic>('shutdown');
  }
}
