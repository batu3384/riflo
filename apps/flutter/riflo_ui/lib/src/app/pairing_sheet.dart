import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/device_directory.dart';
import '../data/device_model.dart';
import '../theme/riflo_theme.dart';
import '../theme/riflo_theme_ext.dart';
import 'riflo_strings.dart';
import 'riflo_widgets.dart';

Future<bool?> showPairingSheet(
  BuildContext context,
  RifloDirectory directory,
  RifloDevice device,
) {
  return showDialog<bool>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.55),
    builder: (_) => PairingSheet(directory: directory, device: device),
  );
}

class PairingSheet extends StatefulWidget {
  const PairingSheet({
    super.key,
    required this.directory,
    required this.device,
  });
  final RifloDirectory directory;
  final RifloDevice device;

  @override
  State<PairingSheet> createState() => _PairingSheetState();
}

class _PairingSheetState extends State<PairingSheet> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focus = FocusNode();
  String? _error;
  bool _working = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final pin = _controller.text;
    if (pin.length != 6 || _working) return;
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      await widget.directory.pair(widget.device, pin);
      if (mounted) Navigator.of(context).pop(true);
    } on PairingException catch (error) {
      if (mounted) {
        setState(() {
          _working = false;
          _error = error.userMessage;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _working = false;
          _error = '${S.pairingFailed} $error';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final pin = _controller.text;
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: RifloSpacingX.pairingSheetWidth,
        ),
        child: GlassCard(
          radius: RifloRadius.hero,
          padding: const EdgeInsets.all(RifloSpacing.pairingSheetPadding),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.only(
                  top: RifloSpacingX.sheetIconTopPadding,
                ),
                child: Icon(
                  widget.device.icon,
                  size: RifloSpacingX.sheetIconSize,
                  color: RifloColors.accent.withValues(alpha: 0.88),
                  weight: 100,
                ),
              ),
              const SizedBox(height: RifloSpacingX.x8),
              Text(
                '${S.pairWith(widget.device.displayName)} ',
                style: RifloTypographyX.title2Semibold,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: RifloSpacingX.x10),
              Text(
                S.pairingInstructions,
                style: RifloTypography.body.copyWith(
                  color: RifloColors.textSecondary,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: RifloSpacingX.x22),
              Stack(
                alignment: Alignment.center,
                children: [
                  Opacity(
                    opacity: RifloOpacityX.invisibleTextField,
                    child: SizedBox(
                      width: 300,
                      height: 54,
                      child: TextField(
                        controller: _controller,
                        focusNode: _focus,
                        autofocus: true,
                        keyboardType: TextInputType.number,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                          LengthLimitingTextInputFormatter(6),
                        ],
                        onChanged: (value) {
                          setState(() => _error = null);
                          if (value.length == 6) _submit();
                        },
                        onSubmitted: (_) => _submit(),
                      ),
                    ),
                  ),
                  GestureDetector(
                    onTap: () => _focus.requestFocus(),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        for (var index = 0; index < 6; index++)
                          Padding(
                            padding: EdgeInsets.only(
                              left: index == 0
                                  ? 0
                                  : RifloSpacingX.pinBoxSpacing,
                            ),
                            child: _PinBox(
                              digit: index < pin.length ? pin[index] : '',
                              active:
                                  index == pin.length ||
                                  (pin.length == 6 && index == 5),
                              error: _error != null,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              if (_error != null) ...[
                const SizedBox(height: RifloSpacingX.x10),
                Text(
                  _error!,
                  style: RifloTypography.callout.copyWith(
                    color: RifloColors.danger,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
              const SizedBox(height: RifloSpacingX.x20),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  RifloButton(
                    label: S.cancel,
                    onPressed: _working
                        ? null
                        : () => Navigator.of(context).pop(false),
                  ),
                  const SizedBox(width: RifloSpacingX.x10),
                  Expanded(
                    child: RifloButton(
                      label: S.pairAndConnect,
                      prominent: true,
                      busy: _working,
                      onPressed: pin.length == 6 && !_working ? _submit : null,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PinBox extends StatelessWidget {
  const _PinBox({
    required this.digit,
    required this.active,
    required this.error,
  });
  final String digit;
  final bool active;
  final bool error;

  @override
  Widget build(BuildContext context) {
    final border = error
        ? RifloColors.danger
        : active
        ? RifloColors.accent
        : RifloColorsX.hairline;
    return AnimatedContainer(
      duration: RifloMotion.snappyFast,
      width: RifloSpacingX.pinBoxWidth,
      height: RifloSpacingX.pinBoxHeight,
      decoration: ShapeDecoration(
        shape: RifloRadius.shape(RifloRadius.control).copyWith(
          side: BorderSide(color: border, width: active || error ? 1.5 : 1),
        ),
        color: digit.isEmpty
            ? RifloColors.glassFill
            : RifloColors.glassFillStrong,
      ),
      child: Center(child: Text(digit, style: RifloTypography.pinDigit)),
    );
  }
}

Future<bool?> showConnectByIdentitySheet(
  BuildContext context,
  RifloDirectory directory,
) {
  return showDialog<bool>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.55),
    builder: (_) => ConnectByIdentitySheet(directory: directory),
  );
}

class ConnectByIdentitySheet extends StatefulWidget {
  const ConnectByIdentitySheet({super.key, required this.directory});
  final RifloDirectory directory;

  @override
  State<ConnectByIdentitySheet> createState() => _ConnectByIdentitySheetState();
}

class _ConnectByIdentitySheetState extends State<ConnectByIdentitySheet> {
  final TextEditingController _id = TextEditingController();
  final TextEditingController _pin = TextEditingController();
  String? _error;
  bool _working = false;

  bool get _validId => RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(_id.text.trim());
  bool get _validPin => RegExp(r'^[0-9]{6}$').hasMatch(_pin.text.trim());

  Future<void> _connect() async {
    if (!_validId || !_validPin || _working) return;
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      await widget.directory.pairRemote(
        _id.text.trim().toLowerCase(),
        _pin.text.trim(),
      );
      if (mounted) Navigator.of(context).pop(true);
    } on PairingException catch (error) {
      if (mounted) {
        setState(() {
          _working = false;
          _error = error.userMessage;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _working = false;
          _error = '${S.pairingFailed} $error';
        });
      }
    }
  }

  @override
  void dispose() {
    _id.dispose();
    _pin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: RifloSpacingX.connectSheetWidth,
        ),
        child: GlassCard(
          radius: RifloRadius.hero,
          padding: const EdgeInsets.all(RifloSpacing.sheetPadding),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.language,
                      color: RifloColors.accent,
                      size: 26,
                    ),
                    const SizedBox(width: RifloSpacingX.x10),
                    Text(
                      S.connectRemoteDevice,
                      style: RifloTypography.sheetTitle,
                    ),
                  ],
                ),
                const SizedBox(height: RifloSpacingX.x8),
                Text(
                  S.remoteIdentityHelp,
                  style: RifloTypography.body.copyWith(
                    color: RifloColors.textSecondary,
                  ),
                ),
                const SizedBox(height: RifloSpacingX.x18),
                Text(
                  S.deviceIdentityLabel,
                  style: RifloTypography.captionSemibold,
                ),
                const SizedBox(height: RifloSpacingX.x6),
                _SheetField(
                  controller: _id,
                  monospace: true,
                  maxLength: 64,
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: RifloSpacingX.x14),
                Text(
                  S.pairingCodeLabel,
                  style: RifloTypography.captionSemibold,
                ),
                const SizedBox(height: RifloSpacingX.x6),
                _SheetField(
                  controller: _pin,
                  keyboardType: TextInputType.number,
                  maxLength: 6,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  onChanged: (_) => setState(() {}),
                ),
                if (_error != null) ...[
                  const SizedBox(height: RifloSpacingX.x10),
                  Text(
                    _error!,
                    style: RifloTypography.callout.copyWith(
                      color: RifloColors.danger,
                    ),
                  ),
                ],
                const SizedBox(height: RifloSpacingX.x20),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    RifloButton(
                      label: S.cancel,
                      onPressed: _working
                          ? null
                          : () => Navigator.of(context).pop(false),
                    ),
                    const SizedBox(width: RifloSpacingX.x10),
                    RifloButton(
                      label: S.connect,
                      prominent: true,
                      busy: _working,
                      onPressed: _validId && _validPin ? _connect : null,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SheetField extends StatelessWidget {
  const _SheetField({
    required this.controller,
    this.keyboardType,
    this.maxLength,
    this.inputFormatters,
    this.monospace = false,
    this.onChanged,
  });

  final TextEditingController controller;
  final TextInputType? keyboardType;
  final int? maxLength;
  final List<TextInputFormatter>? inputFormatters;
  final bool monospace;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      keyboardType: keyboardType,
      maxLength: maxLength,
      inputFormatters: inputFormatters,
      onChanged: onChanged,
      style: monospace
          ? RifloTypography.mono.copyWith(fontSize: 12)
          : RifloTypography.body,
      decoration: InputDecoration(
        counterText: '',
        filled: true,
        fillColor: RifloColors.inputFill,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 13,
          vertical: 12,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(RifloRadius.control),
          borderSide: const BorderSide(color: RifloColors.glassBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(RifloRadius.control),
          borderSide: const BorderSide(color: RifloColors.accent),
        ),
      ),
    );
  }
}
