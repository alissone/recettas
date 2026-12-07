import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import '../app_theme.dart';
import '../screens/note_screen.dart';

/// An assistant reply: Markdown (tables included), plus two fenced blocks
/// the model can write (see transcriber/bot_chat.py, "Formatação no chat"):
///
/// ```chart
/// {"type": "bar"|"line"|"pie", "title": "...", "labels": ["..."],
///  "series": [{"name": "...", "data": [1, 2]}]}
/// ```
///
/// ```stats
/// [{"label": "...", "value": "...", "hint": "optional"}]
/// ```
///
/// A block that doesn't parse is shown as plain code, never dropped.
///
/// Links open in the browser, except `note:<id>#s<n>` citations of the
/// user's notes (transcriber/bot_notes.py), which open that note at the
/// cited section.
class BotRichText extends StatelessWidget {
  final String text;
  final TextStyle style;

  const BotRichText({super.key, required this.text, required this.style});

  static final _block = RegExp(r'```(chart|stats)[ \t]*\r?\n([\s\S]*?)```');

  @override
  Widget build(BuildContext context) {
    final parts = <Widget>[];
    var at = 0;
    for (final m in _block.allMatches(text)) {
      _addMarkdown(context, parts, text.substring(at, m.start));
      parts.add(
        _special(context, m.group(1)!, m.group(2)!) ??
            _markdown(context, '```\n${m.group(2)}```'),
      );
      at = m.end;
    }
    _addMarkdown(context, parts, text.substring(at));
    if (parts.length == 1) return parts.first;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < parts.length; i++) ...[
          if (i > 0) const SizedBox(height: 8),
          parts[i],
        ],
      ],
    );
  }

  void _addMarkdown(BuildContext context, List<Widget> parts, String chunk) {
    if (chunk.trim().isNotEmpty) parts.add(_markdown(context, chunk.trim()));
  }

  Widget? _special(BuildContext context, String kind, String body) {
    try {
      final data = jsonDecode(body);
      if (kind == 'chart' && data is Map) {
        final spec = ChartSpec.fromJson(Map<String, dynamic>.from(data));
        return spec == null ? null : BotChart(spec: spec);
      }
      if (kind == 'stats' && data is List) {
        final items = [
          for (final s in data)
            if (s is Map) StatItem.fromJson(Map<String, dynamic>.from(s)),
        ];
        return items.isEmpty ? null : BotStats(items: items);
      }
    } catch (_) {}
    return null;
  }

  Widget _markdown(BuildContext context, String data) {
    return MarkdownBody(
      data: data,
      selectable: true,
      softLineBreak: true,
      onTapLink: (text, href, title) {
        if (href != null) NoteScreen.openLink(context, href);
      },
      styleSheet: MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
        p: style,
        listBullet: style,
        strong: style.copyWith(fontWeight: FontWeight.w700),
        a: style.copyWith(
          color: AppTheme.primaryOrange,
          fontWeight: FontWeight.w600,
          decoration: TextDecoration.underline,
          decorationColor: AppTheme.primaryOrange.withValues(alpha: 0.5),
        ),
        code: style.copyWith(
          fontFamily: 'monospace',
          fontSize: 13,
          backgroundColor: AppTheme.creamBackground,
        ),
        tableHead: style.copyWith(fontSize: 13, fontWeight: FontWeight.w700),
        tableBody: style.copyWith(fontSize: 13),
        tableBorder: TableBorder.all(color: AppTheme.lightPeach),
        tableHeadAlign: TextAlign.left,
        tableCellsPadding: const EdgeInsets.symmetric(
          horizontal: 8,
          vertical: 5,
        ),
        // Wide tables scroll sideways instead of squeezing the columns.
        tableColumnWidth: const IntrinsicColumnWidth(),
        blockquoteDecoration: BoxDecoration(
          color: AppTheme.creamBackground,
          border: const Border(
            left: BorderSide(color: AppTheme.primaryOrange, width: 3),
          ),
        ),
      ),
    );
  }
}

const _palette = [
  AppTheme.primaryOrange,
  Color(0xFF4F8A8B),
  Color(0xFF8E6C88),
  Color(0xFF6D9F71),
  Color(0xFFE9B949),
  Color(0xFF5C6B9C),
  Color(0xFFC0675B),
];

// --- Stats ---

class StatItem {
  final String label;
  final String value;
  final String? hint;

  StatItem(this.label, this.value, this.hint);

  factory StatItem.fromJson(Map<String, dynamic> j) => StatItem(
    '${j['label'] ?? ''}',
    '${j['value'] ?? ''}',
    j['hint'] == null || '${j['hint']}'.isEmpty ? null : '${j['hint']}',
  );
}

class BotStats extends StatelessWidget {
  final List<StatItem> items;

  const BotStats({super.key, required this.items});

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final s in items)
          Container(
            constraints: const BoxConstraints(minWidth: 110, maxWidth: 220),
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            decoration: BoxDecoration(
              color: AppTheme.creamBackground,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppTheme.lightPeach),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  s.label,
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppTheme.mediumBrown,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  s.value,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: AppTheme.darkBrown,
                  ),
                ),
                if (s.hint != null)
                  Text(
                    s.hint!,
                    style: const TextStyle(
                      fontSize: 11,
                      color: AppTheme.mediumBrown,
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

// --- Charts ---

class ChartSeries {
  final String name;
  final List<double> data;

  ChartSeries(this.name, this.data);
}

class ChartSpec {
  final String type;
  final String? title;
  final List<String> labels;
  final List<ChartSeries> series;

  ChartSpec(this.type, this.title, this.labels, this.series);

  static ChartSpec? fromJson(Map<String, dynamic> j) {
    final type = '${j['type'] ?? 'bar'}';
    if (!const {'bar', 'line', 'pie'}.contains(type)) return null;
    final labels = [for (final l in (j['labels'] as List?) ?? const []) '$l'];
    final series = <ChartSeries>[];
    for (final s in (j['series'] as List?) ?? const []) {
      if (s is! Map) continue;
      final data = [
        for (final v in (s['data'] as List?) ?? const [])
          v is num ? v.toDouble() : double.tryParse('$v') ?? 0,
      ];
      if (data.isNotEmpty) series.add(ChartSeries('${s['name'] ?? ''}', data));
    }
    if (series.isEmpty) return null;
    final n = series.map((s) => s.data.length).reduce(math.max);
    return ChartSpec(type, j['title'] == null ? null : '${j['title']}', [
      for (var i = 0; i < n; i++) i < labels.length ? labels[i] : '${i + 1}',
    ], series);
  }
}

class BotChart extends StatelessWidget {
  final ChartSpec spec;

  const BotChart({super.key, required this.spec});

  @override
  Widget build(BuildContext context) {
    final pie = spec.type == 'pie';
    final legend = pie
        ? [
            for (var i = 0; i < spec.labels.length; i++)
              (spec.labels[i], _palette[i % _palette.length]),
          ]
        : spec.series.length > 1
        ? [
            for (var i = 0; i < spec.series.length; i++)
              (spec.series[i].name, _palette[i % _palette.length]),
          ]
        : <(String, Color)>[];
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
      decoration: BoxDecoration(
        color: AppTheme.creamBackground,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.lightPeach),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (spec.title != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                spec.title!,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.darkBrown,
                ),
              ),
            ),
          if (pie)
            Row(
              children: [
                SizedBox(
                  width: 130,
                  height: 130,
                  child: CustomPaint(painter: _PiePainter(spec.series.first)),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _Legend(items: legend, values: _pieShares()),
                ),
              ],
            )
          else ...[
            SizedBox(
              height: 170,
              width: double.infinity,
              child: CustomPaint(painter: _AxesPainter(spec)),
            ),
            if (legend.isNotEmpty) ...[
              const SizedBox(height: 6),
              _Legend(items: legend),
            ],
          ],
        ],
      ),
    );
  }

  List<String> _pieShares() {
    final data = spec.series.first.data;
    final total = data.fold<double>(0, (a, b) => a + math.max(b, 0));
    return [
      for (final v in data)
        total == 0 ? '' : '${(math.max(v, 0) / total * 100).round()}%',
    ];
  }
}

class _Legend extends StatelessWidget {
  final List<(String, Color)> items;
  final List<String>? values;

  const _Legend({required this.items, this.values});

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 10,
      runSpacing: 4,
      children: [
        for (var i = 0; i < items.length; i++)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: items[i].$2,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
              const SizedBox(width: 4),
              Text(
                values != null && values![i].isNotEmpty
                    ? '${items[i].$1} · ${values![i]}'
                    : items[i].$1,
                style: const TextStyle(fontSize: 11, color: AppTheme.darkBrown),
              ),
            ],
          ),
      ],
    );
  }
}

String _compact(double v) {
  final a = v.abs();
  if (a >= 1e6) return '${_trim(v / 1e6)}M';
  if (a >= 1e3) return '${_trim(v / 1e3)}k';
  return _trim(v);
}

String _trim(double v) {
  final s = v.toStringAsFixed(v.abs() < 10 && v != v.roundToDouble() ? 1 : 0);
  return s.replaceAll('.', ',');
}

/// A round axis maximum: 1, 2, 2.5 or 5 times a power of ten.
double _niceCeil(double v) {
  if (v <= 0) return 1;
  final p = math.pow(10, (math.log(v) / math.ln10).floor()).toDouble();
  for (final m in const [1.0, 2.0, 2.5, 5.0, 10.0]) {
    if (m * p >= v) return m * p;
  }
  return 10 * p;
}

void _text(
  Canvas canvas,
  String s,
  Offset at, {
  double maxWidth = 60,
  TextAlign align = TextAlign.center,
  double size = 10,
}) {
  final tp = TextPainter(
    text: TextSpan(
      text: s,
      style: TextStyle(fontSize: size, color: AppTheme.mediumBrown),
    ),
    textDirection: TextDirection.ltr,
    textAlign: align,
    maxLines: 1,
    ellipsis: '…',
  )..layout(maxWidth: maxWidth);
  final dx = switch (align) {
    TextAlign.center => at.dx - tp.width / 2,
    TextAlign.right => at.dx - tp.width,
    _ => at.dx,
  };
  tp.paint(canvas, Offset(dx, at.dy - tp.height / 2));
}

class _AxesPainter extends CustomPainter {
  final ChartSpec spec;

  _AxesPainter(this.spec);

  @override
  void paint(Canvas canvas, Size size) {
    const left = 34.0, bottom = 20.0, top = 6.0;
    final plot = Rect.fromLTRB(left, top, size.width - 4, size.height - bottom);
    final all = spec.series.expand((s) => s.data);
    final minV = all.reduce(math.min), maxV = all.reduce(math.max);
    double lo, hi;
    if (spec.type == 'line') {
      // Lines zoom to their range (weight 71-72 kg must not look flat).
      final pad = maxV == minV
          ? math.max(maxV.abs() * 0.05, 1.0)
          : (maxV - minV) * 0.15;
      lo = minV - pad;
      hi = maxV + pad;
    } else {
      lo = math.min(0.0, minV);
      hi = _niceCeil(maxV);
    }
    final span = (hi - lo) == 0 ? 1.0 : hi - lo;
    double y(double v) => plot.bottom - (v - lo) / span * plot.height;

    final grid = Paint()
      ..color = AppTheme.lightPeach
      ..strokeWidth = 1;
    for (var i = 0; i <= 4; i++) {
      final v = lo + span * i / 4;
      canvas.drawLine(Offset(plot.left, y(v)), Offset(plot.right, y(v)), grid);
      _text(
        canvas,
        _compact(v),
        Offset(left - 4, y(v)),
        align: TextAlign.right,
        maxWidth: left - 4,
      );
    }

    final n = spec.labels.length;
    final slot = plot.width / n;
    final every = (n / 8).ceil();
    for (var i = 0; i < n; i += every) {
      _text(
        canvas,
        spec.labels[i],
        Offset(plot.left + slot * (i + 0.5), plot.bottom + bottom / 2 + 1),
        maxWidth: slot * every - 2,
      );
    }

    if (spec.type == 'line') {
      for (var s = 0; s < spec.series.length; s++) {
        final color = _palette[s % _palette.length];
        final line = Paint()
          ..color = color
          ..strokeWidth = 2.2
          ..style = PaintingStyle.stroke;
        final path = Path();
        final data = spec.series[s].data;
        for (var i = 0; i < data.length; i++) {
          final p = Offset(plot.left + slot * (i + 0.5), y(data[i]));
          i == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
          canvas.drawCircle(p, 2.8, Paint()..color = color);
        }
        canvas.drawPath(path, line);
      }
      return;
    }

    final groups = spec.series.length;
    final barW = slot * 0.72 / groups;
    for (var s = 0; s < groups; s++) {
      final paint = Paint()..color = _palette[s % _palette.length];
      final data = spec.series[s].data;
      for (var i = 0; i < data.length; i++) {
        final x = plot.left + slot * i + slot * 0.14 + barW * s;
        final r = Rect.fromLTRB(
          x,
          y(math.max(data[i], 0)),
          x + barW,
          y(math.min(data[i], 0)),
        );
        canvas.drawRRect(
          RRect.fromRectAndCorners(
            r,
            topLeft: const Radius.circular(3),
            topRight: const Radius.circular(3),
          ),
          paint,
        );
        if (groups == 1 && n <= 12) {
          _text(
            canvas,
            _compact(data[i]),
            Offset(x + barW / 2, r.top - 7),
            maxWidth: slot,
            size: 9,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _AxesPainter old) => old.spec != spec;
}

class _PiePainter extends CustomPainter {
  final ChartSeries series;

  _PiePainter(this.series);

  @override
  void paint(Canvas canvas, Size size) {
    final total = series.data.fold<double>(0, (a, b) => a + math.max(b, 0));
    if (total == 0) return;
    final stroke = size.shortestSide * 0.22;
    final rect = Rect.fromCircle(
      center: size.center(Offset.zero),
      radius: size.shortestSide / 2 - stroke / 2,
    );
    var start = -math.pi / 2;
    for (var i = 0; i < series.data.length; i++) {
      final sweep = math.max(series.data[i], 0) / total * 2 * math.pi;
      canvas.drawArc(
        rect,
        start,
        sweep,
        false,
        Paint()
          ..color = _palette[i % _palette.length]
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke,
      );
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(covariant _PiePainter old) => old.series != series;
}
