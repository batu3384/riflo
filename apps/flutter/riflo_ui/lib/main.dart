import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'src/app/riflo_l10n.dart';
import 'src/app/riflo_shell.dart';
import 'src/app/tray_status.dart';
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
  // Windows tray durum satiri — app yasam dongusuyle ayni omurde, dispose
  // edilmez. Windows disinda kendiliginden no-op.
  TrayStatusPusher(directory: directory).start();
  runApp(RifloApp(directory: directory));
  unawaited(
    directory.start().then((_) {
      unawaited(_runSpikeAutopairHook(directory));
      unawaited(_runSpikeHostmodeHook(directory));
    }),
  );
}

/// GAP 2 host-chat e2e hook'u — harness `--connect` modu bu host'a client
/// olarak baglanir: sharing acilir, pairing arm edilip PIN `/tmp/riflo-app-pin`'e
/// yazilir (harness connectMain'in okudugu kanonik path). Gelen chat mesajlari
/// loglanir ve hostSendChat fan-out'uyla reply gonderilir — harness tarafinda
/// /tmp/riflo-connect-chat.log'a duser. Yalnizca RIFLO_SPIKE_HOSTMODE=1 ile.
Future<void> _runSpikeHostmodeHook(RifloDirectory directory) async {
  if (Platform.environment['RIFLO_SPIKE_HOSTMODE'] != '1') return;
  try {
    await directory.backend.setSharingEnabled(true);
    final pin = await directory.backend.beginPairing();
    File('/tmp/riflo-app-pin').writeAsStringSync(pin);
    // ignore: avoid_print
    print('spike-hostmode: sharing acik, pairing arm pin=$pin');
  } catch (error) {
    // ignore: avoid_print
    print('spike-hostmode-hata: $error');
    return;
  }
  var lastCount = 0;
  directory.hostChat.addListener(() {
    final messages = directory.hostChat.messages;
    if (messages.length <= lastCount) return;
    for (final message in messages.sublist(lastCount)) {
      if (message.fromMe) continue;
      // ignore: avoid_print
      print('spike-hostchat-inbound: ${message.text}');
      unawaited(
        directory.backend
            .hostSendChat('flutter-host-reply: ${message.text}')
            .then((_) {
              // ignore: avoid_print
              print('spike-hostchat-reply: gonderildi');
            })
            .catchError((Object error) {
              // ignore: avoid_print
              print('spike-hostchat-reply-hata: $error');
            }),
      );
    }
    lastCount = messages.length;
  });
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
  // Ses zinciri headless dogrulamasi — session_page wiring'iyle ayni
  // primitive'ler: FRB pcm stream'i -> riflo/audio kanali -> native render.
  // Sayaclar (written/played/underrun) zincirin canli oldugunun kaniti.
  const audioChannel = MethodChannel('riflo/audio');
  try {
    await audioChannel.invokeMethod<dynamic>('init');
  } catch (_) {}
  var audioChunks = 0;
  watchAudioPcm()
      .map((dto) => dto.samples)
      .listen(
        (samples) {
          if (samples.isEmpty) return;
          audioChunks++;
          final bytes = samples.buffer.asUint8List(
            samples.offsetInBytes,
            samples.lengthInBytes,
          );
          unawaited(audioChannel.invokeMethod('pcm', {'data': bytes}));
        },
        onError: (Object error) {
          // ignore: avoid_print
          print('spike-audio-hata: $error');
        },
      );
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
      final audioStats = await audioChannel.invokeMethod<dynamic>('stats');
      // ignore: avoid_print
      print(
        'spike-video: wire=$count native=$decoded audio=$audioChunks stats=$audioStats',
      );
    } catch (_) {}
  }
}
