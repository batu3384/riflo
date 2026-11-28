import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/device_model.dart';
import '../rust/api.dart';
import '../theme/riflo_theme.dart';
import 'riflo_strings.dart';
import 'riflo_widgets.dart';

/// Gerçek client oturumu. Spike'ta kanitlanan MethodChannel→VideoToolbox ve
/// wire-frame forwarding zinciri korunur; yalnizca tam ekran chrome'a tasindi.
class RemoteSessionPage extends StatefulWidget {
  const RemoteSessionPage({
    super.key,
    required this.device,
    required this.onClose,
  });
  final RifloDevice device;
  final VoidCallback onClose;

  @override
  State<RemoteSessionPage> createState() => _RemoteSessionPageState();
}

class _RemoteSessionPageState extends State<RemoteSessionPage> {
  static const MethodChannel _videoChannel = MethodChannel('riflo/video');

  StreamSubscription<FrameDto>? _frames;
  Timer? _statsTimer;
  int? _textureId;
  int _videoWidth = 0;
  int _videoHeight = 0;
  int _wireCount = 0;
  int _decodedCount = 0;
  Size _surfaceSize = Size.zero;
  String _status = S.connectingTo;
  bool _failed = false;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    unawaited(_connect());
  }

  Future<void> _connect() async {
    setState(() => _status = '${S.connectingTo} ${widget.device.displayName}…');
    try {
      final result = await _videoChannel.invokeMethod<dynamic>('init');
      if (result is Map) _textureId = result['textureId'] as int?;
    } catch (_) {
      // Native renderer plugin'i olmayan test target'inda wire sayimi yine calisir.
    }
    try {
      _frames = connectDevice(peerHex: widget.device.id).listen(
        (frame) {
          _wireCount++;
          unawaited(
            _videoChannel.invokeMethod('frame', {
              'data': frame.data,
              'keyframe': frame.keyframe,
            }),
          );
        },
        onError: (Object error) {
          if (mounted) {
            setState(() {
              _failed = true;
              _status = '${S.connectionFailed}: $error';
            });
          }
        },
      );
      _started = true;
      _statsTimer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => unawaited(_pollStats()),
      );
      if (mounted) setState(() => _status = S.waitingForVideo);
    } catch (error) {
      if (mounted) {
        setState(() {
          _failed = true;
          _status = '${S.connectionFailed}: $error';
        });
      }
    }
  }

  Future<void> _pollStats() async {
    if (!mounted) return;
    try {
      final decoded = await _videoChannel.invokeMethod<dynamic>('decodedCount');
      if (decoded is int) _decodedCount = decoded;
      final size = await _videoChannel.invokeMethod<dynamic>('videoSize');
      if (size is Map) {
        _videoWidth = (size['width'] as num?)?.toInt() ?? _videoWidth;
        _videoHeight = (size['height'] as num?)?.toInt() ?? _videoHeight;
      }
      if (mounted) setState(() {});
    } catch (_) {}
  }

  void _sendMouse(PointerEvent event, String kind) {
    if (_videoWidth <= 0 ||
        _videoHeight <= 0 ||
        _surfaceSize.width <= 0 ||
        _surfaceSize.height <= 0) {
      return;
    }
    final scale = (_surfaceSize.width / _videoWidth).clamp(
      0.0,
      double.infinity,
    );
    final fittedHeight = _videoHeight * scale;
    final verticalOffset = (_surfaceSize.height - fittedHeight) / 2;
    final x = (event.localPosition.dx / scale).round();
    final y = ((event.localPosition.dy - verticalOffset) / scale).round();
    if (x < 0 || y < 0 || x >= _videoWidth || y >= _videoHeight) return;
    unawaited(sendMouseInput(x: x, y: y, kind: kind).catchError((_) {}));
  }

  Future<void> _close() async {
    await _frames?.cancel();
    _statsTimer?.cancel();
    try {
      await disconnectDevice();
    } catch (_) {}
    widget.onClose();
  }

  @override
  void dispose() {
    unawaited(_frames?.cancel() ?? Future<void>.value());
    _statsTimer?.cancel();
    unawaited(disconnectDevice().catchError((_) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hasVideo = _textureId != null && _videoWidth > 0;
    return Scaffold(
      backgroundColor: RifloColors.sessionBlack,
      body: Stack(
        fit: StackFit.expand,
        children: [
          Center(
            child: hasVideo
                ? LayoutBuilder(
                    builder: (context, constraints) {
                      _surfaceSize = constraints.biggest;
                      return Listener(
                        onPointerHover: (event) => _sendMouse(event, 'move'),
                        onPointerDown: (event) => _sendMouse(
                          event,
                          event.buttons == kSecondaryMouseButton
                              ? 'right_down'
                              : 'left_down',
                        ),
                        onPointerUp: (event) => _sendMouse(
                          event,
                          event.buttons == kSecondaryMouseButton
                              ? 'right_up'
                              : 'left_up',
                        ),
                        child: Texture(textureId: _textureId!),
                      );
                    },
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (!_failed)
                        const SizedBox(
                          width: 34,
                          height: 34,
                          child: CircularProgressIndicator(
                            color: RifloColors.accent,
                            strokeWidth: 2.5,
                          ),
                        ),
                      if (!_failed) const SizedBox(height: 18),
                      Text(
                        _status,
                        style: RifloTypography.body.copyWith(
                          color: RifloColors.textSecondary,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      if (_wireCount > 0) ...[
                        const SizedBox(height: 8),
                        Text(
                          'wire=$_wireCount decoded=$_decodedCount',
                          style: RifloTypography.statsMono.copyWith(
                            color: RifloColors.textTertiary,
                          ),
                        ),
                      ],
                      if (_failed) ...[
                        const SizedBox(height: 16),
                        RifloButton(
                          label: S.tryAgain,
                          prominent: true,
                          onPressed: () {
                            setState(() {
                              _failed = false;
                              _wireCount = 0;
                              _decodedCount = 0;
                            });
                            unawaited(_connect());
                          },
                        ),
                      ],
                    ],
                  ),
          ),
          Positioned(
            top: RifloSpacing.toolbarTopOffset,
            left: 0,
            right: 0,
            child: Center(
              child: GlassSurface(
                shape: RifloRadius.capsule,
                padding: const EdgeInsets.symmetric(
                  horizontal: RifloSpacing.toolbarPaddingH,
                  vertical: RifloSpacing.toolbarPaddingV,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    StatusDot(
                      color: _started && !_failed
                          ? RifloColors.online
                          : _failed
                          ? RifloColors.danger
                          : RifloColors.warning,
                      pulsing: _started && !_failed,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      widget.device.displayName,
                      style: RifloTypography.calloutSemibold,
                    ),
                    const SizedBox(width: RifloSpacing.toolbarSpacing),
                    Pressable(
                      onPressed: _close,
                      child: const GlassCircle(
                        size: 32,
                        child: Icon(
                          Icons.close,
                          size: 15,
                          color: RifloColors.textBright,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
