import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;

import '../app_theme.dart';

/// Quick-note preview: the part of the document format
/// (C:\dev\document\LANGUAGE.md) that renders instantly in Dart.
///
/// - Front matter (`---` … `---`): `standfirst` shown as the lead, `meta`
///   / `eyebrow` as a small line; the rest ignored.
/// - Markdown (GitHub flavored: tables, task lists, strikethrough).
/// - Inline: `==highlight==`, `[High]{.hi}` pills (`.hi .med .lo .mvp .late
///   .good .warn .info`), `[x]{.mono}`, and `[[Other note]]` /
///   `[[Other note|label]]` wikilinks.
/// - Blocks: `::: callout|note|info|tip|success|warn|warning|caution|
///   critical|danger Title`, colour callouts (quick notes only):
///   `::: blue|green|amber|yellow|red|purple|pink|teal|gray Title`,
///   `:::: split` with `::: panel Title`, `::: lead`, `::: image` (URLs).
///   Nesting: outer fence has more colons than the inner one.
/// - Anything else (`phase`, `diagram`, `tiles`, `request`…) is kept and
///   shown as its source, since only the full document build draws it.
///
/// The note is split into sections at top-level headings; section N is
/// what `note:<id>#sN` citations (transcriber/bot_notes.py, same rules)
/// point at.
class NoteView extends StatefulWidget {
  final String source;

  /// Called for `[[wikilinks]]` with the linked title.
  final void Function(String title)? onWikiLink;

  /// Called for every other link (`https:`, `note:`).
  final void Function(String href)? onLink;

  /// Scroll to and briefly highlight this section after the first build.
  final int? highlightSection;

  const NoteView({
    super.key,
    required this.source,
    this.onWikiLink,
    this.onLink,
    this.highlightSection,
  });

  @override
  State<NoteView> createState() => _NoteViewState();
}

class _NoteViewState extends State<NoteView> {
  final _sectionKeys = <int, GlobalKey>{};
  int? _flash;

  @override
  void initState() {
    super.initState();
    _flash = widget.highlightSection;
    if (_flash != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final ctx = _sectionKeys[_flash]?.currentContext;
        if (ctx != null) {
          Scrollable.ensureVisible(
            ctx,
            duration: const Duration(milliseconds: 350),
            alignment: 0.1,
          );
        }
        Future.delayed(const Duration(milliseconds: 2600), () {
          if (mounted) setState(() => _flash = null);
        });
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final doc = parseNote(widget.source);
    final ctx = _RenderCtx(
      onLink: (href) {
        if (href.startsWith('wiki:')) {
          widget.onWikiLink?.call(Uri.decodeComponent(href.substring(5)));
        } else {
          widget.onLink?.call(href);
        }
      },
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (doc.meta.isNotEmpty) _FrontMatter(meta: doc.meta, ctx: ctx),
        for (final s in doc.sections)
          if (s.blocks.isNotEmpty)
            AnimatedContainer(
              key: _sectionKeys.putIfAbsent(s.index, GlobalKey.new),
              duration: const Duration(milliseconds: 600),
              margin: const EdgeInsets.only(bottom: 4),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: _flash == s.index
                    ? AppTheme.primaryOrange.withValues(alpha: 0.12)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(AppTheme.radiusXSmall),
              ),
              child: _Blocks(blocks: s.blocks, ctx: ctx),
            ),
      ],
    );
  }
}

// --- Parsing ---

sealed class NoteBlock {}

class MarkdownBlock extends NoteBlock {
  final String text;
  MarkdownBlock(this.text);
}

class DirectiveBlock extends NoteBlock {
  final String name;
  final String title;

  /// The body as written, for blocks shown as source.
  final String raw;
  final List<NoteBlock> children;
  DirectiveBlock(this.name, this.title, this.raw, this.children);
}

class NoteSection {
  final int index;
  final List<NoteBlock> blocks;
  NoteSection(this.index, this.blocks);
}

class ParsedNote {
  final Map<String, String> meta;
  final List<NoteSection> sections;
  ParsedNote(this.meta, this.sections);
}

final _frontMatter = RegExp(r'^---[ \t]*\r?\n([\s\S]*?)\r?\n---[ \t]*(?:\r?\n|$)');
final _opener = RegExp(r'^(:{3,})\s*([A-Za-z][\w-]*)\s*(.*)$');
final _fence = RegExp(r'^\s*(`{3,}|~{3,})');
final _heading = RegExp(r'^#{1,6}\s');

ParsedNote parseNote(String source) {
  var text = source.replaceAll('\r\n', '\n');
  final meta = <String, String>{};
  final fm = _frontMatter.firstMatch(text);
  if (fm != null) {
    String? parent;
    for (final line in fm.group(1)!.split('\n')) {
      final m = RegExp(r'^(\s*)([\w-]+):\s*(.*)$').firstMatch(line);
      if (m == null) continue;
      final value = m.group(3)!.trim().replaceAll(RegExp(r'''^["']|["']$'''), '');
      if (m.group(1)!.isEmpty) {
        parent = m.group(2);
        if (value.isNotEmpty) meta[parent!] = value;
      } else if (parent == 'meta' && value.isNotEmpty) {
        meta['meta.${m.group(2)}'] = value;
      }
    }
    text = text.substring(fm.end);
  }
  final sections = <NoteSection>[NoteSection(0, [])];
  _parseBlocks(text.split('\n'), sections: sections);
  return ParsedNote(meta, sections);
}

/// Block structure of [lines]. With [sections] (top level only), a heading
/// outside code fences and directives starts a new section.
List<NoteBlock> _parseBlocks(List<String> lines, {List<NoteSection>? sections}) {
  final out = <NoteBlock>[];
  final buf = <String>[];
  List<NoteBlock> target() => sections == null ? out : sections.last.blocks;
  void flush() {
    if (buf.join('\n').trim().isNotEmpty) target().add(MarkdownBlock(buf.join('\n')));
    buf.clear();
  }

  String? inFence;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (inFence != null) {
      buf.add(line);
      if (line.trim().startsWith(inFence) &&
          line.trim().replaceAll(inFence[0], '').isEmpty) {
        inFence = null;
      }
      continue;
    }
    final fence = _fence.firstMatch(line);
    if (fence != null) {
      inFence = fence.group(1);
      buf.add(line);
      continue;
    }
    if (sections != null && _heading.hasMatch(line)) {
      flush();
      sections.add(NoteSection(sections.length, []));
      buf.add(line);
      continue;
    }
    final open = _opener.firstMatch(line);
    if (open != null) {
      flush();
      final colons = open.group(1)!.length;
      final body = <String>[];
      String? innerFence;
      var j = i + 1;
      for (; j < lines.length; j++) {
        final l = lines[j];
        if (innerFence == null && RegExp('^:{$colons}\\s*\$').hasMatch(l)) break;
        final f = _fence.firstMatch(l);
        if (innerFence != null) {
          if (l.trim().startsWith(innerFence) &&
              l.trim().replaceAll(innerFence[0], '').isEmpty) {
            innerFence = null;
          }
        } else if (f != null) {
          innerFence = f.group(1);
        }
        body.add(l);
      }
      final name = open.group(2)!.toLowerCase();
      target().add(DirectiveBlock(
        name,
        open.group(3)!.trim(),
        body.join('\n'),
        _containers.contains(name) || _callouts.containsKey(name)
            ? _parseBlocks(body)
            : const [],
      ));
      i = j;
      continue;
    }
    buf.add(line);
  }
  flush();
  return out;
}

// --- Rendering ---

class _Tone {
  final Color fg;
  final Color _lightBg;
  const _Tone(this.fg, this._lightBg);
  Color get bg => AppTheme.pale(_lightBg, fg);
}

const _accent = _Tone(AppTheme.primaryOrange, Color(0xFFFFF1E7));
const _green = _Tone(Color(0xFF2E7D4F), Color(0xFFE8F5EC));
const _amber = _Tone(Color(0xFFB7791F), Color(0xFFFDF4E1));
const _red = _Tone(Color(0xFFC0392B), Color(0xFFFCEAE8));
const _blue = _Tone(Color(0xFF2F6DB5), Color(0xFFE8F0FA));
const _purple = _Tone(Color(0xFF7B4FA6), Color(0xFFF2EBF8));
const _pink = _Tone(Color(0xFFC2457A), Color(0xFFFBE9F1));
const _teal = _Tone(Color(0xFF2A8C8C), Color(0xFFE5F4F4));
const _gray = _Tone(Color(0xFF6B6B6B), Color(0xFFF1EFEE));

const _callouts = <String, _Tone>{
  'callout': _accent,
  'note': _accent,
  'info': _accent,
  'tip': _green,
  'success': _green,
  'warn': _amber,
  'warning': _amber,
  'caution': _amber,
  'critical': _red,
  'danger': _red,
  // Colour callouts: quick notes only, not in the document format.
  'blue': _blue,
  'green': _green,
  'amber': _amber,
  'yellow': _amber,
  'orange': _accent,
  'red': _red,
  'purple': _purple,
  'pink': _pink,
  'teal': _teal,
  'gray': _gray,
  'grey': _gray,
};

/// Directives whose body is more note content.
const _containers = {'split', 'panel', 'lead', 'prose', 'plain', 'questions', 'scroll'};

const _pills = <String, _Tone>{
  'hi': _red,
  'med': _amber,
  'lo': _green,
  'mvp': _accent,
  'late': _gray,
  'good': _green,
  'warn': _amber,
  'info': _blue,
};

class _RenderCtx {
  final void Function(String href) onLink;
  const _RenderCtx({required this.onLink});
}

class _Blocks extends StatelessWidget {
  final List<NoteBlock> blocks;
  final _RenderCtx ctx;
  final TextStyle? style;

  const _Blocks({required this.blocks, required this.ctx, this.style});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < blocks.length; i++)
          Padding(
            padding: EdgeInsets.only(top: i == 0 ? 0 : 10),
            child: switch (blocks[i]) {
              MarkdownBlock b => _NoteMarkdown(data: b.text, ctx: ctx, style: style),
              DirectiveBlock d => _directive(context, d),
            },
          ),
      ],
    );
  }

  Widget _directive(BuildContext context, DirectiveBlock d) {
    final tone = _callouts[d.name];
    if (tone != null) return _Callout(block: d, tone: tone, ctx: ctx);
    switch (d.name) {
      case 'split':
        final panels = d.children;
        return LayoutBuilder(builder: (context, c) {
          final cards = [
            for (final p in panels)
              p is DirectiveBlock
                  ? _Panel(title: p.title, blocks: p.children, ctx: ctx)
                  : _Blocks(blocks: [p], ctx: ctx),
          ];
          if (c.maxWidth < 520) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < cards.length; i++)
                  Padding(padding: EdgeInsets.only(top: i == 0 ? 0 : 8), child: cards[i]),
              ],
            );
          }
          return IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < cards.length; i++) ...[
                  if (i > 0) const SizedBox(width: 10),
                  Expanded(child: cards[i]),
                ],
              ],
            ),
          );
        });
      case 'panel':
        return _Panel(title: d.title, blocks: d.children, ctx: ctx);
      case 'lead':
        return _Blocks(
          blocks: d.children,
          ctx: ctx,
          style: _baseStyle.copyWith(fontSize: 17, height: 1.5),
        );
      case 'prose' || 'plain' || 'questions' || 'scroll':
        return _Blocks(blocks: d.children, ctx: ctx, style: style);
      case 'image' || 'image-full':
        return _NoteImage(block: d, ctx: ctx);
      default:
        return _Unsupported(block: d);
    }
  }
}

TextStyle get _baseStyle => TextStyle(fontSize: 15, height: 1.45, color: AppTheme.darkBrown);

/// One Markdown chunk with the quick-note inline extensions.
class _NoteMarkdown extends StatelessWidget {
  final String data;
  final _RenderCtx ctx;
  final TextStyle? style;

  const _NoteMarkdown({required this.data, required this.ctx, this.style});

  @override
  Widget build(BuildContext context) {
    final base = style ?? _baseStyle;
    return MarkdownBody(
      data: wikiLinksToMarkdown(data),
      softLineBreak: true,
      extensionSet: md.ExtensionSet.gitHubFlavored,
      inlineSyntaxes: [_HighlightSyntax(), _SpanSyntax()],
      builders: {'mark': _MarkBuilder(), 'span': _SpanBuilder()},
      onTapLink: (text, href, title) {
        if (href != null) ctx.onLink(href);
      },
      styleSheet: noteStyleSheet(context, base),
    );
  }
}

/// `[[Title]]` / `[[Title|label]]` as ordinary `wiki:` links, so the
/// Markdown widget handles taps and text flow.
String wikiLinksToMarkdown(String text) => text.replaceAllMapped(
  RegExp(r'\[\[([^\[\]|\n]+)(?:\|([^\[\]\n]+))?\]\]'),
  (m) => '[${(m.group(2) ?? m.group(1))!.trim()}](wiki:${Uri.encodeComponent(m.group(1)!.trim())})',
);

MarkdownStyleSheet noteStyleSheet(BuildContext context, TextStyle base) {
  return MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
    p: base,
    listBullet: base,
    strong: base.copyWith(fontWeight: FontWeight.w700),
    a: base.copyWith(
      color: AppTheme.primaryOrange,
      fontWeight: FontWeight.w600,
      decoration: TextDecoration.underline,
      decorationColor: AppTheme.primaryOrange.withValues(alpha: 0.5),
    ),
    h1: base.copyWith(fontSize: 24, fontWeight: FontWeight.w800, height: 1.25),
    h2: base.copyWith(fontSize: 20, fontWeight: FontWeight.w800, height: 1.3),
    h3: base.copyWith(fontSize: 17, fontWeight: FontWeight.w700),
    h4: base.copyWith(fontSize: 15, fontWeight: FontWeight.w700),
    h2Padding: const EdgeInsets.only(top: 6),
    code: base.copyWith(
      fontFamily: 'monospace',
      fontSize: 13,
      backgroundColor: AppTheme.lightPeach.withValues(alpha: 0.6),
    ),
    codeblockDecoration: BoxDecoration(
      color: AppTheme.pale(const Color(0xFFF6F1EC), AppTheme.mediumBrown),
      borderRadius: BorderRadius.circular(AppTheme.radiusXSmall),
    ),
    tableHead: base.copyWith(fontSize: 13, fontWeight: FontWeight.w700),
    tableBody: base.copyWith(fontSize: 13),
    tableBorder: TableBorder.all(color: AppTheme.lightPeach),
    tableCellsPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
    tableColumnWidth: const IntrinsicColumnWidth(),
    blockquoteDecoration: BoxDecoration(
      color: AppTheme.pale(const Color(0xFFFBF5F0), AppTheme.lightOrange),
      border: Border(left: BorderSide(color: AppTheme.lightOrange, width: 3)),
    ),
    horizontalRuleDecoration: BoxDecoration(
      border: Border(top: BorderSide(color: AppTheme.lightPeach, width: 1)),
    ),
  );
}

class _HighlightSyntax extends md.InlineSyntax {
  _HighlightSyntax() : super(r'==([^=\n]+)==');

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    parser.addNode(md.Element.text('mark', match[1]!));
    return true;
  }
}

/// `[text]{.class .other}`.
class _SpanSyntax extends md.InlineSyntax {
  _SpanSyntax() : super(r'\[([^\[\]\n]+)\]\{([^}\n]*)\}');

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final el = md.Element.text('span', match[1]!.replaceAll(RegExp(r'[*_`]'), ''));
    el.attributes['class'] = match[2]!.replaceAll('.', ' ').trim();
    parser.addNode(el);
    return true;
  }
}

class _MarkBuilder extends MarkdownElementBuilder {
  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    return Text.rich(TextSpan(
      text: element.textContent,
      style: (parentStyle ?? _baseStyle).copyWith(
        backgroundColor: const Color(0xFFFFE98A),
      ),
    ));
  }
}

class _SpanBuilder extends MarkdownElementBuilder {
  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final classes = (element.attributes['class'] ?? '').split(RegExp(r'\s+'));
    final parent = parentStyle ?? _baseStyle;
    final text = element.textContent;
    if (classes.contains('mono')) {
      return Text.rich(TextSpan(
        text: text,
        style: parent.copyWith(fontFamily: 'monospace', fontSize: 13),
      ));
    }
    final tone = classes.map((c) => _pills[c]).whereType<_Tone>().firstOrNull;
    if (tone == null && !classes.contains('pill')) {
      return Text.rich(TextSpan(text: text, style: parent));
    }
    final t = tone ?? _accent;
    return Text.rich(WidgetSpan(
      alignment: PlaceholderAlignment.middle,
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 2),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
        decoration: BoxDecoration(
          color: t.bg,
          borderRadius: BorderRadius.circular(99),
          border: Border.all(color: t.fg.withValues(alpha: 0.35)),
        ),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: t.fg,
            height: 1.3,
          ),
        ),
      ),
    ));
  }
}

class _Callout extends StatelessWidget {
  final DirectiveBlock block;
  final _Tone tone;
  final _RenderCtx ctx;

  const _Callout({required this.block, required this.tone, required this.ctx});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      decoration: BoxDecoration(
        color: tone.bg,
        borderRadius: BorderRadius.circular(AppTheme.radiusXSmall),
        border: Border(left: BorderSide(color: tone.fg, width: 4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (block.title.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                block.title.toUpperCase(),
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.8,
                  color: tone.fg,
                ),
              ),
            ),
          _Blocks(blocks: block.children, ctx: ctx),
        ],
      ),
    );
  }
}

class _Panel extends StatelessWidget {
  final String title;
  final List<NoteBlock> blocks;
  final _RenderCtx ctx;

  const _Panel({required this.title, required this.blocks, required this.ctx});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.white,
        borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
        border: Border.all(color: AppTheme.lightPeach),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(title, style: AppTheme.valueBold),
            ),
          _Blocks(blocks: blocks, ctx: ctx),
        ],
      ),
    );
  }
}

class _NoteImage extends StatelessWidget {
  final DirectiveBlock block;
  final _RenderCtx ctx;

  const _NoteImage({required this.block, required this.ctx});

  @override
  Widget build(BuildContext context) {
    String? src;
    var caption = block.title;
    double? height = block.name == 'image' ? 300 : null;
    for (final raw in block.raw.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      final kv = RegExp(r'^(alt|caption|height|src):\s*(.*)$').firstMatch(line);
      if (kv == null) {
        src ??= line.replaceAll('"', '');
      } else if (kv.group(1) == 'src') {
        src = kv.group(2);
      } else if (kv.group(1) == 'caption') {
        caption = kv.group(2)!;
      } else if (kv.group(1) == 'height') {
        height = double.tryParse(kv.group(2)!) ?? height;
      }
    }
    if (src == null && RegExp(r'^(https?:|[A-Za-z]:\\|/|~)').hasMatch(caption)) {
      src = caption;
      caption = '';
    }
    final isUrl = src != null && RegExp(r'^https?://').hasMatch(src);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (isUrl)
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: height ?? double.infinity),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppTheme.radiusXSmall),
              child: Image.network(
                src,
                fit: BoxFit.contain,
                errorBuilder: (_, _, _) => _missing(src!),
              ),
            ),
          )
        else
          _missing(src ?? '(sem caminho)', local: true),
        if (caption.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(caption, style: AppTheme.caption),
          ),
      ],
    );
  }

  Widget _missing(String src, {bool local = false}) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(10),
    decoration: BoxDecoration(
      color: AppTheme.pale(const Color(0xFFF6F1EC), AppTheme.mediumBrown),
      borderRadius: BorderRadius.circular(AppTheme.radiusXSmall),
    ),
    child: Text(
      local ? 'Imagem local (aparece no documento completo):\n$src' : 'Imagem não encontrada:\n$src',
      style: AppTheme.caption.copyWith(fontWeight: FontWeight.w400),
    ),
  );
}

/// A block only the full document build draws (diagram, phase, tiles…):
/// its source, labelled, so nothing in the note is hidden.
class _Unsupported extends StatelessWidget {
  final DirectiveBlock block;

  const _Unsupported({required this.block});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppTheme.radiusXSmall),
        border: Border.all(color: AppTheme.lightPeach, style: BorderStyle.solid),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${block.name}${block.title.isEmpty ? '' : ' · ${block.title}'}  ·  só no documento completo',
            style: AppTheme.caption.copyWith(fontSize: 11),
          ),
          if (block.raw.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              block.raw.trim(),
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 12,
                color: AppTheme.lightBrown,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _FrontMatter extends StatelessWidget {
  final Map<String, String> meta;
  final _RenderCtx ctx;

  const _FrontMatter({required this.meta, required this.ctx});

  @override
  Widget build(BuildContext context) {
    final items = [
      for (final e in meta.entries)
        if (e.key.startsWith('meta.')) '${e.key.substring(5)}: ${e.value}',
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 0, 6, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (meta['eyebrow'] != null)
            Text(
              meta['eyebrow']!.toUpperCase(),
              style: const TextStyle(
                fontSize: 11,
                letterSpacing: 1,
                fontWeight: FontWeight.w700,
                color: AppTheme.primaryOrange,
              ),
            ),
          if (meta['standfirst'] != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: _NoteMarkdown(
                data: meta['standfirst']!,
                ctx: ctx,
                style: _baseStyle.copyWith(fontSize: 17, color: AppTheme.lightBrown),
              ),
            ),
          if (items.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(items.join('   ·   '), style: AppTheme.caption),
            ),
        ],
      ),
    );
  }
}
