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
  String _peerId = '—';
  String _endpointResult = 'bekleniyor…';

  @override
  void initState() {
    super.initState();
    _runSpike();
  }

  Future<void> _runSpike() async {
    final peer = await generatePeerIdHex();
    setState(() => _peerId = peer);
    try {
      final res = await testEndpointBind();
      setState(() => _endpointResult = 'OK: $res');
    } catch (e) {
      setState(() => _endpointResult = 'HATA: $e');
    }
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
            Text('peer id: $_peerId'),
            const SizedBox(height: 8),
            Text('endpoint bind: $_endpointResult'),
          ],
        ),
      ),
    );
  }
}
