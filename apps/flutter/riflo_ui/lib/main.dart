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
            Text('cihazlar: ${_devices.length}'),
            Expanded(
              child: ListView(
                children: [
                  for (final d in _devices.values)
                    ListTile(
                      dense: true,
                      title: Text(d.name.isEmpty ? '(isimsiz)' : d.name),
                      subtitle: Text(
                        '${d.platform} · ${d.peerIdHex.substring(0, d.peerIdHex.length.clamp(0, 12))}…\n${_pairResults[d.peerIdHex] ?? d.addrs.join(", ")}',
                        style: TextStyle(
                          fontSize: 11,
                          color: (_pairResults[d.peerIdHex] ?? '').startsWith('accepted') ? Colors.greenAccent : null,
                        ),
                      ),
                      trailing: FilledButton.tonal(
                        onPressed: () => _pairDialog(d),
                        child: const Text('Pair'),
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
