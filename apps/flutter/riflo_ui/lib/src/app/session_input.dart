// ignore_for_file: prefer_initializing_formals — cross-library
// constructor injection; private named param cagiran tarafta erisilemez.

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/session_bridge.dart';
import 'video/video_geometry.dart';

/// Uzak masaustu input katmani — webui'nin oldugu bug siniflarinin hicbirini
/// tekrarlamaz:
///
/// 1. NORMALIZE 0..65535: protokol piksel degil normalize koordinat ister ve
///    normalizasyon AKTIF MONITORUN rect'ine goredir. Aktif monitorun goruntusu
///    videonun kendisi oldugundan, normalizasyon letterbox-aware video icerik
///    rect'i uzerinden yapilir — render ve input production'da ayni
///    [VideoViewportController.transform] kaynagini paylasir.
/// 2. Piksel gondermek YASAK: webui'nin imleci sol üst köşeye sabitleyen bug'i.
/// 3. Hareketler aninda gonderilir — webui'nin 200ms batching'i hissedilir
///    gecikmeydi. Burada hic bekleme yok; tek birlestirme rust drain tarafinda
///    ve yalnizca backpressure birikmis bayat hareketler arasinda (gecikmeyi
///    AZALTIR, arttirmaz).
/// 4. Sıralama: tik/tus/hareket zinciri bozulmaz — dart Future zinciri +
///    rust FIFO kanali uctan uca sirayi garantiler.

/// Protokol normalize ust siniri.
const int kNormalizedMax = 65535;

/// Letterbox-aware normalize esleme. Apple client `sendPosition` parity'si;
/// tek fark Flutter koordinati zaten ust-sol orijinli — Y flip YOK (macOS
/// AppKit bottom-up oldugu icin apple'da vardi).
///
/// Letterbox cubuklarindaki noktalar kenara CLAMP edilir (apple davranisi;
/// surukleme kenarda devam eder). Video/surface boyutu yoksa null — input
/// uretilmez.
(int, int)? normalizeToWire({
  required Offset local,
  required double videoWidth,
  required double videoHeight,
  required double surfaceWidth,
  required double surfaceHeight,
}) {
  final fit = fitContain(
    videoWidth: videoWidth,
    videoHeight: videoHeight,
    surfaceWidth: surfaceWidth,
    surfaceHeight: surfaceHeight,
  );
  final transform = ViewportTransform(
    videoWidth: videoWidth,
    videoHeight: videoHeight,
    videoRect: fit,
  );
  // Legacy API her zaman drag-edge clamp'lidir; widget katmaninin hover/
  // drag ayrimi canonical viewport kullanan SessionInputController'dadir.
  final unit = transform.surfaceToUnit(local, clampToEdges: true);
  if (unit == null) return null;
  return (
    (unit.dx * kNormalizedMax).round(),
    (unit.dy * kNormalizedMax).round(),
  );
}

// --- fare dugme takibi ---

/// Flutter buttons bitmask -> protokol dugme indexi.
/// Protokol sirasi: 0=sol 1=sag 2=orta 3=X1(geri) 4=X2(ileri).
int? protocolButtonForBit(int bit) => switch (bit) {
  kPrimaryMouseButton => 0,
  kSecondaryMouseButton => 1,
  kMiddleMouseButton => 2,
  kBackMouseButton => 3,
  kForwardMouseButton => 4,
  _ => null,
};

/// Basili dugme bitmask'ini takip edip down/up olaylarini diff'leyerek cikarir.
///
/// Neden diff: PointerUpEvent.buttons basili-KALAN dugmeleri tasir, birakilanin
/// hangisi oldugu ancak onceki durumla kiyaslayinca belli olur. Spike'in
/// `buttons == kSecondaryMouseButton` kontrolu up sirasinda asla sag dugmeyi
/// secemiyordu (up'ta bit coktan dusmus) — sag tik birakma hic gitmiyordu.
class MouseButtonTracker {
  int _pressed = 0;

  /// test/gozlem amacli: su an basili bilinen bitmask
  int get pressedBitmask => _pressed;

  /// PointerDownEvent: yeni basilan bitler -> down olaylari.
  List<InputButton> buttonsDown(int buttons) {
    final fresh = buttons & ~_pressed;
    _pressed = buttons;
    return [
      for (final bit in _bits)
        if (fresh & bit != 0)
          if (protocolButtonForBit(bit) case final button?)
            InputButton(button, true),
    ];
  }

  /// PointerUpEvent: birakilan bitler -> up olaylari.
  List<InputButton> buttonsUp(int buttons) {
    final released = _pressed & ~buttons;
    _pressed = buttons;
    return [
      for (final bit in _bits)
        if (released & bit != 0)
          if (protocolButtonForBit(bit) case final button?)
            InputButton(button, false),
    ];
  }

  static const _bits = [
    kPrimaryMouseButton,
    kSecondaryMouseButton,
    kMiddleMouseButton,
    kBackMouseButton,
    kForwardMouseButton,
  ];

  /// Oturum/fokus kaybinda basili kalan dugmelerin up olaylari — host'ta
  /// dugme basili kalmamali.
  List<InputButton> releaseAll() {
    final released = _pressed;
    _pressed = 0;
    return [
      for (final bit in _bits)
        if (released & bit != 0)
          if (protocolButtonForBit(bit) case final button?)
            InputButton(button, false),
    ];
  }
}

// --- scroll ---

/// Trackpad pan deltasini protokol birimine ceviren katsayi.
/// Protokol: 1 birim = satirin 1/10'u ≈ 1pt; trackpad delta zaten logical
/// pixel ≈ point — birebir.
const double kScrollPreciseScale = 1.0;

/// Mouse tekerlegi logical pixel -> protokol birimi kalibrasyonu.
/// Hedef: bir notch ≈ 3 satir = 30 birim (native davranis). Flutter desktop'ta
/// bir notch tipik ~100 logical pixel delta uretir; 0.3 katsayisi bunu native
/// davranisa kalibre eder. Kesin olcum cihaz dogrulamasi bekliyor — tek sabit
/// noktasinda toplu ki ayarlama tek satirlik degisiklik olsun.
const double kScrollWheelScale = 0.3;

/// Kesirli scroll biriktirici — trackpad'in 1 birimden kucuk delta'lari
/// yuvarlamayla kaybolmasin diye kalan saklanir (apple scrollRemainder parity).
/// Isaret: wire'da pozitif dy = yukari kaydirma; Flutter delta'si pozitif dy =
/// asagi — bu yuzden isaretlar TERSLENIR (webui `-e.deltaY` ile ayni yon).
class ScrollAccumulator {
  double _remainderX = 0;
  double _remainderY = 0;

  /// dx/dy: Flutter scroll delta (logical pixel, pozitif = asagi/saga).
  /// Donen liste bos olabilir — birikim esigi asilmadi.
  List<InputScroll> accumulate(double dx, double dy, {required bool precise}) {
    final scale = precise ? kScrollPreciseScale : kScrollWheelScale;
    _remainderX += -dx * scale;
    _remainderY += -dy * scale;
    final outX = _remainderX.truncate();
    final outY = _remainderY.truncate();
    if (outX == 0 && outY == 0) return const [];
    _remainderX -= outX;
    _remainderY -= outY;
    return [InputScroll(outX, outY)];
  }

  void reset() {
    _remainderX = 0;
    _remainderY = 0;
  }
}

// --- klavye ---

/// riflo_protocol UNICODE_KEY_FLAG — karakterin kendisini tasiyan metin tusu.
/// Host duzenden bagimsiz karakteri basar (Turkce i/s/g, @ { } gibi duzene gore
/// farkli yerdeki semboller).
const int kUnicodeKeyFlag = 0x80000000;

/// USB HID keyboard usage page isareti — Flutter physical key ust bitleri.
const int _hidKeyboardPage = 0x07;

/// Flutter physicalKey.usbHidUsage'dan HID kullanim id'si — yalniz keyboard
/// usage page (0x07) tasinir; medya/tuketici page tuslari (volume vs.) host
/// HID tablolarinda olmadigindan dusurulur.
int? hidUsageOf(PhysicalKeyboardKey key) {
  final raw = key.usbHidUsage;
  if ((raw >> 16) != _hidKeyboardPage) return null;
  final usage = raw & 0xFFFF;
  return usage == 0 ? null : usage;
}

/// Yazdirilabilir ve duzen-bagimsiz gonderilmesi gereken karakter mi?
/// Apple KeyText.unicodeUsage parity'si: tek skaler, kontrol degil, private-use
/// degil, space/enter/tab degil (onlar evrensel HID konumludur).
int? unicodeUsageFor(String char) {
  if (char.isEmpty || char.length != 1) return null;
  if (char == ' ' || char == '\n' || char == '\r' || char == '\t') return null;
  final runes = char.runes.toList();
  if (runes.length != 1) return null;
  final scalar = runes.first;
  if (scalar < 0x20 || scalar == 0x7F) return null;
  if (scalar >= 0xF700 && scalar <= 0xF8FF) return null;
  return kUnicodeKeyFlag | scalar;
}

/// HID modifier usage araligi: 0xE0..0xE7 (ctrl/shift/alt/meta sol+sag).
bool _isModifierUsage(int usage) => usage >= 0xE0 && usage <= 0xE7;

/// Klavye olay eslemesi — apple RemoteInputView parity'si:
///
/// - Kisayol degilse yazilan karakter UNICODE gider: iki tarafin klavye duzeni
///   farkli olsa da ayni karakter cikar.
/// - Kisayolsa (ctrl/meta) HID konumu gider — cmd+space gibi sistem kisayollari
///   konumsal olmalidir.
/// - Windows AltGr tuzagi: AltGr fiziksel olarak ctrl+alt uretir; ctrl+alt
///   birlikteyken unicode yolu KAPANMAZ yoksa Turkce/Avrupa duzenlerinde @ { }
///   yazilamaz. ctrl tek basina gercek kisayoldur.
/// - HID tekrarlari dusurulur — uzak sistem kendi tekrarini uretir; unicode
///   tekrarlari apple parity ile yeniden gonderilir (karakter tekrari beklenen
///   davranis).
/// - Fokus kaybinda/oturum sonunda basili her sey birakilir — host'ta "shift
///   basili" kalmamali.
class KeyboardMapper {
  final Set<int> _textKeys = {};
  final Set<int> _heldHid = {};
  bool _ctrlDown = false;
  bool _metaDown = false;
  bool _altDown = false;

  /// test/gozlem: basili bilinen HID tuslar
  Set<int> get heldHidUsages => Set.unmodifiable(_heldHid);

  void _trackModifier(int usage, bool down) {
    switch (usage) {
      case 0xE0:
      case 0xE4:
        _ctrlDown = down;
      case 0xE3:
      case 0xE7:
        _metaDown = down;
      case 0xE2:
      case 0xE6:
        _altDown = down;
    }
  }

  bool get _shortcutChord => _metaDown || (_ctrlDown && !_altDown);

  /// KeyDownEvent/KeyRepeatEvent icin gonderilecek olaylar.
  ///
  /// [character] KeyEvent.character — dead-key kompozisyonu icermeyebilir
  /// (bilinen sinir: bazi platformlarda olu tus birlesimi base karakteri
  /// uretir; apple'in NSEvent karakter kompozisyonu kadar zengin degil).
  List<SessionInputEvent> keyDown({
    required int hidUsage,
    required String? character,
    required bool isRepeat,
  }) {
    final isModifier = _isModifierUsage(hidUsage);
    if (!isRepeat) {
      if (isModifier) _trackModifier(hidUsage, true);
    }
    // unicode metin yolu — kisayol degilse ve karakter yazdirilabilirse
    if (!_shortcutChord && character != null && character.isNotEmpty) {
      final usages = [
        for (final rune in character.runes)
          unicodeUsageFor(String.fromCharCode(rune)),
      ];
      if (usages.isNotEmpty && usages.every((u) => u != null)) {
        _textKeys.add(hidUsage);
        _heldHid.remove(hidUsage);
        return [
          for (final usage in usages) ...[
            InputKey(usage!, true),
            InputKey(usage, false),
          ],
        ];
      }
    }
    // HID yolu — modifier'lar, fonksiyon/ok tuslari, space/enter/tab,
    // kisayol kombinasyonlari
    if (isRepeat) return const [];
    _heldHid.add(hidUsage);
    return [InputKey(hidUsage, true)];
  }

  /// KeyUpEvent icin gonderilecek olaylar — unicode giden tusun up'i yutulur
  /// (down+up cifti zaten aninda gonderildi).
  List<SessionInputEvent> keyUp({required int hidUsage}) {
    if (_isModifierUsage(hidUsage)) _trackModifier(hidUsage, false);
    if (_textKeys.remove(hidUsage)) return const [];
    if (!_heldHid.remove(hidUsage)) return const [];
    return [InputKey(hidUsage, false)];
  }

  /// Fokus kaybi/oturum kapanisi — basili her HID tusu birakilir.
  List<SessionInputEvent> releaseAll() {
    final events = [for (final usage in _heldHid) InputKey(usage, false)];
    _heldHid.clear();
    _textKeys.clear();
    _ctrlDown = false;
    _metaDown = false;
    _altDown = false;
    return events;
  }
}

// --- ust duzey controller ---

/// Widget katmaninin tek input noktasi. Pointer/key eventlerini wire olaylarina
/// cevirir ve sirali gonderim zincirine basar.
///
/// Sıralama sozlesmesi: her batch onceki gonderimin Future'ina zincirlenir —
/// FRB cagrilari havuzda paralel yuruse bile zincir sayesinde siradan cikmaz
/// (apple inputQueue serial parity'si). Zincir hata yutmaz ama hata zinciri
/// kirmaz: input hatasi olusan oturum zaten kopmus demektir, video katmani
/// durumu yuzeye tasir.
class SessionInputController {
  SessionInputController({
    required Future<void> Function(List<SessionInputEvent>) send,
  }) : _send = send;

  final Future<void> Function(List<SessionInputEvent>) _send;
  final MouseButtonTracker buttons = MouseButtonTracker();
  final ScrollAccumulator scroll = ScrollAccumulator();
  final KeyboardMapper keyboard = KeyboardMapper();

  double videoWidth = 0;
  double videoHeight = 0;
  double surfaceWidth = 0;
  double surfaceHeight = 0;

  /// Canonical session viewport'i. Bagliysa normalize mapping her event'te
  /// bu controller'in guncel transform'undan okunur — zoom/pan/mode degisimi
  /// input ile render arasinda drift uretemez. Null ise eski contain-fit
  /// alanlari kullanilir (birim testler ve gecis donemi geriye uyumlulugu).
  VideoViewportController? viewport;

  /// true iken hicbir input uretilmez (izleme modu / oturum hazir degil).
  bool inputEnabled = true;

  Future<void> _chain = Future<void>.value();
  int _enqueuedBatches = 0;

  /// test/gozlem: kac batch zincirlendi
  int get enqueuedBatches => _enqueuedBatches;

  void _enqueue(List<SessionInputEvent> events) {
    if (!inputEnabled || events.isEmpty) return;
    _enqueuedBatches++;
    _chain = _chain.then((_) async {
      try {
        await _send(events);
      } catch (_) {
        // input hatasi oturum kopmasinin belirtisidir — zincir kirilmadan
        // yutulur; baglanti durumu video/chat katmaninda yuzeylenir
      }
    });
  }

  /// Testlerde siralama zincirinin bosalmasini beklemek icin.
  Future<void> flush() => _chain;

  (int, int)? _normalized(Offset local) {
    final activeViewport = viewport;
    if (activeViewport != null) {
      // Hover/video disi null kalir; basili dugumle devam eden surukleme ise
      // pointer-capture parity'siyle en yakin kenara clamp'lenir.
      final unit = activeViewport.transform.surfaceToUnit(
        local,
        clampToEdges: buttons.pressedBitmask != 0,
      );
      if (unit == null) return null;
      return (
        (unit.dx * kNormalizedMax).round(),
        (unit.dy * kNormalizedMax).round(),
      );
    }
    return normalizeToWire(
      local: local,
      videoWidth: videoWidth,
      videoHeight: videoHeight,
      surfaceWidth: surfaceWidth,
      surfaceHeight: surfaceHeight,
    );
  }

  void _sendMove(Offset local) {
    final point = _normalized(local);
    if (point == null) return;
    _enqueue([InputMove(point.$1, point.$2)]);
  }

  /// Listener onPointerHover/onPointerMove — hareket aninda gonderilir.
  void pointerMove(Offset local) => _sendMove(local);

  /// PointerDownEvent: once konum sonra dugme — tik imlecin o anki yerine
  /// degil bu noktaya dusmelidir (apple mouseDown parity'si).
  void pointerDown(PointerDownEvent event) {
    // Letterbox'ta BASLAYAN tik tamamen yutulur. Aksi halde Listener artik tum
    // surface'i kapladigi icin bar'daki down onceki imlec konumuna dugme
    // sizintisi uretir; eski davranis listener'in yalniz fit rect'te olmasiydi.
    // Aktif baska dugme varken _normalized drag-edge clamp'i zaten gecerli
    // konum uretir, boylece cok-dugmeli surukleme kesilmez.
    final point = _normalized(event.localPosition);
    if (point == null) return;
    final down = buttons.buttonsDown(event.buttons);
    _enqueue([InputMove(point.$1, point.$2), ...down]);
  }

  void pointerUp(PointerUpEvent event) {
    final point = _normalized(event.localPosition);
    final up = buttons.buttonsUp(event.buttons);
    if (point == null && up.isEmpty) return;
    _enqueue([if (point != null) InputMove(point.$1, point.$2), ...up]);
  }

  /// Scroll — Listener onPointerSignal PointerScrollEvent. macOS desktop'ta
  /// trackpad pan de scroll event'i olarak gelir; `precise` event.kind'in
  /// trackpad olmasina baglanir (wheel kalibrasyonu ayri katsayidadir).
  void pointerScroll(Offset delta, {bool precise = false}) {
    _enqueue(scroll.accumulate(delta.dx, delta.dy, precise: precise));
  }

  /// Trackpad pan — Listener onPointerPanZoomUpdate panDelta.
  void trackpadPan(Offset delta) {
    _enqueue(scroll.accumulate(delta.dx, delta.dy, precise: true));
  }

  /// Focus/KeyboardListener onKeyEvent — tukenirse handled.
  KeyEventResult keyEvent(KeyEvent event) {
    final usage = hidUsageOf(event.physicalKey);
    if (usage == null) return KeyEventResult.ignored;
    final events = switch (event) {
      KeyDownEvent() => keyboard.keyDown(
        hidUsage: usage,
        character: event.character,
        isRepeat: false,
      ),
      KeyRepeatEvent() => keyboard.keyDown(
        hidUsage: usage,
        character: event.character,
        isRepeat: true,
      ),
      KeyUpEvent() => keyboard.keyUp(hidUsage: usage),
      _ => const <SessionInputEvent>[],
    };
    // keyboard-page tuslari hicbir zaman yerel uygulamaya kacmamali — unicode
    // up yutulmasi ve HID tekrar dusurulmesi de handled doner. (usage null
    // olan medya tuslari erken donuste ignored kalir.)
    _enqueue(events);
    return KeyEventResult.handled;
  }

  /// Oturum kapanisi/fokus kaybi — basili tus ve dugme birakilir.
  void releaseAll() {
    _enqueue([...buttons.releaseAll(), ...keyboard.releaseAll()]);
    scroll.reset();
  }
}
