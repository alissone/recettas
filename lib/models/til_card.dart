enum TilStatus { requested, processing, done, error }

/// Languages a TIL can be translated into. null target = keep original.
const tilLangs = {'pt': 'Português', 'en': 'English', 'es': 'Español'};

/// A fun fact turned into a shareable picture (table til_cards, migration
/// 056). The worker on the PC fills [translation] / [note]; until then the
/// card shows [text] as written.
class TilCard {
  final String id;
  final String text;
  final String? targetLang;
  final bool wantNote;

  /// 'qwen' (local) or 'claude'.
  final String model;
  final TilStatus status;
  final String? translation;
  final String? note;
  final String? sourceLang;
  final String? modelUsed;
  final String? theme;
  final String? errorMessage;
  final DateTime createdAt;
  final DateTime updatedAt;

  TilCard({
    required this.id,
    required this.text,
    this.targetLang,
    this.wantNote = false,
    this.model = 'qwen',
    required this.status,
    this.translation,
    this.note,
    this.sourceLang,
    this.modelUsed,
    this.theme,
    this.errorMessage,
    required this.createdAt,
    required this.updatedAt,
  });

  bool get isBusy =>
      status == TilStatus.requested || status == TilStatus.processing;

  factory TilCard.fromJson(Map<String, dynamic> json) {
    final created = DateTime.parse(json['created_at']).toLocal();
    return TilCard(
      id: json['id'],
      text: json['text'] ?? '',
      targetLang: json['target_lang'],
      wantNote: json['want_note'] == true,
      model: json['model'] ?? 'qwen',
      status: TilStatus.values.firstWhere(
        (s) => s.name == json['status'],
        orElse: () => TilStatus.error,
      ),
      translation: json['translation'],
      note: json['note'],
      sourceLang: json['source_lang'],
      modelUsed: json['model_used'],
      theme: json['theme'],
      errorMessage: json['error_message'],
      createdAt: created,
      updatedAt: json['updated_at'] == null
          ? created
          : DateTime.parse(json['updated_at']).toLocal(),
    );
  }
}

/// One paragraph of a TIL: an optional kicker ("Fun Fact") and its body.
class TilBlock {
  final String? label;
  final String body;

  const TilBlock(this.label, this.body);

  @override
  bool operator ==(Object other) =>
      other is TilBlock && other.label == label && other.body == body;

  @override
  int get hashCode => Object.hash(label, body);

  @override
  String toString() => 'TilBlock($label, $body)';
}

/// "Fun Fact: ..." — a short lead-in (up to 5 words, no URL) before a colon.
final _kicker = RegExp(r'^([^:\n/]{1,40}?):\s+(\S[\s\S]*)$');

/// Splits a TIL into paragraphs (blank lines; single line breaks too when
/// there are no blank lines), pulling a leading "Label:" out of each.
List<TilBlock> parseTil(String text) {
  final t = text.replaceAll('\r\n', '\n').trim();
  if (t.isEmpty) return const [];
  final parts = t.contains(RegExp(r'\n\s*\n'))
      ? t.split(RegExp(r'\n\s*\n'))
      : t.split('\n');
  final out = <TilBlock>[];
  for (final raw in parts) {
    final p = raw.trim();
    if (p.isEmpty) continue;
    final m = _kicker.firstMatch(p);
    final label = m?.group(1)!.trim();
    if (m != null && label!.split(RegExp(r'\s+')).length <= 5) {
      out.add(TilBlock(label, m.group(2)!.trim()));
    } else {
      out.add(TilBlock(null, p));
    }
  }
  return out;
}

/// Rough guess of the language a text is in, used for the card's own
/// captions before (or without) the worker's answer.
String guessLang(String text) {
  final words = text.toLowerCase().split(RegExp(r"[^a-zà-ÿ']+"));
  var en = 0, pt = 0, es = 0;
  for (final w in words) {
    if (const {
      'the',
      'of',
      'and',
      'is',
      'that',
      'none',
      'any',
      'have',
      "isn't",
      'where',
      'about',
      'two',
    }.contains(w))
      en++;
    if (const {
      'de',
      'que',
      'não',
      'é',
      'uma',
      'um',
      'os',
      'nenhum',
      'com',
      'sobre',
      'você',
      'são',
    }.contains(w))
      pt++;
    if (const {
      'el',
      'los',
      'las',
      'que',
      'es',
      'una',
      'ninguna',
      'del',
      'sobre',
      'y',
      'con',
    }.contains(w))
      es++;
  }
  if (en >= pt && en >= es) return en == 0 ? 'pt' : 'en';
  return pt >= es ? 'pt' : 'es';
}
