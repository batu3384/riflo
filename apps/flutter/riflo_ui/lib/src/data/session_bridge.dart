import '../rust/api.dart' as frb;

/// Oturum-bazli backend sozlesmesi — directory-seviye [RifloBackend]'den ayri:
/// bu yuzey bir bagli oturumun input/chat/monitor/pano/metrik trafikligini yapar.
/// Widget testleri sahte implementasyonla calisir; production FRB implementasyonu.
///
/// KRITIK input ordering sozlesmesi: [sendInput] cagrilari ard arda zincirlenir
/// (controller tarafinda) ve her batch ici sira korunur. Rust tarafi tek FIFO
/// kanaldan wire'a yazar — tik/hareket/tus sirasi asla karisamaz. Bu yuzden
/// butun input turleri TEK metottan akar; ayri sendMouse/sendKey metotlari
/// olsaydi turler arasi siralama kaybolurdu (apple client'in inputQueue ile
/// cozdugu bug sinifi).
abstract interface class RifloSessionBridge {
  /// Host'tan gelen oturum ici olaylar: monitor listesi, chat, pano.
  Stream<SessionEvent> watchEvents();

  /// Sirali input gonderimi — batch icindeki sira wire sirasidir.
  Future<void> sendInput(List<SessionInputEvent> events);

  /// Monitor secimi — monitorId protokol u8'i; 255 span (yalniz macOS host).
  Future<void> selectMonitor(int monitorId);

  /// Kalite profili: 0=Akici 1=Dengeli 2=Keskin.
  Future<void> setQuality(int qualityProfile);

  Future<void> sendChat(String text);
  Future<void> sendClipboardText(String text);

  /// Ag gecikmesi ms — olculemezse negatif.
  Future<double> measureRttMs();
}

// --- input olay modeli ---

sealed class SessionInputEvent {
  const SessionInputEvent();
}

/// Normalize mutlak konum — 0..65535, aktif monitorun video icerik rect'i icinde.
/// Asla piksel degil: webui'nin oldurucu bug'i piksel gondermekti.
final class InputMove extends SessionInputEvent {
  const InputMove(this.x, this.y);
  final int x;
  final int y;
}

/// button: 0=sol 1=sag 2=orta 3=X1(geri) 4=X2(ileri) — protokol sirasi.
final class InputButton extends SessionInputEvent {
  const InputButton(this.button, this.down);
  final int button;
  final bool down;
}

/// dx/dy protokol birimi: satirin 1/10'u. Pozitif dy yukari kaydirma.
final class InputScroll extends SessionInputEvent {
  const InputScroll(this.dx, this.dy);
  final int dx;
  final int dy;
}

/// usageId: HID kullanimi ya da UNICODE_KEY_FLAG|codepoint metin tusu.
final class InputKey extends SessionInputEvent {
  const InputKey(this.usageId, this.down);
  final int usageId;
  final bool down;
}

// --- host -> client oturum olaylari ---

sealed class SessionEvent {
  const SessionEvent();
}

final class MonitorInfoData {
  const MonitorInfoData({
    required this.monitorId,
    required this.width,
    required this.height,
    required this.refreshMhz,
    required this.scaleX100,
    required this.positionX,
    required this.positionY,
    required this.primary,
  });

  final int monitorId;
  final int width;
  final int height;
  final int refreshMhz;
  final int scaleX100;
  final int positionX;
  final int positionY;
  final bool primary;

  @override
  bool operator ==(Object other) =>
      other is MonitorInfoData &&
      other.monitorId == monitorId &&
      other.width == width &&
      other.height == height &&
      other.refreshMhz == refreshMhz &&
      other.scaleX100 == scaleX100 &&
      other.positionX == positionX &&
      other.positionY == positionY &&
      other.primary == primary;

  @override
  int get hashCode => Object.hash(
    monitorId,
    width,
    height,
    refreshMhz,
    scaleX100,
    positionX,
    positionY,
    primary,
  );
}

/// Host monitor listesi — baglanti basina birden cok kez gelebilir (Windows
/// host 3 kopya gonderir). Dinleyici kullanici secimini EZMEMEKLE yukumlu.
final class MonitorListEvent extends SessionEvent {
  const MonitorListEvent(this.monitors);
  final List<MonitorInfoData> monitors;
}

final class ChatReceivedEvent extends SessionEvent {
  const ChatReceivedEvent(this.text);
  final String text;
}

final class ClipboardTextEvent extends SessionEvent {
  const ClipboardTextEvent(this.text);
  final String text;
}

/// v1: metin panosu disinda bilgi amacli tasiyici — UI tarafi imaji yoksayar.
final class ClipboardPngEvent extends SessionEvent {
  const ClipboardPngEvent(this.byteLength);
  final int byteLength;
}

// --- FRB implementasyonu ---

class FrbSessionBridge implements RifloSessionBridge {
  const FrbSessionBridge();

  @override
  Stream<SessionEvent> watchEvents() => frb.watchSessionEvents().map((dto) {
    switch (dto.kind) {
      case 'monitors':
        return MonitorListEvent([
          for (final m in dto.monitors)
            MonitorInfoData(
              monitorId: m.monitorId,
              width: m.width,
              height: m.height,
              refreshMhz: m.refreshMhz,
              scaleX100: m.scaleX100,
              positionX: m.positionX,
              positionY: m.positionY,
              primary: m.primary,
            ),
        ]);
      case 'chat':
        return ChatReceivedEvent(dto.text);
      case 'clipboard_text':
        return ClipboardTextEvent(dto.text);
      default:
        return ClipboardPngEvent(dto.png.length);
    }
  });

  @override
  Future<void> sendInput(List<SessionInputEvent> events) {
    final dtos = [
      for (final event in events)
        switch (event) {
          InputMove(:final x, :final y) => frb.InputEventDto(
            kind: 'move',
            x: x,
            y: y,
            button: 0,
            down: false,
            usageId: 0,
          ),
          InputButton(:final button, :final down) => frb.InputEventDto(
            kind: 'button',
            x: 0,
            y: 0,
            button: button,
            down: down,
            usageId: 0,
          ),
          InputScroll(:final dx, :final dy) => frb.InputEventDto(
            kind: 'scroll',
            x: dx,
            y: dy,
            button: 0,
            down: false,
            usageId: 0,
          ),
          InputKey(:final usageId, :final down) => frb.InputEventDto(
            kind: 'key',
            x: 0,
            y: 0,
            button: 0,
            down: down,
            usageId: usageId,
          ),
        },
    ];
    return frb.sendInputEvents(events: dtos);
  }

  @override
  Future<void> selectMonitor(int monitorId) =>
      frb.sessionSelectMonitor(monitorId: monitorId);

  @override
  Future<void> setQuality(int qualityProfile) =>
      frb.sessionSetQuality(profile: qualityProfile);

  @override
  Future<void> sendChat(String text) => frb.sessionSendChat(text: text);

  @override
  Future<void> sendClipboardText(String text) =>
      frb.sessionSendClipboardText(text: text);

  @override
  Future<double> measureRttMs() => frb.sessionMeasureRttMs();
}
