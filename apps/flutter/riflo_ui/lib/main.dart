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
    return const MaterialApp(
      title: 'Riflo Flutter Spike',
      home: SpikeHome(),
    );
  }
}

class SpikeHome extends StatefulWidget {
  const SpikeHome({super.key});

  @override
  State<SpikeHome> createState() => _SpikeHomeState();
}

class _SpikeHomeState extends State<SpikeHome> {
  String _endpointResult = 'bekleniyor…';
  final Map<String, DeviceDto> _devices = {};

  @override
  void initState() {
    super.initState();
    _runSpike();
  }

  Future<void> _runSpike() async {
    try {
      final res = await testEndpointBind();
      setState(() => _endpointResult = 'OK: $res');
    } catch (e) {
      setState(() => _endpointResult = 'HATA: $e');
    }
    watchDevices().listen((device) {
      setState(() => _devices[device.peerIdHex] = device);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Riflo FRB Spike')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('endpoint bind: $_endpointResult'),
            const SizedBox(height: 12),
            Text('cihazlar: ${_devices.length}'),
            const SizedBox(height: 4),
            Expanded(
              child: ListView(
                children: [
                  for (final d in _devices.values)
                    ListTile(
                      dense: true,
                      title: Text(d.name.isEmpty ? '(isimsiz)' : d.name),
                      subtitle: Text('${d.platform} · ${d.peerIdHex.substring(0, d.peerIdHex.length.clamp(0, 16))}…\n${d.addrs.join(", ")}'),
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
