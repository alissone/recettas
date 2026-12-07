import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// When this build was made, with no database involved:
/// - web: `--dart-define=BUILD_TIME=<UTC epoch ms>`, passed by
///   scripts/build_web.py, which the deploy runs right before
///   `firebase deploy`, so it is also when the site was published;
/// - Android: Gradle stamps BuildConfig.BUILD_TIME on every compile
///   (android/app/build.gradle.kts), read through MainActivity.
class BuildInfo {
  BuildInfo._();

  static const _defined = String.fromEnvironment('BUILD_TIME');
  static const _channel = MethodChannel('recettas/build');

  static Future<DateTime?>? _cached;

  static Future<DateTime?> time() => _cached ??= _load();

  static Future<DateTime?> _load() async {
    final ms = int.tryParse(_defined);
    if (ms != null) return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return null;
    try {
      final v = await _channel.invokeMethod<int>('buildTime');
      return v == null ? null : DateTime.fromMillisecondsSinceEpoch(v, isUtc: true);
    } catch (_) {
      return null;
    }
  }

  /// "07/12/2026 19:40" in GMT-3, whatever the device's time zone.
  static String formatGmt3(DateTime t) {
    final b = t.toUtc().subtract(const Duration(hours: 3));
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(b.day)}/${two(b.month)}/${b.year} ${two(b.hour)}:${two(b.minute)}';
  }

  /// "Publicado" on the web (built for the deploy), "Compilado" in the app.
  static String get label => kIsWeb ? 'Publicado' : 'Compilado';
}
