import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';

/// Video/surface geometri donusumleri — saf fonksiyonlar, birim testli.
///
/// macOS session view davranisi: aspect koruyan contain-fit + letterbox.
/// Spike'taki yalnizca-genislik-olcekli matematik yatay letterbox durumunda
/// yanlis offset uretiyordu ve Texture widget videoyu yuzeye esneyerek
/// bozuyordu; render ve input-mapping artik ayni kanonik rect uzerinden
/// calisiyor — iki tarafin ayrı hesap yapmasi drift'in ta kendisiydi.

/// Video'yu [surface] icine aspect koruyarak sigdiran ortaklanmis rect.
///
/// Video veya surface sifir-boyutluysa bos rect doner (cagiran taraf
/// gizlemekten sorumlu — nan uretmek yerine belirgin sentinel).
Rect fitContain({
  required double videoWidth,
  required double videoHeight,
  required double surfaceWidth,
  required double surfaceHeight,
}) {
  if (videoWidth <= 0 || videoHeight <= 0 ||
      surfaceWidth <= 0 || surfaceHeight <= 0) {
    return Rect.zero;
  }
  final scaleW = surfaceWidth / videoWidth;
  final scaleH = surfaceHeight / videoHeight;
  final scale = scaleW < scaleH ? scaleW : scaleH;
  final width = videoWidth * scale;
  final height = videoHeight * scale;
  final left = (surfaceWidth - width) / 2;
  final top = (surfaceHeight - height) / 2;
  return Rect.fromLTWH(left, top, width, height);
}

/// Surface noktasini video piksel koordinatina donusturur.
///
/// [fitted] [fitContain] ciktisi; nokta letterbox cubuklarina (rect disina)
/// duserse ya da sonuc video sinirlarini asarsa null doner — input'un
/// host'a gitmemesi gereken durum budur (macOS client davranisiyla ayni:
/// bar'a tiklama input uretmez).
Offset? surfaceToVideo(
  Offset point,
  Rect fitted,
  double videoWidth,
  double videoHeight,
) {
  final transform = ViewportTransform(
    videoWidth: videoWidth,
    videoHeight: videoHeight,
    videoRect: fitted,
  );
  return transform.surfaceToVideo(point);
}

/// Kanonik viewport donusumu: video koordinat uzayinin surface uzerindeki
/// eksen-hizali rect'i. Renderer bu rect'i texture+cursor katmanina aynen
/// uygular; input ise tersini kullanir. Rect tek basina yeterlidir cunku
/// x/y olcekleri `width/videoWidth` ve `height/videoHeight` olarak tasinir —
/// stretch modundaki non-uniform donusum de boylece tek sozlesmede kalir.
@immutable
class ViewportTransform {
  const ViewportTransform({
    required this.videoWidth,
    required this.videoHeight,
    required this.videoRect,
  });

  final double videoWidth;
  final double videoHeight;
  final Rect videoRect;

  bool get isValid =>
      videoWidth > 0 &&
      videoHeight > 0 &&
      videoRect.width > 0 &&
      videoRect.height > 0;

  double get scaleX => isValid ? videoRect.width / videoWidth : 0;
  double get scaleY => isValid ? videoRect.height / videoHeight : 0;

  /// Video piksel noktasini surface koordinatina tasir.
  Offset videoToSurface(Offset point) {
    return Offset(
      videoRect.left + point.dx * scaleX,
      videoRect.top + point.dy * scaleY,
    );
  }

  /// Normalize 0..1 video noktasini surface koordinatina tasir.
  Offset unitToSurface(Offset unit) {
    return Offset(
      videoRect.left + unit.dx * videoRect.width,
      videoRect.top + unit.dy * videoRect.height,
    );
  }

  /// Surface noktasini normalize 0..1 video koordinatina donusturur.
  ///
  /// Nokta video rect disindaysa default null doner (hover input uretmez).
  /// [clampToEdges] aktif sürüklemede kullanılır: pointer capture kenardan
  /// taşsa bile hareket en yakın video kenarına kilitlenir (apple drag-edge
  /// parity). Non-uniform stretch'te x/y bağımsız normalize edilir.
  Offset? surfaceToUnit(Offset point, {bool clampToEdges = false}) {
    if (!isValid) return null;
    var x = point.dx;
    var y = point.dy;
    if (!videoRect.contains(point)) {
      if (!clampToEdges) return null;
      x = x.clamp(videoRect.left, videoRect.right).toDouble();
      y = y.clamp(videoRect.top, videoRect.bottom).toDouble();
    }
    return Offset(
      ((x - videoRect.left) / videoRect.width).clamp(0.0, 1.0).toDouble(),
      ((y - videoRect.top) / videoRect.height).clamp(0.0, 1.0).toDouble(),
    );
  }

  /// Surface noktasini video piksel koordinatina donusturur.
  Offset? surfaceToVideo(Offset point, {bool clampToEdges = false}) {
    final unit = surfaceToUnit(point, clampToEdges: clampToEdges);
    if (unit == null) return null;
    return Offset(
      (unit.dx * videoWidth).clamp(0.0, videoWidth - 1).toDouble(),
      (unit.dy * videoHeight).clamp(0.0, videoHeight - 1).toDouble(),
    );
  }
}

/// Viewport sunum modu. [fit] aspect koruyan varsayilan; [actual] video
/// pikselini 1:1 logical pixel yapar; [stretch] surface'i doldurmak icin
/// aspect'i bilerek bozar. Zoom tum modlarda uniform bir carpandir.
enum VideoViewportMode { fit, actual, stretch }

/// Tek-kaynak viewport durumu.
///
/// Render, input mapping ve cursor overlay bu controller'in urettigi ayni
/// [ViewportTransform]'i paylasir. Controller geometry/video bilgisini pasif
/// olarak gunceller (LayoutBuilder zaten rebuild icindedir); kullanici
/// aksiyonlari (mode/zoom/pan) notify eder.
class VideoViewportController extends ChangeNotifier {
  static const double minZoom = 0.25;
  static const double maxZoom = 8.0;

  Size _videoSize = Size.zero;
  Size _surfaceSize = Size.zero;
  VideoViewportMode _mode = VideoViewportMode.fit;
  double _zoom = 1.0;
  Offset _pan = Offset.zero;
  Rect _videoRect = Rect.zero;

  VideoViewportMode get mode => _mode;
  double get zoom => _zoom;
  Offset get pan => _pan;
  Size get videoSize => _videoSize;
  Size get surfaceSize => _surfaceSize;

  /// Icerik herhangi bir eksende surface'i asiyorsa pan anlamlidir. Fit
  /// letterbox'ta middle-click uzak host'a gitmeye devam eder; pan jesti
  /// yalnizca gercekten kaydirilabilir viewport'ta yakalanir.
  bool get canPan =>
      _videoRect.width > _surfaceSize.width + 0.001 ||
      _videoRect.height > _surfaceSize.height + 0.001;

  ViewportTransform get transform => ViewportTransform(
    videoWidth: _videoSize.width,
    videoHeight: _videoSize.height,
    videoRect: _videoRect,
  );

  /// Layout rebuild'i sirasinda cagrilir. Geometry degisimi ayrica notify
  /// etmez; cagiran zaten yeni frame'i insa ediyordur.
  void updateGeometry({required Size videoSize, required Size surfaceSize}) {
    if (videoSize == _videoSize && surfaceSize == _surfaceSize) return;
    _videoSize = videoSize;
    _surfaceSize = surfaceSize;
    _pan = _clampPan(_pan);
    _recomputeRect();
  }

  /// Mod secimi her zaman o modun kanonik baslangicina doner: zoom 1,
  /// pan merkez. Boylece "Fit" butonu zoom/pan'dan sonra da guvenilir reset
  /// aksiyonudur.
  void setMode(VideoViewportMode mode) {
    final changed = mode != _mode || _zoom != 1.0 || _pan != Offset.zero;
    _mode = mode;
    _zoom = 1.0;
    _pan = Offset.zero;
    _recomputeRect();
    if (changed) notifyListeners();
  }

  /// [factor] kadar surekli zoom; [focalPoint] surface koordinatinda sabit
  /// kalir. Kenar clamp'i video view'i tamamen disari kaydirmayi engeller.
  void zoomAt(double factor, Offset focalPoint) {
    if (!_hasGeometry || !factor.isFinite || factor <= 0) return;
    final nextZoom = (_zoom * factor).clamp(minZoom, maxZoom).toDouble();
    if ((nextZoom - _zoom).abs() < 0.000001) return;

    final ratio = nextZoom / _zoom;
    final desiredLeft =
        focalPoint.dx - (focalPoint.dx - _videoRect.left) * ratio;
    final desiredTop = focalPoint.dy - (focalPoint.dy - _videoRect.top) * ratio;

    _zoom = nextZoom;
    final content = _contentSize();
    final baseLeft = (_surfaceSize.width - content.width) / 2;
    final baseTop = (_surfaceSize.height - content.height) / 2;
    _pan = _clampPan(Offset(desiredLeft - baseLeft, desiredTop - baseTop));
    _recomputeRect();
    notifyListeners();
  }

  /// Surface delta kadar pan. Video surface'den kucuk eksenlerde pan merkeze
  /// kilitlenir; buyuk eksenlerde bos siyah alan acilmayacak sinirda durur.
  void panBy(Offset delta) {
    if (!_hasGeometry || delta == Offset.zero) return;
    final next = _clampPan(_pan + delta);
    if (next == _pan) return;
    _pan = next;
    _recomputeRect();
    notifyListeners();
  }

  bool get _hasGeometry =>
      _videoSize.width > 0 &&
      _videoSize.height > 0 &&
      _surfaceSize.width > 0 &&
      _surfaceSize.height > 0;

  Size _contentSize() {
    if (!_hasGeometry) return Size.zero;
    final base = _baseScale();
    return Size(
      _videoSize.width * base.dx * _zoom,
      _videoSize.height * base.dy * _zoom,
    );
  }

  Offset _baseScale() {
    if (!_hasGeometry) return Offset.zero;
    switch (_mode) {
      case VideoViewportMode.fit:
        final scaleX = _surfaceSize.width / _videoSize.width;
        final scaleY = _surfaceSize.height / _videoSize.height;
        final scale = math.min(scaleX, scaleY);
        return Offset(scale, scale);
      case VideoViewportMode.actual:
        return const Offset(1, 1);
      case VideoViewportMode.stretch:
        return Offset(
          _surfaceSize.width / _videoSize.width,
          _surfaceSize.height / _videoSize.height,
        );
    }
  }

  Offset _clampPan(Offset pan) {
    if (!_hasGeometry) return Offset.zero;
    final content = _contentSize();
    return Offset(
      _clampPanAxis(
        pan: pan.dx,
        contentExtent: content.width,
        surfaceExtent: _surfaceSize.width,
      ),
      _clampPanAxis(
        pan: pan.dy,
        contentExtent: content.height,
        surfaceExtent: _surfaceSize.height,
      ),
    );
  }

  static double _clampPanAxis({
    required double pan,
    required double contentExtent,
    required double surfaceExtent,
  }) {
    if (contentExtent <= surfaceExtent) return 0;
    final base = (surfaceExtent - contentExtent) / 2;
    final minOffset = surfaceExtent - contentExtent;
    final desired = base + pan;
    final clamped = desired.clamp(minOffset, 0.0).toDouble();
    return clamped - base;
  }

  void _recomputeRect() {
    final content = _contentSize();
    if (content.width <= 0 || content.height <= 0) {
      _videoRect = Rect.zero;
      return;
    }
    _videoRect = Rect.fromLTWH(
      (_surfaceSize.width - content.width) / 2 + _pan.dx,
      (_surfaceSize.height - content.height) / 2 + _pan.dy,
      content.width,
      content.height,
    );
  }
}

/// Ctrl+wheel/pinch benzeri continuous zoom icin scroll delta carpani.
/// Pozitif wheel delta (asagi) zoom-out, negatif delta zoom-in uretir;
/// 100px'lik klasik notch yaklasik %16 degisime denk gelir.
double zoomFactorForScrollDelta(double deltaY) => math.exp(-deltaY * 0.0015);
