// l10n mimarisi testleri — tablo tamligi (script-style key audit),
// dil degisimi reaktivitesi, parametre interpolasyonu, kalicilik.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:riflo_ui/src/app/riflo_l10n.dart';
import 'package:riflo_ui/src/app/riflo_strings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late String savedPreference;

  setUp(() {
    savedPreference = RifloL10n.instance.preference;
    RifloL10n.debugStore = L10nMemoryStore();
  });

  tearDown(() {
    RifloL10n.instance.debugSetPreference(savedPreference);
    RifloL10n.debugStore = null;
  });

  group('tablo tamligi', () {
    test('TR ve EN tablolari birebir ayni key setine sahip', () {
      final enKeys = RifloL10n.en.keys.toSet();
      final trKeys = RifloL10n.tr.keys.toSet();
      final onlyEn = enKeys.difference(trKeys);
      final onlyTr = trKeys.difference(enKeys);
      expect(
        onlyEn,
        isEmpty,
        reason: 'TR tablosunda eksik keyler: ${onlyEn.join(', ')}',
      );
      expect(
        onlyTr,
        isEmpty,
        reason: 'EN tablosunda eksik keyler: ${onlyTr.join(', ')}',
      );
    });

    test('hicbir ceviri degeri bos degil', () {
      for (final entry in RifloL10n.en.entries) {
        expect(entry.value.trim(), isNotEmpty, reason: 'en/${entry.key}');
      }
      for (final entry in RifloL10n.tr.entries) {
        expect(entry.value.trim(), isNotEmpty, reason: 'tr/${entry.key}');
      }
    });

    test('parametre yer tutuculari iki dilde eslesiyor', () {
      final pattern = RegExp(r'\{(\w+)\}');
      for (final key in RifloL10n.en.keys) {
        Set<String> params(String text) =>
            pattern.allMatches(text).map((m) => m.group(1)!).toSet();
        expect(
          params(RifloL10n.tr[key]!),
          params(RifloL10n.en[key]!),
          reason: '$key parametreleri iki dilde farkli',
        );
      }
    });

    // Script-style audit: lib/ altindaki tum S.<key> kullanimlari tabloda
    // var olmali; tersi de gecerli (tablodaki her key bir S uyesi olarak
    // yuzeyde olmali — yetim ceviri birikmesin).
    test('kodda kullanilan tum S keyleri tabloda tanimli', () {
      final libDir = Directory('lib');
      final usage = <String>{};
      final pattern = RegExp(r'\bS\.(\w+)');
      for (final file in libDir.listSync(recursive: true)) {
        if (file is! File || !file.path.endsWith('.dart')) continue;
        if (file.path.endsWith('riflo_strings.dart') ||
            file.path.endsWith('riflo_l10n.dart') ||
            file.path.endsWith('theme_showcase.dart')) {
          continue;
        }
        for (final match in pattern.allMatches(file.readAsStringSync())) {
          usage.add(match.group(1)!);
        }
      }
      expect(usage, isNotEmpty);
      final missing = usage.where((key) => !RifloL10n.en.containsKey(key));
      expect(
        missing,
        isEmpty,
        reason: 'Tabloda tanimli olmayan S kullanimlari: ${missing.join(', ')}',
      );
    });

    test('tablodaki her key riflo_strings.dart yuzeyinde var', () {
      final surface = File('lib/src/app/riflo_strings.dart').readAsStringSync();
      final missing = <String>[];
      for (final key in RifloL10n.en.keys) {
        if (!surface.contains("'$key'")) missing.add(key);
      }
      expect(
        missing,
        isEmpty,
        reason: 'S yuzeyinde olmayan tablo keyleri: ${missing.join(', ')}',
      );
    });
  });

  group('lookup ve interpolasyon', () {
    test('varsayilan system locale en cozulur (test dispatcher en_US)', () {
      RifloL10n.instance.debugSetPreference('system');
      expect(RifloL10n.instance.active, 'en');
      expect(S.cancel, 'Cancel');
    });

    test('tr preference Turkce metin dondurur', () {
      RifloL10n.instance.debugSetPreference('tr');
      expect(RifloL10n.instance.active, 'tr');
      expect(S.cancel, 'Vazgeç');
      expect(S.navDevices, 'Cihazlar');
      expect(S.pairAndConnect, 'Eşleş ve bağlan');
    });

    test('apple L10n.swift ile birebir ayni metin ornekleri', () {
      RifloL10n.instance.debugSetPreference('tr');
      // L10n.swift kaynak string'leri — kopya degil, sozlesme:
      expect(
        S.pairingInstructions,
        'O cihazda Riflo\'da görünen 6 haneli eşleştirme kodunu girin.',
      );
      expect(S.reconnecting, 'Bağlantı yeniden kuruluyor…');
      expect(S.qualitySmooth, 'Akıcı');
      expect(S.noPairedDevices, 'Henüz eşleşmiş cihaz yok.');
      RifloL10n.instance.debugSetPreference('en');
      // L10n.swift EN tablosu degerleri:
      expect(
        S.pairingInstructions,
        'Enter the 6-digit pairing code shown in Riflo on that device.',
      );
      expect(S.reconnecting, 'Reconnecting…');
      expect(S.qualitySmooth, 'Smooth');
      expect(S.noPairedDevices, 'No paired devices yet.');
    });

    test('parametre interpolasyonu iki dilde de yer tutucuyu doldurur', () {
      RifloL10n.instance.debugSetPreference('en');
      expect(S.pairWith('BATU'), 'Pair with BATU');
      expect(S.connectingTo('BATU'), 'Connecting to BATU…');
      expect(S.deviceSummary(3, 1), '3 devices · 1 online');
      RifloL10n.instance.debugSetPreference('tr');
      expect(S.pairWith('BATU'), 'BATU ile eşleş');
      expect(S.connectingTo('BATU'), 'BATU bağlanıyor…');
      expect(S.deviceSummary(3, 1), '3 cihaz · 1 çevrimiçi');
    });

    test('bilinmeyen key crash etmeden EN/key fallbackine duser', () {
      expect(RifloL10n.t('boyle-bir-key-yok'), 'boyle-bir-key-yok');
    });
  });

  group('kalicilik', () {
    test('memory store roundtrip', () async {
      final store = L10nMemoryStore();
      RifloL10n.debugStore = store;
      await RifloL10n.instance.setPreference('tr');
      expect(store.value, 'tr');
    });

    test('dosya store roundtrip — gecici dizin', () async {
      final dir = await Directory.systemTemp.createTemp('riflo-l10n-test');
      try {
        final store = L10nFileStore(
          file: File('${dir.path}/riflo/ui-settings.json'),
        );
        expect(await store.read(), isNull);
        await store.write('tr');
        expect(await store.read(), 'tr');
        // bozuk json crash etmeden null donmeli
        await File('${dir.path}/riflo/ui-settings.json')
            .writeAsString('{bozuk');
        expect(await store.read(), isNull);
      } finally {
        await dir.delete(recursive: true);
      }
    });

    test(
      'dosya store write host ayar keylerini koruyarak merge eder',
      () async {
        final dir = await Directory.systemTemp.createTemp('riflo-l10n-merge');
        try {
          final file = File('${dir.path}/ui-settings.json');
          await file.writeAsString('{"lan_only":true,"require_approval":true}');
          final store = L10nFileStore(file: file);
          await store.write('tr');
          await store.write('en');
          final text = await file.readAsString();
          expect(text, contains('"lan_only":true'));
          expect(text, contains('"require_approval":true'));
          expect(text, contains('"language":"en"'));
        } finally {
          await dir.delete(recursive: true);
        }
      },
    );

    test('gecersiz preference degeri reddedilir', () async {
      RifloL10n.instance.debugSetPreference('system');
      await RifloL10n.instance.setPreference('fr');
      expect(RifloL10n.instance.preference, 'system');
    });
  });

  group('reaktivite', () {
    testWidgets('dil degisimi widget agacini hemen yeniden kurar', (
      tester,
    ) async {
      RifloL10n.instance.debugSetPreference('en');
      await tester.pumpWidget(
        AnimatedBuilder(
          animation: RifloL10n.instance,
          builder: (context, _) =>
              MaterialApp(home: Scaffold(body: Text(S.navSettings))),
        ),
      );
      await tester.pump();
      expect(find.text('Settings'), findsOneWidget);

      RifloL10n.instance.debugSetPreference('tr');
      await tester.pump();
      expect(find.text('Ayarlar'), findsOneWidget);
      expect(find.text('Settings'), findsNothing);

      RifloL10n.instance.debugSetPreference('en');
      await tester.pump();
      expect(find.text('Settings'), findsOneWidget);
    });

    testWidgets('parametreli icerik de dil degisimiyle tazelenir', (
      tester,
    ) async {
      RifloL10n.instance.debugSetPreference('en');
      await tester.pumpWidget(
        AnimatedBuilder(
          animation: RifloL10n.instance,
          builder: (context, _) =>
              MaterialApp(home: Scaffold(body: Text(S.deviceSummary(2, 1)))),
        ),
      );
      await tester.pump();
      expect(find.text('2 devices · 1 online'), findsOneWidget);
      RifloL10n.instance.debugSetPreference('tr');
      await tester.pump();
      expect(find.text('2 cihaz · 1 çevrimiçi'), findsOneWidget);
    });

    test('setPreference dinleyicileri uyariyor', () async {
      var notified = 0;
      void listener() => notified++;
      RifloL10n.instance.addListener(listener);
      try {
        RifloL10n.instance.debugSetPreference('system');
        await RifloL10n.instance.setPreference('tr');
        expect(notified, greaterThan(0));
      } finally {
        RifloL10n.instance.removeListener(listener);
      }
    });
  });

  group('windows override cozumu', () {
    tearDown(() {
      RifloL10n.debugWindowsOverride = null;
    });

    test('windows aktifken bu-cihaz stringleri PC varyantina doner', () {
      RifloL10n.debugWindowsOverride = true;
      RifloL10n.instance.debugSetPreference('tr');
      expect(RifloL10n.t('navThisMac'), 'Bu Bilgisayar');
      expect(RifloL10n.t('keepAwake'), 'Bilgisayarı uyanık tut');
      // controlledRemotely bilincli platform-fork'suz: SM R5 canonical copy.
      expect(
        RifloL10n.t('controlledRemotely'),
        'Bu cihaz şu anda uzaktan kontrol ediliyor',
      );
      RifloL10n.instance.debugSetPreference('en');
      expect(RifloL10n.t('navThisMac'), 'This PC');
      expect(
        RifloL10n.t('controlledRemotely'),
        'This device is being controlled right now',
      );
    });

    test('windows kapaliyken apple parity mac isimlendirmesi korunur', () {
      RifloL10n.debugWindowsOverride = false;
      RifloL10n.instance.debugSetPreference('tr');
      expect(RifloL10n.t('navThisMac'), 'Bu Mac');
      RifloL10n.instance.debugSetPreference('en');
      expect(RifloL10n.t('navThisMac'), 'This Mac');
    });

    test('override disi key\'ler base tablo degerini korur', () {
      RifloL10n.debugWindowsOverride = true;
      RifloL10n.instance.debugSetPreference('en');
      expect(RifloL10n.t('cancel'), RifloL10n.en['cancel']);
      expect(RifloL10n.t('filterAll'), RifloL10n.en['filterAll']);
      RifloL10n.instance.debugSetPreference('tr');
      expect(RifloL10n.t('cancel'), RifloL10n.tr['cancel']);
    });

    test('windows override tablolari key parity', () {
      expect(
        RifloL10n.enWindows.keys.toSet(),
        RifloL10n.trWindows.keys.toSet(),
      );
      // her override key'i base tabloda var olmali — olmayan key'ler
      // sessizce olu kod olurdu
      for (final key in RifloL10n.enWindows.keys) {
        expect(
          RifloL10n.en.containsKey(key),
          isTrue,
          reason: '$key base tabloda yok',
        );
      }
    });
  });
}
