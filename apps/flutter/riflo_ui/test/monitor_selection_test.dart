import 'package:flutter_test/flutter_test.dart';
import 'package:riflo_ui/src/app/monitor_picker.dart';
import 'package:riflo_ui/src/data/session_bridge.dart';

MonitorInfoData monitor(int id, {bool primary = false}) => MonitorInfoData(
  monitorId: id,
  width: 1920,
  height: 1080,
  refreshMhz: 60000,
  scaleX100: 100,
  positionX: id * 1920,
  positionY: 0,
  primary: primary,
);

void main() {
  group('MonitorSelection state machine', () {
    test('baslangicta secim NULL — 0 sentinel degil', () {
      final sel = MonitorSelection(isWindowsHost: true, send: (_) async {});
      expect(sel.activeMonitorId, isNull);
      expect(sel.userDidSelect, isFalse);
    });

    test('windows host ilk cok-ekranli listede monitor 0 varsayilan gosterir', () {
      final sel = MonitorSelection(isWindowsHost: true, send: (_) async {});
      sel.applyMonitorList([monitor(0, primary: true), monitor(1)]);
      expect(sel.activeMonitorId, 0);
      expect(sel.userDidSelect, isFalse);
    });

    test('macos host ilk cok-ekranli listede span 255 varsayilan gosterir', () {
      final sel = MonitorSelection(isWindowsHost: false, send: (_) async {});
      sel.applyMonitorList([monitor(0, primary: true), monitor(1)]);
      expect(sel.activeMonitorId, kSpanMonitorId);
    });

    test('tek monitorlu liste varsayilan uretmez', () {
      final sel = MonitorSelection(isWindowsHost: true, send: (_) async {});
      sel.applyMonitorList([monitor(0, primary: true)]);
      expect(sel.activeMonitorId, isNull);
      expect(sel.hasMultiple, isFalse);
    });

    test('KRITIK: host listesi 3x gonderse kullanici secimi ezilmez', () async {
      // Windows host 400/1200/2000ms'de uc kopya gonderir — stomp senaryosu.
      final sel = MonitorSelection(isWindowsHost: true, send: (_) async {});
      final list = [monitor(0, primary: true), monitor(1), monitor(2)];
      sel.applyMonitorList(list);
      await sel.select(1);
      sel.applyMonitorList(list);
      sel.applyMonitorList(list);
      sel.applyMonitorList(list);
      expect(sel.activeMonitorId, 1);
      expect(sel.userDidSelect, isTrue);
    });

    test('secim oncesi ikinci liste varsayilani degistirmez', () {
      final sel = MonitorSelection(isWindowsHost: true, send: (_) async {});
      sel.applyMonitorList([monitor(0, primary: true), monitor(1)]);
      sel.applyMonitorList([monitor(0, primary: true), monitor(1), monitor(2)]);
      expect(sel.activeMonitorId, 0); // hala ilk varsayilan
    });

    test('monitor 0 gecerli secimdir — sentinel degil', () async {
      final sent = <int>[];
      final sel = MonitorSelection(
        isWindowsHost: false,
        send: (id) async => sent.add(id),
      );
      sel.applyMonitorList([monitor(0), monitor(1)]);
      await sel.select(0);
      expect(sel.activeMonitorId, 0);
      expect(sent, [0]);
    });

    test('secim wire a gonderilir', () async {
      final sent = <int>[];
      final sel = MonitorSelection(
        isWindowsHost: true,
        send: (id) async => sent.add(id),
      );
      await sel.select(1);
      expect(sent, [1]);
    });

    test('resendUserSelection: kullanici secimi reconnectte yeniden gider', () async {
      final sent = <int>[];
      final sel = MonitorSelection(
        isWindowsHost: false,
        send: (id) async => sent.add(id),
      );
      await sel.select(2);
      sent.clear();
      await sel.resendUserSelection();
      expect(sent, [2]);
    });

    test('resendUserSelection: hic secim yoksa no-op', () async {
      final sent = <int>[];
      final sel = MonitorSelection(
        isWindowsHost: true,
        send: (id) async => sent.add(id),
      );
      await sel.resendUserSelection();
      expect(sent, isEmpty);
    });

    test('span secenegi windows hostta gizli, macosta gorunur', () {
      final win = MonitorSelection(isWindowsHost: true, send: (_) async {});
      final mac = MonitorSelection(isWindowsHost: false, send: (_) async {});
      expect(win.showSpan, isFalse);
      expect(mac.showSpan, isTrue);
    });

    test('resetForReconnect listeyi temizler, kullanici secimi korunur', () async {
      final sel = MonitorSelection(isWindowsHost: true, send: (_) async {});
      sel.applyMonitorList([monitor(0, primary: true), monitor(1)]);
      await sel.select(1);
      sel.resetForReconnect();
      expect(sel.monitors, isEmpty);
      expect(sel.activeMonitorId, 1); // secim korunur
      // yeniden liste gelince varsayilan YENIDEN uygulanmaz — secim var
      sel.applyMonitorList([monitor(0, primary: true), monitor(1)]);
      expect(sel.activeMonitorId, 1);
    });
  });
}
