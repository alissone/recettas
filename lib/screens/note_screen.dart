import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_theme.dart';
import '../models/note.dart';
import '../services/notes_repository.dart';
import '../utils/links.dart';
import '../widgets/note_markdown.dart';
import '../widgets/source_editor.dart';

/// One note: the source on the left (or the "Editar" tab on a phone) and
/// the live preview on the right, like a LaTeX editor that rebuilds on
/// every keystroke. Saves itself a moment after you stop typing.
class NoteScreen extends StatefulWidget {
  /// Null for a new note.
  final Note? note;

  /// Open in preview, scrolled to this section (from a citation).
  final int? section;

  /// Body for a new note (e.g. a chat message saved as a note).
  final String initialTitle;
  final String initialBody;

  const NoteScreen({
    super.key,
    this.note,
    this.section,
    this.initialTitle = '',
    this.initialBody = '',
  });

  /// Opens a `note:<id>#s<section>` link (assistant citations).
  static Future<void> openRef(BuildContext context, String href) async {
    final m = RegExp(
      r'^note:([0-9a-fA-F-]{36})(?:#s(\d+))?',
    ).firstMatch(href.trim());
    if (m == null) return;
    final messenger = ScaffoldMessenger.of(context);
    Note? note;
    try {
      note = await NotesRepository.instance.byId(m.group(1)!);
    } catch (_) {}
    if (!context.mounted) return;
    if (note == null) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Essa nota não existe mais.')),
      );
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) =>
            NoteScreen(note: note, section: int.tryParse(m.group(2) ?? '')),
      ),
    );
  }

  /// Opens a link from a note or a chat reply: notes in the app, the rest
  /// in the browser.
  static Future<void> openLink(BuildContext context, String href) async {
    if (href.startsWith('note:')) return openRef(context, href);
    await Links.open(context, href);
  }

  @override
  State<NoteScreen> createState() => _NoteScreenState();
}

enum _Save { saved, pending, saving, failed }

class _NoteScreenState extends State<NoteScreen> {
  late final TextEditingController _title;
  late final TextEditingController _body;
  Note? _note;
  late bool _starred;
  late bool _preview;
  // Web only: the CodeMirror source editor and its Vim keys (remembered).
  final _source = SourceEditorController();
  bool _vim = false;
  static const _vimKey = 'notes_vim';
  _Save _state = _Save.saved;
  Timer? _debounce;
  Future<void> _saving = Future.value();

  static const _wide = 900.0;

  @override
  void initState() {
    super.initState();
    _note = widget.note;
    _starred = widget.note?.starred ?? false;
    _title = TextEditingController(
      text: widget.note?.title ?? widget.initialTitle,
    );
    _body = TextEditingController(
      text: widget.note?.body ?? widget.initialBody,
    );
    _preview =
        widget.section != null ||
        (widget.note?.body.trim().isNotEmpty ?? false);
    _title.addListener(_changed);
    _body.addListener(_changed);
    if (widget.note == null && widget.initialBody.isNotEmpty) _changed();
    if (kSourceEditorAvailable) {
      SharedPreferences.getInstance().then((p) {
        if (mounted) setState(() => _vim = p.getBool(_vimKey) ?? false);
      });
    }
  }

  Future<void> _toggleVim() async {
    setState(() => _vim = !_vim);
    (await SharedPreferences.getInstance()).setBool(_vimKey, _vim);
    _source.focus();
  }

  @override
  void dispose() {
    if (_debounce?.isActive ?? false) {
      _debounce!.cancel();
      unawaited(_save());
    }
    _title.dispose();
    _body.dispose();
    super.dispose();
  }

  void _changed() {
    if (_note != null &&
        _title.text == _note!.title &&
        _body.text == _note!.body) {
      return;
    }
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 700), _save);
    if (mounted) setState(() => _state = _Save.pending);
  }

  /// Saves are chained so a slow first save can't create the note twice.
  Future<void> _save() {
    _saving = _saving.then((_) async {
      final title = _title.text.trim();
      final body = _body.text;
      try {
        if (_note == null) {
          if (title.isEmpty && body.trim().isEmpty) return;
          _mark(_Save.saving);
          _note = await NotesRepository.instance.create(
            title: title,
            body: body,
            starred: _starred,
          );
        } else {
          if (title == _note!.title && body == _note!.body) {
            _mark(_Save.saved);
            return;
          }
          _mark(_Save.saving);
          _note = await NotesRepository.instance.update(
            _note!,
            title: title,
            body: body,
          );
        }
        _mark(_debounce?.isActive ?? false ? _Save.pending : _Save.saved);
      } catch (e) {
        debugPrint('Note save failed: $e');
        _mark(_Save.failed);
      }
    });
    return _saving;
  }

  void _mark(_Save s) {
    if (mounted) setState(() => _state = s);
  }

  Future<void> _toggleStar() async {
    setState(() => _starred = !_starred);
    await _save();
    if (_note != null && _note!.starred != _starred) {
      try {
        _note = await NotesRepository.instance.update(
          _note!,
          starred: _starred,
        );
      } catch (e) {
        _snack('Não foi possível salvar: $e');
      }
    }
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Apagar nota?'),
        content: Text('"${_note?.displayTitle ?? 'Sem título'}" será apagada.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Apagar'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    _debounce?.cancel();
    await _saving;
    if (_note != null) await NotesRepository.instance.delete(_note!);
    if (mounted) Navigator.pop(context);
  }

  Future<void> _openWiki(String title) async {
    await _save();
    final repo = NotesRepository.instance;
    final target = repo.byTitle(title);
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => target != null
            ? NoteScreen(note: target)
            : NoteScreen(initialTitle: title),
      ),
    );
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  // --- Editing helpers ---

  void _wrap(String left, [String? right]) {
    right ??= left;
    if (_source.attached) return _source.wrap(left, right);
    final text = _body.text;
    var sel = _body.selection;
    if (!sel.isValid) sel = TextSelection.collapsed(offset: text.length);
    final inner = text.substring(sel.start, sel.end);
    _body.value = TextEditingValue(
      text: text.replaceRange(sel.start, sel.end, '$left$inner$right'),
      selection: inner.isEmpty
          ? TextSelection.collapsed(offset: sel.start + left.length)
          : TextSelection(
              baseOffset: sel.start + left.length,
              extentOffset: sel.start + left.length + inner.length,
            ),
    );
  }

  /// Inserts [block] on its own lines at the cursor; [cursorAt] is where
  /// the cursor lands inside it.
  void _insertBlock(String block, {int? cursorAt}) {
    if (_source.attached) return _source.insertBlock(block, cursorAt: cursorAt);
    final text = _body.text;
    var sel = _body.selection;
    if (!sel.isValid) sel = TextSelection.collapsed(offset: text.length);
    final before = text.substring(0, sel.start);
    final selected = text.substring(sel.start, sel.end);
    final lead = before.isEmpty || before.endsWith('\n\n')
        ? ''
        : before.endsWith('\n')
        ? '\n'
        : '\n\n';
    var insert = block;
    var cursor = cursorAt ?? block.length;
    if (selected.isNotEmpty && block.contains('\n\n:::')) {
      // Wrap the selection in the block.
      insert = block.replaceFirst('\n\n:::', '\n$selected\n:::');
      cursor = insert.length;
    }
    _body.value = TextEditingValue(
      text: text.replaceRange(sel.start, sel.end, '$lead$insert'),
      selection: TextSelection.collapsed(
        offset: sel.start + lead.length + cursor,
      ),
    );
  }

  void _callout(String name) {
    final head = '::: $name ';
    _insertBlock('$head\n\n:::', cursorAt: head.length);
  }

  // --- Build ---

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final wide = c.maxWidth >= _wide;
        return Scaffold(
          backgroundColor: AppTheme.creamBackground,
          appBar: AppBar(
            backgroundColor: AppTheme.creamBackground,
            surfaceTintColor: Colors.transparent,
            foregroundColor: AppTheme.darkBrown,
            titleSpacing: 0,
            title: _status(),
            actions: [
              IconButton(
                tooltip: _starred
                    ? 'Tirar estrela'
                    : 'Marcar com estrela (o assistente consulta)',
                icon: Icon(
                  _starred ? Icons.star_rounded : Icons.star_border_rounded,
                  color: _starred
                      ? const Color(0xFFE9B949)
                      : AppTheme.darkBrown,
                ),
                onPressed: _toggleStar,
              ),
              if (!wide)
                // Labelled, so it can't be missed.
                TextButton.icon(
                  icon: Icon(
                    _preview ? Icons.edit_outlined : Icons.visibility_outlined,
                    size: 18,
                  ),
                  label: Text(_preview ? 'Editar' : 'Ver'),
                  style: TextButton.styleFrom(
                    foregroundColor: AppTheme.darkBrown,
                  ),
                  onPressed: () {
                    FocusScope.of(context).unfocus();
                    setState(() => _preview = !_preview);
                  },
                ),
              PopupMenuButton<String>(
                onSelected: (v) {
                  if (v == 'delete') _delete();
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'delete', child: Text('Apagar nota')),
                ],
              ),
            ],
          ),
          body: SafeArea(
            top: false,
            child: wide
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: _editor()),
                      const VerticalDivider(
                        width: 1,
                        color: AppTheme.lightPeach,
                      ),
                      Expanded(child: _previewPane()),
                    ],
                  )
                : _preview
                ? _previewPane()
                : _editor(),
          ),
        );
      },
    );
  }

  Widget _status() {
    final (text, color) = switch (_state) {
      _Save.saved => (
        _note == null ? 'Nova nota' : 'Salvo',
        AppTheme.mediumBrown,
      ),
      _Save.pending || _Save.saving => ('Salvando…', AppTheme.mediumBrown),
      _Save.failed => ('Não salvou — toque para tentar', Colors.red.shade700),
    };
    return GestureDetector(
      onTap: _state == _Save.failed ? _save : null,
      child: Text(text, style: AppTheme.caption.copyWith(color: color)),
    );
  }

  Widget _editor() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
          child: TextField(
            controller: _title,
            style: AppTheme.headingMedium,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              hintText: 'Título',
              border: InputBorder.none,
            ),
          ),
        ),
        _toolbar(),
        const Divider(height: 1, color: AppTheme.lightPeach),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: kSourceEditorAvailable
                ? SourceEditor(
                    text: _body,
                    controller: _source,
                    vim: _vim,
                    placeholder:
                        'Escreva em Markdown: ::: tip, ==destaque==, '
                        '[Alta]{.hi}, [[outra nota]]…',
                    onSave: _save,
                    onQuit: () => Navigator.maybePop(context),
                  )
                : TextField(
                    controller: _body,
                    autofocus:
                        widget.note == null && widget.initialBody.isEmpty,
                    maxLines: null,
                    expands: true,
                    textAlignVertical: TextAlignVertical.top,
                    keyboardType: TextInputType.multiline,
                    textCapitalization: TextCapitalization.sentences,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 14,
                      height: 1.5,
                      color: AppTheme.darkBrown,
                    ),
                    decoration: const InputDecoration(
                      hintText:
                          'Escreva em Markdown.\n\n'
                          '::: tip Dica\nCallouts com :::, ==destaque==, [Alta]{.hi}\n'
                          'e [[links para outras notas]].\n:::',
                      border: InputBorder.none,
                    ),
                  ),
          ),
        ),
      ],
    );
  }

  Widget _toolbar() {
    Widget btn(IconData icon, String tip, VoidCallback onTap) => IconButton(
      tooltip: tip,
      visualDensity: VisualDensity.compact,
      icon: Icon(icon, size: 20, color: AppTheme.lightBrown),
      onPressed: onTap,
    );
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        children: [
          if (kSourceEditorAvailable)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: FilterChip(
                label: const Text('Vim'),
                tooltip: 'Teclas do Vim (:w salva, :q volta, jk = Esc)',
                selected: _vim,
                showCheckmark: false,
                visualDensity: VisualDensity.compact,
                onSelected: (_) => _toggleVim(),
              ),
            ),
          btn(Icons.title, 'Título de seção', () => _insertBlock('## ')),
          btn(Icons.format_bold, 'Negrito', () => _wrap('**')),
          btn(Icons.format_italic, 'Itálico', () => _wrap('*')),
          btn(Icons.highlight, 'Destaque', () => _wrap('==')),
          btn(
            Icons.check_box_outlined,
            'Caixa de seleção',
            () => _insertBlock('- [ ] '),
          ),
          btn(Icons.format_list_bulleted, 'Lista', () => _insertBlock('- ')),
          btn(Icons.link, 'Link para nota', () => _wrap('[[', ']]')),
          btn(Icons.label_outline, 'Etiqueta', () => _wrap('[', ']{.hi}')),
          PopupMenuButton<String>(
            tooltip: 'Bloco colorido',
            icon: const Icon(
              Icons.dashboard_customize_outlined,
              size: 20,
              color: AppTheme.lightBrown,
            ),
            onSelected: (v) {
              if (v == 'split') {
                _insertBlock(
                  ':::: split\n::: panel Esquerda\n- \n:::\n::: panel Direita\n- \n:::\n::::',
                  cursorAt: ':::: split\n::: panel Esquerda\n- '.length,
                );
              } else {
                _callout(v);
              }
            },
            itemBuilder: (_) => [
              for (final (v, label) in const [
                ('callout', 'Destaque (laranja)'),
                ('tip', 'Dica (verde)'),
                ('warn', 'Atenção (amarelo)'),
                ('critical', 'Crítico (vermelho)'),
                ('blue', 'Azul'),
                ('purple', 'Roxo'),
                ('teal', 'Verde-água'),
                ('pink', 'Rosa'),
                ('gray', 'Cinza'),
                ('split', 'Duas colunas'),
              ])
                PopupMenuItem(value: v, child: Text(label)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _previewPane() {
    return ListenableBuilder(
      listenable: Listenable.merge([
        _title,
        _body,
        NotesRepository.instance.notes,
      ]),
      builder: (context, _) {
        final current = _note?.copyWith(title: _title.text, body: _body.text);
        final backlinks = current == null
            ? const <Note>[]
            : NotesRepository.instance.backlinks(current);
        final title = _title.text.trim();
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 48),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 0, 6, 12),
                child: Text(
                  title.isEmpty
                      ? (current?.displayTitle ?? 'Sem título')
                      : title,
                  style: AppTheme.headingLarge,
                ),
              ),
              if (_body.text.trim().isEmpty)
                Padding(
                  padding: const EdgeInsets.all(6),
                  child: Text('Nota vazia.', style: AppTheme.caption),
                )
              else
                NoteView(
                  source: _body.text,
                  highlightSection: widget.section,
                  onWikiLink: _openWiki,
                  onLink: (href) => NoteScreen.openLink(context, href),
                ),
              if (backlinks.isNotEmpty) ...[
                const SizedBox(height: 24),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Text(
                    'MENCIONADA EM',
                    style: AppTheme.caption.copyWith(
                      fontSize: 11,
                      letterSpacing: 1,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                for (final n in backlinks)
                  ListTile(
                    dense: true,
                    leading: const Icon(
                      Icons.subdirectory_arrow_right,
                      size: 18,
                      color: AppTheme.mediumBrown,
                    ),
                    title: Text(n.displayTitle, style: AppTheme.valueBold),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => NoteScreen(note: n)),
                    ),
                  ),
              ],
            ],
          ),
        );
      },
    );
  }
}
