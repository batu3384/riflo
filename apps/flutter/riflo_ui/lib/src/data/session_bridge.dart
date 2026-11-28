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

  // FAZ4-d: dosya aktarimi. send* transfer id'yi hemen doner; ilerleme ve
  // bitis [FileProgressEvent] event'leriyle akar (tek slot degil, id bazli).
  Future<int> sendFile(String path);
  Future<int> sendFileInto(String path, String directory);
  Future<void> acceptFile(int transferId, String destPath);
  Future<void> rejectFile(int transferId);
  Future<RemoteDirectoryListing> listDirectory(String path);
  Future<void> pullFile(String path);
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

/// Alici tarafinda karar bekleyen dosya teklifi. Accept/reject transfer id ile
/// geri gonderilir; eszamanli teklifler birbirini ezmez.
final class FileOfferEvent extends SessionEvent {
  const FileOfferEvent(this.transferId, this.name, this.size);
  final int transferId;
  final String name;
  final int size;
}

/// Dosya aktarim ilerleme/bitis olayi.
/// direction: 0=receive, 1=send. status receive icin core semantigi
/// (0=devam,1=tamam,-1=hata,-2=iptal); send-done icin 0=tamam,-3=hata,-4=reject.
final class FileProgressEvent extends SessionEvent {
  const FileProgressEvent({
    required this.transferId,
    required this.done,
    required this.total,
    required this.status,
    required this.isSend,
    required this.terminal,
  });
  final int transferId;
  final int done;
  final int total;
  final int status;
  final bool isSend;
  final bool terminal;
}

final class CursorPositionEvent extends SessionEvent {
  const CursorPositionEvent(this.x, this.y);
  final int x;
  final int y;
}

final class CursorShapeEvent extends SessionEvent {
  const CursorShapeEvent(this.hash);
  final int hash;
}

final class CursorBitmapEvent extends SessionEvent {
  const CursorBitmapEvent({
    required this.hash,
    required this.hotspotX,
    required this.hotspotY,
    required this.width,
    required this.height,
    required this.rgba,
  });
  final int hash;
  final int hotspotX;
  final int hotspotY;
  final int width;
  final int height;
  final List<int> rgba;
}

final class RemoteFileEntry {
  const RemoteFileEntry({
    required this.name,
    required this.path,
    required this.isDirectory,
    required this.size,
  });
  final String name;
  final String path;
  final bool isDirectory;
  final int size;
}

final class RemoteDirectoryListing {
  const RemoteDirectoryListing({required this.path, required this.entries});
  final String path;
  final List<RemoteFileEntry> entries;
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
      case 'file_offer':
        return FileOfferEvent(dto.transferId, dto.name, dto.size.toInt());
      case 'file_recv_progress':
        return FileProgressEvent(
          transferId: dto.transferId,
          done: dto.done.toInt(),
          total: dto.total.toInt(),
          status: dto.status,
          isSend: false,
          terminal: dto.status != 0,
        );
      case 'file_send_progress':
        return FileProgressEvent(
          transferId: dto.transferId,
          done: dto.done.toInt(),
          total: dto.total.toInt(),
          status: 0,
          isSend: true,
          terminal: false,
        );
      case 'file_send_done':
        return FileProgressEvent(
          transferId: dto.transferId,
          done: dto.done.toInt(),
          total: dto.total.toInt(),
          status: dto.status,
          isSend: true,
          terminal: true,
        );
      case 'cursor_position':
        return CursorPositionEvent(dto.x, dto.y);
      case 'cursor_shape':
        return CursorShapeEvent(dto.hash.toInt());
      case 'cursor_bitmap':
        return CursorBitmapEvent(
          hash: dto.hash.toInt(),
          hotspotX: dto.hotspotX,
          hotspotY: dto.hotspotY,
          width: dto.width,
          height: dto.height,
          rgba: dto.rgba,
        );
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

  @override
  Future<int> sendFile(String path) => frb.sessionSendFile(path: path);

  @override
  Future<int> sendFileInto(String path, String directory) =>
      frb.sessionSendFileInto(path: path, directory: directory);

  @override
  Future<void> acceptFile(int transferId, String destPath) =>
      frb.sessionFileAccept(transferId: transferId, destPath: destPath);

  @override
  Future<void> rejectFile(int transferId) =>
      frb.sessionFileReject(transferId: transferId);

  @override
  Future<RemoteDirectoryListing> listDirectory(String path) async {
    final listing = await frb.sessionListDirectory(path: path);
    return RemoteDirectoryListing(
      path: listing.path,
      entries: [
        for (final entry in listing.entries)
          RemoteFileEntry(
            name: entry.name,
            path: joinRemotePath(listing.path, entry.name),
            isDirectory: entry.isDir,
            size: entry.size.toInt(),
          ),
      ],
    );
  }

  @override
  Future<void> pullFile(String path) => frb.sessionPullFile(path: path);
}

/// Platformlar arasi remote path birlestirme — host tarafi canonical path'i
/// kendi separatoruyle doner; hem POSIX hem Windows kokleri icin son segmente
/// guvenli sekilde ekler.
String joinRemotePath(String base, String name) {
  if (base.isEmpty) return name;
  final separator = base.contains('\\') ? '\\' : '/';
  if (base.endsWith('/') || base.endsWith('\\')) return '$base$name';
  return '$base$separator$name';
}
