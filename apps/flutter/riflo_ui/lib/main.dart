import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'src/rust/api.dart';
import 'src/rust/frb_generated.dart';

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
    watchDevicesRegistered().listen((device) {
      setState(() => _devices[device.peerIdHex] = device);
    });
    // spike test hook: harness kesfedilince otomatik pair dener — e2e kanit
    if (Platform.environment['RIFLO_SPIKE_AUTOPAIR'] == '1') {
      final pinFile = File('/tmp/riflo-test-pin');
      if (!pinFile.existsSync()) return;
      final pin = pinFile.readAsStringSync().trim();
      for (var i = 0; i < 30; i++) {
        await Future.delayed(const Duration(seconds: 1));
        final harness = _devices.values.where((d) => d.name.contains('riflo-e2e')).firstOrNull;
        if (harness != null) {
          setState(() => _pairResults[harness.peerIdHex] = 'autopair deneniyor…');
          try {
            final res = await pairDevice(peerHex: harness.peerIdHex, pin: pin);
            setState(() => _pairResults[harness.peerIdHex] = res);
            if (res.startsWith('accepted')) {
              await Future.delayed(const Duration(seconds: 1));
              unawaited(_connect(harness));
            }
          } catch (e) {
            setState(() => _pairResults[harness.peerIdHex] = 'HATA: $e');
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

  Future<void> _connect(DeviceDto d) async {
    setState(() => _connectResults[d.peerIdHex] = 'baglaniyor…');
    try {
      connectDevice(peerHex: d.peerIdHex).listen((frame) {
        // frame akisi canli — sayac pollaniyor
      }, onError: (_) {});
      setState(() {
        _connectResults[d.peerIdHex] = 'stream acik';
        _activeSession = d.peerIdHex;
      });
      // frame sayacini poll et — akis kaniti
      while (_activeSession == d.peerIdHex && mounted) {
        await Future.delayed(const Duration(seconds: 1));
        final count = await videoFrameCount();
        setState(() => _frameCount = count);
      }
    } catch (e) {
      setState(() => _connectResults[d.peerIdHex] = 'HATA: $e');
    }
  }


  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Riflo Faz 2 Spike')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_endpointResult, style: const TextStyle(fontSize: 11)),
            const SizedBox(height: 8),
            if (_frameCount > 0)
              Text('video frame: $_frameCount', style: const TextStyle(color: Colors.greenAccent)),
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
