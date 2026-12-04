import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/shopping_forecast.dart';

/// Shopping forecasts (Compras > Previsão). The app only inserts a request
/// row; the transcriber worker on the PC (transcriber/worker.py ->
/// scripts/previsao_compras.py) reads the last 60 days of expenses, groups
/// the item names with the local model and writes the report back.
class ShoppingForecastRepository {
  ShoppingForecastRepository._();

  static final ShoppingForecastRepository instance =
      ShoppingForecastRepository._();

  static const _table = 'shopping_forecasts';

  SupabaseClient get _client => Supabase.instance.client;
  String get _userId => _client.auth.currentUser!.id;

  /// Latest requests, newest first, updating live as the worker fills them.
  /// A few are kept so the last finished report still shows while a new
  /// one is being made.
  Stream<List<ShoppingForecast>> watch() => _client
      .from(_table)
      .stream(primaryKey: ['id'])
      .order('created_at', ascending: false)
      .limit(5)
      .map((rows) => rows.map(ShoppingForecast.fromJson).toList());

  Future<void> request({int days = 60}) async {
    await _client.from(_table).insert({
      'user_id': _userId,
      'days': days,
      'status': 'requested',
    });
  }

  /// Stops a pending request; the worker drops its result if it's mid-way.
  Future<void> cancel(String id) async {
    await _client.from(_table).update({
      'status': 'error',
      'error_message': 'Cancelado',
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    }).eq('id', id);
  }

  /// Keeps the latest finished report and drops older rows.
  Future<void> prune(String keepId) async {
    await _client
        .from(_table)
        .delete()
        .eq('user_id', _userId)
        .neq('id', keepId)
        .inFilter('status', ['done', 'error']);
  }
}
