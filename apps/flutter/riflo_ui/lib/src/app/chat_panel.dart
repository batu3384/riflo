// ignore_for_file: prefer_initializing_formals — cross-library
// constructor injection; private named param cagiran tarafta erisilemez.

import 'package:material_ui/material_ui.dart';

import '../theme/riflo_theme.dart';
import 'riflo_strings.dart';
import 'riflo_widgets.dart';

/// Tek sohbet mesaji. [failed] gonderim hatasi — apple client `try?` ile
/// yutuyordu; slice B sozlesmesi hata yuzeyleme gerektirir.
class ChatMessage {
  ChatMessage({required this.text, required this.fromMe});

  final String text;
  final bool fromMe;
  bool failed = false;
}

/// Oturum ici sohbet durumu — apple RemoteSession chat parity'si:
/// 200 mesaj tavani, panel kapaliyken okunmamiz rozeti, trim bos mesaj gitmez.
/// Hata yuzeyleme: gonderim basarisizsa mesaj failed isaretlenir, kullaniciya
/// panele yansir (sessiz kayip yok).
class ChatController extends ChangeNotifier {
  ChatController({required Future<void> Function(String text) send})
    : _send = send;

  final Future<void> Function(String text) _send;

  final List<ChatMessage> messages = [];
  int _unread = 0;
  bool _panelOpen = false;

  int get unread => _unread;
  bool get panelOpen => _panelOpen;

  /// Host'tan gelen mesaj — panel kapaliysa rozet artar.
  void receive(String text) {
    messages.add(ChatMessage(text: text, fromMe: false));
    if (messages.length > 200) messages.removeRange(0, messages.length - 200);
    if (!_panelOpen) _unread += 1;
    notifyListeners();
  }

  /// Optimistic yerel ekleme; gonderim hatasi mesaj uzerinde isaretlenir.
  void send(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    final message = ChatMessage(text: trimmed, fromMe: true);
    messages.add(message);
    if (messages.length > 200) messages.removeRange(0, messages.length - 200);
    notifyListeners();
    _send(trimmed).catchError((_) {
      message.failed = true;
      notifyListeners();
    });
  }

  void markRead() {
    if (_unread == 0) return;
    _unread = 0;
    notifyListeners();
  }

  void setPanelOpen(bool open) {
    _panelOpen = open;
    if (open) markRead();
  }

  /// Yeni oturumda gecmis tasiyici degildir — apple parity: mesajlar oturum
  /// kapsamli, reconnect'te korunur (host paneli de oyle); tam reset yalnizca
  /// yeni cihaz oturumunda.
  void reset() {
    messages.clear();
    _unread = 0;
    _panelOpen = false;
    notifyListeners();
  }
}

/// Sohbet butonu rozeti — 9 ustu "9+" (apple ChatBadge parity).
class ChatBadge extends StatelessWidget {
  const ChatBadge({super.key, required this.count});
  final int count;

  @override
  Widget build(BuildContext context) {
    if (count <= 0) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: const BoxDecoration(
        color: RifloColors.danger,
        shape: BoxShape.circle,
      ),
      child: Text(
        count > 9 ? '9+' : '$count',
        style: const TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: RifloColors.textBright,
          height: 1,
        ),
      ),
    );
  }
}

/// Sohbet paneli — apple ChatPanel replikasi. Webui'nin gizli-container
/// bug'inin karsiti: panel acildiginda gorunur overlay olarak render edilir,
/// hicbir zaman display:none turu bir kapsayiciya gomulmez.
class ChatPanel extends StatefulWidget {
  const ChatPanel({super.key, required this.controller});

  final ChatController controller;

  @override
  State<ChatPanel> createState() => _ChatPanelState();
}

class _ChatPanelState extends State<ChatPanel> {
  final TextEditingController _draft = TextEditingController();
  final ScrollController _scroll = ScrollController();
  final FocusNode _inputFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.controller.setPanelOpen(true);
      _inputFocus.requestFocus();
    });
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() {});
    // yeni mesajda alta kaydir — panel acikken gelen mesajlar okunmus sayilir
    if (widget.controller.panelOpen) widget.controller.markRead();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: RifloMotion.snappy,
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChanged);
    widget.controller.setPanelOpen(false);
    _draft.dispose();
    _scroll.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  void _send() {
    final text = _draft.text.trim();
    if (text.isEmpty) return;
    widget.controller.send(text);
    _draft.clear();
    _inputFocus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final messages = widget.controller.messages;
    return SizedBox(
      width: 340,
      height: 400,
      child: Column(
        children: [
          Expanded(
            child: messages.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.chat_bubble_outline_rounded,
                            size: 28,
                            color: RifloColors.accent,
                          ),
                          const SizedBox(height: 10),
                          Text(
                            S.chatEmptyTitle,
                            style: RifloTypography.headline,
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            S.chatEmptyDetail,
                            style: RifloTypography.callout.copyWith(
                              color: RifloColors.textSecondary,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    ),
                  )
                : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.all(14),
                    itemCount: messages.length,
                    itemBuilder: (context, index) =>
                        _ChatBubble(message: messages[index]),
                  ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: Container(
                    decoration: const ShapeDecoration(
                      shape: RifloRadius.capsule,
                      color: RifloColors.inputFill,
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: TextField(
                      controller: _draft,
                      focusNode: _inputFocus,
                      style: RifloTypography.body.copyWith(
                        color: RifloColors.textBright,
                      ),
                      decoration: InputDecoration(
                        hintText: S.chatMessagePlaceholder,
                        hintStyle: RifloTypography.body.copyWith(
                          color: RifloColors.textTertiary,
                        ),
                        border: InputBorder.none,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          vertical: 10,
                        ),
                      ),
                      minLines: 1,
                      maxLines: 4,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Pressable(
                  onPressed: _send,
                  child: GlassCircle(
                    size: 36,
                    tint: RifloColors.accent,
                    tintOpacity: 0.5,
                    child: const Icon(
                      Icons.arrow_upward_rounded,
                      size: 16,
                      color: RifloColors.textBright,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ChatBubble extends StatelessWidget {
  const _ChatBubble({required this.message});

  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    final fromMe = message.fromMe;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        mainAxisAlignment: fromMe
            ? MainAxisAlignment.end
            : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Flexible(
            child: Container(
              margin: EdgeInsets.only(
                left: fromMe ? 48 : 0,
                right: fromMe ? 0 : 48,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: ShapeDecoration(
                shape: RifloRadius.shape(18),
                color: fromMe
                    ? RifloColors.accent
                    : RifloColors.textBright.withValues(alpha: 0.10),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Flexible(
                    child: SelectableText(
                      message.text,
                      style: RifloTypography.body.copyWith(
                        color: RifloColors.textBright,
                      ),
                    ),
                  ),
                  if (message.failed) ...[
                    const SizedBox(width: 6),
                    Tooltip(
                      message: S.chatSendFailed,
                      child: const Icon(
                        Icons.error_outline_rounded,
                        size: 14,
                        color: RifloColors.danger,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
