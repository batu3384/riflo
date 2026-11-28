import 'package:material_ui/material_ui.dart';

import 'src/theme/riflo_theme.dart';
import 'src/theme/theme_showcase.dart';

/// Rust'suz hafif tema onizleme entrypoint'i — UI iterasyonu icin:
/// `flutter run -d macos -t lib/theme_preview.dart`
/// Spike akisini ve rust zincirini baslatmaz; yalnizca theme showcase render eder.
void main() {
  runApp(MaterialApp(
    title: 'Riflo Tema Önizleme',
    debugShowCheckedModeBanner: false,
    theme: buildRifloTheme(),
    home: const ThemeShowcase(),
  ));
}
