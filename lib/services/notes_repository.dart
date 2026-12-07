import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/note.dart';

/// The user's notes (migration 055), live from Supabase on every device.
/// Online only, like the clipboard: notes are edited where they are read.
class NotesRepository {
  NotesRepository._();

  static final NotesRepository instance = NotesRepository._();

  static const _table = 'notes';

  SupabaseClient get _client => Supabase.instance.client;

  /// Newest edit first.
  final ValueNotifier<List<Note>> notes = ValueNotifier(const []);

  /// Set when the stream fails (most likely: migration 055 not run).
  final ValueNotifier<String?> error = ValueNotifier(null);

  StreamSubscription<List<Map<String, dynamic>>>? _sub;
  String? _watchingUser;

  /// Starts (or restarts, after a sign-in) the live subscription.
  void watch() {
    final user = _client.auth.currentUser?.id;
    if (user == null) {
      _sub?.cancel();
      _sub = null;
      _watchingUser = null;
      notes.value = const [];
      return;
    }
    if (_sub != null && _watchingUser == user) return;
    _sub?.cancel();
    _watchingUser = user;
    _sub = _client
        .from(_table)
        .stream(primaryKey: ['id'])
        .eq('user_id', user)
        .listen(
          (rows) {
            error.value = null;
            _publish(rows.map(Note.fromJson));
          },
          onError: (Object e) {
            debugPrint('Notes stream failed: $e');
            error.value = '$e'.contains('notes')
                ? 'Notas ainda não ativadas: rode a migração 055 no Supabase.'
                : 'Não foi possível carregar as notas: $e';
            _sub = null;
            _watchingUser = null;
          },
        );
  }

  void _publish(Iterable<Note> list) {
    notes.value = list.toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  }

  void _put(Note note) {
    _publish([note, ...notes.value.where((n) => n.id != note.id)]);
  }

  Note? cached(String id) {
    for (final n in notes.value) {
      if (n.id == id) return n;
    }
    return null;
  }

  Future<Note?> byId(String id) async {
    final hit = cached(id);
    if (hit != null) return hit;
    final row = await _client.from(_table).select().eq('id', id).maybeSingle();
    return row == null ? null : Note.fromJson(row);
  }

  /// The note a `[[wikilink]]` points at: same title, case and spacing
  /// ignored.
  Note? byTitle(String title) {
    final key = _key(title);
    for (final n in notes.value) {
      if (_key(n.displayTitle) == key) return n;
    }
    return null;
  }

  /// Notes whose body links to [note] with `[[its title]]`.
  List<Note> backlinks(Note note) {
    final key = _key(note.displayTitle);
    final link = RegExp(r'\[\[([^\]|]+)(?:\|[^\]]*)?\]\]');
    return [
      for (final n in notes.value)
        if (n.id != note.id &&
            link.allMatches(n.body).any((m) => _key(m.group(1)!) == key))
          n,
    ];
  }

  static String _key(String s) =>
      s.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  Future<Note> create({String title = '', String body = '', bool starred = false}) async {
    final row = await _client
        .from(_table)
        .insert({
          'user_id': _client.auth.currentUser!.id,
          'title': title,
          'body': body,
          'starred': starred,
        })
        .select()
        .single();
    final note = Note.fromJson(row);
    _put(note);
    return note;
  }

  Future<Note> update(Note note, {String? title, String? body, bool? starred}) async {
    final now = DateTime.now();
    final next = note.copyWith(
      title: title,
      body: body,
      starred: starred,
      updatedAt: now,
    );
    _put(next);
    await _client.from(_table).update({
      'title': ?title,
      'body': ?body,
      'starred': ?starred,
      'updated_at': now.toUtc().toIso8601String(),
    }).eq('id', note.id);
    return next;
  }

  /// Adds [text] at the end of the note, after a blank line.
  Future<Note> append(Note note, String text) {
    final body = note.body.trimRight();
    return update(note, body: body.isEmpty ? text.trim() : '$body\n\n${text.trim()}');
  }

  Future<void> delete(Note note) async {
    _publish(notes.value.where((n) => n.id != note.id));
    await _client.from(_table).delete().eq('id', note.id);
  }
}
