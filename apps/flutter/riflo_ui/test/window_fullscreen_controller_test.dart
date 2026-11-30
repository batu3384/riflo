import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riflo_ui/src/app/window_fullscreen_controller.dart';

void main() {
  group('fullscreen shortcut', () {
    test('F11 modifiersiz ve modifier ile yerel yakalanir', () {
      expect(
        isFullscreenShortcut(
          LogicalKeyboardKey.f11,
          controlPressed: false,
          altPressed: false,
        ),
        isTrue,
      );
      expect(
        isFullscreenShortcut(
          LogicalKeyboardKey.f11,
          controlPressed: true,
          altPressed: true,
        ),
        isTrue,
      );
    });

    test('Ctrl+Alt+Enter ana ve numpad Enter icin yerel yakalanir', () {
      for (final key in [
        LogicalKeyboardKey.enter,
        LogicalKeyboardKey.numpadEnter,
      ]) {
        expect(
          isFullscreenShortcut(key, controlPressed: true, altPressed: true),
          isTrue,
        );
      }
      expect(
        isFullscreenShortcut(
          LogicalKeyboardKey.enter,
          controlPressed: true,
          altPressed: false,
        ),
        isFalse,
      );
    });

    test('Escape ve siradan tuslar remote akisa birakilir', () {
      expect(
        isFullscreenShortcut(
          LogicalKeyboardKey.escape,
          controlPressed: false,
          altPressed: false,
        ),
        isFalse,
      );
      expect(
        isFullscreenShortcut(
          LogicalKeyboardKey.keyA,
          controlPressed: true,
          altPressed: true,
        ),
        isFalse,
      );
    });
  });

  group('WindowFullscreenController', () {
    test('native state map ve bool cevaplari cozulur', () {
      expect(
        WindowFullscreenController.fullscreenStateFromResult({
          'fullscreen': true,
        }),
        isTrue,
      );
      expect(
        WindowFullscreenController.fullscreenStateFromResult(false),
        isFalse,
      );
      expect(
        WindowFullscreenController.fullscreenStateFromResult({'other': true}),
        isNull,
      );
    });

    test(
      'start initial state sorgular, enter/exit dogru verbleri cagirir',
      () async {
        final calls = <String>[];
        var nativeFullscreen = false;
        final controller = WindowFullscreenController(
          supported: true,
          invoker: (method) async {
            calls.add(method);
            if (method == 'enterFullscreen') nativeFullscreen = true;
            if (method == 'exitFullscreen') nativeFullscreen = false;
            return {'fullscreen': nativeFullscreen};
          },
        );
        await controller.start();
        expect(calls, ['getFullscreenState']);
        expect(controller.isFullscreen, isFalse);

        var notifications = 0;
        controller.addListener(() => notifications++);
        expect(await controller.enterFullscreen(), isTrue);
        expect(controller.isFullscreen, isTrue);
        expect(notifications, 1);
        expect(await controller.exitFullscreen(), isFalse);
        expect(controller.isFullscreen, isFalse);
        expect(notifications, 2);
        expect(calls, [
          'getFullscreenState',
          'enterFullscreen',
          'exitFullscreen',
        ]);
        controller.dispose();
      },
    );

    test(
      'in-flight transition sirasinda ikinci istek dusurulmez, sirayla isler',
      () async {
        // Regression: eski busy-drop semantigi ikinci F11'i sessizce yutuyor
        // ve bayat state donuyordu — deserialize olmus state makinesi hem
        // caption strip desync'ine hem intermittent exit failure'a yol aciyordu.
        final calls = <String>[];
        final completer = Completer<Object?>();
        final controller = WindowFullscreenController(
          supported: true,
          invoker: (method) {
            calls.add(method);
            return completer.future;
          },
        );
        final first = controller.enterFullscreen();
        final second = controller.enterFullscreen();
        // Serialize zincir microtask ile baslar — ilk invocation'in native'e
        // ulastigini gormek icin bir microtask flush yeterli.
        await Future<void>.delayed(Duration.zero);
        expect(calls, ['enterFullscreen']);
        completer.complete({'fullscreen': true});
        // Ikinci enter execution aninda zaten fullscreen — native round-trip
        // atlanir ama kullanici niyeti dogru state ile tamamlanir.
        expect(await first, isTrue);
        expect(await second, isTrue);
        expect(calls, ['enterFullscreen']);
        controller.dispose();
      },
    );

    test(
      'ardisik toggle cifti enter+exit olarak serialize isler',
      () async {
        // Toggle target'i cagri aninda degil execution aninda cozulur:
        // hizli F11+F11 enter sonra exit uretmeli, bayat state ile iki enter
        // degil.
        final calls = <String>[];
        var nativeFullscreen = false;
        final controller = WindowFullscreenController(
          supported: true,
          invoker: (method) async {
            calls.add(method);
            if (method == 'enterFullscreen') nativeFullscreen = true;
            if (method == 'exitFullscreen') nativeFullscreen = false;
            return {'fullscreen': nativeFullscreen};
          },
        );
        final first = controller.toggleFullscreen();
        final second = controller.toggleFullscreen();
        expect(await first, isTrue);
        expect(await second, isFalse);
        expect(controller.isFullscreen, isFalse);
        expect(calls, ['enterFullscreen', 'exitFullscreen']);
        controller.dispose();
      },
    );

    test(
      'transition invoke failure zinciri kirilmaz, sonraki istek calisir',
      () async {
        final calls = <String>[];
        var failNext = true;
        var nativeFullscreen = false;
        final controller = WindowFullscreenController(
          supported: true,
          invoker: (method) async {
            calls.add(method);
            if (failNext && method == 'enterFullscreen') {
              failNext = false;
              throw PlatformException(code: 'boom');
            }
            if (method == 'enterFullscreen') nativeFullscreen = true;
            return {'fullscreen': nativeFullscreen};
          },
        );
        expect(await controller.enterFullscreen(), isFalse);
        expect(controller.isFullscreen, isFalse);
        expect(await controller.enterFullscreen(), isTrue);
        expect(controller.isFullscreen, isTrue);
        controller.dispose();
      },
    );

    test(
      'transition ilk state query donmeden basladiysa sirayla bekler',
      () async {
        final calls = <String>[];
        final query = Completer<Object?>();
        final controller = WindowFullscreenController(
          supported: true,
          invoker: (method) {
            calls.add(method);
            if (method == 'getFullscreenState') return query.future;
            if (method == 'enterFullscreen') {
              return Future<Object?>.value({'fullscreen': true});
            }
            return Future<Object?>.value({'fullscreen': false});
          },
        );
        unawaited(controller.start());
        final enter = controller.enterFullscreen();
        await Future<void>.delayed(Duration.zero);
        expect(calls, ['getFullscreenState']);
        query.complete({'fullscreen': false});
        expect(await enter, isTrue);
        expect(calls, ['getFullscreenState', 'enterFullscreen']);
        controller.dispose();
      },
    );

    test('unsupported platform kanal cagirmaz ve state degistirmez', () async {
      final calls = <String>[];
      final controller = WindowFullscreenController(
        supported: false,
        invoker: (method) async {
          calls.add(method);
          return {'fullscreen': true};
        },
      );
      await controller.start();
      expect(await controller.enterFullscreen(), isFalse);
      expect(controller.isFullscreen, isFalse);
      expect(calls, isEmpty);
      controller.dispose();
    });
  });
}
