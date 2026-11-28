import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'src/app/riflo_l10n.dart';
import 'src/app/riflo_shell.dart';
import 'src/data/device_directory.dart';
import 'src/data/device_model.dart';
import 'src/data/riflo_backend.dart';
import 'src/rust/api.dart';
import 'src/rust/frb_generated.dart';
import 'src/theme/riflo_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  await RifloL10n.instance.load();
  final directory = RifloDirectory(
    backend: const FrbRifloBackend(),
    deviceName: Platform.localHostname.isEmpty
        ? 'Riflo device'
        : Platform.localHostname,
  );
  runApp(RifloApp(directory: directory));
  unawaited(
    directory.start().then((_) => unawaited(_runSpikeAutopairHook(directory))),
  );
}

class RifloApp extends StatelessWidget {
  const RifloApp({super.key, required this.directory});
  final RifloDirectory directory;

  @override
  Widget build(BuildContext context) {
    // Dil degisimi tum agaci yeniden kurar — S lookup'lari build sirasinda
    // aktif dilde tekrar okunur (apple @AppStorage invalidation parity'si).
    return AnimatedBuilder(
      animation: RifloL10n.instance,
      builder: (context, _) => MaterialApp(
        title: 'Riflo',
        debugShowCheckedModeBanner: false,
        theme: buildRifloTheme(),
        home: RifloShell(directory: directory),
      ),
    );
  }
}

/// Eski spike harness'inin e2e hook'u. Production akisini bozmamak icin yalnizca
/// RIFLO_SPIKE_AUTOPAIR=1 ile devreye girer; discovery/pair/video-forward zincirini
/// headless testlerde kanitlamaya devam eder.
Future<void> _runSpikeAutopairHook(RifloDirectory directory) async {
  if (Platform.environment['RIFLO_SPIKE_AUTOPAIR'] != '1') return;
  final pinFile = File('/tmp/riflo-test-pin');
  if (!pinFile.existsSync()) return;
  final pin = pinFile.readAsStringSync().trim();
  final peerFile = File('/tmp/riflo-test-peer');
  final wanted = peerFile.existsSync()
      ? peerFile.readAsStringSync().trim()
      : '';
  for (var attempt = 0; attempt < 30; attempt++) {
    await Future<void>.delayed(const Duration(seconds: 1));
    final target = directory.devices.where((device) {
      if (wanted.isNotEmpty) return device.id == wanted;
      return device.name.contains('riflo-e2e');
    }).firstOrNull;
    if (target == null) continue;
    // ignore: avoid_print
    print(
      'spike-autopair: bulundu ${target.name} ${target.id.substring(0, 8)}',
    );
    try {
      await directory.pair(target, pin).timeout(const Duration(seconds: 12));
      // ignore: avoid_print
      print('spike-pair: accepted');
    } catch (error) {
      // Eski spike davranisi: trusted ama pairing kapali cihazda connect yine denenir.
      // ignore: avoid_print
      print('spike-pair-hata: $error — connect yine de deneniyor');
    }
    unawaited(_forwardHarnessVideo(target));
    return;
  }
}

Future<void> _forwardHarnessVideo(RifloDevice target) async {
  const channel = MethodChannel('riflo/video');
  try {
    await channel.invokeMethod<dynamic>('init');
  } catch (_) {}
  var count = 0;
  connectDevice(peerHex: target.id).listen(
    (frame) {
      count++;
      unawaited(
        channel.invokeMethod('frame', {
          'data': frame.data,
          'keyframe': frame.keyframe,
        }),
      );
    },
    onError: (Object error) {
      // ignore: avoid_print
      print('spike-video-hata: $error');
    },
  );
  while (true) {
    await Future<void>.delayed(const Duration(seconds: 1));
    try {
      final decoded = await channel.invokeMethod<dynamic>('decodedCount');
      // ignore: avoid_print
      print('spike-video: wire=$count native=$decoded');
    } catch (_) {}
  }
}
