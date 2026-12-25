import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../models/home_item.dart';
import '../services/home_items_repository.dart';
import '../services/voice_note_repository.dart';
import '../widgets/app_banner.dart';
import '../widgets/home_item_sheet.dart';
import '../widgets/voice_recorder_sheet.dart';

/// "Casa": things to do, find and put away at home, by room and category.
/// Shown in place of the todos by the house button of the Afazeres tab.
///
/// The microphone records a note with target 'home': the PC transcribes
/// it and adds what isn't on the list yet (transcriber/home_agent.py).
class HomeItemsScreen extends StatefulWidget {
  final VoidCallback onShowTodos;
  final VoidCallback onOpenVoiceNotes;

  const HomeItemsScreen({
    super.key,
    required this.onShowTodos,
    required this.onOpenVoiceNotes,
  });

  @override
  State<HomeItemsScreen> createState() => _HomeItemsScreenState();
}

class _HomeItemsScreenState extends State<HomeItemsScreen> {
  /// How long ticked items stay under "Feitos".
  static const _doneDays = 30;

  final _repo = HomeItemsRepository.instance;
  HomeKind _kind = HomeKind.fazer;

  /// Null: every room.
  String? _room;
  bool _showDone = false;

  @override
  void initState() {
    super.initState();
    _repo.watch();
  }

  Future<void> _add() async {
    final draft = await HomeItemSheet.show(
      context,
      kind: _kind,
      rooms: [?_room],
      knownItems: _repo.items.value,
    );
    if (draft == null) return;
    await _repo.add(
      title: draft.title,
      kind: draft.kind,
      rooms: draft.rooms,
      category: draft.category,
    );
    if (mounted) setState(() => _kind = draft.kind);
  }

  Future<void> _edit(HomeItem item) async {
    final draft = await HomeItemSheet.show(
      context,
      title: item.title,
      kind: item.kind,
      rooms: item.rooms,
      category: item.categoryName,
      knownItems: _repo.items.value,
    );
    if (draft == null) return;
    await _repo.update(item.copyWith(
      title: draft.title,
      kind: draft.kind,
      rooms: draft.rooms,
      category: draft.category,
    ));
  }

  Future<void> _remove(HomeItem item) async {
    await _repo.archive(item);
    showToast(
      'Removido',
      body: item.title,
      icon: Icons.delete_outline,
      actionLabel: 'Desfazer',
      onAction: () => _repo.unarchive(item),
    );
  }

  Future<void> _record() async {
    final saved = await VoiceRecorderSheet.show(
      context,
      target: 'home',
      title: 'O que tem na casa?',
    );
    if (saved != true || !mounted) return;
    showToast(
      'Áudio da casa salvo',
      body: 'O PC vai anotar o que ainda não está na lista',
      actionLabel: 'Ver',
      onAction: widget.onOpenVoiceNotes,
    );
  }

  // --- Build ---

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([_repo.items, _repo.missingTable]),
      builder: (context, _) {
        final missing = _repo.missingTable.value;
        return Scaffold(
          backgroundColor: AppTheme.creamBackground,
          floatingActionButton: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Recordings are files on disk; no web support.
              if (!kIsWeb && !missing) ...[
                FloatingActionButton.small(
                  heroTag: 'home_voice_fab',
                  tooltip: 'Falar o que tem na casa',
                  onPressed: _record,
                  child: const Icon(Icons.mic),
                ),
                const SizedBox(height: 12),
              ],
              FloatingActionButton(
                heroTag: 'home_fab',
                tooltip: 'Adicionar',
                onPressed: _add,
                child: const Icon(Icons.add),
              ),
            ],
          ),
          body: SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildHeader(),
                if (missing) _buildMissingNotice(),
                _buildKinds(),
                _buildRooms(),
                Expanded(child: _buildList()),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildHeader() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 8, 16),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Casa', style: AppTheme.headingLarge),
                const SizedBox(height: 4),
                Text(
                  'Fazer, achar e guardar',
                  style:
                      AppTheme.bodyText.copyWith(color: AppTheme.mediumBrown),
                ),
              ],
            ),
          ),
          if (!kIsWeb)
            ValueListenableBuilder<int>(
              valueListenable: VoiceNoteRepository.instance.pendingCount,
              builder: (_, pending, _) => IconButton(
                tooltip: 'Notas de voz',
                icon: Badge(
                  isLabelVisible: pending > 0,
                  label: Text('$pending'),
                  child: Icon(Icons.graphic_eq, color: AppTheme.darkBrown),
                ),
                onPressed: widget.onOpenVoiceNotes,
              ),
            ),
          IconButton(
            tooltip: 'Ver afazeres',
            icon: Icon(Icons.checklist, color: AppTheme.darkBrown),
            onPressed: widget.onShowTodos,
          ),
        ],
      ),
    );
  }

  Widget _buildMissingNotice() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
      child: Text(
        'Lista ainda não ativada no servidor: rode a migração 065 no '
        'Supabase. O que você anotar fica guardado neste aparelho.',
        style: AppTheme.caption.copyWith(color: Colors.red.shade400),
      ),
    );
  }

  Iterable<HomeItem> _open(HomeKind kind, String? room) => _repo.items.value
      .where((i) => !i.isDone && i.kind == kind && i.isIn(room));

  Widget _buildKinds() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
      child: SizedBox(
        width: double.infinity,
        child: SegmentedButton<HomeKind>(
          showSelectedIcon: false,
          segments: [
            for (final k in HomeKind.values)
              ButtonSegment(
                value: k,
                label: Text(
                  switch (_open(k, _room).length) {
                    0 => k.label,
                    final n => '${k.label} ($n)',
                  },
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          selected: {_kind},
          onSelectionChanged: (s) => setState(() => _kind = s.first),
          style: SegmentedButton.styleFrom(
            foregroundColor: AppTheme.mediumBrown,
            selectedBackgroundColor:
                AppTheme.primaryOrange.withValues(alpha: 0.15),
            selectedForegroundColor: AppTheme.primaryOrange,
            // "Guardar (12)" has to fit a third of a 320dp screen.
            textStyle: const TextStyle(fontSize: 12),
            padding: const EdgeInsets.symmetric(horizontal: 4),
            visualDensity: VisualDensity.compact,
          ),
        ),
      ),
    );
  }

  Widget _buildRooms() {
    final rooms = HomeItem.mergeNames(HomeItem.defaultRooms,
        _repo.items.value.expand((i) => i.rooms))
      ..remove(HomeItem.wholeHouse);
    Widget chip(String label, String? room) => Padding(
          padding: const EdgeInsets.only(right: 8),
          child: HomeChoiceChip(
            label: label,
            selected: _room == room,
            onTap: () =>
                setState(() => _room = _room == room ? null : room),
          ),
        );
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
      child: Row(
        children: [
          chip('Todos', null),
          for (final r in rooms) chip(r, r),
        ],
      ),
    );
  }

  Widget _buildList() {
    final groups = HomeItem.byCategory(_open(_kind, _room));
    final since = DateTime.now().subtract(const Duration(days: _doneDays));
    final done = _repo.items.value
        .where((i) =>
            i.isDone &&
            i.kind == _kind &&
            i.isIn(_room) &&
            i.doneAt!.isAfter(since))
        .toList()
      ..sort((a, b) => b.doneAt!.compareTo(a.doneAt!));
    return RefreshIndicator(
      color: AppTheme.primaryOrange,
      onRefresh: _repo.sync,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 140),
        children: [
          if (groups.isEmpty) _buildEmpty(),
          for (final (category, items) in groups) ...[
            _buildCategoryTitle(category, items.length),
            for (final item in items) _buildTile(item),
            const SizedBox(height: 8),
          ],
          if (done.isNotEmpty) ...[
            TextButton.icon(
              onPressed: () => setState(() => _showDone = !_showDone),
              style: TextButton.styleFrom(
                foregroundColor: AppTheme.mediumBrown,
                alignment: Alignment.centerLeft,
              ),
              icon: Icon(_showDone ? Icons.expand_less : Icons.expand_more),
              label: Text('Feitos nos últimos $_doneDays dias '
                  '(${done.length})'),
            ),
            if (_showDone) for (final item in done) _buildTile(item),
          ],
        ],
      ),
    );
  }

  Widget _buildEmpty() {
    final where = _room == null ? '' : ' em $_room';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 16),
      child: Column(
        children: [
          Icon(_kind.icon,
              size: 48, color: AppTheme.mediumBrown.withValues(alpha: 0.4)),
          const SizedBox(height: 12),
          Text('Nada para ${_kind.label.toLowerCase()}$where',
              textAlign: TextAlign.center, style: AppTheme.sectionTitle),
          const SizedBox(height: 4),
          Text(
            kIsWeb
                ? 'Toque em + para anotar.'
                : 'Toque em + para anotar, ou no microfone e vá falando.',
            textAlign: TextAlign.center,
            style: AppTheme.bodyText.copyWith(color: AppTheme.mediumBrown),
          ),
        ],
      ),
    );
  }

  Widget _buildCategoryTitle(String category, int count) {
    final (icon, color) = HomeItem.categoryStyle(category);
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 8),
      child: Row(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(category,
                style: AppTheme.valueBold, overflow: TextOverflow.ellipsis),
          ),
          Text('$count', style: AppTheme.caption),
        ],
      ),
    );
  }

  Widget _buildTile(HomeItem item) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Dismissible(
        key: ValueKey(item.id),
        direction: DismissDirection.endToStart,
        onDismissed: (_) => _remove(item),
        background: Container(
          alignment: Alignment.centerRight,
          padding: const EdgeInsets.only(right: 20),
          decoration: BoxDecoration(
            color: Colors.red.shade300,
            borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
          ),
          child: const Icon(Icons.delete_outline, color: Colors.white),
        ),
        child: Material(
          color: AppTheme.white,
          borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
          child: InkWell(
            borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
            onTap: () => _edit(item),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 12, 4),
              child: Row(
                children: [
                  Checkbox(
                    value: item.isDone,
                    activeColor: AppTheme.primaryOrange,
                    onChanged: (v) => _repo.setDone(item, v ?? false),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.title,
                            style: AppTheme.bodyText.copyWith(
                              height: 1.3,
                              color:
                                  item.isDone ? AppTheme.mediumBrown : null,
                              decoration: item.isDone
                                  ? TextDecoration.lineThrough
                                  : null,
                            ),
                          ),
                          if (item.rooms.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(item.rooms.join(' · '),
                                style: AppTheme.caption),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
