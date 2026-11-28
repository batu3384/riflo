// ignore_for_file: prefer_initializing_formals — cross-library
// constructor injection; private named param cagiran tarafta erisilemez.

import 'dart:async';

import 'package:flutter/services.dart';

/// Metin panosu senkronu — apple ClipboardSync parity'si (iki yon, echo yok):
///
/// - Yerel pano 500ms'de bir okunur; degistiyse host'a gonderilir.
/// - Uzaktan gelen metin yerel panoya yazilir ve echo bastirilir: hemen
///   ardindan yapilan okuma gonderimi tetiklemez (host tarafi da ayni sekilde
///   bastirir — zincirleme ping-pong olusmaz).
/// - PNG v1 kapsam disi (protokol hazir, Flutter cross-platform image pano
///   API'si sinirli).
///
/// Test edilebilirlik: pano erisimi enjekte edilir (production'da Flutter
/// Clipboard API'si, testte sahte).
class ClipboardSyncController {
  ClipboardSyncController({
    required Future<void> Function(String text) send,
    Future<String?> Function()? readLocal,
    Future<void> Function(String text)? writeLocal,
    Duration pollInterval = const Duration(milliseconds: 500),
  }) : _send = send,
       _readLocal = readLocal ?? _platformRead,
       _writeLocal = writeLocal ?? _platformWrite,
       _pollInterval = pollInterval;

  final Future<void> Function(String text) _send;
  final Future<String?> Function() _readLocal;
  final Future<void> Function(String text) _writeLocal;
  final Duration _pollInterval;

  Timer? _timer;
  String? _lastSentText;
  String? _lastAppliedRemote;
  bool _applyingRemote = false;

  static Future<String?> _platformRead() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    return data?.text;
  }

  static Future<void> _platformWrite(String text) =>
      Clipboard.setData(ClipboardData(text: text));

  bool get isRunning => _timer != null;

  void start() {
    if (_timer != null) return;
    _timer = Timer.periodic(_pollInterval, (_) => unawaited(_poll()));
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// testlerde polling'i elle surmek icin
  Future<void> pollNow() => _poll();

  Future<void> _poll() async {
    if (_applyingRemote) return;
    final text = await _safeRead();
    if (text == null || text.isEmpty) return;
    if (text == _lastSentText) return;
    // uzaktan uygulanan icerik geri yankilanmaz
    if (text == _lastAppliedRemote) return;
    _lastSentText = text;
    try {
      await _send(text);
    } catch (_) {
      // pano hatasi sessiz — oturum koptuyse video/chat katmani yuzeyler;
      // sonraki poll ayni metni tekrar denemez (_lastSentText yazildi)
    }
  }

  Future<String?> _safeRead() async {
    try {
      return await _readLocal();
    } catch (_) {
      return null;
    }
  }

  /// Uzaktan gelen pano metni — yerel panoya yazilir, echo bastirilir.
  Future<void> applyRemoteText(String text) async {
    _lastAppliedRemote = text;
    _applyingRemote = true;
    try {
      await _writeLocal(text);
    } catch (_) {
      // pano yazimi bazi masaustu ortamlarinda fail edebilir — sessiz
    } finally {
      _applyingRemote = false;
    }
    // ayni metin zaten gonderilmis olarak da isaretlenir: poll hem echo'yu
    // hem de eski _lastSentText uzerinden gereksiz tekrari engeller
    _lastSentText = text;
  }

  /// Oturum kapanisi — durum sifirlanir ki yeni oturum temiz baslasin.
  void reset() {
    stop();
    _lastSentText = null;
    _lastAppliedRemote = null;
  }
}
