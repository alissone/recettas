import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../models/bot_chat.dart';
import '../models/todo.dart';
import '../models/todo_card.dart';
import '../models/todo_category.dart';
import '../models/todo_daily.dart';
import 'supabase_service.dart';

/// Chats with the local assistant (migration 047). Online only, like the
/// person-to-person chat: the app writes the user's messages and the PC
/// worker (transcriber/bot_chat.py) writes the replies, so everything is
/// stored and comes back when the app is reopened.
class BotChatRepository {
  BotChatRepository._();

  static final BotChatRepository instance = BotChatRepository._();

  SupabaseClient get _client => Supabase.instance.client;

  static const _audioBucket = 'bot-audio';
  static const _imageBucket = 'bot-images';
  static const _uuid = Uuid();
  static const _sttKey = 'bot_last_stt';
  static const _voiceKey = 'bot_last_voice';
  static const _modelKey = 'bot_last_model';

  /// Where the todo snapshot comes from. Defaults to Supabase (what the
  /// web build has); the app swaps in its local cache in main.dart, which
  /// is exactly what the Afazeres tab shows.
  static Future<(List<Todo>, List<TodoCategory>)> Function() loadTodos =
      _loadTodosFromServer;

  /// Runs after an action is undone, so offline-first lists catch up
  /// (main.dart: TodoRepository sync). No-op on the web build.
  static Future<void> Function() refreshLists = () async {};

  static Future<(List<Todo>, List<TodoCategory>)> _loadTodosFromServer() async {
    final results = await Future.wait([
      SupabaseService.getOpenTodos(),
      SupabaseService.getTodoCategories(),
    ]);
    final todos = results[0] as List<Todo>;
    // Same as the app: "@today" pins first, then the manual order.
    return (
      [...todos.where((t) => t.isToday), ...todos.where((t) => !t.isToday)],
      results[1] as List<TodoCategory>,
    );
  }

  // --- Chats ---

  /// The inbox's bot chats, newest first. Kept here rather than read
  /// straight off the realtime stream: Realtime doesn't deliver DELETE
  /// events on a filtered subscription (and an INSERT can arrive late or
  /// not at all), so a chat deleted or created in the app has to show up
  /// in the list right away from what the app itself just did.
  final ValueNotifier<List<BotChat>> chats = ValueNotifier(const []);

  final Map<String, BotChat> _chatsById = {};

  /// Deleted this session: a stale stream snapshot must not bring them
  /// back.
  final Set<String> _deletedChats = {};
  StreamSubscription<List<BotChat>>? _chatsSubscription;
  String? _chatsUserId;

  /// Starts (or, after an account switch, restarts) feeding [chats].
  /// Signed out: empties it.
  void watchChats() {
    final uid = _client.auth.currentUser?.id;
    if (uid == _chatsUserId && (uid == null || _chatsSubscription != null)) {
      return;
    }
    _chatsUserId = uid;
    _chatsSubscription?.cancel();
    _chatsSubscription = null;
    _chatsById.clear();
    _deletedChats.clear();
    _publishChats();
    if (uid == null) return;
    _chatsSubscription = streamChats().listen(
      (rows) {
        for (final c in rows) {
          _chatsById[c.id] = c;
        }
        _publishChats();
      },
      // e.g. migration 047 not run yet: the inbox just has no bot chats.
      onError: (Object e) => debugPrint('Bot chats stream error: $e'),
    );
    unawaited(refreshChats());
  }

  /// One plain read of the chats: the source of truth the stream can't
  /// always be (see [chats]).
  Future<void> refreshChats() async {
    final uid = _client.auth.currentUser?.id;
    if (uid == null) return;
    try {
      final rows = await _client.from('bot_chats').select().eq('user_id', uid);
      if (uid != _chatsUserId) return;
      _chatsById
        ..clear()
        ..addEntries(rows.map(BotChat.fromJson).map((c) => MapEntry(c.id, c)));
      _publishChats();
    } catch (e) {
      debugPrint('Bot chats refresh error: $e');
    }
  }

  void _publishChats() {
    chats.value =
        _chatsById.values.where((c) => !_deletedChats.contains(c.id)).toList()
          ..sort((a, b) => b.sortTime.compareTo(a.sortTime));
  }

  /// Shows a just-sent message as the chat's preview before the server's
  /// trigger round-trips.
  void _bumpLocal(String chatId, String preview) {
    final c = _chatsById[chatId];
    if (c == null) return;
    _chatsById[chatId] = c.copyWith(
      lastMessage: preview,
      lastMessageAt: DateTime.now(),
      lastRole: 'user',
    );
    _publishChats();
  }

  Stream<List<BotChat>> streamChats() {
    final uid = _client.auth.currentUser!.id;
    return _client
        .from('bot_chats')
        .stream(primaryKey: ['id'])
        .eq('user_id', uid)
        .map(
          (rows) =>
              rows.map(BotChat.fromJson).toList()
                ..sort((a, b) => b.sortTime.compareTo(a.sortTime)),
        );
  }

  /// New chats start with the voice and model settings last picked in
  /// any chat.
  Future<BotChat> createChat({String title = 'Assistente'}) async {
    final base = {'user_id': _client.auth.currentUser!.id, 'title': title};
    final prefs = await SharedPreferences.getInstance();
    final stt = SttEngine.values
        .where((e) => e.name == prefs.getString(_sttKey))
        .firstOrNull;
    final voice = prefs.getString(_voiceKey);
    final voiceFields = {
      if (stt != null) 'stt_engine': stt.engine,
      if (stt != null) 'stt_language': stt.language,
      if (voice != null) 'tts_voice': voice,
    };
    final model = prefs.getString(_modelKey);
    // Newest schema first; a server missing migration 049 (model) or 048
    // (voice) still gets a chat, with fewer settings.
    final attempts = [
      {...base, ...voiceFields, if (model != null) 'model': model},
      {...base, ...voiceFields},
      base,
    ];
    for (var i = 0; i < attempts.length; i++) {
      try {
        final row = await _client
            .from('bot_chats')
            .insert(attempts[i])
            .select()
            .single();
        final chat = BotChat.fromJson(row);
        _chatsById[chat.id] = chat;
        _publishChats();
        return chat;
      } on PostgrestException {
        if (i == attempts.length - 1) rethrow;
      }
    }
    throw StateError('unreachable');
  }

  // --- Claude Code (migration 062, transcriber/code_chat.py) ---

  bool? _codeAccess;
  String? _codeAccessUid;

  /// Whether this account may open Claude Code chats: the PC worker puts
  /// the one allowed user (CODE_CHAT_EMAIL) in code_access. False before
  /// migration 062.
  Future<bool> hasCodeAccess() async {
    final uid = _client.auth.currentUser?.id;
    if (uid == null) return false;
    if (_codeAccessUid == uid && _codeAccess != null) return _codeAccess!;
    try {
      final row = await _client
          .from('code_access')
          .select('user_id')
          .eq('user_id', uid)
          .maybeSingle();
      // Only a yes is kept: the worker may add this account later.
      if (row == null) return false;
      _codeAccessUid = uid;
      return _codeAccess = true;
    } catch (_) {
      return false; // offline or 062 not run: ask again next time
    }
  }

  Future<BotChat> createCodeChat() async {
    final row = await _client
        .from('bot_chats')
        .insert({
          'user_id': _client.auth.currentUser!.id,
          'title': 'Claude Code',
          'kind': BotChat.codeKind,
        })
        .select()
        .single();
    final chat = BotChat.fromJson(row);
    _chatsById[chat.id] = chat;
    _publishChats();
    return chat;
  }

  /// A button in a Claude Code chat: [label] is the bubble, [op] what the
  /// PC runs itself (commit / deploy / rollback, see code_chat.run_op).
  Future<void> sendCodeOp(
    String chatId,
    String label,
    Map<String, dynamic> op,
  ) => send(chatId, label, context: jsonEncode(op));

  /// What has been live on the web app, newest first (web_deploys).
  Future<List<WebDeploy>> webDeploys({int limit = 15}) async {
    final rows = await _client
        .from('web_deploys')
        .select()
        .order('deployed_at', ascending: false)
        .limit(limit);
    return rows.map(WebDeploy.fromJson).toList();
  }

  Future<void> setStt(String chatId, SttEngine stt) async {
    await _client
        .from('bot_chats')
        .update({'stt_engine': stt.engine, 'stt_language': stt.language})
        .eq('id', chatId);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_sttKey, stt.name);
  }

  Future<void> setVoice(String chatId, String voice) async {
    await _client
        .from('bot_chats')
        .update({'tts_voice': voice})
        .eq('id', chatId);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_voiceKey, voice);
  }

  /// The assistant's model for the whole app (profiles.assistant_model,
  /// migration 050): chat, voice-note assistant and buttons, recruiter
  /// replies. Null when unset or before 050.
  Future<String?> assistantModel() async {
    try {
      final row = await _client
          .from('profiles')
          .select('assistant_model')
          .eq('id', _client.auth.currentUser!.id)
          .maybeSingle();
      return row?['assistant_model'] as String?;
    } on PostgrestException {
      return null;
    }
  }

  /// Morning briefing settings (migration 051): ('HH:MM' or null = off,
  /// Sunday review on). Null when 051 isn't there yet.
  Future<({String? time, bool review})?> briefingSettings() async {
    try {
      final row = await _client
          .from('profiles')
          .select('briefing_time, weekly_review')
          .eq('id', _client.auth.currentUser!.id)
          .maybeSingle();
      if (row == null) return (time: null, review: false);
      return (
        time: row['briefing_time'] as String?,
        review: row['weekly_review'] == true,
      );
    } on PostgrestException {
      return null;
    }
  }

  Future<void> saveBriefing({String? time, required bool review}) => _client
      .from('profiles')
      .update({'briefing_time': time, 'weekly_review': review})
      .eq('id', _client.auth.currentUser!.id);

  /// "Enviar agora": the PC posts a briefing within a minute.
  Future<void> requestBriefingNow() => _client
      .from('profiles')
      .update({'briefing_now': true})
      .eq('id', _client.auth.currentUser!.id);

  /// Sets the app-wide model; also kept on the chat (049) so a server
  /// without 050 still follows it there.
  Future<void> setModel(String chatId, String model) async {
    await _client
        .from('profiles')
        .update({'assistant_model': model})
        .eq('id', _client.auth.currentUser!.id);
    try {
      await _client.from('bot_chats').update({'model': model}).eq('id', chatId);
    } on PostgrestException {
      // No 049: the profile is what counts anyway.
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_modelKey, model);
  }

  Future<void> renameChat(String chatId, String title) async {
    await _client.from('bot_chats').update({'title': title}).eq('id', chatId);
    final c = _chatsById[chatId];
    if (c != null) {
      _chatsById[chatId] = c.copyWith(title: title);
      _publishChats();
    }
  }

  Future<void> deleteChat(String chatId) async {
    await _client.from('bot_chats').delete().eq('id', chatId);
    _deletedChats.add(chatId);
    _chatsById.remove(chatId);
    _publishChats();
    // The chat's audio files and photos go too (best effort: the rows
    // are gone either way).
    final folder = '${_client.auth.currentUser!.id}/$chatId';
    for (final bucket in [_audioBucket, _imageBucket]) {
      try {
        final files = await _client.storage.from(bucket).list(path: folder);
        if (files.isNotEmpty) {
          await _client.storage.from(bucket).remove([
            for (final f in files) '$folder/${f.name}',
          ]);
        }
      } catch (_) {}
    }
  }

  // --- Messages ---

  Stream<List<BotMessage>> streamMessages(String chatId) {
    return _client
        .from('bot_messages')
        .stream(primaryKey: ['id'])
        .eq('chat_id', chatId)
        .order('created_at', ascending: true)
        .map(
          (rows) =>
              rows
                  // Deleted in the app (migration 057): kept, but not shown.
                  .where((r) => r['archived_at'] == null)
                  .map(BotMessage.fromJson)
                  .toList()
                ..sort((a, b) {
                  final byTime = a.createdAt.compareTo(b.createdAt);
                  return byTime != 0 ? byTime : a.id.compareTo(b.id);
                }),
        );
  }

  /// Queues [content] for the assistant; the worker answers it.
  Future<void> send(String chatId, String content, {String? context}) async {
    await _client.from('bot_messages').insert({
      'chat_id': chatId,
      'user_id': _client.auth.currentUser!.id,
      'role': 'user',
      'content': content,
      if (context != null) 'context': context,
      'status': 'requested',
    });
    _bumpLocal(chatId, content);
  }

  /// Uploads a recorded question (AAC/m4a) and queues it; the PC
  /// transcribes it, answers and speaks the answer back.
  Future<String> sendVoice(
    String chatId,
    Uint8List bytes,
    double seconds,
  ) async {
    final uid = _client.auth.currentUser!.id;
    final id = _uuid.v4();
    final path = '$uid/$chatId/$id.m4a';
    await _client.storage
        .from(_audioBucket)
        .uploadBinary(
          path,
          bytes,
          fileOptions: const FileOptions(
            contentType: 'audio/mp4',
            upsert: true,
          ),
        );
    await _client.from('bot_messages').insert({
      'id': id,
      'chat_id': chatId,
      'user_id': uid,
      'role': 'user',
      'content': '',
      'audio_path': path,
      'audio_seconds': seconds,
      'status': 'requested',
    });
    _bumpLocal(chatId, '🎤 Mensagem de voz');
    return id;
  }

  /// Uploads photos (JPEG bytes) and queues them with [content] (may be
  /// empty); the PC answers with a model that sees (migration 059).
  Future<void> sendPhotos(
    String chatId,
    List<Uint8List> photos,
    String content,
  ) async {
    final uid = _client.auth.currentUser!.id;
    final id = _uuid.v4();
    final paths = <String>[];
    for (var i = 0; i < photos.length; i++) {
      final path = '$uid/$chatId/${id}_$i.jpg';
      await _client.storage
          .from(_imageBucket)
          .uploadBinary(
            path,
            photos[i],
            fileOptions: const FileOptions(
              contentType: 'image/jpeg',
              upsert: true,
            ),
          );
      paths.add(path);
    }
    await _client.from('bot_messages').insert({
      'id': id,
      'chat_id': chatId,
      'user_id': uid,
      'role': 'user',
      'content': content,
      'image_paths': paths,
      'status': 'requested',
    });
    _bumpLocal(chatId, content.isEmpty ? '📷 Foto' : '📷 $content');
  }

  final Map<String, (String, DateTime)> _imageUrls = {};

  /// Signed URL of a photo sent in the chat, cached for most of its hour.
  Future<String> imageUrl(String path) async {
    final cached = _imageUrls[path];
    if (cached != null && cached.$2.isAfter(DateTime.now())) return cached.$1;
    final url = await _client.storage
        .from(_imageBucket)
        .createSignedUrl(path, 3600);
    _imageUrls[path] = (url, DateTime.now().add(const Duration(minutes: 50)));
    return url;
  }

  final Map<String, (String, DateTime)> _urls = {};

  /// Signed URL to stream a voice message, cached for most of its hour.
  Future<String> audioUrl(String path) async {
    final cached = _urls[path];
    if (cached != null && cached.$2.isAfter(DateTime.now())) return cached.$1;
    final url = await _client.storage
        .from(_audioBucket)
        .createSignedUrl(path, 3600);
    _urls[path] = (url, DateTime.now().add(const Duration(minutes: 50)));
    return url;
  }

  /// Signed URL of a document/deck the assistant attached (migration 052).
  Future<String> fileUrl(String path) =>
      _client.storage.from('bot-files').createSignedUrl(path, 3600);

  /// "Apagar mensagem" (migration 057): archives it, so it leaves the
  /// chat and the history the model sees; a question still waiting is
  /// cancelled. Works on replies too.
  Future<void> archiveMessage(String messageId) =>
      _client.rpc('archive_bot_message', params: {'message_id': messageId});

  // --- PC status ---

  /// The worker stamps worker_heartbeats every ~30 s (migration 057);
  /// older than this and the PC counts as offline.
  static const pcTimeout = Duration(seconds: 90);

  /// When the PC worker was last seen; null when it never was (or 057
  /// isn't run yet: then nothing is known and the app doesn't warn).
  Future<({bool known, DateTime? lastSeen})> pcLastSeen() async {
    try {
      final row = await _client
          .from('worker_heartbeats')
          .select('last_seen')
          .order('last_seen', ascending: false)
          .limit(1)
          .maybeSingle();
      final seen = DateTime.tryParse('${row?['last_seen'] ?? ''}');
      return (known: true, lastSeen: seen?.toLocal());
    } on PostgrestException {
      return (known: false, lastSeen: null);
    }
  }

  static bool isOnline(DateTime? lastSeen) =>
      lastSeen != null && DateTime.now().difference(lastSeen) < pcTimeout;

  Future<void> retry(String messageId) => _client
      .from('bot_messages')
      .update({'status': 'requested', 'error_message': null})
      .eq('id', messageId);

  /// Stops waiting for an answer; the worker drops it if it was thinking.
  Future<void> cancel(String messageId) => _client
      .from('bot_messages')
      .update({'status': 'error', 'error_message': 'Cancelado'})
      .eq('id', messageId);

  /// Takes back something a reply saved (deletes its rows) and marks it
  /// undone on the reply.
  Future<void> undoAction(BotMessage reply, BotAction action) async {
    final byTable = <String, List<String>>{};
    for (final r in action.rows) {
      if (r.restore != null) {
        // An edit (completed, pinned, moved, archived): put it back.
        await _client.from(r.table).update(r.restore!).eq('id', r.id);
      } else {
        byTable.putIfAbsent(r.table, () => []).add(r.id);
      }
    }
    for (final e in byTable.entries) {
      await _client.from(e.key).delete().inFilter('id', e.value);
    }
    await _client
        .from('bot_messages')
        .update({
          'actions': [
            for (final a in reply.actions)
              a.id == action.id ? {...a.raw, 'status': 'undone'} : a.raw,
          ],
        })
        .eq('id', reply.id);
    try {
      await refreshLists();
    } catch (_) {}
  }

  // --- Todo snapshot ---

  /// Most open todos sent to the model; the rest are only counted.
  static const maxTodos = 40;

  /// The todo list as plain text, in the order the app shows it, for the
  /// "Resumir meus afazeres" / "Prioridades" buttons.
  Future<String> todoSnapshot() async {
    final (todos, categories) = await loadTodos();
    final names = {for (final c in categories) c.id: c.name};
    final listed = todos.where((t) => TodoDaily.isListed(t)).toList();
    // The daily routine comes back every day and would crowd out the real
    // tasks: listed apart, after them, in one line (as bot_tools.todos_text).
    bool isDaily(Todo t) => TodoCard.parse(t.title).isDaily;
    final pending = listed.where((t) => !t.isCompleted);
    final open = pending.where((t) => !isDaily(t)).toList();
    final daily = pending.where(isDaily).toList();
    final done = listed.where((t) => t.isCompleted).toList();

    final now = DateTime.now();
    final buffer = StringBuffer(
      'Afazeres e eventos em aberto, na ordem em que aparecem no app '
      '(hoje é ${TodoCard.formatDate(now)}):\n',
    );
    if (open.isEmpty) buffer.writeln('(nenhum)');
    for (var i = 0; i < open.length && i < maxTodos; i++) {
      buffer.writeln('${i + 1}. ${_describe(open[i], names)}');
    }
    if (open.length > maxTodos) {
      buffer.writeln('... e mais ${open.length - maxTodos} itens abaixo.');
    }
    if (daily.isNotEmpty) {
      buffer.writeln(
        '\nRotina diária (eventos que repetem todo dia; menos '
        'prioritária que os itens acima): '
        '${daily.map((t) => TodoCard.parse(t.title).eventDisplayTitle).join('; ')}',
      );
    }
    if (done.isNotEmpty) {
      buffer.writeln('\nJá concluídos hoje:');
      for (final t in done.take(20)) {
        buffer.writeln('- ${TodoCard.parse(t.title).summary}');
      }
    }
    return buffer.toString().trim();
  }

  static const _weekdays = ['seg', 'ter', 'qua', 'qui', 'sex', 'sáb', 'dom'];

  /// "criado hoje", "criado ontem", "criado sex 27/11" in the last week,
  /// then "criado 03/10".
  static String _created(DateTime at) {
    final now = DateTime.now();
    final day = DateTime(at.year, at.month, at.day);
    final age = DateTime(now.year, now.month, now.day).difference(day).inDays;
    final dm =
        '${at.day.toString().padLeft(2, '0')}/'
        '${at.month.toString().padLeft(2, '0')}';
    if (age <= 0) return 'criado hoje';
    if (age == 1) return 'criado ontem';
    if (age < 7) return 'criado ${_weekdays[at.weekday - 1]} $dm';
    return 'criado $dm${at.year == now.year ? '' : '/${at.year}'}';
  }

  static String _describe(Todo todo, Map<String, String> categoryNames) {
    final card = TodoCard.parse(todo.title);
    final level = todo.isCompleted ? 0 : card.urgency;
    final tags = <String>[
      if (level > 0) 'urgência $level/4 (${'!' * level})',
      if (todo.isToday) 'fixado para hoje',
      if (card.isDaily) 'diário',
      if (card.isMonthly) 'mensal',
      if (categoryNames[todo.categoryId] != null)
        'categoria: ${categoryNames[todo.categoryId]}',
      // How old it is (not for repeating ones, whose age means nothing);
      // same wording as transcriber/bot_tools.py.
      if (!card.isRepeating && todo.createdAt != null)
        _created(todo.createdAt!.toLocal()),
    ];

    final String head;
    switch (card.kind) {
      case TodoKind.event:
        final when = [
          if (card.date != null) TodoCard.formatDate(card.date!),
          if (card.start != null) TodoCard.formatTime(card.start!),
        ].join(' ');
        head =
            'Evento: ${card.eventDisplayTitle}'
            '${when.isEmpty ? '' : ' ($when)'}';
      case TodoKind.move:
        head =
            'Levar de ${card.from.isEmpty ? '?' : card.from} '
            'para ${card.to.isEmpty ? '?' : card.to}';
      case TodoKind.todo:
        head = card.summary.trim();
    }

    // Checklist lines and notes under the first line, kept short.
    final lines = card.body
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    final extra = (card.kind == TodoKind.todo ? lines.skip(1) : lines)
        .where((l) => l != head)
        .take(6)
        .map((l) => '\n   $l');

    return '$head${tags.isEmpty ? '' : ' [${tags.join(', ')}]'}'
        '${extra.join()}';
  }
}
