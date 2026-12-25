import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../models/voice_note.dart';
import 'local_db.dart';

/// Voice notes: recorded to a local file, queued in SQLite, and uploaded
/// to the "voice-notes" bucket whenever the server is reachable. The
/// local WhisperX worker (transcriber/worker.py) picks up each row,
/// transcribes it and deletes the audio; summaries are requested by
/// flagging the row and also filled in by the worker.
class VoiceNoteRepository {
  VoiceNoteRepository._();

  static final VoiceNoteRepository instance = VoiceNoteRepository._();

  static const _uuid = Uuid();
  static const _bucket = 'voice-notes';
  static const _table = 'voice_notes';
  static const _retryDelay = Duration(seconds: 30);
  static const _languageKey = 'voice_note_language';

  /// Recordings still on this device; drives the badge and the
  /// "aguardando envio" rows.
  final ValueNotifier<int> pendingCount = ValueNotifier(0);

  bool _uploading = false;
  bool _uploadAgain = false;
  Timer? _retryTimer;

  SupabaseClient get _client => Supabase.instance.client;
  String? get _userId => _client.auth.currentUser?.id;

  Future<void> init() async {
    _client.auth.onAuthStateChange.listen((data) {
      if (data.event == AuthChangeEvent.signedIn ||
          data.event == AuthChangeEvent.initialSession) {
        uploadPending();
      }
    });
    uploadPending();
  }

  // --- Language ---

  /// Last language picked on the recorder (Portuguese by default).
  Future<VoiceLanguage> lastLanguage() async {
    final prefs = await SharedPreferences.getInstance();
    return VoiceLanguage.fromKey(prefs.getString(_languageKey));
  }

  Future<void> setLastLanguage(VoiceLanguage language) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_languageKey, language.name);
  }

  // --- Recording ---

  /// Where a new recording should be written; [id] doubles as the note id.
  Future<({String id, String path})> newRecordingPath() async {
    final dir = Directory(
        p.join((await getApplicationDocumentsDirectory()).path, 'voice_notes'));
    await dir.create(recursive: true);
    final id = _uuid.v4();
    return (id: id, path: p.join(dir.path, '$id.m4a'));
  }

  /// Queue a finished recording and try to upload it right away.
  Future<void> addRecording(
      {required String id,
      required String filePath,
      required int durationSeconds,
      VoiceLanguage language = VoiceLanguage.pt,
      String? target}) async {
    final uid = _userId;
    if (uid == null) return;
    final db = await LocalDb.instance;
    await db.insert('voice_uploads', {
      'id': id,
      'user_id': uid,
      'file_path': filePath,
      'duration_seconds': durationSeconds,
      'recorded_at': DateTime.now().toUtc().toIso8601String(),
      'language': language.name,
      'target': target,
    });
    await _refreshPendingCount();
    uploadPending();
  }

  Future<List<PendingVoiceUpload>> getPendingUploads() async {
    final uid = _userId;
    if (uid == null) return [];
    final db = await LocalDb.instance;
    final rows = await db.query('voice_uploads',
        where: 'user_id = ?', whereArgs: [uid], orderBy: 'recorded_at DESC');
    return rows.map(PendingVoiceUpload.fromDb).toList();
  }

  Future<void> discardPendingUpload(PendingVoiceUpload upload) async {
    final db = await LocalDb.instance;
    await db.delete('voice_uploads', where: 'id = ?', whereArgs: [upload.id]);
    await _deleteFile(upload.filePath);
    await _refreshPendingCount();
  }

  // --- Upload queue ---

  /// Upload every queued recording (oldest first). Safe to call any time;
  /// on a network failure it retries on its own.
  Future<void> uploadPending() async {
    if (_userId == null) return;
    if (_uploading) {
      _uploadAgain = true;
      return;
    }
    _uploading = true;
    _retryTimer?.cancel();
    try {
      final db = await LocalDb.instance;
      final rows = await db.query('voice_uploads',
          where: 'user_id = ?', whereArgs: [_userId], orderBy: 'recorded_at');
      for (final row in rows) {
        final upload = PendingVoiceUpload.fromDb(row);
        final file = File(upload.filePath);
        if (!await file.exists()) {
          // Nothing left to send (app data cleared?) - drop the entry.
          await db.delete('voice_uploads',
              where: 'id = ?', whereArgs: [upload.id]);
          continue;
        }
        await _upload(upload, row['user_id'] as String, file);
        await db.delete('voice_uploads',
            where: 'id = ?', whereArgs: [upload.id]);
        await _deleteFile(upload.filePath);
      }
    } catch (e) {
      debugPrint('Voice note upload failed, retrying: $e');
      _retryTimer = Timer(_retryDelay, uploadPending);
    } finally {
      _uploading = false;
      await _refreshPendingCount();
      if (_uploadAgain) {
        _uploadAgain = false;
        uploadPending();
      }
    }
  }

  Future<void> _upload(
      PendingVoiceUpload upload, String userId, File file) async {
    final path = '$userId/${upload.id}.m4a';
    // upsert: a retry after a half-finished attempt overwrites it.
    await _client.storage.from(_bucket).upload(
          path,
          file,
          fileOptions:
              const FileOptions(contentType: 'audio/mp4', upsert: true),
        );
    // upsert on the row too, keyed by the id generated at record time.
    final row = {
      'id': upload.id,
      'user_id': userId,
      'audio_path': path,
      'duration_seconds': upload.durationSeconds,
      'status': 'queued',
      'recorded_at': upload.recordedAt.toIso8601String(),
    };
    try {
      await _client
          .from(_table)
          .upsert({
        ...row,
        'language': upload.language.name,
        // Only sent when set, so regular notes don't need migration 065.
        'target': ?upload.target,
      });
    } on PostgrestException catch (e) {
      // Server without migration 046 (no language column): send it the
      // old way rather than leaving the note stuck on the phone.
      if (!e.message.contains('language')) rethrow;
      await _client.from(_table).upsert(row);
    }
  }

  Future<void> _refreshPendingCount() async {
    pendingCount.value = (await getPendingUploads()).length;
  }

  Future<void> _deleteFile(String path) async {
    try {
      await File(path).delete();
    } catch (_) {}
  }

  // --- Server notes ---

  Future<List<VoiceNote>> getNotes() async {
    final data = await _client
        .from(_table)
        .select()
        .order('recorded_at', ascending: false);
    return data.map<VoiceNote>(VoiceNote.fromJson).toList();
  }

  /// Asks the worker to (re)run [task] on the note; for expenses, a rerun
  /// replaces the purchases the previous run inserted.
  Future<void> requestTask(String id, VoiceTask task) async {
    await _client.from(_table).update({
      task.statusColumn: 'requested',
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    }).eq('id', id);
  }

  /// Takes [task] off the worker's queue (back to "not requested"). If
  /// the worker is already running it, it drops the result when it ends.
  Future<void> cancelTask(String id, VoiceTask task) async {
    await _client.from(_table).update({
      task.statusColumn: null,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    }).eq('id', id);
  }

  // --- Local assistant ---

  /// Moves actions to a new status ('confirmed' = run it, 'discarded',
  /// 'undo' = delete what it created) and asks the worker to apply them.
  Future<void> applyAgentActions(
      VoiceNote note, Map<String, String> newStatusById) async {
    await _client.from(_table).update({
      'agent_actions': [
        for (final a in note.agentActions)
          newStatusById.containsKey(a.id)
              ? a.toJsonWithStatus(newStatusById[a.id]!)
              : a.raw,
      ],
      // Discarding only needs no worker: nothing was created.
      if (newStatusById.values.any((s) => s == 'confirmed' || s == 'undo'))
        'agent_status': 'apply',
      'agent_notified': true,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    }).eq('id', note.id);
  }

  Future<void> markAgentNotified(String id) async {
    await _client
        .from(_table)
        .update({'agent_notified': true}).eq('id', id);
  }

  /// Runs the assistant on the note again (undoing what it did before).
  Future<void> rerunAgent(String id) async {
    await _client.from(_table).update({
      'agent_status': 'requested',
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    }).eq('id', id);
  }

  /// Notes the assistant finished that the user hasn't been told about.
  Future<List<VoiceNote>> unnotifiedAgentNotes() async {
    final data = await _client
        .from(_table)
        .select()
        .eq('agent_status', 'done')
        .eq('agent_notified', false)
        .order('recorded_at');
    return data.map<VoiceNote>(VoiceNote.fromJson).toList();
  }

  Future<void> retryTranscription(String id) async {
    await _client.from(_table).update({
      'status': 'queued',
      'error_message': null,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    }).eq('id', id);
  }

  Future<void> deleteNote(VoiceNote note) async {
    if (note.audioPath != null) {
      await _client.storage.from(_bucket).remove([note.audioPath!]);
    }
    await _client.from(_table).delete().eq('id', note.id);
  }
}
