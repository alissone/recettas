import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/til_card.dart';

/// TIL cards. The app inserts/updates a request row; the worker on the PC
/// (transcriber/worker.py, til_task) translates it with the local Qwen (or
/// Claude) and writes a context note when asked.
class TilRepository {
  TilRepository._();

  static final TilRepository instance = TilRepository._();

  static const _table = 'til_cards';
  static const historySize = 30;

  SupabaseClient get _client => Supabase.instance.client;

  bool get signedIn => _client.auth.currentUser != null;

  Stream<TilCard?> watch(String id) => _client
      .from(_table)
      .stream(primaryKey: ['id'])
      .eq('id', id)
      .map((rows) => rows.isEmpty ? null : TilCard.fromJson(rows.first));

  Future<List<TilCard>> recent() async {
    final rows = await _client
        .from(_table)
        .select()
        .order('created_at', ascending: false)
        .limit(historySize);
    return rows.map(TilCard.fromJson).toList();
  }

  /// Inserts a new request; returns its id.
  Future<String> create({
    required String text,
    String? targetLang,
    required bool wantNote,
    required String model,
    String? theme,
    String? todoId,
  }) async {
    final row = await _client
        .from(_table)
        .insert({
          'user_id': _client.auth.currentUser!.id,
          'text': text.trim(),
          'target_lang': targetLang,
          'want_note': wantNote,
          'model': model,
          'theme': theme,
          'todo_id': todoId,
          'status': 'requested',
        })
        .select('id')
        .single();
    return row['id'] as String;
  }

  /// Asks for what is missing. The worker only fills empty fields, so a
  /// translation or note that is kept (not cleared) is never redone.
  Future<void> request(
    String id, {
    required String text,
    String? targetLang,
    required bool clearTranslation,
    required bool wantNote,
    required bool clearNote,
    required String model,
  }) async {
    await _client
        .from(_table)
        .update({
          'text': text.trim(),
          'target_lang': targetLang,
          'want_note': wantNote,
          'model': model,
          'status': 'requested',
          if (clearTranslation) 'translation': null,
          if (clearTranslation) 'source_lang': null,
          if (clearNote) 'note': null,
          'error_message': null,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        })
        .eq('id', id);
  }

  Future<void> saveTheme(String id, String theme) =>
      _client.from(_table).update({'theme': theme}).eq('id', id);

  Future<void> delete(String id) => _client.from(_table).delete().eq('id', id);
}
