import 'dart:async';
import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'src/rust/api.dart';
import 'src/rust/frb_generated.dart';
import 'src/theme/theme_showcase.dart';

Future<void> main() async {
  await RustLib.init();
  runApp(const RifloSpikeApp());
}

class RifloSpikeApp extends StatelessWidget {
  const RifloSpikeApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Riflo Flutter Spike',
      theme: ThemeData.dark(),
      home: const SpikeHome(),
    );
  }
}

class SpikeHome extends StatefulWidget {
  const SpikeHome({super.key});

  @override
  State<SpikeHome> createState() => _SpikeHomeState();
}

class _SpikeHomeState extends State<SpikeHome> {
  String _endpointResult = 'init…';
  static const _videoChannel = MethodChannel('riflo/video');
  int? _videoTextureId;
  bool _videoInit = false;
  int _videoW = 0;
  int _videoH = 0;
  bool _autoInputSent = false;
  final Map<String, DeviceDto> _devices = {};
  final Map<String, String> _pairResults = {};
  final Map<String, String> _connectResults = {};
  int _frameCount = 0;
  String _activeSession = '';

  @override
  void initState() {
    super.initState();
    _runSpike();
  }

  Future<void> _runSpike() async {
    try {
      final res = await initSpike();
      setState(() => _endpointResult = 'endpoint: $res');
    } catch (e) {
      setState(() => _endpointResult = 'HATA: $e');
    }
    // ignore: avoid_print
    print('spike-boot: endpoint=$_endpointResult autopair=${Platform.environment['RIFLO_SPIKE_AUTOPAIR']} pinfile=${File('/tmp/riflo-test-pin').existsSync()}');
    watchDevicesRegistered().listen((device) {
      // ignore: avoid_print
      print('spike-discovery: ${device.name} ${device.peerIdHex.substring(0, 8)}');
      setState(() => _devices[device.peerIdHex] = device);
    });
    // spike test hook: harness kesfedilince otomatik pair dener — e2e kanit
    if (Platform.environment['RIFLO_SPIKE_AUTOPAIR'] == '1') {
      final pinFile = File('/tmp/riflo-test-pin');
      if (!pinFile.existsSync()) return;
      final pin = pinFile.readAsStringSync().trim();
      for (var i = 0; i < 30; i++) {
        await Future.delayed(const Duration(seconds: 1));
        // zombi peer'lar discovery'de TTL kadar kalir — kesin eslesme peer id ile
        final peerFile = File('/tmp/riflo-test-peer');
        final wantPeer = peerFile.existsSync() ? peerFile.readAsStringSync().trim() : '';
        final harness = _devices.values.where((d) =>
          wantPeer.isNotEmpty ? d.peerIdHex == wantPeer : d.name.contains('riflo-e2e')).firstOrNull;
        // ignore: avoid_print
        print('spike-autopair-scan: i=$i bulundu=${harness != null} cihaz=${_devices.length}');
        if (harness != null) {
          setState(() => _pairResults[harness.peerIdHex] = 'autopair deneniyor…');
          try {
            // trusted peer'da pairing arm olmayabilir — timeout sonrasi connect dene
            final res = await pairDevice(peerHex: harness.peerIdHex, pin: pin)
              .timeout(const Duration(seconds: 12), onTimeout: () => 'timeout');
            // ignore: avoid_print
            print('spike-pair: $res');
            setState(() => _pairResults[harness.peerIdHex] = res);
            if (res.startsWith('accepted') || res == 'timeout') {
              await Future.delayed(const Duration(seconds: 1));
              unawaited(_connect(harness));
            }
          } catch (e) {
            // ignore: avoid_print
            print('spike-pair-hata: $e — connect yine de deneniyor');
            setState(() => _pairResults[harness.peerIdHex] = 'HATA: $e');
            unawaited(_connect(harness));
          }
          return;
        }
      }
    }
  }

  Future<void> _pairDialog(DeviceDto d) async {
    final controller = TextEditingController();
    final pin = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Pair: ${d.name}'),
        content: TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          maxLength: 6,
          decoration: const InputDecoration(labelText: 'PIN (6 hane)'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Vazgeç')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text),
            child: const Text('Eşleştir'),
          ),
        ],
      ),
    );
    if (pin == null || pin.length != 6) return;
    setState(() => _pairResults[d.peerIdHex] = 'pairing…');
    try {
      final res = await pairDevice(peerHex: d.peerIdHex, pin: pin);
      setState(() => _pairResults[d.peerIdHex] = res);
    } catch (e) {
      setState(() => _pairResults[d.peerIdHex] = 'HATA: $e');
    }
  }

  void _sendMouse(PointerEvent e, String kind) {
    if (_videoW == 0) return;
    // localPosition widget rect icinde — video piksel uzayina olcekle
    const boxH = 220.0;
    const boxW = boxH * 16 / 10;
    final x = (e.localPosition.dx / boxW * _videoW).round();
    final y = (e.localPosition.dy / boxH * _videoH).round();
    sendMouseInput(x: x.clamp(0, _videoW - 1), y: y.clamp(0, _videoH - 1), kind: kind);
  }

  Future<void> _connect(DeviceDto d) async {
    if (!_videoInit) {
      try {
        final r = await _videoChannel.invokeMethod('init');
        if (r is Map) _videoTextureId = r['textureId'] as int?;
      } catch (_) {}
      _videoInit = true;
    }
    setState(() => _connectResults[d.peerIdHex] = 'baglaniyor…');
    try {
      var count = 0;
      connectDevice(peerHex: d.peerIdHex).listen((frame) {
        count++;
        // native decode — annexb frame'i VT'ye forward et
        if (frame.keyframe && count < 3) {
          // ignore: avoid_print
          print('spike-hex: ${frame.data.take(40).map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ')}');
        }
        _videoChannel.invokeMethod('frame', {
          'data': frame.data,
          'keyframe': frame.keyframe,
        });
      }, onError: (_) {});
      setState(() {
        _connectResults[d.peerIdHex] = 'stream acik';
        _activeSession = d.peerIdHex;
      });
      // frame sayacini poll et — akis kaniti + native decode kaniti
      while (_activeSession == d.peerIdHex && mounted) {
        await Future.delayed(const Duration(seconds: 1));
        final count = await videoFrameCount();
        setState(() => _frameCount = count);
          // input e2e kaniti — ilk connect'te programatik mouse hareketi
          if (!_autoInputSent && count >= 30) {
            _autoInputSent = true;
            for (var i = 0; i < 5; i++) {
              sendMouseInput(x: 200 + i * 30, y: 150 + i * 20, kind: 'move')
                  .then((_) => debugPrint('spike-input: sent move $i'))
                  .catchError((e) => debugPrint('spike-input: error $e'));
            }
            sendMouseInput(x: 260, y: 190, kind: 'left_down')
                .then((_) => sendMouseInput(x: 260, y: 190, kind: 'left_up'))
                .then((_) => debugPrint('spike-input: click sent'))
                .catchError((e) => debugPrint('spike-input: error $e'));
          }
          try {
          final decoded = await _videoChannel.invokeMethod('decodedCount');
          if (_videoW == 0) {
            try {
              final size = await _videoChannel.invokeMethod('videoSize');
              if (size is Map && size['width'] != null) {
                setState(() {
                  _videoW = size['width'] as int;
                  _videoH = size['height'] as int;
                });
              }
            } catch (_) {}
          }
          // headless kanit — flutter run stdout'una duser
          // ignore: avoid_print
          print('spike-video: wire=$count native=$decoded');
        } catch (_) {}
      }
    } catch (e) {
      setState(() => _connectResults[d.peerIdHex] = 'HATA: $e');
    }
  }


  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Riflo Faz 2 Spike'),
        actions: [
          IconButton(
            tooltip: 'Tema önizleme',
            icon: const Icon(Icons.palette_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const ThemeShowcase()),
            ),
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_endpointResult, style: const TextStyle(fontSize: 11)),
            const SizedBox(height: 8),
            if (_frameCount > 0)
              Text('video frame: $_frameCount', style: const TextStyle(color: Colors.greenAccent)),
            if (_videoTextureId != null)
              SizedBox(
                height: 220,
                child: AspectRatio(
                  aspectRatio: 16 / 10,
                  child: Listener(
                    onPointerHover: (e) => _sendMouse(e, 'move'),
                    onPointerDown: (e) => _sendMouse(e, e.buttons == 2 ? 'right_down' : 'left_down'),
                    onPointerUp: (e) => _sendMouse(e, 'left_up'),
                    child: Texture(textureId: _videoTextureId!),
                  ),
                ),
              ),
            Text('cihazlar: ${_devices.length}'),
            Expanded(
              child: ListView(
                children: [
                  for (final d in _devices.values)
                    ListTile(
                      dense: true,
                      title: Text(d.name.isEmpty ? '(isimsiz)' : d.name),
                      subtitle: Text(
                        '${d.platform} · ${d.peerIdHex.substring(0, d.peerIdHex.length.clamp(0, 12))}…\n${_connectResults[d.peerIdHex] ?? _pairResults[d.peerIdHex] ?? d.addrs.join(", ")}',
                        style: TextStyle(
                          fontSize: 11,
                          color: (_pairResults[d.peerIdHex] ?? '').startsWith('accepted') ? Colors.greenAccent : null,
                        ),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          FilledButton.tonal(
                            onPressed: () => _pairDialog(d),
                            child: const Text('Pair'),
                          ),
                          const SizedBox(width: 6),
                          FilledButton(
                            onPressed: () => _connect(d),
                            child: const Text('Bağlan'),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
