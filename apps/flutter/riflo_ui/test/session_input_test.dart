import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riflo_ui/src/app/session_input.dart';
import 'package:riflo_ui/src/app/video/video_geometry.dart';
import 'package:riflo_ui/src/data/session_bridge.dart';

void main() {
  group('normalizeToWire', () {
    test('tam-fit: merkez ve koseler normalize araliga oturur', () {
      // video 1920x1080, surface ayni aspect'te 960x540 — letterbox yok
      final center = normalizeToWire(
        local: const Offset(480, 270),
        videoWidth: 1920,
        videoHeight: 1080,
        surfaceWidth: 960,
        surfaceHeight: 540,
      );
      expect(center, isNotNull);
      expect(center!.$1, closeTo(32768, 2));
      expect(center.$2, closeTo(32768, 2));

      final topLeft = normalizeToWire(
        local: Offset.zero,
        videoWidth: 1920,
        videoHeight: 1080,
        surfaceWidth: 960,
        surfaceHeight: 540,
      );
      expect(topLeft!.$1, 0);
      expect(topLeft.$2, 0);

      final bottomRight = normalizeToWire(
        local: const Offset(959.999, 539.999),
        videoWidth: 1920,
        videoHeight: 1080,
        surfaceWidth: 960,
        surfaceHeight: 540,
      );
      expect(bottomRight!.$1, closeTo(65535, 2));
      expect(bottomRight.$2, closeTo(65535, 2));
    });

    test('yatay letterbox: ust/alt cubuk offseti hesaba katilir', () {
      // video 16:9 (1920x1080), surface 1000x1000 (kare) — fit width=1000,
      // height=562.5, top=(1000-562.5)/2=218.75
      final insideTopEdge = normalizeToWire(
        local: const Offset(500, 218.75),
        videoWidth: 1920,
        videoHeight: 1080,
        surfaceWidth: 1000,
        surfaceHeight: 1000,
      );
      expect(insideTopEdge, isNotNull);
      expect(insideTopEdge!.$2, 0); // icerik ust kenari -> wire y=0
      expect(insideTopEdge.$1, closeTo(32768, 2));

      // icerik ortasi
      final mid = normalizeToWire(
        local: const Offset(500, 218.75 + 562.5 / 2),
        videoWidth: 1920,
        videoHeight: 1080,
        surfaceWidth: 1000,
        surfaceHeight: 1000,
      );
      expect(mid!.$2, closeTo(32768, 3));
    });

    test('letterbox cubugundaki nokta kenara clamp edilir (drag-edge)', () {
      // ust cubuktaki nokta y=0'a clamp'lenir — null degil
      final inBar = normalizeToWire(
        local: const Offset(500, 50),
        videoWidth: 1920,
        videoHeight: 1080,
        surfaceWidth: 1000,
        surfaceHeight: 1000,
      );
      expect(inBar, isNotNull);
      expect(inBar!.$2, 0);
    });

    test('dikey letterbox: sol cubuk x=0 kenarina clamp edilir', () {
      // video 1080x1920 (portre), surface 1000x1000 — fit height=1000,
      // width=562.5, left=218.75
      final inLeftBar = normalizeToWire(
        local: const Offset(10, 500),
        videoWidth: 1080,
        videoHeight: 1920,
        surfaceWidth: 1000,
        surfaceHeight: 1000,
      );
      expect(inLeftBar!.$1, 0);
      expect(inLeftBar.$2, closeTo(32768, 2));
    });

    test('sifir boyutlu video veya surface null doner — input uretilmez', () {
      expect(
        normalizeToWire(
          local: const Offset(10, 10),
          videoWidth: 0,
          videoHeight: 1080,
          surfaceWidth: 100,
          surfaceHeight: 100,
        ),
        isNull,
      );
      expect(
        normalizeToWire(
          local: const Offset(10, 10),
          videoWidth: 1920,
          videoHeight: 1080,
          surfaceWidth: 0,
          surfaceHeight: 100,
        ),
        isNull,
      );
    });

    test('span-benzeri genis video: oran bagimsiz normalizasyon', () {
      // iki monitor span edilmis 3840x1080 video — normalizasyon cozunurlukten
      // bagimsiz oran isidir, monitor id'sinden etkilenmez
      final right = normalizeToWire(
        local: const Offset(900, 250),
        videoWidth: 3840,
        videoHeight: 1080,
        surfaceWidth: 1000,
        surfaceHeight: 500,
      );
      expect(right, isNotNull);
      // fit: scale=min(1000/3840, 500/1080)=0.2604 -> w=1000 h=281.25 top=109.375
      // x: 900/1000=0.9 -> 58981; y: (250-109.375)/281.25=0.5 -> 32768
      expect(right!.$1, closeTo(58982, 3));
      expect(right.$2, closeTo(32768, 3));
    });
  });

  group('MouseButtonTracker', () {
    test('sol tik down/up diff cifti uretir', () {
      final tracker = MouseButtonTracker();
      final down = tracker.buttonsDown(kPrimaryMouseButton);
      expect(down, [isA<InputButton>()]);
      expect(down.single.button, 0);
      expect(down.single.down, isTrue);

      final up = tracker.buttonsUp(0);
      expect(up.single.button, 0);
      expect(up.single.down, isFalse);
    });

    test('sag dugme birakma up olayi uretir — spike bug sinifi', () {
      // PointerUpEvent.buttons birakilan dugmeyi ICERMEZ; diff zorunlu.
      final tracker = MouseButtonTracker();
      tracker.buttonsDown(kSecondaryMouseButton);
      final up = tracker.buttonsUp(0);
      expect(up.single.button, 1);
      expect(up.single.down, isFalse);
    });

    test('eszamanli dugmeler ayri ayri diff lenir', () {
      final tracker = MouseButtonTracker();
      tracker.buttonsDown(kPrimaryMouseButton | kSecondaryMouseButton);
      // sol birakildi, sag hala basili
      final up = tracker.buttonsUp(kSecondaryMouseButton);
      expect(up.length, 1);
      expect(up.single.button, 0);
      expect(tracker.pressedBitmask, kSecondaryMouseButton);
    });

    test('releaseAll basili dugmeleri birakir', () {
      final tracker = MouseButtonTracker();
      tracker.buttonsDown(kPrimaryMouseButton | kMiddleMouseButton);
      final released = tracker.releaseAll();
      expect(released.length, 2);
      expect(released.every((e) => !e.down), isTrue);
      expect(tracker.pressedBitmask, 0);
    });

    test('orta/x1/x2 dugme indeksleri protokol sirasiyla', () {
      expect(protocolButtonForBit(kMiddleMouseButton), 2);
      expect(protocolButtonForBit(kBackMouseButton), 3);
      expect(protocolButtonForBit(kForwardMouseButton), 4);
    });
  });

  group('ScrollAccumulator', () {
    test('pozitif flutter dy negatif wire dy uretir — isaret ters', () {
      final acc = ScrollAccumulator();
      final out = acc.accumulate(0, 100, precise: false);
      expect(out.single.dy, isNegative);
    });

    test('wheel 100px notch yaklasik 30 birim uretir — 3 satir kalibrasyonu', () {
      final acc = ScrollAccumulator();
      final out = acc.accumulate(0, 100, precise: false);
      expect(out.single.dy.abs(), 30);
    });

    test('kesirli trackpad delta birikir, yuvarlama kaybolmaz', () {
      final acc = ScrollAccumulator();
      // 0.4px lik uc ayri delta — teker teker trunc sifir olurdu
      expect(acc.accumulate(0, 0.4, precise: true), isEmpty);
      expect(acc.accumulate(0, 0.4, precise: true), isEmpty);
      final third = acc.accumulate(0, 0.4, precise: true);
      expect(third.single.dy, -1);
    });

    test('yatay scroll dx tasinir', () {
      final acc = ScrollAccumulator();
      final out = acc.accumulate(2.5, 0, precise: true);
      expect(out.single.dx, -2);
      expect(out.single.dy, 0);
    });
  });

  group('KeyboardMapper', () {
    const keyA = 0x04; // HID usage 'a'
    const keyLeftCtrl = 0xE0;
    const keyLeftAlt = 0xE2;
    const keyEnter = 0x28;

    test('yazdirilabilir karakter unicode down+up cifti gider', () {
      final mapper = KeyboardMapper();
      final events = mapper.keyDown(
        hidUsage: keyA,
        character: 'a',
        isRepeat: false,
      );
      expect(events.length, 2);
      final down = events[0] as InputKey;
      final up = events[1] as InputKey;
      expect(down.usageId, kUnicodeKeyFlag | 'a'.codeUnitAt(0));
      expect(down.down, isTrue);
      expect(up.usageId, down.usageId);
      expect(up.down, isFalse);
    });

    test('turkce karakter unicode gider — host duzeninden bagimsiz', () {
      final mapper = KeyboardMapper();
      final events = mapper.keyDown(
        hidUsage: 0x31, // konumu onemsiz
        character: 'ş',
        isRepeat: false,
      );
      final down = events[0] as InputKey;
      expect(down.usageId, kUnicodeKeyFlag | 'ş'.runes.first);
    });

    test('unicode tusun up olayi yutulur — cift zaten aninda gitti', () {
      final mapper = KeyboardMapper();
      mapper.keyDown(hidUsage: keyA, character: 'a', isRepeat: false);
      expect(mapper.keyUp(hidUsage: keyA), isEmpty);
    });

    test('ctrl basiliyken kisayol HID konumu gider, unicode kapanir', () {
      final mapper = KeyboardMapper();
      mapper.keyDown(hidUsage: keyLeftCtrl, character: null, isRepeat: false);
      final events = mapper.keyDown(
        hidUsage: keyA,
        character: 'a',
        isRepeat: false,
      );
      expect(events.length, 1);
      final key = events.single as InputKey;
      expect(key.usageId, keyA); // unicode flag YOK
      expect(key.usageId & kUnicodeKeyFlag, 0);
    });

    test('AltGr (ctrl+alt) unicode yolunu KAPATMAZ — windows tuzagi', () {
      final mapper = KeyboardMapper();
      mapper.keyDown(hidUsage: keyLeftCtrl, character: null, isRepeat: false);
      mapper.keyDown(hidUsage: keyLeftAlt, character: null, isRepeat: false);
      final events = mapper.keyDown(
        hidUsage: 0x31,
        character: '@',
        isRepeat: false,
      );
      final down = events[0] as InputKey;
      expect(down.usageId & kUnicodeKeyFlag, kUnicodeKeyFlag);
    });

    test('enter/space unicode degil HID konumu gider', () {
      final mapper = KeyboardMapper();
      final events = mapper.keyDown(
        hidUsage: keyEnter,
        character: '\r',
        isRepeat: false,
      );
      final key = events.single as InputKey;
      expect(key.usageId, keyEnter);
    });

    test('HID tekrar dusurulur — uzak sistem kendi tekrarini uretir', () {
      final mapper = KeyboardMapper();
      mapper.keyDown(hidUsage: keyEnter, character: '\r', isRepeat: false);
      final repeat = mapper.keyDown(
        hidUsage: keyEnter,
        character: '\r',
        isRepeat: true,
      );
      expect(repeat, isEmpty);
    });

    test('unicode tekrar yeniden gonderilir — karakter tekrari beklenen', () {
      final mapper = KeyboardMapper();
      mapper.keyDown(hidUsage: keyA, character: 'a', isRepeat: false);
      final repeat = mapper.keyDown(
        hidUsage: keyA,
        character: 'a',
        isRepeat: true,
      );
      expect(repeat.length, 2);
    });

    test('HID up olayi iletilir', () {
      final mapper = KeyboardMapper();
      mapper.keyDown(hidUsage: keyEnter, character: '\r', isRepeat: false);
      final up = mapper.keyUp(hidUsage: keyEnter);
      expect(up.length, 1);
      final key = up.single as InputKey;
      expect(key.usageId, keyEnter);
      expect(key.down, isFalse);
    });

    test('releaseAll basili HID tuslari birakir, modifier state sifirlanir', () {
      final mapper = KeyboardMapper();
      mapper.keyDown(hidUsage: keyLeftCtrl, character: null, isRepeat: false);
      mapper.keyDown(hidUsage: keyEnter, character: '\r', isRepeat: false);
      final released = mapper.releaseAll();
      expect(released.length, 2);
      expect(
        released.cast<InputKey>().every((k) => !k.down),
        isTrue,
      );
      // ctrl artik basili degil — sonraki karakter unicode gitmeli
      final after = mapper.keyDown(
        hidUsage: keyA,
        character: 'a',
        isRepeat: false,
      );
      expect((after[0] as InputKey).usageId & kUnicodeKeyFlag, kUnicodeKeyFlag);
    });

    test('hidUsageOf yalniz keyboard page kabul eder', () {
      expect(hidUsageOf(const PhysicalKeyboardKey(0x00070004)), 0x04);
      expect(hidUsageOf(const PhysicalKeyboardKey(0x000C00E9)), isNull);
      expect(hidUsageOf(const PhysicalKeyboardKey(0x00070000)), isNull);
    });

    test('unicodeUsageFor kontrol/space/private-use dislar', () {
      expect(unicodeUsageFor(' '), isNull);
      expect(unicodeUsageFor('\n'), isNull);
      expect(unicodeUsageFor('\t'), isNull);
      expect(unicodeUsageFor(''), isNull);
      expect(unicodeUsageFor('ab'), isNull);
      expect(unicodeUsageFor('x'), kUnicodeKeyFlag | 'x'.codeUnitAt(0));
    });
  });

  group('SessionInputController', () {
    List<List<SessionInputEvent>> record() => [];
    test('tik oncesi konum gonderilir ve sira korunur', () async {
      final batches = record();
      final controller = SessionInputController(
        send: (events) async {
          batches.add(events);
        },
      );
      controller
        ..videoWidth = 1920
        ..videoHeight = 1080
        ..surfaceWidth = 960
        ..surfaceHeight = 540;

      controller.pointerDown(
        const PointerDownEvent(
          position: Offset(480, 270),
          buttons: kPrimaryMouseButton,
        ),
      );
      await controller.flush();
      expect(batches, hasLength(1));
      final batch = batches.single;
      expect(batch.first, isA<InputMove>());
      final move = batch.first as InputMove;
      expect(move.x, closeTo(32768, 2));
      expect(batch.last, isA<InputButton>());
      expect((batch.last as InputButton).down, isTrue);
    });

    test('inputEnabled false iken hicbir olay uretilmez', () async {
      final batches = record();
      final controller = SessionInputController(
        send: (events) async {
          batches.add(events);
        },
      )..inputEnabled = false;
      controller
        ..videoWidth = 1920
        ..videoHeight = 1080
        ..surfaceWidth = 960
        ..surfaceHeight = 540;
      controller.pointerMove(const Offset(100, 100));
      controller.pointerDown(
        const PointerDownEvent(
          position: Offset(100, 100),
          buttons: kPrimaryMouseButton,
        ),
      );
      await controller.flush();
      expect(batches, isEmpty);
    });

    test('video boyutu yoksa hareket input uretmez', () async {
      final batches = record();
      final controller = SessionInputController(
        send: (events) async {
          batches.add(events);
        },
      );
      controller.pointerMove(const Offset(100, 100));
      await controller.flush();
      expect(batches, isEmpty);
    });

    test(
      'canonical viewport actual-size mapping input ile renderi esler',
      () async {
        final batches = record();
        final viewport = VideoViewportController()
          ..updateGeometry(
            videoSize: const Size(1920, 1080),
            surfaceSize: const Size(1000, 1000),
          );
        viewport.setMode(VideoViewportMode.actual);
        final controller = SessionInputController(
          send: (events) async {
            batches.add(events);
          },
        )..viewport = viewport;

        // Actual mode rect'i (-460,-40,1920,1080). Surface (40,40) video
        // uzayinda (500,80) demektir; wire mapping ayni transformdan cikmali.
        controller.pointerMove(const Offset(40, 40));
        await controller.flush();
        final move = batches.single.single as InputMove;
        expect(move.x, closeTo(17066, 2));
        expect(move.y, closeTo(4853, 2));
      },
    );

    test(
      'viewport zoom sonrasi input mapping eski fit rectte kalmaz',
      () async {
        final batches = record();
        final viewport = VideoViewportController()
          ..updateGeometry(
            videoSize: const Size(1920, 1080),
            surfaceSize: const Size(1000, 1000),
          );
        viewport.setMode(VideoViewportMode.actual);
        viewport.zoomAt(2, const Offset(500, 500));
        final controller = SessionInputController(
          send: (events) async {
            batches.add(events);
          },
        )..viewport = viewport;

        // Focal merkez zoom'da surface merkezi video merkezinde sabit kalir.
        // Render merkezi oraya koyuyorsa input da 0.5/0.5 wire uretmelidir.
        controller.pointerMove(const Offset(500, 500));
        await controller.flush();
        final move = batches.single.single as InputMove;
        expect(move.x, closeTo(32768, 2));
        expect(move.y, closeTo(32768, 2));
      },
    );

    test('canonical hover video disinda susar, aktif drag kenara clamp eder', () async {
      final batches = record();
      final viewport = VideoViewportController()
        ..updateGeometry(
          videoSize: const Size(1920, 1080),
          surfaceSize: const Size(1000, 1000),
        );
      final controller = SessionInputController(
        send: (events) async {
          batches.add(events);
        },
      )..viewport = viewport;

      // Fit rect ustte 218.75px letterbox birakir. Hover burada input uretmez.
      controller.pointerMove(const Offset(500, 50));
      await controller.flush();
      expect(batches, isEmpty);

      // Basili drag ayni noktada en yakin video kenarina kilitlenir; boylece
      // capture kenardan tasinca host dugme basiliyken hareket kaybolmaz.
      controller.pointerDown(
        const PointerDownEvent(
          position: Offset(500, 500),
          buttons: kPrimaryMouseButton,
        ),
      );
      await controller.flush();
      batches.clear();
      controller.pointerMove(const Offset(500, 50));
      await controller.flush();
      final move = batches.single.single as InputMove;
      expect(move.x, closeTo(32768, 2));
      expect(move.y, 0);
    });

    test('letterboxta baslayan tik dugme sizintisi uretmez', () async {
      final batches = record();
      final viewport = VideoViewportController()
        ..updateGeometry(
          videoSize: const Size(1920, 1080),
          surfaceSize: const Size(1000, 1000),
        );
      final controller = SessionInputController(
        send: (events) async {
          batches.add(events);
        },
      )..viewport = viewport;

      controller.pointerDown(
        const PointerDownEvent(
          position: Offset(500, 50),
          buttons: kPrimaryMouseButton,
        ),
      );
      await controller.flush();
      expect(batches, isEmpty);
      expect(controller.buttons.pressedBitmask, 0);

      controller.pointerUp(
        const PointerUpEvent(position: Offset(500, 50), buttons: 0),
      );
      await controller.flush();
      expect(batches, isEmpty);
    });

    test('releaseAll basili dugme ve tuslari sirali birakir', () async {
      final batches = record();
      final controller = SessionInputController(
        send: (events) async {
          batches.add(events);
        },
      );
      controller
        ..videoWidth = 1920
        ..videoHeight = 1080
        ..surfaceWidth = 960
        ..surfaceHeight = 540;
      controller.pointerDown(
        const PointerDownEvent(
          position: Offset(100, 100),
          buttons: kPrimaryMouseButton,
        ),
      );
      await controller.flush();
      controller.releaseAll();
      await controller.flush();
      final lastBatch = batches.last;
      expect(
        lastBatch.whereType<InputButton>().any((b) => !b.down),
        isTrue,
      );
    });
  });
}
