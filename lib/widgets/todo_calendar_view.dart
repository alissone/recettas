import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_theme.dart';
import '../models/todo.dart';
import '../models/todo_card.dart';
import '../models/todo_category.dart';
import '../services/todo_repository.dart';

enum CalendarMode {
  day('Dia', Icons.view_day_outlined),
  week('Semana', Icons.view_week_outlined),
  month('Mês', Icons.calendar_month_outlined);

  final String label;
  final IconData icon;
  const CalendarMode(this.label, this.icon);
}

/// What a todo did on a given day.
enum _Kind {
  event('Eventos', Icons.event_outlined, Color(0xFFE8762B)),
  completed('Concluídas', Icons.check_circle_outline, Color(0xFF2E9E6A)),
  created('Criadas', Icons.add_circle_outline, Color(0xFF8B4513)),
  archived('Arquivadas', Icons.archive_outlined, Color(0xFF5B6BC0));

  final String label;
  final IconData icon;
  final Color color;
  const _Kind(this.label, this.icon, this.color);
}

/// Afazeres -> menu -> "Ver calendário": the todos laid out by day.
/// Each day holds the events dated on it and the todos created,
/// completed or archived on it (history from the server, archived ones
/// included), and every entry can be opened, ticked/unticked, archived
/// or restored from here.
class TodoCalendarView extends StatefulWidget {
  /// The live list (local cache), for events and the freshest state.
  final List<Todo> todos;
  final List<TodoCategory> categories;
  final Future<void> Function(Todo todo) onEdit;

  const TodoCalendarView({
    super.key,
    required this.todos,
    required this.categories,
    required this.onEdit,
  });

  @override
  State<TodoCalendarView> createState() => _TodoCalendarViewState();
}

class _TodoCalendarViewState extends State<TodoCalendarView> {
  static const _prefMode = 'todo_calendar_mode';
  static const _weekdays = ['seg', 'ter', 'qua', 'qui', 'sex', 'sáb', 'dom'];
  static const _months = [
    'janeiro',
    'fevereiro',
    'março',
    'abril',
    'maio',
    'junho',
    'julho',
    'agosto',
    'setembro',
    'outubro',
    'novembro',
    'dezembro',
  ];

  CalendarMode _mode = CalendarMode.week;
  late DateTime _anchor = _today;
  List<Todo> _history = [];
  bool _loading = true;
  int _loadId = 0;
  Timer? _reloadDebounce;

  TodoRepository get _repo => TodoRepository.instance;

  static DateTime get _today {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  static DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      final i = p.getInt(_prefMode);
      if (i != null && i < CalendarMode.values.length && mounted) {
        setState(() => _mode = CalendarMode.values[i]);
        _load();
      }
    });
    _repo.onChange.addListener(_scheduleReload);
    _load();
  }

  @override
  void dispose() {
    _repo.onChange.removeListener(_scheduleReload);
    _reloadDebounce?.cancel();
    super.dispose();
  }

  /// Edits go to the server through the sync queue: re-read once it has
  /// had a moment.
  void _scheduleReload() {
    _reloadDebounce?.cancel();
    _reloadDebounce = Timer(const Duration(milliseconds: 1500), _load);
  }

  (DateTime, DateTime) get _range {
    switch (_mode) {
      case CalendarMode.day:
        return (_anchor, _anchor.add(const Duration(days: 1)));
      case CalendarMode.week:
        final start = _anchor.subtract(Duration(days: _anchor.weekday - 1));
        return (start, DateTime(start.year, start.month, start.day + 7));
      case CalendarMode.month:
        final first = DateTime(_anchor.year, _anchor.month, 1);
        // The whole grid, Monday to Sunday.
        final start = first.subtract(Duration(days: first.weekday - 1));
        final last = DateTime(_anchor.year, _anchor.month + 1, 0);
        final end = last.add(Duration(days: 8 - last.weekday));
        return (start, end);
    }
  }

  Future<void> _load() async {
    final id = ++_loadId;
    final (from, to) = _range;
    if (mounted) setState(() => _loading = true);
    final history = await _repo.getHistory(from, to);
    if (!mounted || id != _loadId) return;
    setState(() {
      _history = history;
      _loading = false;
    });
  }

  Future<void> _setMode(CalendarMode mode) async {
    setState(() => _mode = mode);
    _load();
    final p = await SharedPreferences.getInstance();
    await p.setInt(_prefMode, mode.index);
  }

  void _shift(int dir) {
    setState(() {
      _anchor = switch (_mode) {
        CalendarMode.day => DateTime(
          _anchor.year,
          _anchor.month,
          _anchor.day + dir,
        ),
        CalendarMode.week => DateTime(
          _anchor.year,
          _anchor.month,
          _anchor.day + 7 * dir,
        ),
        CalendarMode.month => DateTime(_anchor.year, _anchor.month + dir, 1),
      };
    });
    _load();
  }

  void _openDay(DateTime day) {
    setState(() {
      _anchor = day;
      _mode = CalendarMode.day;
    });
    _load();
  }

  /// Live list first (freshest), then history rows it doesn't have.
  List<Todo> get _all {
    final byId = <String, Todo>{for (final t in _history) t.id: t};
    for (final t in widget.todos) {
      byId[t.id] = t;
    }
    return byId.values.toList();
  }

  /// Entries per day in the visible range.
  Map<DateTime, Map<_Kind, List<Todo>>> _entries() {
    final (from, to) = _range;
    final out = <DateTime, Map<_Kind, List<Todo>>>{};
    void put(DateTime? at, _Kind kind, Todo t) {
      if (at == null) return;
      final d = _day(at.toLocal());
      if (d.isBefore(from) || !d.isBefore(to)) return;
      final list = out.putIfAbsent(d, () => {}).putIfAbsent(kind, () => []);
      if (!list.any((x) => x.id == t.id)) list.add(t);
    }

    for (final t in _all) {
      final card = TodoCard.parse(t.title);
      if (card.kind == TodoKind.event && card.date != null && !t.isArchived) {
        put(card.date, _Kind.event, t);
      }
      if (t.isCompleted) put(t.completedAt, _Kind.completed, t);
      put(t.createdAt, _Kind.created, t);
      if (t.isArchived) put(t.archivedAt, _Kind.archived, t);
    }
    for (final day in out.values) {
      day[_Kind.event]?.sort((a, b) {
        final x = TodoCard.parse(a.title).start;
        final y = TodoCard.parse(b.title).start;
        final xm = x == null ? -1 : x.hour * 60 + x.minute;
        final ym = y == null ? -1 : y.hour * 60 + y.minute;
        return xm.compareTo(ym);
      });
    }
    return out;
  }

  String _title() {
    final (from, to) = _range;
    switch (_mode) {
      case CalendarMode.day:
        final diff = _anchor.difference(_today).inDays;
        final rel = switch (diff) {
          0 => 'Hoje, ',
          -1 => 'Ontem, ',
          1 => 'Amanhã, ',
          _ => '${_weekdays[_anchor.weekday - 1]}, ',
        };
        return '$rel${_anchor.day} de ${_months[_anchor.month - 1]}';
      case CalendarMode.week:
        final end = to.subtract(const Duration(days: 1));
        return '${from.day}/${from.month} – ${end.day}/${end.month}';
      case CalendarMode.month:
        return '${_months[_anchor.month - 1][0].toUpperCase()}'
            '${_months[_anchor.month - 1].substring(1)} ${_anchor.year}';
    }
  }

  // --- Build ---

  @override
  Widget build(BuildContext context) {
    final entries = _entries();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
          child: SegmentedButton<CalendarMode>(
            segments: [
              for (final m in CalendarMode.values)
                ButtonSegment(
                  value: m,
                  label: Text(m.label),
                  icon: Icon(m.icon, size: 18),
                ),
            ],
            selected: {_mode},
            showSelectedIcon: false,
            style: SegmentedButton.styleFrom(
              selectedBackgroundColor: AppTheme.primaryOrange,
              selectedForegroundColor: Colors.white,
              foregroundColor: AppTheme.darkBrown,
              backgroundColor: AppTheme.white,
              side: const BorderSide(color: AppTheme.lightPeach),
            ),
            onSelectionChanged: (s) => _setMode(s.first),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            children: [
              IconButton(
                icon: const Icon(Icons.chevron_left, color: AppTheme.darkBrown),
                onPressed: () => _shift(-1),
              ),
              Expanded(
                child: GestureDetector(
                  onTap: () {
                    setState(() => _anchor = _today);
                    _load();
                  },
                  child: Text(
                    _title(),
                    textAlign: TextAlign.center,
                    style: AppTheme.sectionTitle.copyWith(fontSize: 17),
                  ),
                ),
              ),
              if (_loading)
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: AppTheme.primaryOrange,
                  ),
                ),
              IconButton(
                icon: const Icon(
                  Icons.chevron_right,
                  color: AppTheme.darkBrown,
                ),
                onPressed: () => _shift(1),
              ),
            ],
          ),
        ),
        Expanded(
          child: switch (_mode) {
            CalendarMode.day => _buildDay(entries[_anchor] ?? const {}),
            CalendarMode.week => _buildWeek(entries),
            CalendarMode.month => _buildMonth(entries),
          },
        ),
      ],
    );
  }

  Widget _buildDay(Map<_Kind, List<Todo>> day) {
    if (day.isEmpty && !_loading) {
      return Center(
        child: Text(
          'Nada registrado neste dia.',
          style: AppTheme.caption.copyWith(fontWeight: FontWeight.w400),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 100),
      children: [
        for (final kind in _Kind.values)
          if (day[kind]?.isNotEmpty ?? false) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 10, 4, 6),
              child: Row(
                children: [
                  Icon(kind.icon, size: 16, color: kind.color),
                  const SizedBox(width: 6),
                  Text(
                    '${kind.label} (${day[kind]!.length})',
                    style: AppTheme.caption.copyWith(
                      fontWeight: FontWeight.w700,
                      color: AppTheme.darkBrown,
                    ),
                  ),
                ],
              ),
            ),
            for (final t in day[kind]!) _entryTile(t, kind),
          ],
      ],
    );
  }

  Color? _categoryColor(Todo t) =>
      widget.categories.where((c) => c.id == t.categoryId).firstOrNull?.color;

  String _time(DateTime? at) {
    if (at == null) return '';
    final l = at.toLocal();
    return '${l.hour.toString().padLeft(2, '0')}:'
        '${l.minute.toString().padLeft(2, '0')}';
  }

  Widget _entryTile(Todo t, _Kind kind) {
    final card = TodoCard.parse(t.title);
    final title = card.kind == TodoKind.event
        ? card.eventDisplayTitle
        : card.summary;
    final stamp = switch (kind) {
      _Kind.event => card.start == null ? '' : TodoCard.formatTime(card.start!),
      _Kind.completed => _time(t.completedAt),
      _Kind.created => _time(t.createdAt),
      _Kind.archived => _time(t.archivedAt),
    };
    final cat = _categoryColor(t);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: AppTheme.white,
        borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
        boxShadow: AppTheme.softShadow,
        border: cat == null
            ? null
            : Border(left: BorderSide(color: cat, width: 4)),
      ),
      child: ListTile(
        dense: true,
        contentPadding: const EdgeInsets.only(left: 4, right: 4),
        leading: t.isArchived
            ? IconButton(
                tooltip: 'Restaurar',
                icon: const Icon(
                  Icons.unarchive_outlined,
                  color: AppTheme.mediumBrown,
                ),
                onPressed: () => _repo.unarchiveTodo(t),
              )
            : Checkbox(
                value: t.isCompleted,
                activeColor: AppTheme.primaryOrange,
                onChanged: (v) => _repo.toggleTodo(t.id, v ?? false),
              ),
        title: Text(
          title,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: t.isArchived || t.isCompleted
                ? AppTheme.mediumBrown
                : AppTheme.darkBrown,
            decoration: t.isCompleted ? TextDecoration.lineThrough : null,
          ),
        ),
        subtitle: stamp.isEmpty ? null : Text(stamp, style: AppTheme.caption),
        trailing: t.isArchived
            ? null
            : IconButton(
                tooltip: 'Arquivar',
                icon: Icon(
                  Icons.archive_outlined,
                  size: 20,
                  color: AppTheme.mediumBrown.withValues(alpha: 0.6),
                ),
                onPressed: () => _repo.archiveTodo(t),
              ),
        onTap: () => widget.onEdit(t),
      ),
    );
  }

  Widget _buildWeek(Map<DateTime, Map<_Kind, List<Todo>>> entries) {
    final (from, _) = _range;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 100),
      children: [
        for (var i = 0; i < 7; i++)
          _weekDay(
            DateTime(from.year, from.month, from.day + i),
            entries[DateTime(from.year, from.month, from.day + i)] ?? const {},
          ),
      ],
    );
  }

  Widget _weekDay(DateTime day, Map<_Kind, List<Todo>> e) {
    final isToday = day == _today;
    final lines = <(Todo, _Kind)>[
      for (final kind in [_Kind.event, _Kind.completed])
        for (final t in e[kind] ?? const <Todo>[]) (t, kind),
    ];
    return GestureDetector(
      onTap: () => _openDay(day),
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: AppTheme.white,
          borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
          boxShadow: AppTheme.softShadow,
          border: isToday
              ? Border.all(color: AppTheme.primaryOrange, width: 1.5)
              : null,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 44,
              child: Column(
                children: [
                  Text(
                    _weekdays[day.weekday - 1],
                    style: AppTheme.caption.copyWith(fontSize: 12),
                  ),
                  Text(
                    '${day.day}',
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.bold,
                      color: isToday
                          ? AppTheme.primaryOrange
                          : AppTheme.darkBrown,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (lines.isEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Text(
                        'Nada registrado',
                        style: AppTheme.caption.copyWith(
                          fontWeight: FontWeight.w400,
                          color: AppTheme.mediumBrown.withValues(alpha: 0.6),
                        ),
                      ),
                    ),
                  for (final (t, kind) in lines.take(6))
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        children: [
                          Icon(kind.icon, size: 14, color: kind.color),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              _shortTitle(t),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 14,
                                color: AppTheme.darkBrown,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (lines.length > 6)
                    Text('+ ${lines.length - 6}', style: AppTheme.caption),
                  _counts(e),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _shortTitle(Todo t) {
    final card = TodoCard.parse(t.title);
    if (card.kind != TodoKind.event) return card.summary;
    final start = card.start;
    return '${start == null ? '' : '${TodoCard.formatTime(start)} '}'
        '${card.eventDisplayTitle}';
  }

  /// "+3 criadas · 1 arquivada" under a week day.
  Widget _counts(Map<_Kind, List<Todo>> e) {
    final created = e[_Kind.created]?.length ?? 0;
    final archived = e[_Kind.archived]?.length ?? 0;
    if (created == 0 && archived == 0) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text(
        [
          if (created > 0) '$created criada${created == 1 ? '' : 's'}',
          if (archived > 0) '$archived arquivada${archived == 1 ? '' : 's'}',
        ].join(' · '),
        style: AppTheme.caption.copyWith(fontSize: 11),
      ),
    );
  }

  Widget _buildMonth(Map<DateTime, Map<_Kind, List<Todo>>> entries) {
    final (from, to) = _range;
    final days = <DateTime>[
      for (
        var d = from;
        d.isBefore(to);
        d = DateTime(d.year, d.month, d.day + 1)
      )
        d,
    ];
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 100),
      children: [
        Row(
          children: [
            for (final w in _weekdays)
              Expanded(
                child: Center(
                  child: Text(
                    w,
                    style: AppTheme.caption.copyWith(fontSize: 12),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        GridView.count(
          crossAxisCount: 7,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 4,
          crossAxisSpacing: 4,
          childAspectRatio: 0.8,
          children: [
            for (final d in days) _monthCell(d, entries[d] ?? const {}),
          ],
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 14,
          runSpacing: 4,
          children: [
            for (final k in _Kind.values)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: k.color,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Text(k.label, style: AppTheme.caption.copyWith(fontSize: 11)),
                ],
              ),
          ],
        ),
      ],
    );
  }

  Widget _monthCell(DateTime d, Map<_Kind, List<Todo>> e) {
    final inMonth = d.month == _anchor.month;
    final isToday = d == _today;
    return GestureDetector(
      onTap: () => _openDay(d),
      child: Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: inMonth ? AppTheme.white : Colors.transparent,
          borderRadius: BorderRadius.circular(AppTheme.radiusXSmall),
          border: isToday
              ? Border.all(color: AppTheme.primaryOrange, width: 1.5)
              : null,
        ),
        child: Column(
          children: [
            Text(
              '${d.day}',
              style: TextStyle(
                fontSize: 13,
                fontWeight: isToday ? FontWeight.bold : FontWeight.w500,
                color: !inMonth
                    ? AppTheme.mediumBrown.withValues(alpha: 0.4)
                    : isToday
                    ? AppTheme.primaryOrange
                    : AppTheme.darkBrown,
              ),
            ),
            const Spacer(),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 2,
              runSpacing: 2,
              children: [
                for (final k in _Kind.values)
                  if ((e[k]?.length ?? 0) > 0)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 3),
                      decoration: BoxDecoration(
                        color: k.color.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        '${e[k]!.length}',
                        style: TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.w700,
                          color: k.color,
                        ),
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
