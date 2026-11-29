// ignore_for_file: prefer_initializing_formals — cross-library
// constructor injection; private named param cagiran tarafta erisilemez.

import 'package:material_ui/material_ui.dart';

import '../data/session_bridge.dart';
import '../theme/riflo_theme.dart';
import 'riflo_strings.dart';
import 'riflo_widgets.dart';

/// Span ("Tumu") monitor id'si — protokolde 255.
/// WINDOWS HOSTLAR SPAN DESTEKLEMEZ (ledger karari): Tumu secenegi yalniz
/// macOS hostlarda gosterilir. Monitor id 0 gecerli bir monitordur — hicbir
/// yerde sentinel olarak kullanilmaz; secimsiz durum null'dur.
const int kSpanMonitorId = 255;

/// Monitor secim durumu — apple RemoteSession monitor parity'si.
///
/// Anti-bug sozlesmeleri:
/// 1. [activeMonitorId] NULLABLE: 0 gecerli monitor id'sidir, "secim yok"
///    ancak null olabilir. Sentinel kullanmak yasak.
/// 2. Host monitor listesini baglanti basina birden cok kez gonderir (Windows
///    host 3 kopya) — liste kullanici secimini ASLA ezmez. Varsayilan yalnizca
///    ilk cok-ekranli listeye ve yalniz kullanici hic secim yapmadıysa yazilir.
/// 3. Reconnect sonrasi host varsayilana doner; kullanici secimi yeniden
///    gonderilir ([resendUserSelection]).
class MonitorSelection extends ChangeNotifier {
  MonitorSelection({
    required this.isWindowsHost,
    required Future<void> Function(int monitorId) send,
  }) : _send = send;

  final bool isWindowsHost;
  final Future<void> Function(int monitorId) _send;

  List<MonitorInfoData> _monitors = const [];
  int? _activeMonitorId;
  bool _userDidSelect = false;
  bool _defaultApplied = false;

  List<MonitorInfoData> get monitors => _monitors;

  /// null: kullanici/host varsayilani disinda henuz bir secim bilinmiyor.
  /// 0 gecerli degerdir — sentinel degildir.
  int? get activeMonitorId => _activeMonitorId;
  bool get userDidSelect => _userDidSelect;

  /// Picker'in gosterilmesi icin birden cok monitor sart (apple parity).
  bool get hasMultiple => _monitors.length > 1;

  /// "Tumu" secenegi gorunur mu — Windows host span desteklemez.
  bool get showSpan => !isWindowsHost;

  /// Gelen monitor listesi. Kullanici secimine HICBIR kosulda dokunmaz;
  /// varsayilani yalniz ilk cok-ekranli listeye bir kez yazar.
  ///
  /// Varsayilan goruntuleme: macOS host cok ekranda span capture ile baslar
  /// (HostController startSpanPipeline) — picker 255 gosterir. Windows host
  /// output 0 yakalar — picker monitor_id 0'i (yoksa ilk kaydi) gosterir.
  /// Bu yalnizca GORUNTULEME varsayilanidir; host'a hicbir sey gonderilmez.
  void applyMonitorList(List<MonitorInfoData> list) {
    _monitors = List.unmodifiable(list);
    if (list.length > 1 && !_userDidSelect && !_defaultApplied) {
      _defaultApplied = true;
      if (isWindowsHost) {
        final hasZero = list.any((m) => m.monitorId == 0);
        _activeMonitorId = hasZero ? 0 : list.first.monitorId;
      } else {
        _activeMonitorId = kSpanMonitorId;
      }
    }
    notifyListeners();
  }

  /// Kullanici picker'dan secti — wire'a gonderilir.
  Future<void> select(int monitorId) async {
    _userDidSelect = true;
    _activeMonitorId = monitorId;
    notifyListeners();
    await _send(monitorId);
  }

  /// Reconnect sonrasi: host monitoru varsayilana dondurur ama picker eskiyi
  /// gosterir — kullanici secimi her baglantida yeniden gonderilir
  /// (apple didConnect parity'si). Kullanici hic secim yapmadiysa no-op.
  Future<void> resendUserSelection() async {
    if (!_userDidSelect) return;
    final id = _activeMonitorId;
    if (id == null) return;
    await _send(id);
  }

  /// Yeni oturum icin sifirlama — kullanici secimi ve varsayilan bayragi
  /// oturum kapsamindadir; yeniden baglanilirken liste yeniden gelecek.
  /// Dikkat: kullanici secimi KORUNUR (reconnect restore senaryosu), yalnizca
  /// liste ve varsayilan-uygulama bayragi yenilenir.
  void resetForReconnect() {
    _monitors = const [];
    _defaultApplied = false;
    notifyListeners();
  }
}

// --- picker UI ---

/// Monitor secim popover'i — macOS SessionOptionsMenu picker bolumu replikasi.
/// "Ekran N · WxH" satirlari + (yalniz macOS host) "Tumu".
class MonitorPicker extends StatelessWidget {
  const MonitorPicker({super.key, required this.selection});

  final MonitorSelection selection;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: selection,
      builder: (context, _) {
        if (!selection.hasMultiple) return const SizedBox.shrink();
        return Pressable(
          onPressed: () => _showPopover(context),
          child: GlassCircle(
            size: 32,
            child: const Icon(
              Icons.desktop_windows_outlined,
              size: 15,
              color: RifloColors.textBright,
            ),
          ),
        );
      },
    );
  }

  void _showPopover(BuildContext context) {
    final overlay = Overlay.of(context);
    final box = context.findRenderObject() as RenderBox?;
    if (box == null) return;
    final position = box.localToGlobal(Offset.zero);
    late OverlayEntry entry;
    entry = OverlayEntry(
      builder: (context) => _MonitorPopover(
        selection: selection,
        anchor: Rect.fromLTWH(
          position.dx,
          position.dy,
          box.size.width,
          box.size.height,
        ),
        onDismiss: () => entry.remove(),
      ),
    );
    overlay.insert(entry);
  }
}

class _MonitorPopover extends StatelessWidget {
  const _MonitorPopover({
    required this.selection,
    required this.anchor,
    required this.onDismiss,
  });

  final MonitorSelection selection;
  final Rect anchor;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onDismiss,
          child: const SizedBox.expand(),
        ),
        Positioned(
          left: anchor.left - 90,
          top: anchor.bottom + 8,
          child: GestureDetector(
            onTap: () {},
            // Giris animasyonu — showGlassPopover ile ayni dil: fade +
            // 0.96->1 scale, snappyFast. TweenAnimationBuilder ilk frame'de
            // begin'den baslar; entrance icin istenen davranis tam olarak bu.
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : RifloMotion.snappyFast,
              curve: Curves.easeOut,
              builder: (context, t, child) => Opacity(
                opacity: t,
                child: Transform.scale(
                  scale: 0.96 + 0.04 * t,
                  alignment: Alignment.topCenter,
                  child: child,
                ),
              ),
              child: GlassSurface(
                radius: RifloRadius.control,
                shadows: RifloGlass.cardShadow,
                child: AnimatedBuilder(
                  animation: selection,
                  builder: (context, _) {
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (selection.showSpan)
                        _MonitorRow(
                          label: S.monitorAll,
                          selected: selection.activeMonitorId == kSpanMonitorId,
                          onTap: () => _pick(kSpanMonitorId),
                        ),
                      for (final monitor in selection.monitors)
                        _MonitorRow(
                          label:
                              '${S.monitorScreen} ${monitor.monitorId + 1} · '
                              '${monitor.width}×${monitor.height}',
                          selected:
                              selection.activeMonitorId == monitor.monitorId,
                          onTap: () => _pick(monitor.monitorId),
                        ),
                    ],
                  );
                  },
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  void _pick(int monitorId) {
    onDismiss();
    // secim hatasi oturum kopmasi disinda beklenmez — secim state'i zaten
    // optimistic yazildi, hata sessizce yutulmaz: reopen'da liste tekrar gelir
    selection.select(monitorId).catchError((_) {});
  }
}

class _MonitorRow extends StatelessWidget {
  const _MonitorRow({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Pressable.builder(
      onPressed: onTap,
      builder: (context, hover) {
        return Container(
          width: 210,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          // Hover'da satir dolgusu guclenir — glass hover dilinin
          // popover-ici esdegeri (satirlar cam yuzey icinde oldugu icin
          // duz renk lerp'i; ek cam katmani gereksiz blur olurdu).
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            color: Color.lerp(
              const Color(0x00000000),
              RifloColors.glassFillStrong,
              hover,
            ),
          ),
          child: Row(
            children: [
              Icon(
                selected ? Icons.check_circle : Icons.circle_outlined,
                size: 13,
                color: selected ? RifloColors.accent : RifloColors.textTertiary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  style: RifloTypography.callout.copyWith(
                    color: selected
                        ? RifloColors.textBright
                        : RifloColors.textPrimary,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
