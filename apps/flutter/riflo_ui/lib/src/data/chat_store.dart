// ignore_for_file: prefer_initializing_formals — cross-library
// constructor injection; private named param cagiran tarafta erisilemez.

import 'package:flutter/foundation.dart';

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
/// panele yansir (sessizlik yok).
///
/// Client oturumu ve host tarafi ayni sinifi kullanir (apple ChatStore/RemoteSession
/// parity'si); fark yalnizca send callback'inin baglandigi transporttur.
class ChatController extends ChangeNotifier {
  ChatController({required Future<void> Function(String text) send})
    : _send = send;

  final Future<void> Function(String text) _send;

  final List<ChatMessage> messages = [];
  int _unread = 0;
  bool _panelOpen = false;

  int get unread => _unread;
  bool get panelOpen => _panelOpen;

  /// Karsi taraftan gelen mesaj — panel kapaliysa rozet artar.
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
  /// yeni cihaz oturumunda (host tarafinda: son istemci oturumu kapandiginda).
  void reset() {
    messages.clear();
    _unread = 0;
    _panelOpen = false;
    notifyListeners();
  }
}
