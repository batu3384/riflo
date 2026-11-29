// UX-STATUS-MODEL R4/R6 copy ve count semantics testleri.

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:riflo_ui/src/app/riflo_l10n.dart';
import 'package:riflo_ui/src/app/riflo_strings.dart';
import 'package:riflo_ui/src/app/riflo_widgets.dart';
import 'package:riflo_ui/src/app/tray_status.dart';
import 'package:riflo_ui/src/data/device_model.dart';

RifloDevice device({
  bool paired = true,
  bool online = false,
  int lastUsed = 0,
}) => RifloDevice(
  id: 'peer',
  name: 'Test PC',
  platform: DevicePlatform.windows,
  isPaired: paired,
  addresses: online ? const ['192.168.1.10:4433'] : const [],
  lastUsedUnix: lastUsed,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late String savedPreference;

  setUp(() {
    savedPreference = RifloL10n.instance.preference;
    RifloL10n.debugStore = L10nMemoryStore();
    RifloL10n.instance.debugSetPreference('en');
  });

  tearDown(() {
    RifloL10n.instance.debugSetPreference(savedPreference);
    RifloL10n.debugStore = null;
  });

  group('R6 library count semantics', () {
    test('summary yalniz paired cihazlari sayar — nearby dedupe disi', () {
      expect(
        librarySummaryText(
          pairedCount: 3,
          pairedOnlineCount: 1,
          nearbyOnlineCount: 2,
        ),
        '3 devices · 1 online',
      );
    });

    test('paired yok + nearby var -> devicesFoundNearby fallback', () {
      expect(
        librarySummaryText(
          pairedCount: 0,
          pairedOnlineCount: 0,
          nearbyOnlineCount: 2,
        ),
        '2 devices found nearby',
      );
    });

    test('directory tamamen bossa scanningNetwork', () {
      expect(
        librarySummaryText(
          pairedCount: 0,
          pairedOnlineCount: 0,
          nearbyOnlineCount: 0,
        ),
        'Scanning the network',
      );
    });
  });

  group('R4/R5 device fact split ve copy deck', () {
    test('online paired subtitle yalniz path tasir — Hazir tekrari yok', () {
      expect(device(online: true).statusText, 'Local network');
    });

    test('online unpaired nearby durumunu korur', () {
      expect(
        device(paired: false, online: true).statusText,
        'Nearby · not paired',
      );
    });

    test('offline never-connected canonical Offline copy', () {
      expect(device().statusText, 'Offline');
    });

    test('offline history lastConnected secilir', () {
      final value = device(lastUsed: 1).statusText;
      expect(value, startsWith('Last connected '));
      expect(value, isNot('Offline'));
    });

    test('controlled/untrusted/reconnect copy canonical deck', () {
      expect(S.controlledRemotely, 'This device is being controlled right now');
      expect(S.untrustedHost, 'Re-pairing required');
      expect(S.reconnectAttempt(2), 'Attempt 2/4');
      RifloL10n.instance.debugSetPreference('tr');
      expect(S.controlledRemotely, 'Bu cihaz şu anda uzaktan kontrol ediliyor');
      expect(S.untrustedHost, 'Yeniden eşleştirme gerekli');
      expect(S.reconnectAttempt(2), 'Deneme 2/4');
    });
  });

  group('tray state mapping', () {
    test('off/ready/controlled visual state uc durumu da map eder', () {
      expect(
        TrayStatusPusher.visualState(sharingEnabled: false, activeSessions: 0),
        TrayVisualState.off,
      );
      expect(
        TrayStatusPusher.visualState(sharingEnabled: true, activeSessions: 0),
        TrayVisualState.ready,
      );
      expect(
        TrayStatusPusher.visualState(sharingEnabled: true, activeSessions: 1),
        TrayVisualState.controlled,
      );
    });

    test('tekil session da count formu kullanir ve pluralize edilir', () {
      expect(
        TrayStatusPusher.statusText(sharingEnabled: true, activeSessions: 1),
        '1 device connected',
      );
      expect(
        TrayStatusPusher.statusText(sharingEnabled: true, activeSessions: 2),
        '2 devices connected',
      );
    });
  });

  group('DeviceCard active chip', () {
    testWidgets('Etkin > Çevrimiçi > hicbiri priority', (tester) async {
      Future<void> pump({required bool inSession, required bool online}) {
        return tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 320,
                height: 210,
                child: DeviceCard(
                  device: device(online: online),
                  inSession: inSession,
                  onPressed: () {},
                ),
              ),
            ),
          ),
        );
      }

      await pump(inSession: true, online: true);
      expect(find.text(S.active), findsOneWidget);
      expect(find.text(S.online), findsNothing);

      await pump(inSession: false, online: true);
      expect(find.text(S.active), findsNothing);
      expect(find.text(S.online), findsOneWidget);

      await pump(inSession: false, online: false);
      expect(find.text(S.active), findsNothing);
      expect(find.text(S.online), findsNothing);
    });
  });
}
