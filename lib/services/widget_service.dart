import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// The iOS Home/Lock Screen widget (ios/TodoWidget).
///
/// The widget fetches its todos from the server with a per-account code
/// (migration 060) because it can't read the app's cache: that would need
/// an App Group, which a free personal team can't have. All the app does
/// is hand out the code and nudge the widget to refetch after a sync.
class WidgetService {
  WidgetService._();

  static const _channel = MethodChannel('recettas/widget');

  static bool get _isIos =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  static DateTime _lastReload = DateTime.fromMillisecondsSinceEpoch(0);

  /// Asks iOS to refresh the widgets. Reloads requested by the app in the
  /// foreground don't count against the widget's refresh budget; still,
  /// a burst of syncs only needs one.
  static Future<void> reload() async {
    if (!_isIos) return;
    final now = DateTime.now();
    if (now.difference(_lastReload) < const Duration(seconds: 3)) return;
    _lastReload = now;
    try {
      await _channel.invokeMethod('reload');
    } catch (_) {
      // No widget extension in this build: nothing to refresh.
    }
  }

  static SupabaseClient get _client => Supabase.instance.client;

  /// This account's widget code, made on first use.
  static Future<String> token() async {
    final uid = _client.auth.currentUser!.id;
    final row = await _client
        .from('widget_tokens')
        .select('token')
        .eq('user_id', uid)
        .maybeSingle();
    if (row != null) return row['token'] as String;
    final created = await _client
        .from('widget_tokens')
        .insert({'user_id': uid})
        .select('token')
        .single();
    return created['token'] as String;
  }

  /// Revokes the current code (widgets using it go blank) and makes a new
  /// one.
  static Future<String> regenerate() async {
    final uid = _client.auth.currentUser!.id;
    await _client.from('widget_tokens').delete().eq('user_id', uid);
    return token();
  }
}
