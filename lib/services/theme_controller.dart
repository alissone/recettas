import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_theme.dart';

/// Light / dark / follow-the-phone, chosen in Mais > Aparência and kept
/// on the device.
///
/// Screens read their colors straight from [AppTheme]'s getters rather
/// than from Theme.of(context), so swapping MaterialApp's theme alone
/// would leave most of them stale. On a change this sets
/// [AppTheme.isDark] and then marks every element in the tree dirty -
/// state (scroll positions, open screens, half-typed text) survives.
class ThemeController extends ChangeNotifier with WidgetsBindingObserver {
  ThemeController._();
  static final ThemeController instance = ThemeController._();

  static const _prefKey = 'theme_mode';

  ThemeMode _mode = ThemeMode.light;
  ThemeMode get mode => _mode;

  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    _mode = switch (prefs.getString(_prefKey)) {
      'dark' => ThemeMode.dark,
      'system' => ThemeMode.system,
      _ => ThemeMode.light,
    };
    AppTheme.isDark = _resolveDark();
    WidgetsBinding.instance.addObserver(this);
  }

  Future<void> setMode(ThemeMode mode) async {
    if (mode == _mode) return;
    _mode = mode;
    _apply();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefKey, mode.name);
  }

  bool _resolveDark() => switch (_mode) {
        ThemeMode.dark => true,
        ThemeMode.light => false,
        ThemeMode.system =>
          SchedulerBinding.instance.platformDispatcher.platformBrightness ==
              Brightness.dark,
      };

  void _apply() {
    final dark = _resolveDark();
    if (dark == AppTheme.isDark) return;
    AppTheme.isDark = dark;
    notifyListeners();
    final root = WidgetsBinding.instance.rootElement;
    if (root == null) return;
    // Painters (charts, calendars) read AppTheme inside paint() and may
    // answer shouldRepaint=false for unchanged data, so repaint too.
    void rebuild(Element e) {
      e.markNeedsBuild();
      if (e is RenderObjectElement) e.renderObject.markNeedsPaint();
      e.visitChildren(rebuild);
    }

    root.visitChildren(rebuild);
  }

  @override
  void didChangePlatformBrightness() {
    if (_mode == ThemeMode.system) _apply();
  }
}
