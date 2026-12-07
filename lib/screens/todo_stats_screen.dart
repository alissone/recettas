import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../models/todo.dart';
import '../models/todo_card.dart';
import '../services/todo_repository.dart';

/// Afazeres -> menu -> "Estatísticas": how many todos were created,
/// completed and archived per day (per week over 90 days), plus the
/// recently archived ones with when they were archived.
class TodoStatsScreen extends StatefulWidget {
  const TodoStatsScreen({super.key});

  @override
  State<TodoStatsScreen> createState() => _TodoStatsScreenState();
}

/// The three series, in fixed order (validated palette: orange, green,
/// indigo on white; legend + tap tooltip carry identity too).
enum _Series {
  created('Criadas', Color(0xFFE8762B)),
  completed('Concluídas', Color(0xFF2E9E6A)),
  archived('Arquivadas', Color(0xFF5B6BC0));

  final String label;
  final Color color;
  const _Series(this.label, this.color);
}

class _Bucket {
  final DateTime start;
  final List<int> counts = [0, 0, 0];
  _Bucket(this.start);
}

class _TodoStatsScreenState extends State<TodoStatsScreen> {
  static const _ranges = [7, 14, 30, 90];
  int _days = 14;
  bool _loading = true;
  String? _error;
  List<Todo> _todos = [];
  int? _selected;

  @override
  void initState() {
    super.initState();
    _load();
  }

  DateTime get _today {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  DateTime get _from => _today.subtract(Duration(days: _days - 1));

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _selected = null;
    });
    try {
      final todos = await TodoRepository.instance.getHistory(
        _from,
        _today.add(const Duration(days: 1)),
      );
      if (!mounted) return;
      setState(() {
        _todos = todos;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  bool get _weekly => _days > 30;

  DateTime _bucketStart(DateTime local) {
    final day = DateTime(local.year, local.month, local.day);
    if (!_weekly) return day;
    return day.subtract(Duration(days: day.weekday - 1));
  }

  List<_Bucket> _buckets() {
    final buckets = <DateTime, _Bucket>{};
    var d = _bucketStart(_from);
    while (!d.isAfter(_today)) {
      buckets[d] = _Bucket(d);
      d = DateTime(d.year, d.month, d.day + (_weekly ? 7 : 1));
    }
    void add(DateTime? at, _Series s) {
      if (at == null) return;
      final local = at.toLocal();
      if (local.isBefore(_from)) return;
      buckets[_bucketStart(local)]?.counts[s.index]++;
    }

    for (final t in _todos) {
      add(t.createdAt, _Series.created);
      if (t.isCompleted) add(t.completedAt, _Series.completed);
      if (t.isArchived) add(t.archivedAt, _Series.archived);
    }
    return buckets.values.toList();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.creamBackground,
      appBar: AppBar(
        title: const Text('Estatísticas', style: AppTheme.sectionTitle),
        backgroundColor: AppTheme.creamBackground,
      ),
      body: RefreshIndicator(
        color: AppTheme.primaryOrange,
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
          children: [
            _buildRangePicker(),
            const SizedBox(height: 16),
            if (_loading)
              const Padding(
                padding: EdgeInsets.only(top: 80),
                child: Center(
                  child: CircularProgressIndicator(
                    color: AppTheme.primaryOrange,
                  ),
                ),
              )
            else if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 40),
                child: Text(
                  'Não foi possível carregar: $_error',
                  style: AppTheme.caption,
                  textAlign: TextAlign.center,
                ),
              )
            else
              ..._buildBody(),
          ],
        ),
      ),
    );
  }

  Widget _buildRangePicker() {
    return Wrap(
      spacing: 8,
      children: [
        for (final r in _ranges)
          ChoiceChip(
            label: Text('$r dias'),
            selected: _days == r,
            selectedColor: AppTheme.primaryOrange,
            labelStyle: TextStyle(
              color: _days == r ? Colors.white : AppTheme.darkBrown,
              fontWeight: FontWeight.w600,
            ),
            backgroundColor: AppTheme.white,
            side: const BorderSide(color: AppTheme.lightPeach),
            showCheckmark: false,
            onSelected: (_) {
              if (_days == r) return;
              setState(() => _days = r);
              _load();
            },
          ),
      ],
    );
  }

  List<Widget> _buildBody() {
    final buckets = _buckets();
    final totals = [0, 0, 0];
    for (final b in buckets) {
      for (var i = 0; i < 3; i++) {
        totals[i] += b.counts[i];
      }
    }
    final archived = _todos.where((t) => t.isArchived).toList()
      ..sort((a, b) {
        final x = a.archivedAt ?? DateTime(0);
        final y = b.archivedAt ?? DateTime(0);
        return y.compareTo(x);
      });
    final selected = _selected != null && _selected! < buckets.length
        ? buckets[_selected!]
        : null;

    return [
      Row(
        children: [
          for (final s in _Series.values) ...[
            if (s.index > 0) const SizedBox(width: 10),
            Expanded(
              child: _StatTile(series: s, value: totals[s.index]),
            ),
          ],
        ],
      ),
      const SizedBox(height: 16),
      Container(
        padding: const EdgeInsets.fromLTRB(12, 14, 12, 10),
        decoration: BoxDecoration(
          color: AppTheme.white,
          borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
          boxShadow: AppTheme.softShadow,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _weekly ? 'Por semana' : 'Por dia',
              style: AppTheme.caption.copyWith(
                fontWeight: FontWeight.w700,
                color: AppTheme.darkBrown,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 14,
              children: [
                for (final s in _Series.values)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          color: s.color,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      const SizedBox(width: 5),
                      Text(s.label, style: AppTheme.caption),
                    ],
                  ),
              ],
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 200,
              child: LayoutBuilder(
                builder: (context, c) => GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapDown: (d) {
                    final i = _TodoBarsPainter.indexAt(
                      d.localPosition.dx,
                      c.maxWidth,
                      buckets.length,
                    );
                    setState(() => _selected = _selected == i ? null : i);
                  },
                  child: CustomPaint(
                    size: Size(c.maxWidth, 200),
                    painter: _TodoBarsPainter(
                      buckets: buckets,
                      weekly: _weekly,
                      selected: _selected,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            AnimatedSize(
              duration: const Duration(milliseconds: 150),
              child: selected == null
                  ? Text(
                      'Toque numa barra para ver os números.',
                      style: AppTheme.caption.copyWith(
                        fontWeight: FontWeight.w400,
                      ),
                    )
                  : Text(
                      '${_bucketLabel(selected.start)}:  '
                      '${selected.counts[0]} criadas · '
                      '${selected.counts[1]} concluídas · '
                      '${selected.counts[2]} arquivadas',
                      style: AppTheme.caption.copyWith(
                        color: AppTheme.darkBrown,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 24),
      Text('Arquivadas no período', style: AppTheme.sectionTitle),
      const SizedBox(height: 8),
      if (archived.isEmpty)
        Text(
          'Nenhuma tarefa arquivada nesses $_days dias.',
          style: AppTheme.caption.copyWith(fontWeight: FontWeight.w400),
        )
      else
        for (final t in archived) _archivedTile(t),
    ];
  }

  String _bucketLabel(DateTime start) {
    String dm(DateTime d) =>
        '${d.day.toString().padLeft(2, '0')}/'
        '${d.month.toString().padLeft(2, '0')}';
    if (!_weekly) return dm(start);
    return '${dm(start)} – ${dm(start.add(const Duration(days: 6)))}';
  }

  Widget _archivedTile(Todo t) {
    final at = t.archivedAt?.toLocal();
    final when = at == null
        ? 'data não registrada'
        : '${at.day.toString().padLeft(2, '0')}/'
              '${at.month.toString().padLeft(2, '0')}/${at.year} às '
              '${at.hour.toString().padLeft(2, '0')}:'
              '${at.minute.toString().padLeft(2, '0')}';
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: AppTheme.white,
        borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
        boxShadow: AppTheme.softShadow,
      ),
      child: ListTile(
        dense: true,
        leading: Icon(Icons.archive_outlined, color: _Series.archived.color),
        title: Text(
          TodoCard.parse(t.title).summary,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: AppTheme.darkBrown,
            fontWeight: FontWeight.w600,
          ),
        ),
        subtitle: Text('Arquivada em $when', style: AppTheme.caption),
        trailing: IconButton(
          tooltip: 'Restaurar',
          icon: const Icon(
            Icons.unarchive_outlined,
            color: AppTheme.mediumBrown,
          ),
          onPressed: () async {
            await TodoRepository.instance.unarchiveTodo(t);
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Tarefa restaurada'),
                backgroundColor: AppTheme.darkBrown,
              ),
            );
            _load();
          },
        ),
      ),
    );
  }
}

class _StatTile extends StatelessWidget {
  final _Series series;
  final int value;

  const _StatTile({required this.series, required this.value});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
      decoration: BoxDecoration(
        color: AppTheme.white,
        borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
        boxShadow: AppTheme.softShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: series.color,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  series.label,
                  style: AppTheme.caption,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '$value',
            style: const TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.bold,
              color: AppTheme.darkBrown,
            ),
          ),
        ],
      ),
    );
  }
}

/// Grouped bars (created / completed / archived) per bucket, a light
/// grid and a few x labels.
class _TodoBarsPainter extends CustomPainter {
  final List<_Bucket> buckets;
  final bool weekly;
  final int? selected;

  _TodoBarsPainter({
    required this.buckets,
    required this.weekly,
    required this.selected,
  });

  static const _left = 26.0;
  static const _bottom = 20.0;

  static int indexAt(double x, double width, int count) {
    if (count == 0) return 0;
    final slot = (width - _left) / count;
    return ((x - _left) / slot).floor().clamp(0, count - 1);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final chartH = size.height - _bottom;
    final chartW = size.width - _left;
    var maxV = 1;
    for (final b in buckets) {
      for (final c in b.counts) {
        if (c > maxV) maxV = c;
      }
    }
    // A "nice" top: 1, 2, 5, 10... steps, four grid lines.
    final step = _niceStep(maxV / 4);
    final top = (maxV / step).ceil() * step;

    final grid = Paint()
      ..color = AppTheme.mediumBrown.withValues(alpha: 0.12)
      ..strokeWidth = 1;
    for (var v = 0; v <= top; v += step) {
      final y = chartH - chartH * v / top;
      canvas.drawLine(Offset(_left, y), Offset(size.width, y), grid);
      _text(
        canvas,
        '$v',
        Offset(0, y - 6),
        10,
        width: _left - 4,
        align: TextAlign.right,
      );
    }

    if (buckets.isEmpty) return;
    final slot = chartW / buckets.length;
    if (selected != null && selected! < buckets.length) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(_left + slot * selected!, 0, slot, chartH),
          const Radius.circular(4),
        ),
        Paint()..color = AppTheme.primaryOrange.withValues(alpha: 0.08),
      );
    }
    const gap = 1.5;
    final groupW = (slot * 0.8).clamp(3.0, 42.0);
    final barW = ((groupW - gap * 2) / 3).clamp(1.0, 14.0);
    final realGroupW = barW * 3 + gap * 2;
    final labelEvery = (buckets.length / 7).ceil();

    for (var i = 0; i < buckets.length; i++) {
      final b = buckets[i];
      final x0 = _left + slot * i + (slot - realGroupW) / 2;
      for (var s = 0; s < 3; s++) {
        final v = b.counts[s];
        if (v == 0) continue;
        final h = chartH * v / top;
        final rect = Rect.fromLTWH(x0 + s * (barW + gap), chartH - h, barW, h);
        final r = Radius.circular(barW >= 6 ? 3 : 1);
        canvas.drawRRect(
          RRect.fromRectAndCorners(rect, topLeft: r, topRight: r),
          Paint()..color = _Series.values[s].color,
        );
      }
      if (i % labelEvery == 0 || i == buckets.length - 1 && labelEvery == 1) {
        final d = b.start;
        _text(
          canvas,
          '${d.day}/${d.month}',
          Offset(_left + slot * i - 10, chartH + 5),
          10,
          width: slot + 20,
          align: TextAlign.center,
        );
      }
    }
  }

  static int _niceStep(double raw) {
    if (raw <= 1) return 1;
    for (final s in [2, 5, 10, 20, 25, 50, 100, 200, 500]) {
      if (raw <= s) return s;
    }
    return 1000;
  }

  void _text(
    Canvas canvas,
    String s,
    Offset at,
    double size, {
    double width = 40,
    TextAlign align = TextAlign.left,
  }) {
    final tp = TextPainter(
      text: TextSpan(
        text: s,
        style: TextStyle(fontSize: size, color: AppTheme.mediumBrown),
      ),
      textAlign: align,
      textDirection: TextDirection.ltr,
    )..layout(minWidth: width, maxWidth: width);
    tp.paint(canvas, at);
  }

  @override
  bool shouldRepaint(covariant _TodoBarsPainter old) =>
      old.buckets != buckets || old.selected != selected;
}
