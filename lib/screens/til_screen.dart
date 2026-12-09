import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:share_plus/share_plus.dart';

import '../app_theme.dart';
import '../models/til_card.dart';
import '../services/clipboard_repository.dart';
import '../services/til_repository.dart';

/// A look for the TIL picture.
class TilTheme {
  final String id;
  final String name;
  final List<Color> background;
  final Alignment begin;
  final Alignment end;
  final Color text;

  /// Kicker pill and rule color.
  final Color accent;

  /// Text on the kicker pill.
  final Color onAccent;

  /// The two soft light blobs behind the text.
  final Color glowA;
  final Color glowB;

  /// Neon glow on the text.
  final bool neon;

  /// Monospace "terminal" look: kickers as `// label`.
  final bool mono;

  const TilTheme({
    required this.id,
    required this.name,
    required this.background,
    this.begin = Alignment.topLeft,
    this.end = Alignment.bottomRight,
    required this.text,
    required this.accent,
    required this.onAccent,
    required this.glowA,
    required this.glowB,
    this.neon = false,
    this.mono = false,
  });

  bool get dark => text.computeLuminance() > 0.5;
}

const tilThemes = [
  TilTheme(
    id: 'neon',
    name: 'Neon',
    background: [Color(0xFF0D0221), Color(0xFF1A0B3D), Color(0xFF0D0221)],
    text: Colors.white,
    accent: Color(0xFFFF2BD6),
    onAccent: Colors.white,
    glowA: Color(0xFFFF2BD6),
    glowB: Color(0xFF00F0FF),
    neon: true,
  ),
  TilTheme(
    id: 'synthwave',
    name: 'Synthwave',
    background: [Color(0xFF3A0CA3), Color(0xFFB5179E), Color(0xFFFF7A00)],
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    text: Colors.white,
    accent: Color(0xFFFFE066),
    onAccent: Color(0xFF3A0CA3),
    glowA: Color(0xFF4CC9F0),
    glowB: Color(0xFFFFE066),
  ),
  TilTheme(
    id: 'aurora',
    name: 'Aurora',
    background: [Color(0xFF041B2D), Color(0xFF0B5D5E), Color(0xFF4B2E83)],
    text: Colors.white,
    accent: Color(0xFF7CFFCB),
    onAccent: Color(0xFF041B2D),
    glowA: Color(0xFF7CFFCB),
    glowB: Color(0xFFB794F6),
  ),
  TilTheme(
    id: 'fire',
    name: 'Fogo',
    background: [Color(0xFFF12711), Color(0xFFF5AF19)],
    text: Colors.white,
    accent: Color(0xFF2D0A00),
    onAccent: Color(0xFFFFE8A3),
    glowA: Color(0xFFFFF3B0),
    glowB: Color(0xFFB80F0A),
  ),
  TilTheme(
    id: 'citrus',
    name: 'Cítrico',
    background: [Color(0xFFFFF35C), Color(0xFFFFB238)],
    text: Color(0xFF1F1300),
    accent: Color(0xFFD7263D),
    onAccent: Colors.white,
    glowA: Colors.white,
    glowB: Color(0xFFFF6B35),
  ),
  TilTheme(
    id: 'candy',
    name: 'Algodão-doce',
    background: [Color(0xFFFBC2EB), Color(0xFFA6C1EE)],
    text: Color(0xFF2B2160),
    accent: Color(0xFFE0399B),
    onAccent: Colors.white,
    glowA: Colors.white,
    glowB: Color(0xFF8EC5FC),
  ),
  TilTheme(
    id: 'terminal',
    name: 'Terminal',
    background: [Color(0xFF020602), Color(0xFF0B1F0B)],
    text: Color(0xFFB6FFB0),
    accent: Color(0xFF39FF14),
    onAccent: Color(0xFF020602),
    glowA: Color(0xFF39FF14),
    glowB: Color(0xFF00B37A),
    neon: true,
    mono: true,
  ),
  TilTheme(
    id: 'paper',
    name: 'Papel',
    background: [Color(0xFFFFF8F3), Color(0xFFFFE4D6)],
    text: Color(0xFF2D1B14),
    accent: Color(0xFFFF8C42),
    onAccent: Colors.white,
    glowA: Color(0xFFFFB366),
    glowB: Color(0xFFFFFFFF),
  ),
];

enum TilShape {
  square('Quadrado', 1, Icons.crop_square_rounded),
  story('Story', 9 / 16, Icons.crop_portrait_rounded),
  wide('Paisagem', 16 / 9, Icons.crop_landscape_rounded);

  final String label;
  final double aspect;
  final IconData icon;
  const TilShape(this.label, this.aspect, this.icon);
}

/// Captions printed on the card, in the card's language.
const _captions = {
  'pt': 'Hoje eu aprendi',
  'en': 'Today I learned',
  'es': 'Hoy aprendí',
};

/// Mais > TIL, or "TIL" in a to-do's editor: a fun fact becomes a flashy
/// PNG to share or copy. The local Qwen on the PC (worker til_task)
/// translates it and, if asked, adds a Community-Notes-style context box;
/// while the PC is off the card simply stays in the original language.
class TilScreen extends StatefulWidget {
  final String initialText;
  final String? todoId;

  const TilScreen({super.key, this.initialText = '', this.todoId});

  @override
  State<TilScreen> createState() => _TilScreenState();
}

class _TilScreenState extends State<TilScreen> {
  static const _offlineAfter = Duration(seconds: 20);

  final _repo = TilRepository.instance;
  final _boundary = GlobalKey();
  late final _text = TextEditingController(text: widget.initialText);

  String? _target = 'pt';
  bool _wantNote = false;
  String _model = 'qwen';
  int _theme = 0;
  TilShape _shape = TilShape.square;
  bool _showTranslation = true;
  bool _busy = false;

  String? _rowId;
  TilCard? _row;
  String? _sent;
  DateTime? _sentAt;
  String? _requestError;
  StreamSubscription<TilCard?>? _sub;
  Timer? _debounce;
  Timer? _offlineTimer;

  bool get _canCopy =>
      kIsWeb ||
      !(defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.fuchsia);

  @override
  void initState() {
    super.initState();
    _text.addListener(_onTextChanged);
    _loadPrefs();
  }

  @override
  void dispose() {
    _sub?.cancel();
    _debounce?.cancel();
    _offlineTimer?.cancel();
    _text.dispose();
    super.dispose();
  }

  Future<void> _loadPrefs() async {
    final p = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      final t = tilThemes.indexWhere((t) => t.id == p.getString('til_theme'));
      if (t >= 0) _theme = t;
      final lang = p.getString('til_lang');
      if (lang != null) _target = lang == 'orig' ? null : lang;
      _wantNote = p.getBool('til_note') ?? false;
      _model = p.getString('til_model') ?? 'qwen';
      _shape = TilShape.values.firstWhere(
        (s) => s.name == p.getString('til_shape'),
        orElse: () => TilShape.square,
      );
    });
    _sync();
  }

  Future<void> _savePrefs() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('til_theme', tilThemes[_theme].id);
    await p.setString('til_lang', _target ?? 'orig');
    await p.setBool('til_note', _wantNote);
    await p.setString('til_model', _model);
    await p.setString('til_shape', _shape.name);
  }

  void _onTextChanged() {
    setState(() {});
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 1500), _sync);
  }

  void _changeOptions(VoidCallback change) {
    setState(change);
    _savePrefs();
    _sync();
  }

  bool get _needsWorker => _target != null || _wantNote;

  /// Everything the worker has answered this session, so switching the
  /// note or the language back never asks the model again. Keyed by the
  /// trimmed text (and language).
  final _translations = <String, String>{};
  final _notes = <String, String>{};

  String get _key => _text.text.trim();
  String _langKey(String text, String lang) => '$lang\u0000$text';

  void _remember(TilCard row) {
    final text = row.text.trim();
    final t = row.translation?.trim() ?? '';
    if (row.targetLang != null && t.isNotEmpty) {
      _translations[_langKey(text, row.targetLang!)] = t;
    }
    final n = row.note?.trim() ?? '';
    if (n.isNotEmpty) _notes[text] = n;
  }

  /// Sends only what is still missing (translation into [_target] and/or
  /// the context note) for the current text.
  Future<void> _sync() async {
    _debounce?.cancel();
    final text = _key;
    if (text.isEmpty || !_needsWorker || !_repo.signedIn) return;
    final row = _row;
    final sameText = row != null && row.text.trim() == text;
    final pending = sameText && row.isBusy;
    final needTranslation =
        _target != null &&
        !_translations.containsKey(_langKey(text, _target!)) &&
        !(pending && row.targetLang == _target && row.translation == null);
    final needNote =
        _wantNote &&
        !_notes.containsKey(text) &&
        !(pending && row.wantNote && row.note == null);
    if (!needTranslation && !needNote) return;
    final sig = '$text|${needTranslation ? _target : ''}|$needNote';
    if (sig == _sent) return;
    _sent = sig;
    try {
      if (_rowId == null) {
        final id = await _repo.create(
          text: text,
          targetLang: needTranslation ? _target : null,
          wantNote: needNote,
          model: _model,
          theme: tilThemes[_theme].id,
          todoId: widget.todoId,
        );
        _listen(id);
      } else {
        // A translation already on the row stays (and isn't redone)
        // unless the text or the language changed.
        await _repo.request(
          _rowId!,
          text: text,
          targetLang: needTranslation
              ? _target
              : (sameText ? row.targetLang : null),
          clearTranslation: needTranslation || !sameText,
          wantNote: needNote,
          clearNote: !sameText,
          model: _model,
        );
      }
      _requestError = null;
      _sentAt = DateTime.now();
      _showTranslation = true;
      _offlineTimer?.cancel();
      _offlineTimer = Timer(_offlineAfter, () {
        if (mounted) setState(() {});
      });
    } catch (e) {
      // Offline or migration 056 not run: the card stays in the original.
      _sent = null;
      _requestError = '$e';
    }
    if (mounted) setState(() {});
  }

  void _listen(String id) {
    _sub?.cancel();
    _rowId = id;
    _sub = _repo.watch(id).listen((row) {
      if (!mounted) return;
      setState(() {
        _row = row;
        if (row != null) _remember(row);
      });
    }, onError: (_) {});
  }

  /// Translation of the current text into [_target], if known and
  /// actually different from the original.
  String? get _translation {
    if (_target == null) return null;
    final t = _translations[_langKey(_key, _target!)];
    return t == null || t == _key ? null : t;
  }

  bool get _translated => _translation != null;

  String get _shownText =>
      _translated && _showTranslation ? _translation! : _text.text;

  String get _shownLang {
    if (_translated && _showTranslation) return _target!;
    final row = _row;
    final src = row != null && row.text.trim() == _key && row.sourceLang != null
        ? row.sourceLang!
        : guessLang(_text.text);
    return _captions.containsKey(src) ? src : 'en';
  }

  /// The context note: always in Portuguese, hidden while the switch is off.
  String? get _shownNote => _wantNote ? _notes[_key] : null;

  String get _modelName => _model == 'claude' ? 'Claude' : 'Qwen';

  Future<Uint8List> _png() async {
    final boundary =
        _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    // 1080 px on the short side whatever the screen.
    final short = math.min(boundary.size.width, boundary.size.height);
    final image = await boundary.toImage(pixelRatio: 1080 / short);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  }

  String get _fileName {
    final first = parseTil(_shownText).firstOrNull;
    final words = (first?.body ?? 'til')
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9à-ÿ]+'), '_')
        .split('_')
        .where((w) => w.isNotEmpty)
        .take(6)
        .join('_');
    return 'til_$words.png';
  }

  Future<void> _share() async {
    await _run(() async {
      final bytes = await _png();
      final name = _fileName;
      final note = _shownNote;
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile.fromData(bytes, name: name, mimeType: 'image/png')],
          fileNameOverrides: [name],
          text: note == null ? _shownText : '$_shownText\n\n($note)',
        ),
      );
    });
  }

  Future<void> _copy() async {
    await _run(() async {
      await ClipboardRepository.instance.writeImage(await _png());
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Imagem copiada')));
    });
  }

  Future<void> _run(Future<void> Function() work) async {
    if (_text.text.trim().isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() => _busy = true);
    try {
      await work();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Não foi possível criar a imagem: $e'),
          backgroundColor: AppTheme.darkBrown,
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openHistory() async {
    List<TilCard> items;
    try {
      items = await _repo.recent();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Sem histórico: $e')));
      return;
    }
    if (!mounted) return;
    final picked = await showModalBottomSheet<TilCard>(
      context: context,
      backgroundColor: AppTheme.white,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.radiusLarge),
        ),
      ),
      builder: (context) => _HistorySheet(items: items, repo: _repo),
    );
    if (picked == null || !mounted) return;
    _text.removeListener(_onTextChanged);
    _text.text = picked.text;
    _text.addListener(_onTextChanged);
    setState(() {
      _target = picked.targetLang;
      _wantNote = picked.wantNote;
      _model = picked.model;
      final t = tilThemes.indexWhere((t) => t.id == picked.theme);
      if (t >= 0) _theme = t;
      _row = picked;
      _remember(picked);
      _sent = null;
      _sentAt = picked.updatedAt;
      _showTranslation = true;
    });
    _listen(picked.id);
  }

  @override
  Widget build(BuildContext context) {
    final theme = tilThemes[_theme];
    return Scaffold(
      backgroundColor: AppTheme.creamBackground,
      appBar: AppBar(
        title: const Text('TIL'),
        actions: [
          IconButton(
            tooltip: _shape.label,
            icon: Icon(_shape.icon),
            onPressed: () => _changeOptions(() {
              _shape =
                  TilShape.values[(_shape.index + 1) % TilShape.values.length];
            }),
          ),
          if (_repo.signedIn)
            IconButton(
              tooltip: 'Anteriores',
              icon: const Icon(Icons.history_rounded),
              onPressed: _openHistory,
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                  child: AspectRatio(
                    aspectRatio: _shape.aspect,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        boxShadow: AppTheme.imageShadow,
                      ),
                      child: RepaintBoundary(
                        key: _boundary,
                        child: TilCardView(
                          text: _shownText.trim().isEmpty
                              ? 'Fun Fact: escreva aqui algo que você aprendeu hoje.'
                              : _shownText,
                          note: _shownNote,
                          lang: _shownLang,
                          theme: theme,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            _buildStatus(),
            _buildControls(),
          ],
        ),
      ),
    );
  }

  /// What the worker is doing, and the Original/Tradução switch.
  Widget _buildStatus() {
    if (_text.text.trim().isEmpty || !_needsWorker) {
      return const SizedBox(height: 4);
    }
    final row = _row;
    final stale = row != null && row.text.trim() != _text.text.trim();
    Widget line(IconData icon, String text, {Widget? trailing, Color? color}) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 12, 4),
        child: Row(
          children: [
            Icon(icon, size: 16, color: color ?? AppTheme.mediumBrown),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                text,
                style: AppTheme.caption.copyWith(color: color),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            ?trailing,
          ],
        ),
      );
    }

    if (!_repo.signedIn) {
      return line(
        Icons.cloud_off_rounded,
        'Entre na conta para o $_modelName traduzir. A imagem vai no original.',
      );
    }
    if (_requestError != null) {
      return line(
        Icons.cloud_off_rounded,
        'Sem conexão com a fila (rodou a migração 056?). A imagem vai no original.',
        trailing: TextButton(onPressed: _sync, child: const Text('Tentar')),
      );
    }
    final missing =
        (_target != null &&
            _translation == null &&
            !_translations.containsKey(_langKey(_key, _target!))) ||
        (_wantNote && !_notes.containsKey(_key));
    if (missing && (row == null || stale || row.isBusy)) {
      final waiting =
          _sentAt != null &&
          DateTime.now().difference(_sentAt!) > _offlineAfter;
      if (waiting && row?.status != TilStatus.processing) {
        return line(
          Icons.power_off_rounded,
          'PC desligado? A imagem vai no original até o $_modelName responder.',
        );
      }
      final what = [
        if (row != null && row.targetLang != null && row.translation == null)
          'traduzindo',
        if (row != null && row.wantNote && row.note == null)
          'checando os fatos',
      ].join(' e ');
      return line(
        Icons.hourglass_top_rounded,
        row?.status == TilStatus.processing
            ? '$_modelName $what…'
            : 'Na fila para o $_modelName…',
      );
    }
    if (row != null && row.status == TilStatus.error && missing) {
      return line(
        Icons.error_outline_rounded,
        'Sem resposta: ${row.errorMessage ?? 'erro'}. A imagem vai no original.',
        trailing: TextButton(
          onPressed: () {
            _sent = null;
            _sync();
          },
          child: const Text('Tentar'),
        ),
      );
    }
    if (!_translated) return const SizedBox(height: 4);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 12, 4),
      child: Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          ChoiceChip(
            label: const Text('Original'),
            selected: !_showTranslation,
            onSelected: (_) => setState(() => _showTranslation = false),
          ),
          ChoiceChip(
            label: Text(tilLangs[_target] ?? 'Tradução'),
            selected: _showTranslation,
            onSelected: (_) => setState(() => _showTranslation = true),
          ),
          if (row?.modelUsed != null)
            Text('por ${row!.modelUsed}', style: AppTheme.caption),
        ],
      ),
    );
  }

  Widget _buildControls() {
    final maxHeight = MediaQuery.sizeOf(context).height * 0.45;
    return Container(
      constraints: BoxConstraints(maxHeight: maxHeight),
      color: AppTheme.white,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _text,
              minLines: 2,
              maxLines: 6,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                hintText:
                    'Fun Fact: ...\n\nFunner Fact: ... (um parágrafo por fato)',
                isDense: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
                ),
              ),
            ),
            const SizedBox(height: 10),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  const Icon(
                    Icons.translate_rounded,
                    size: 18,
                    color: AppTheme.mediumBrown,
                  ),
                  const SizedBox(width: 8),
                  for (final entry in <String?, String>{
                    null: 'Original',
                    ...tilLangs,
                  }.entries)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(entry.value),
                        selected: _target == entry.key,
                        onSelected: (_) =>
                            _changeOptions(() => _target = entry.key),
                      ),
                    ),
                ],
              ),
            ),
            Row(
              children: [
                Expanded(
                  child: SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Nota de contexto'),
                    subtitle: const Text('Checagem estilo Twitter'),
                    value: _wantNote,
                    activeThumbColor: AppTheme.primaryOrange,
                    onChanged: (v) => _changeOptions(() => _wantNote = v),
                  ),
                ),
                const SizedBox(width: 8),
                SegmentedButton<String>(
                  showSelectedIcon: false,
                  style: const ButtonStyle(
                    visualDensity: VisualDensity.compact,
                  ),
                  segments: const [
                    ButtonSegment(value: 'qwen', label: Text('Qwen')),
                    ButtonSegment(value: 'claude', label: Text('Claude')),
                  ],
                  selected: {_model},
                  onSelectionChanged: (s) =>
                      _changeOptions(() => _model = s.first),
                ),
              ],
            ),
            const SizedBox(height: 6),
            SizedBox(
              height: 44,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  for (var i = 0; i < tilThemes.length; i++)
                    Tooltip(
                      message: tilThemes[i].name,
                      child: GestureDetector(
                        onTap: () {
                          _changeOptions(() => _theme = i);
                          if (_rowId != null) {
                            _repo
                                .saveTheme(_rowId!, tilThemes[i].id)
                                .catchError((_) {});
                          }
                        },
                        child: Container(
                          width: 44,
                          height: 44,
                          margin: const EdgeInsets.only(right: 10),
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: tilThemes[i].begin,
                              end: tilThemes[i].end,
                              colors: tilThemes[i].background.length > 1
                                  ? tilThemes[i].background
                                  : [
                                      tilThemes[i].background.first,
                                      tilThemes[i].background.first,
                                    ],
                            ),
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: i == _theme
                                  ? AppTheme.primaryOrange
                                  : AppTheme.borderBrown,
                              width: i == _theme ? 3 : 1,
                            ),
                          ),
                          child: Center(
                            child: Text(
                              'TIL',
                              style: TextStyle(
                                fontFamily: 'BebasNeue',
                                color: tilThemes[i].accent,
                                fontSize: 15,
                                letterSpacing: 1,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                if (_canCopy) ...[
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _busy ? null : _copy,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppTheme.primaryOrange,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                      icon: const Icon(Icons.copy_rounded),
                      label: const Text('Copiar'),
                    ),
                  ),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  flex: 2,
                  child: ElevatedButton.icon(
                    onPressed: _busy ? null : _share,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.primaryOrange,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    icon: _busy
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.ios_share_rounded),
                    label: const Text('Compartilhar imagem'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _HistorySheet extends StatefulWidget {
  final List<TilCard> items;
  final TilRepository repo;

  const _HistorySheet({required this.items, required this.repo});

  @override
  State<_HistorySheet> createState() => _HistorySheetState();
}

class _HistorySheetState extends State<_HistorySheet> {
  late final _items = List.of(widget.items);

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.7,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('TILs anteriores', style: AppTheme.sectionTitle),
            ),
            if (_items.isEmpty)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Text('Nenhum ainda', style: AppTheme.caption),
              ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final t in _items)
                    ListTile(
                      leading: Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: LinearGradient(
                            colors: [
                              ...(tilThemes
                                          .where((x) => x.id == t.theme)
                                          .firstOrNull ??
                                      tilThemes.first)
                                  .background,
                              tilThemes.first.background.last,
                            ].take(2).toList(),
                          ),
                        ),
                      ),
                      title: Text(
                        t.text,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        [
                          tilLangs[t.targetLang] ?? 'Original',
                          if (t.wantNote) 'com contexto',
                          if (t.status == TilStatus.error) 'erro',
                          if (t.isBusy) 'na fila',
                        ].join(' · '),
                        style: AppTheme.caption,
                      ),
                      onTap: () => Navigator.pop(context, t),
                      trailing: IconButton(
                        tooltip: 'Apagar',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () async {
                          setState(() => _items.remove(t));
                          await widget.repo.delete(t.id).catchError((_) {});
                        },
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The picture itself. Laid out in a fixed 360-wide design space and
/// scaled to fit, so preview and export look identical at any size.
class TilCardView extends StatelessWidget {
  final String text;
  final String? note;

  /// Language of [text]: picks the card's own captions.
  final String lang;
  final TilTheme theme;

  const TilCardView({
    super.key,
    required this.text,
    this.note,
    this.lang = 'en',
    required this.theme,
  });

  static const _designWidth = 360.0;
  static const _padX = 30.0;

  String get _font => theme.mono ? 'JetBrainsMono' : 'Inter';

  List<Shadow>? _glow(Color c, [double blur = 12]) => theme.neon
      ? [
          Shadow(color: c.withValues(alpha: 0.85), blurRadius: blur),
          Shadow(color: c.withValues(alpha: 0.45), blurRadius: blur * 2.5),
        ]
      : null;

  TextStyle _bodyStyle(double size) => TextStyle(
    fontFamily: _font,
    fontSize: size,
    height: 1.3,
    fontWeight: FontWeight.w600,
    fontVariations: const [FontVariation('wght', 640)],
    letterSpacing: theme.mono ? 0 : -0.2,
    color: theme.text,
    shadows: _glow(theme.glowA.withValues(alpha: 0.6), 10),
  );

  static const _noteStyle = TextStyle(fontSize: 11.5, height: 1.35);

  static double _labelSize(double size) => (size * 0.48).clamp(10.0, 15.0);

  static double _textHeight(String text, TextStyle style, double width) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: width);
    final h = tp.height;
    tp.dispose();
    return h;
  }

  /// Largest body size (34 down to 10) whose blocks and note fit in
  /// [width] x [height]; the FittedBox below still guards anything left.
  double _fitSize(
    List<TilBlock> blocks,
    double width,
    double height, {
    bool withNote = true,
  }) {
    final noteH = note == null || !withNote
        ? 0.0
        : 22 +
              _textHeight(
                note!,
                _noteStyle.copyWith(fontFamily: _font),
                width - 24,
              );
    for (var size = 34.0; size > 10; size -= 1) {
      var h = noteH == 0 ? 0.0 : noteH + size * 0.9;
      for (var i = 0; i < blocks.length; i++) {
        if (i > 0) h += size * 0.9;
        if (blocks[i].label != null) {
          h += _labelSize(size) * 1.25 + 6 + size * 0.35;
        }
        h += _textHeight(blocks[i].body, _bodyStyle(size), width);
        if (h > height) break;
      }
      if (h <= height) return size;
    }
    return 10;
  }

  @override
  Widget build(BuildContext context) {
    final caption = _captions[lang] ?? _captions['en']!;
    final blocks = parseTil(text);
    return LayoutBuilder(
      builder: (context, c) {
        final h = _designWidth * c.maxHeight / c.maxWidth;
        final contentW = _designWidth - 2 * _padX;
        // Padding, header and footer take ~110 of the height.
        // Landscape: the context note goes beside the text, not under it.
        final side = note != null && h < _designWidth * 0.75;
        const gap = 14.0;
        final textW = side ? (contentW - gap) * 0.6 : contentW;
        final noteW = contentW - gap - textW;
        final size = _fitSize(blocks, textW, h - 112, withNote: !side);
        final text = SizedBox(
          width: textW,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < blocks.length; i++) ...[
                if (i > 0) SizedBox(height: size * 0.9),
                _block(blocks[i], size),
              ],
              if (note != null && !side) ...[
                SizedBox(height: size * 0.9),
                _note(),
              ],
            ],
          ),
        );
        return FittedBox(
          child: Material(
            type: MaterialType.transparency,
            child: SizedBox(
              width: _designWidth,
              height: h,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: theme.begin,
                    end: theme.end,
                    colors: theme.background.length > 1
                        ? theme.background
                        : [theme.background.first, theme.background.first],
                  ),
                ),
                child: Stack(
                  clipBehavior: Clip.hardEdge,
                  children: [
                    _blob(theme.glowA, 260, top: -90, right: -80),
                    _blob(theme.glowB, 300, bottom: -130, left: -110),
                    if (theme.mono) const Positioned.fill(child: _Scanlines()),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(_padX, 26, _padX, 22),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _header(caption),
                          const SizedBox(height: 14),
                          Expanded(
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: side
                                    ? Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.center,
                                        children: [
                                          text,
                                          const SizedBox(width: gap),
                                          SizedBox(
                                            width: noteW,
                                            child: _note(),
                                          ),
                                        ],
                                      )
                                    : text,
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Container(
                                width: 28,
                                height: 3,
                                decoration: BoxDecoration(
                                  color: theme.accent,
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              ),
                              const Spacer(),
                              Text(
                                '#TIL',
                                style: TextStyle(
                                  fontFamily: _font,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 1.5,
                                  color: theme.text.withValues(alpha: 0.55),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _blob(
    Color color,
    double size, {
    double? top,
    double? left,
    double? right,
    double? bottom,
  }) {
    return Positioned(
      top: top,
      left: left,
      right: right,
      bottom: bottom,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(
            colors: [
              color.withValues(alpha: theme.dark ? 0.45 : 0.6),
              color.withValues(alpha: 0),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(String caption) {
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(10, 3, 10, 1),
          decoration: BoxDecoration(
            color: theme.mono ? null : theme.accent,
            border: theme.mono ? Border.all(color: theme.accent) : null,
            borderRadius: BorderRadius.circular(theme.mono ? 2 : 20),
            boxShadow: theme.neon
                ? [
                    BoxShadow(
                      color: theme.accent.withValues(alpha: 0.7),
                      blurRadius: 14,
                    ),
                  ]
                : null,
          ),
          child: Text(
            theme.mono ? r'$ til' : 'TIL',
            style: TextStyle(
              fontFamily: theme.mono ? _font : 'BebasNeue',
              fontSize: theme.mono ? 13 : 22,
              height: 1.1,
              letterSpacing: theme.mono ? 0 : 2,
              color: theme.mono ? theme.accent : theme.onAccent,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            caption.toUpperCase(),
            style: TextStyle(
              fontFamily: _font,
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              fontVariations: const [FontVariation('wght', 700)],
              letterSpacing: 1.8,
              color: theme.text.withValues(alpha: 0.75),
            ),
          ),
        ),
        Icon(
          Icons.auto_awesome,
          size: 18,
          color: theme.accent,
          shadows: _glow(theme.accent, 8),
        ),
      ],
    );
  }

  Widget _block(TilBlock b, double size) {
    final body = Text(b.body, style: _bodyStyle(size));
    if (b.label == null) return body;
    final labelSize = _labelSize(size);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (theme.mono)
          Text(
            '// ${b.label!.toLowerCase().replaceAll(' ', '_')}',
            style: TextStyle(
              fontFamily: _font,
              fontSize: labelSize,
              color: theme.accent,
              shadows: _glow(theme.accent, 6),
            ),
          )
        else
          Container(
            padding: const EdgeInsets.fromLTRB(9, 3, 9, 3),
            decoration: BoxDecoration(
              color: theme.accent,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              b.label!.toUpperCase(),
              style: TextStyle(
                fontFamily: _font,
                fontSize: labelSize,
                fontWeight: FontWeight.w800,
                fontVariations: const [FontVariation('wght', 800)],
                letterSpacing: 1.4,
                color: theme.onAccent,
              ),
            ),
          ),
        SizedBox(height: size * 0.35),
        body,
      ],
    );
  }

  /// Community-Notes-style box.
  Widget _note() {
    final onDark = theme.dark;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 11),
      decoration: BoxDecoration(
        color: onDark
            ? Colors.white.withValues(alpha: 0.10)
            : Colors.white.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(theme.mono ? 2 : 12),
        border: Border.all(
          color: theme.text.withValues(alpha: onDark ? 0.25 : 0.15),
        ),
      ),
      child: Text(
        note!,
        style: _noteStyle.copyWith(
          fontFamily: _font,
          color: theme.text.withValues(alpha: 0.9),
        ),
      ),
    );
  }
}

/// Faint CRT lines for the terminal look.
class _Scanlines extends StatelessWidget {
  const _Scanlines();

  @override
  Widget build(BuildContext context) =>
      CustomPaint(painter: _ScanlinePainter());
}

class _ScanlinePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()..color = Colors.white.withValues(alpha: 0.035);
    for (double y = 0; y < size.height; y += 3) {
      canvas.drawRect(Rect.fromLTWH(0, y, size.width, 1), p);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
