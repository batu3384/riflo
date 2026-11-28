// E2E video decode olcum harness'i — production disi dev entrypoint.
//
//   flutter run -d macos -t integration_test/e2e_video_decode_main.dart
//
// --advertise modundaki RifloE2EHarness'a baglanir, Faz 3 video pipeline'inin
// TAM zincirini (wire -> DecoderController -> MethodChannel -> native VT decode
// -> texture) olcer ve stdout'a 1sn'lik ornekler basar. Verdict dosyasi:
// /tmp/riflo-flutter-e2e-video.txt
//
// Session page'in forwarding mantigini birebir tekrarlar — ui automation
// olmadan gercek olcum almak icin bilerek kopya; session_page davranisi
// degisirse bu harness de guncellenmeli.

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:riflo_ui/src/app/video/decoder_controller.dart';
import 'package:riflo_ui/src/app/video/video_stats.dart';
import 'package:riflo_ui/src/app/video/video_texture_bridge.dart';
import 'package:riflo_ui/src/rust/api.dart';
import 'package:riflo_ui/src/rust/frb_generated.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  runApp(const _E2EApp());
  unawaited(_run());
}

class _E2EApp extends StatelessWidget {
  const _E2EApp();

  @override
  Widget build(BuildContext context) {
    return const MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        backgroundColor: Color(0xFF000000),
        body: Center(child: _TextureHost()),
      ),
    );
  }
}

// Texture widget gercekten display ediliyor — textureFrameAvailable'in raster
// maliyeti de olcume dahil olsun diye (saf decode degil tam pipeline olcumu).
class _TextureHost extends StatefulWidget {
  const _TextureHost();

  @override
  State<_TextureHost> createState() => _TextureHostState();
}

class _TextureHostState extends State<_TextureHost> {
  @override
  Widget build(BuildContext context) {
    final id = _textureId;
    if (id == null) {
      return const Text('e2e: texture bekleniyor',
          style: TextStyle(color: Color(0xFFFFFFFF)));
    }
    return SizedBox(
      width: 960,
      height: 540,
      child: Texture(textureId: id),
    );
  }
}

int? _textureId;

Future<void> _log(String line) async {
  // ignore: avoid_print
  print(line);
  final f = File('/tmp/riflo-flutter-e2e-video.txt');
  f.writeAsStringSync('$line\n', mode: FileMode.append);
}

Future<void> _run() async {
  File('/tmp/riflo-flutter-e2e-video.txt').writeAsStringSync('');
  await _log('e2e-video: basladi');
  final stopwatch = Stopwatch()..start();

  await initDevice(deviceName: 'riflo-flutter-e2e');
  await _log('e2e-video: initDevice tamam');

  final pinFile = File('/tmp/riflo-test-pin');
  final peerFile = File('/tmp/riflo-test-peer');
  if (!pinFile.existsSync()) {
    await _log('e2e-video: FATAL /tmp/riflo-test-pin yok — harness --advertise calisiyor mu');
    exit(2);
  }
  final pin = pinFile.readAsStringSync().trim();
  final wanted =
      peerFile.existsSync() ? peerFile.readAsStringSync().trim() : '';

  // discovery: hedef peer'i bekle
  final found = Completer<String>();
  final sub = watchDeviceEvents().listen((event) {
    if (event.kind != 'found') return;
    if (wanted.isNotEmpty && event.peerIdHex != wanted) return;
    if (wanted.isEmpty && !event.name.contains('riflo-e2e')) return;
    if (!found.isCompleted) found.complete(event.peerIdHex);
  });

  String peerHex;
  try {
    peerHex = await found.future.timeout(const Duration(seconds: 20));
  } catch (_) {
    await _log('e2e-video: FATAL peer kesfedilemedi 20sn');
    exit(2);
  }
  await _log('e2e-video: peer bulundu ${peerHex.substring(0, 8)}');

  try {
    final result = await pairDevice(peerHex: peerHex, pin: pin)
        .timeout(const Duration(seconds: 12));
    await _log('e2e-video: pair sonuc $result');
  } catch (error) {
    await _log('e2e-video: pair hata $error — trusted kayitla connect deneniyor');
  }
  await sub.cancel();

  // video pipeline — session_page ile ayni mantik
  final bridge = MethodChannelVideoBridge();
  final controller = DecoderController();
  final sampler = StatsSampler();
  try {
    _textureId = await bridge.initialize();
    await _log('e2e-video: texture id=$_textureId');
  } catch (error) {
    await _log('e2e-video: FATAL texture init $error');
    exit(2);
  }

  var wireCount = 0;
  var inFlightSends = 0;
  const congestionThreshold = 8;

  connectDevice(peerHex: peerHex).listen(
    (frame) {
      wireCount++;
      final decision = controller.decide(frame.data, keyframe: frame.keyframe);
      if (!decision.forward) return;
      inFlightSends++;
      unawaited(
        bridge
            .sendFrame(
          frame.data,
          keyframe: frame.keyframe,
          reconfigure: decision.reconfigure,
          seq: frame.seq,
        )
            .then((depth) {
          inFlightSends--;
          final effective = (depth ?? 0) + inFlightSends;
          if (effective >= congestionThreshold) {
            controller.enterRecovery();
            if (controller.consumeKeyframeRequest()) {
              unawaited(requestKeyframe().catchError((_) {}));
            }
          }
        }).catchError((_) {
          inFlightSends--;
        }),
      );
    },
    onError: (Object error) {
      unawaited(_log('e2e-video: stream hata $error'));
    },
  );
  await _log('e2e-video: connect acildi');

  // 20sn olcum — her saniye ornek
  for (var t = 0; t < 20; t++) {
    await Future<void>.delayed(const Duration(seconds: 1));
    final counters = await bridge.readCounters();
    if (counters == null) continue;
    sampler.sample(counters);
    final fps = sampler.decodeFps.toStringAsFixed(1);
    final latMs = (counters.avgLatencyUs / 1000).toStringAsFixed(2);
    await _log(
      'e2e-video: t=${t + 1}s wire=$wireCount decoded=${counters.decoded} '
      'fps=$fps lat=${latMs}ms q=${counters.inFlight} '
      'drops=${counters.dropped} reconf=${counters.configures} '
      'size=${counters.width}x${counters.height} '
      'ctrl{gate=${controller.droppedGate} fmt=${controller.droppedFormat} '
      'rec=${controller.droppedRecovery}}',
    );
  }

  final counters = sampler.latest;
  final fps = sampler.decodeFps;
  final verdict = counters != null && counters.decoded > 100 && fps > 20
      ? 'PASS'
      : 'INCONCLUSIVE';
  await _log(
    'e2e-video: VERDICT $verdict elapsed=${stopwatch.elapsed.inSeconds}s '
    'fps=${fps.toStringAsFixed(1)}',
  );
  exit(0);
}
