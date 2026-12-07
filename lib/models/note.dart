/// A row of `notes` (migration 055). [body] is the note's source in the
/// quick-notes subset of the document format (see note_markdown.dart).
class Note {
  final String id;
  final String title;
  final String body;

  /// 'quick' (previewed in the app) or 'document' (built on the PC, later).
  final String kind;
  final bool starred;
  final DateTime createdAt;
  final DateTime updatedAt;

  const Note({
    required this.id,
    required this.title,
    required this.body,
    this.kind = 'quick',
    this.starred = false,
    required this.createdAt,
    required this.updatedAt,
  });

  factory Note.fromJson(Map<String, dynamic> j) => Note(
    id: j['id'] as String,
    title: (j['title'] as String?) ?? '',
    body: (j['body'] as String?) ?? '',
    kind: (j['kind'] as String?) ?? 'quick',
    starred: (j['starred'] as bool?) ?? false,
    createdAt: DateTime.parse(j['created_at'] as String).toLocal(),
    updatedAt: DateTime.parse(j['updated_at'] as String).toLocal(),
  );

  /// The title, or the body's first line when the title is empty.
  String get displayTitle {
    if (title.trim().isNotEmpty) return title.trim();
    for (final line in body.split('\n')) {
      final t = line.replaceAll(RegExp(r'^[#>\-*\s:]+|\[.\]\s*'), '').trim();
      if (t.isNotEmpty && t != '---') {
        return t.length > 60 ? '${t.substring(0, 60)}…' : t;
      }
    }
    return 'Sem título';
  }

  /// The first lines of the body as plain text, for the list.
  String get preview {
    final text = body
        .replaceAll(RegExp(r'^---\n[\s\S]*?\n---\n', multiLine: false), '')
        .replaceAll(RegExp(r'^:{3,}.*$', multiLine: true), '')
        .replaceAll(RegExp(r'[#*`>=]|\{[^}]*\}'), '')
        .replaceAllMapped(RegExp(r'\[\[([^\]|]+)(?:\|([^\]]+))?\]\]'),
            (m) => m.group(2) ?? m.group(1)!)
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return text.length > 140 ? '${text.substring(0, 140)}…' : text;
  }

  Note copyWith({String? title, String? body, bool? starred, DateTime? updatedAt}) =>
      Note(
        id: id,
        title: title ?? this.title,
        body: body ?? this.body,
        kind: kind,
        starred: starred ?? this.starred,
        createdAt: createdAt,
        updatedAt: updatedAt ?? this.updatedAt,
      );
}
