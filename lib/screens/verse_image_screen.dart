import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:share_plus/share_plus.dart';

import '../app_theme.dart';
import 'bible_screen.dart' show BibleChapter;

/// A look for the verse picture: background, text and accent colors.
class _VerseStyle {
  final String name;
  final Gradient background;
  final Color text;
  final Color accent;

  const _VerseStyle(this.name, this.background, this.text, this.accent);
}

const _styles = [
  _VerseStyle(
    'Pergaminho',
    LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFFFFF8F3), Color(0xFFFFE4D6)],
    ),
    Color(0xFF2D1B14),
    Color(0xFFFF8C42),
  ),
  _VerseStyle(
    'Pôr do sol',
    LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFFFF8C42), Color(0xFFE5533D), Color(0xFF8E2C48)],
    ),
    Colors.white,
    Color(0xFFFFE4D6),
  ),
  _VerseStyle(
    'Noite',
    LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [Color(0xFF1B2140), Color(0xFF2D1B14)],
    ),
    Color(0xFFFFF8F3),
    Color(0xFFFFB366),
  ),
  _VerseStyle(
    'Oliveira',
    LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFFEFF3E6), Color(0xFFC9D6B0)],
    ),
    Color(0xFF2F3B22),
    Color(0xFF6B8E23),
  ),
  _VerseStyle(
    'Mar',
    LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF0F4C5C), Color(0xFF2A7F8F)],
    ),
    Colors.white,
    Color(0xFFB8E3E9),
  ),
];

/// Bíblia -> hold a verse (or the image button): turns the verse into a
/// shareable PNG, the text in Noto Serif italic with the reference in
/// Cookie. Extend to the following verses, pick a look and a shape, then
/// share (the share sheet also saves to Photos).
class VerseImageScreen extends StatefulWidget {
  final BibleChapter chapter;

  /// Index into chapter.verses.
  final int verseIndex;

  const VerseImageScreen({
    super.key,
    required this.chapter,
    required this.verseIndex,
  });

  @override
  State<VerseImageScreen> createState() => _VerseImageScreenState();
}

class _VerseImageScreenState extends State<VerseImageScreen> {
  final _boundary = GlobalKey();
  late int _first = widget.verseIndex;
  late int _last = widget.verseIndex;
  int _style = 0;
  bool _square = true;
  bool _sharing = false;

  int get _count => widget.chapter.verses.length;

  String get _text => widget.chapter.verses
      .sublist(_first, _last + 1)
      .map((v) => v.text.trim())
      .join(' ');

  String get _reference {
    final a = widget.chapter.verses[_first].number;
    final b = widget.chapter.verses[_last].number;
    return '${widget.chapter.bookName} ${widget.chapter.number}:'
        '${a == b ? '$a' : '$a-$b'}';
  }

  Future<void> _share() async {
    setState(() => _sharing = true);
    try {
      final boundary =
          _boundary.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      // 1080 px wide whatever the screen.
      final ratio = 1080 / boundary.size.width;
      final image = await boundary.toImage(pixelRatio: ratio);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final bytes = data!.buffer.asUint8List();
      final name = '${_reference.replaceAll(RegExp(r'[^\w]+'), '_')}.png';
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile.fromData(bytes, name: name, mimeType: 'image/png')],
          fileNameOverrides: [name],
          text: '$_text\n— $_reference',
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Não foi possível criar a imagem: $e'),
          backgroundColor: AppTheme.darkBrown,
        ),
      );
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.creamBackground,
      appBar: AppBar(
        title: const Text('Criar imagem'),
        actions: [
          IconButton(
            tooltip: _square ? 'Formato story' : 'Formato quadrado',
            icon: Icon(
              _square ? Icons.crop_portrait_rounded : Icons.crop_square_rounded,
            ),
            onPressed: () => setState(() => _square = !_square),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: AspectRatio(
                    aspectRatio: _square ? 1 : 9 / 16,
                    child: Container(
                      decoration: BoxDecoration(
                        boxShadow: AppTheme.imageShadow,
                      ),
                      child: RepaintBoundary(
                        key: _boundary,
                        child: _VerseCard(
                          text: _text,
                          reference: _reference,
                          style: _styles[_style],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            _buildControls(),
          ],
        ),
      ),
    );
  }

  Widget _buildControls() {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      color: AppTheme.white,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Text('Versículos', style: AppTheme.caption),
              const Spacer(),
              IconButton(
                tooltip: 'Começar antes',
                icon: const Icon(Icons.first_page_rounded),
                onPressed: _first > 0 ? () => setState(() => _first--) : null,
              ),
              IconButton(
                tooltip: 'Tirar o primeiro',
                icon: const Icon(Icons.chevron_right_rounded),
                onPressed: _first < _last
                    ? () => setState(() => _first++)
                    : null,
              ),
              Text(
                '${widget.chapter.verses[_first].number}'
                '${_first == _last ? '' : '–${widget.chapter.verses[_last].number}'}',
                style: AppTheme.valueBold,
              ),
              IconButton(
                tooltip: 'Tirar o último',
                icon: const Icon(Icons.chevron_left_rounded),
                onPressed: _last > _first
                    ? () => setState(() => _last--)
                    : null,
              ),
              IconButton(
                tooltip: 'Incluir o próximo',
                icon: const Icon(Icons.last_page_rounded),
                onPressed: _last < _count - 1
                    ? () => setState(() => _last++)
                    : null,
              ),
            ],
          ),
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (var i = 0; i < _styles.length; i++)
                  GestureDetector(
                    onTap: () => setState(() => _style = i),
                    child: Container(
                      width: 44,
                      height: 44,
                      margin: const EdgeInsets.only(right: 10),
                      decoration: BoxDecoration(
                        gradient: _styles[i].background,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: i == _style
                              ? AppTheme.primaryOrange
                              : AppTheme.borderBrown,
                          width: i == _style ? 3 : 1,
                        ),
                      ),
                      child: Center(
                        child: Text(
                          'Aa',
                          style: TextStyle(
                            fontFamily: 'NotoSerif',
                            fontStyle: FontStyle.italic,
                            color: _styles[i].text,
                            fontSize: 14,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: _sharing ? null : _share,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primaryOrange,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              icon: _sharing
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
    );
  }
}

/// The picture itself. Laid out in a fixed 360-wide design space and
/// scaled to fit, so preview and export look identical at any size.
class _VerseCard extends StatelessWidget {
  final String text;
  final String reference;
  final _VerseStyle style;

  const _VerseCard({
    required this.text,
    required this.reference,
    required this.style,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        const designWidth = 360.0;
        final designHeight = designWidth * c.maxHeight / c.maxWidth;
        // Long passages get smaller type.
        final len = text.length;
        final size = len < 120
            ? 24.0
            : len < 220
            ? 20.0
            : len < 380
            ? 17.0
            : len < 600
            ? 14.5
            : 12.5;
        return FittedBox(
          child: SizedBox(
            width: designWidth,
            height: designHeight,
            child: Container(
              decoration: BoxDecoration(gradient: style.background),
              child: Stack(
                children: [
                  // A big faded quote mark behind the text.
                  Positioned(
                    top: 8,
                    left: 18,
                    child: Text(
                      '“',
                      style: TextStyle(
                        fontFamily: 'NotoSerif',
                        fontSize: 140,
                        height: 1,
                        color: style.accent.withValues(alpha: 0.22),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(34, 40, 34, 30),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Flexible(
                          child: Text(
                            text,
                            textAlign: TextAlign.center,
                            overflow: TextOverflow.fade,
                            style: TextStyle(
                              fontFamily: 'NotoSerif',
                              fontStyle: FontStyle.italic,
                              fontSize: size,
                              height: 1.5,
                              color: style.text,
                            ),
                          ),
                        ),
                        const SizedBox(height: 22),
                        Container(width: 46, height: 2, color: style.accent),
                        const SizedBox(height: 10),
                        Text(
                          reference,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontFamily: 'Cookie',
                            fontSize: 30,
                            height: 1.1,
                            color: style.text,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Positioned(
                    bottom: 10,
                    left: 0,
                    right: 0,
                    child: Text(
                      'NVI',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontFamily: 'NotoSerif',
                        fontSize: 9,
                        letterSpacing: 2,
                        color: style.text.withValues(alpha: 0.5),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
