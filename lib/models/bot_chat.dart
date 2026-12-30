/// A conversation with the local assistant (migration 047). Private to
/// its owner; the replies are written by the PC worker
/// (transcriber/bot_chat.py).
class BotChat {
  final String id;
  final String title;
  final String? lastMessage;
  final DateTime? lastMessageAt;

  /// 'user' or 'assistant': who sent [lastMessage].
  final String? lastRole;
  final DateTime? updatedAt;

  /// Voice settings (migration 048): how spoken questions are transcribed
  /// and which Kokoro voice reads the answers.
  final SttEngine stt;
  final String ttsVoice;

  /// Local model that answers (migration 049); null = the PC's default.
  final String? model;

  /// null = assistant, 'briefing' (051), 'code' = Claude Code on the PC
  /// (062, transcriber/code_chat.py).
  final String? kind;

  bool get isCode => kind == codeKind;
  static const codeKind = 'code';

  BotChat({
    required this.id,
    required this.title,
    this.lastMessage,
    this.lastMessageAt,
    this.lastRole,
    this.updatedAt,
    this.stt = SttEngine.parakeet,
    this.ttsVoice = KokoroVoice.defaultId,
    this.model,
    this.kind,
  });

  factory BotChat.fromJson(Map<String, dynamic> json) => BotChat(
    id: json['id'],
    title: (json['title'] ?? 'Assistente').toString(),
    lastMessage: json['last_message'],
    lastMessageAt: _time(json['last_message_at']),
    lastRole: json['last_role'],
    updatedAt: _time(json['updated_at']),
    stt: SttEngine.from(json['stt_engine'], json['stt_language']),
    ttsVoice: (json['tts_voice'] ?? KokoroVoice.defaultId).toString(),
    model: json['model'],
    kind: json['kind'],
  );

  BotChat copyWith({
    String? title,
    String? lastMessage,
    DateTime? lastMessageAt,
    String? lastRole,
  }) => BotChat(
    id: id,
    title: title ?? this.title,
    lastMessage: lastMessage ?? this.lastMessage,
    lastMessageAt: lastMessageAt ?? this.lastMessageAt,
    lastRole: lastRole ?? this.lastRole,
    updatedAt: updatedAt,
    stt: stt,
    ttsVoice: ttsVoice,
    model: model,
    kind: kind,
  );

  /// Same rule as ChatRoom.sortTime, so both kinds sort together.
  DateTime get sortTime =>
      lastMessageAt ?? updatedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
}

class BotMessage {
  final String id;
  final String chatId;

  /// 'user' or 'assistant'.
  final String role;
  final String content;

  /// Data the app attached for the model (e.g. the todo list); not shown
  /// in the bubble.
  final String? context;

  /// User messages only: requested -> processing -> done | error.
  final String? status;
  final String? errorMessage;
  final DateTime createdAt;

  /// Voice message (migration 048): path in the bot-audio bucket. For a
  /// user message [content] is the transcript, empty until the PC writes
  /// it; for a reply it is the text Kokoro read.
  final String? audioPath;
  final double? audioSeconds;

  /// Replies: the model that wrote it (migration 049).
  final String? model;

  /// Replies: what it saved in the app through the chat tools
  /// (migration 050), each undoable.
  final List<BotAction> actions;

  /// Replies: documents / slide decks it made (migration 052).
  final List<BotAttachment> attachments;

  /// User messages: photos sent with it (migration 059), paths in the
  /// bot-images bucket. The PC shows them to a model that sees.
  final List<String> imagePaths;

  BotMessage({
    required this.id,
    required this.chatId,
    required this.role,
    required this.content,
    this.context,
    this.status,
    this.errorMessage,
    required this.createdAt,
    this.audioPath,
    this.audioSeconds,
    this.model,
    this.actions = const [],
    this.attachments = const [],
    this.imagePaths = const [],
  });

  factory BotMessage.fromJson(Map<String, dynamic> json) => BotMessage(
    id: json['id'],
    chatId: json['chat_id'],
    role: (json['role'] ?? 'user').toString(),
    content: (json['content'] ?? '').toString(),
    context: json['context'],
    status: json['status'],
    errorMessage: json['error_message'],
    createdAt: _time(json['created_at']) ?? DateTime.now(),
    audioPath: json['audio_path'],
    audioSeconds: (json['audio_seconds'] as num?)?.toDouble(),
    model: json['model'],
    actions: [
      for (final a in (json['actions'] as List?) ?? const [])
        if (a is Map) BotAction.fromJson(Map<String, dynamic>.from(a)),
    ],
    attachments: [
      for (final a in (json['attachments'] as List?) ?? const [])
        if (a is Map) BotAttachment.fromJson(Map<String, dynamic>.from(a)),
    ],
    imagePaths: [
      for (final p in (json['image_paths'] as List?) ?? const [])
        if (p is String) p,
    ],
  );

  bool get isMine => role == 'user';

  /// Live snapshots only exist on the pending question. Completed replies
  /// arrive as separate assistant rows.
  String? get replyPreview {
    const prefix = 'preview:';
    final value = errorMessage;
    if (isMine &&
        status == 'processing' &&
        value != null &&
        value.startsWith(prefix)) {
      return value.substring(prefix.length);
    }
    return null;
  }

  bool get isWaiting => status == 'requested' || status == 'processing';
  bool get hasContext => (context ?? '').trim().isNotEmpty && !isCodeOp;

  /// A Claude Code chat button (commit, deploy, rollback): its context is
  /// the JSON op the PC runs, not something to show.
  bool get isCodeOp => (context ?? '').trimLeft().startsWith('{"op"');
  bool get hasAudio => audioPath != null;
  bool get hasImages => imagePaths.isNotEmpty;

  /// A voice question the PC hasn't transcribed yet.
  bool get isTranscribing => hasAudio && isMine && content.trim().isEmpty;
}

/// A file a reply carries (transcriber/bot_files.py): one output of a
/// document or slide deck, in the private bot-files bucket.
class BotAttachment {
  final String fileId;

  /// 'pdf', 'html' or 'json'.
  final String format;
  final String name;
  final String path;
  final int version;

  BotAttachment({
    required this.fileId,
    required this.format,
    required this.name,
    required this.path,
    required this.version,
  });

  factory BotAttachment.fromJson(Map<String, dynamic> json) => BotAttachment(
    fileId: '${json['file_id'] ?? ''}',
    format: '${json['format'] ?? 'pdf'}',
    name: '${json['name'] ?? 'arquivo'}',
    path: '${json['path'] ?? ''}',
    version: (json['version'] as num?)?.toInt() ?? 1,
  );
}

/// Something a reply saved in the app (a todo, event, purchase...), same
/// shape as the voice-note assistant's actions. [rows] are what to delete
/// to undo it.
class BotAction {
  final String id;
  final String tool;
  final String summary;

  /// 'done', 'undone' or 'error'.
  final String status;

  /// Rows the action touched. [restore] set: an edit, undone by writing
  /// those old values back; null: an insert, undone by deleting the row.
  final List<({String table, String id, Map<String, dynamic>? restore})> rows;
  final Map<String, dynamic> raw;

  BotAction({
    required this.id,
    required this.tool,
    required this.summary,
    required this.status,
    required this.rows,
    required this.raw,
  });

  factory BotAction.fromJson(Map<String, dynamic> json) => BotAction(
    id: (json['id'] ?? '').toString(),
    tool: (json['tool'] ?? '').toString(),
    summary: (json['summary'] ?? '').toString(),
    status: (json['status'] ?? 'done').toString(),
    rows: [
      for (final r in (json['rows'] as List?) ?? const [])
        if (r is Map)
          (
            table: '${r['table']}',
            id: '${r['id']}',
            restore: r['restore'] is Map
                ? Map<String, dynamic>.from(r['restore'] as Map)
                : null,
          ),
    ],
    raw: json,
  );

  bool get isDone => status == 'done';
  bool get isUndone => status == 'undone';
}

/// Speech to text for a chat's voice messages. Stored as
/// (stt_engine, stt_language).
enum SttEngine {
  parakeet('parakeet', 'pt', 'Parakeet', 'Rápido · português e inglês'),
  whisperPt('whisper', 'pt', 'Whisper · português', 'Mais lento, mais preciso'),
  whisperEn('whisper', 'en', 'Whisper · inglês', 'Mais lento, mais preciso');

  final String engine;
  final String language;
  final String label;
  final String hint;

  const SttEngine(this.engine, this.language, this.label, this.hint);

  static SttEngine from(dynamic engine, dynamic language) {
    if (engine != 'whisper') return parakeet;
    return language == 'en' ? whisperEn : whisperPt;
  }
}

/// Models the assistant can use: local ones on the PC (C:\dev\locallama)
/// or Claude through the API. One choice for the whole app
/// (profiles.assistant_model, migration 050). Must match BOT_MODELS in
/// transcriber/bot_chat.py.
class BotModel {
  final String id;
  final String name;
  final String hint;

  const BotModel(this.id, this.name, this.hint);

  static const defaultId = 'qwen3.5-9b';

  static const all = [
    BotModel(
      'qwen3.5-9b',
      'Qwen 3.5 9B',
      'Padrão · rápido, cabe inteiro na GPU',
    ),
    BotModel('gemma4-12b', 'Gemma 4 12B', 'Denso · rápido'),
    BotModel(
      'qwen3.6-35b-a3b',
      'Qwen 3.6 35B-A3B',
      'MoE · bem mais esperto, ~1 min para carregar',
    ),
    BotModel('qwen3.8-27b', 'Qwen 3.8 27B', 'Denso · esperto, mais lento'),
    BotModel(
      'qwen3.8-flash-next',
      'Qwen 3.8 Flash Next',
      'MoE 125B via Strata · o melhor local; precisa do Strata no PC',
    ),
    BotModel(
      'qwen4-35b-a3b',
      'Qwen 4 35B-A3B',
      'MoE sem censura · 4 bits, ~2 min para carregar',
    ),
    BotModel(
      'qwen4-35b-a3b-q8',
      'Qwen 4 35B-A3B Q8',
      'MoE sem censura · 8 bits, mais esperto; usa ~60 GB de RAM',
    ),
    BotModel(
      'qwen4-35b-a3b-umtp',
      'Qwen 4 35B-A3B (MTP sem censura)',
      'Igual ao 4 bits, com a cabeça MTP original do modelo sem censura',
    ),
    BotModel(
      'qwen4-35b-a3b-q8-umtp',
      'Qwen 4 35B-A3B Q8 (MTP sem censura)',
      'Igual ao Q8, com a cabeça MTP original do modelo sem censura',
    ),
    BotModel(
      'muse-glimmer',
      'Muse Glimmer 1.5 30B',
      'Denso, da Meta · escreve melhor, pensa no máximo; vê fotos',
    ),
    BotModel(
      'muse-glimmer-unc',
      'Muse Glimmer 1.5 30B (sem censura)',
      'Igual ao Muse, sem recusas',
    ),
    BotModel(
      'nemochonk-nano',
      'NemoChonk Nano 95B-A7B',
      'MoE da Mistral · o mais esperto local e ~2x mais rápido que o Qwen 4; vê fotos',
    ),
    BotModel(
      'nemochonk-nano-unc',
      'NemoChonk Nano 95B-A7B (sem censura)',
      'Igual ao NemoChonk, sem recusas',
    ),
    BotModel(
      'claude',
      'Claude',
      'Na nuvem (API da Anthropic) · o mais esperto, sem usar a GPU; '
          'sem internet, responde o 9B',
    ),
  ];

  /// Replies in Claude Code chats (migration 062).
  static const claudeCode = BotModel('claude-code', 'Claude Code', '');

  /// Unknown or null: what the PC uses by default.
  static BotModel byId(String? id) => id == claudeCode.id
      ? claudeCode
      : all.firstWhere((m) => m.id == id, orElse: () => all.first);
}

/// Kokoro voices offered in the app (Brazilian Portuguese and English).
class KokoroVoice {
  final String id;
  final String name;
  final String language;
  final bool female;

  const KokoroVoice(this.id, this.name, this.language, this.female);

  static const defaultId = 'pf_dora';

  static const all = [
    KokoroVoice('pf_dora', 'Dora', 'Português', true),
    KokoroVoice('pm_alex', 'Alex', 'Português', false),
    KokoroVoice('pm_santa', 'Santa', 'Português', false),
    KokoroVoice('af_heart', 'Heart', 'Inglês (EUA)', true),
    KokoroVoice('af_bella', 'Bella', 'Inglês (EUA)', true),
    KokoroVoice('af_nicole', 'Nicole', 'Inglês (EUA)', true),
    KokoroVoice('af_sarah', 'Sarah', 'Inglês (EUA)', true),
    KokoroVoice('am_michael', 'Michael', 'Inglês (EUA)', false),
    KokoroVoice('am_fenrir', 'Fenrir', 'Inglês (EUA)', false),
    KokoroVoice('am_puck', 'Puck', 'Inglês (EUA)', false),
    KokoroVoice('bf_emma', 'Emma', 'Inglês (UK)', true),
    KokoroVoice('bm_george', 'George', 'Inglês (UK)', false),
  ];

  static KokoroVoice byId(String id) =>
      all.firstWhere((v) => v.id == id, orElse: () => all.first);
}

DateTime? _time(dynamic value) =>
    value == null ? null : DateTime.tryParse(value.toString())?.toLocal();

/// One version that was live on Firebase Hosting (migration 062). The
/// newest row is what is live now.
class WebDeploy {
  final String id;
  final String version;

  /// 'app' (deploy button), 'rollback', 'outside' (devdash, terminal).
  final String source;
  final String? commitSha;
  final String? commitSubject;
  final bool dirty;
  final DateTime deployedAt;

  const WebDeploy({
    required this.id,
    required this.version,
    required this.source,
    this.commitSha,
    this.commitSubject,
    this.dirty = false,
    required this.deployedAt,
  });

  factory WebDeploy.fromJson(Map<String, dynamic> json) => WebDeploy(
    id: json['id'],
    version: json['version'],
    source: json['source'] ?? 'outside',
    commitSha: json['commit_sha'],
    commitSubject: json['commit_subject'],
    dirty: json['dirty'] == true,
    deployedAt: DateTime.parse(json['deployed_at']).toLocal(),
  );
}
