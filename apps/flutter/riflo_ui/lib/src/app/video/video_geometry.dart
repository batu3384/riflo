import 'dart:ui';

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
Offset? surfaceToVideo(Offset point, Rect fitted, double videoWidth,
    double videoHeight) {
  if (fitted.width <= 0 || fitted.height <= 0) return null;
  if (!fitted.contains(point)) return null;
  final scale = fitted.width / videoWidth;
  if (scale <= 0) return null;
  final x = (point.dx - fitted.left) / scale;
  final y = (point.dy - fitted.top) / scale;
  // Kenar yuvarlama: rect icinde ama double yuvarlamasiyla sinir disi
  // cikabilir — clamp etmek input kaybina yol acmaz.
  final cx = x.clamp(0.0, videoWidth - 1);
  final cy = y.clamp(0.0, videoHeight - 1);
  return Offset(cx, cy);
}
