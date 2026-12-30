import 'dart:async';
import 'dart:math' show Random, pi;
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../app_theme.dart';
import '../models/category_base.dart';
import '../models/contact.dart';
import '../models/todo.dart';
import '../models/todo_card.dart';
import '../models/todo_category.dart';
import '../models/todo_daily.dart';
import '../models/todo_tags.dart';
import '../services/category_store.dart';
import '../services/lists_repository.dart';
import '../services/supabase_service.dart';
import '../services/todo_repository.dart';
import '../services/voice_note_repository.dart';
import '../utils/links.dart';
import '../widgets/categorize_overlay.dart';
import '../widgets/daily_nags.dart';
import '../widgets/mention_suggestions.dart';
import '../widgets/swipe_action_card.dart';
import '../widgets/todo_calendar_view.dart';
import '../widgets/todo_widget_sheet.dart';
import '../widgets/unrolling_icons.dart';
import '../widgets/sync_indicator.dart';
import '../widgets/voice_recorder_sheet.dart';
import 'clipboard_screen.dart';
import 'edit_categories_screen.dart';
import 'gym_screen.dart';
import 'home_items_screen.dart';
import 'home_shell.dart';
import 'quiz_list_screen.dart';
import 'til_screen.dart';
import 'todo_stats_screen.dart';
import 'todo_tips_screen.dart';
import 'voice_notes_screen.dart';
import '../widgets/app_banner.dart';

class TodoScreen extends StatefulWidget {
  const TodoScreen({super.key});

  @override
  State<TodoScreen> createState() => _TodoScreenState();
}

class _TodoScreenState extends State<TodoScreen> {
  static const List<String> _surpriseDescriptions = [
    'Monitore suas tarefas',
    'O que vamos conquistar hoje?',
    'Pequenos passos, grandes resultados.',
    'Tudo em ordem, uma tarefa de cada vez.',
    'Seu dia começa aqui.',
    'Hora de fazer acontecer.',
    'Organize. Execute. Repita.',
    'Nada escapa da sua lista.',
    'Mais foco, menos preocupação.',
    'Transforme planos em conquistas.',
    'Seu futuro agradece.',
    'Missão do dia: avançar.',
    'Cada tarefa concluída conta.',
    'Produtividade sem complicação.',
    'Seu segundo cérebro.',
    'A próxima vitória está na lista.',
    'Comece por qualquer lugar.',
    'Só falta dar o primeiro passo.',
    'Um check de cada vez.',
    'Menos bagunça, mais progresso.',
    'Respire. Priorize. Faça.',
    'Hoje é um bom dia para terminar pendências.',
    'Tudo pronto para um dia produtivo?',
    'Vamos riscar alguns itens?',
    'Seu plano está esperando.',
    'Não deixe para depois.',
    'O impossível começa com uma tarefa.',
    'Mais ação, menos procrastinação.',
    'Qual será a próxima conquista?',
    'Seu tempo vale ouro.',
    'Você está no controle.',
    'Uma lista organizada, uma mente tranquila.',
    'Foco no que realmente importa.',
    'Cada tarefa é um passo à frente.',
    'A consistência vence.',
    'Organização é liberdade.',
    'Faça do hoje um bom dia.',
    'Sua produtividade mora aqui.',
    'Pronto para marcar alguns ✓?',
    'Vamos deixar essa lista menor?',
    'Uma tarefa a menos, um sorriso a mais.',
    'Seu eu do futuro vai agradecer.',
    'Não pare agora.',
    'A próxima tarefa é a mais importante.',
    'O progresso acontece aos poucos.',
    'Tudo fica mais fácil quando está organizado.',
    'Seu painel de missões.',
    'Que comece a produtividade.',
    'Nada como um bom checklist.',
    'Vamos fazer acontecer.',
  ];

  List<Todo> _todos = [];
  List<TodoCategory> _categories = [];
  // "Pessoas", for "@" autocomplete and the tag badges on cards.
  List<Contact> _contacts = [];
  bool _isLoading = true;
  bool _isAdding = false;
  // UI-only grouping: never touches the stored order. The flag and the
  // group order live in SharedPreferences; collapse state is per-session.
  static const String _uncategorizedKey = '__uncategorized__';
  static const String _prefGroupByCategory = 'todo_group_by_category';
  static const String _prefGroupOrder = 'todo_group_order';
  static const String _prefEventsMode = 'todo_events_mode';
  // Values of [_prefEventsMode]; 0 was a since removed "normal" mode and
  // reads as shown.
  static const int _eventsModeShown = 1;
  static const int _eventsModeHidden = 2;
  static const String _prefCalendar = 'todo_calendar_view';
  bool _groupByCategory = false;
  // Calendar view (day / week / month) instead of the list.
  bool _calendarView = false;
  AppLifecycleListener? _lifecycle;
  // Events (and daily events) tend to pile up at the top: they live in one
  // card previewing the main ones, which opens into all of them when
  // tapped (closed at start), or are hidden altogether.
  bool _eventsHidden = false;
  bool _eventsExpanded = false;
  List<String> _groupOrder = [];
  final Set<String> _collapsedGroups = {};
  bool _searchVisible = false;
  // The header switch: regular todos or the Casa list.
  bool _showHome = false;
  final _searchController = TextEditingController();
  final _searchFocusNode = FocusNode();
  String _surpriseDescription = _surpriseDescriptions[
      Random().nextInt(_surpriseDescriptions.length)];
  final _textController = TextEditingController();
  final _focusNode = FocusNode();
  // Focused whenever this tab is active and the add/categorize field isn't,
  // so Space can be used to bring up the "add" field from the keyboard.
  final _screenFocusNode = FocusNode();
  StreamSubscription? _authSubscription;

  // Categorize overlay state
  Todo? _categorizingTodo;
  final _overlayKey = GlobalKey<CategorizeOverlayState>();

  TodoRepository get _repo => TodoRepository.instance;

  @override
  void initState() {
    super.initState();
    _loadAll();
    _loadGroupPrefs();
    _focusNode.onKeyEvent = _handleAddFieldKeyEvent;

    // New surprise description whenever the user switches tabs. The screen
    // stays alive in the IndexedStack, so initState alone isn't enough.
    homeTabIndex.addListener(_pickSurpriseDescription);
    // Reclaim keyboard focus when the user tabs back to this screen, so the
    // Space shortcut keeps working after visiting another tab.
    homeTabIndex.addListener(_onTabChanged);

    // Reload whenever the local cache changes (own writes or background
    // sync pulling fresh data from the server).
    _repo.onChange.addListener(_loadAll);

    // "Quiz de hoje" reminder: checked at start, on coming back to the
    // app and on returning to this tab.
    DailyNags.instance.refresh();
    _lifecycle = AppLifecycleListener(
      onResume: DailyNags.instance.refresh,
      onHide: _collapseErrands,
    );

    _authSubscription = SupabaseService.authDataChanges.listen((data) {
      if (mounted) {
        setState(() {});
        _loadAll();
        DailyNags.instance.refresh();
      }
    }, onError: (error) {
      if (SupabaseService.isNetworkError(error)) showNoInternetBanner();
    });
  }

  @override
  void dispose() {
    homeTabIndex.removeListener(_pickSurpriseDescription);
    homeTabIndex.removeListener(_onTabChanged);
    _repo.onChange.removeListener(_loadAll);
    _lifecycle?.dispose();
    _authSubscription?.cancel();
    _textController.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _focusNode.dispose();
    _screenFocusNode.dispose();
    super.dispose();
  }

  void _pickSurpriseDescription() {
    if (!mounted) return;
    setState(() {
      _surpriseDescription = _surpriseDescriptions[
          Random().nextInt(_surpriseDescriptions.length)];
    });
  }

  void _onTabChanged() {
    if (homeTabIndex.value != 0) _collapseErrands();
    if (homeTabIndex.value == 0) DailyNags.instance.refresh();
    if (homeTabIndex.value == 0 && !_isAdding) {
      _screenFocusNode.requestFocus();
    }
  }

  // --- Keyboard shortcuts (Windows) ---

  /// Space brings up the add-todo field, mirroring the FAB.
  KeyEventResult _handleScreenKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.space &&
        _isAuthenticated &&
        !_showHome &&
        !_isAdding &&
        _categorizingTodo == null) {
      _startAdding();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Escape dismisses the add-todo field, same as tapping outside of it.
  KeyEventResult _handleAddFieldKeyEvent(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      _saveAndStopAdding();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  bool get _isAuthenticated => SupabaseService.currentUser != null;

  Future<void> _loadAll() async {
    if (!_isAuthenticated) {
      if (mounted) {
        setState(() {
          _todos = [];
          _categories = [];
          _contacts = [];
          _isLoading = false;
        });
      }
      return;
    }
    try {
      final results = await Future.wait([
        _repo.getTodos(),
        _repo.getCategories(),
        _repo.getContacts(),
      ]);
      if (mounted) {
        setState(() {
          _todos = results[0] as List<Todo>;
          _categories = results[1] as List<TodoCategory>;
          _contacts = results[2] as List<Contact>;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // --- Grouping preferences ---

  Future<void> _loadGroupPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _groupByCategory =
          prefs.getBool(_prefGroupByCategory) ?? false;
      _groupOrder = prefs.getStringList(_prefGroupOrder) ?? [];
      _calendarView = prefs.getBool(_prefCalendar) ?? false;
      _eventsHidden = prefs.getInt(_prefEventsMode) == _eventsModeHidden;
    });
  }

  Future<void> _toggleEventsHidden() async {
    setState(() => _eventsHidden = !_eventsHidden);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_prefEventsMode,
        _eventsHidden ? _eventsModeHidden : _eventsModeShown);
  }

  bool _isEvent(Todo t) => TodoCard.parse(t.title).kind == TodoKind.event;

  /// Todos shown as regular cards: all of them, minus the errands
  /// ("achar", "levar", ...) and the events, which have their own cards.
  List<Todo> get _listTodos => _todos
      .where((t) => _ErrandKind.of(t) == null)
      .where((t) => !_isEvent(t))
      .toList();

  /// One icon per errand kind ("achar ...", "levar ...", ...), in a row;
  /// tapping it unrolls the card with every todo of that kind. Nothing for
  /// a kind with none.
  Widget _buildErrands() {
    final byKind = <_ErrandKind, List<Todo>>{};
    for (final todo in _todos) {
      final kind = _ErrandKind.of(todo);
      if (kind != null) byKind.putIfAbsent(kind, () => []).add(todo);
    }
    return UnrollingIcons(
      columns: _ErrandKind.values.length,
      open: _openErrands,
      onOpen: (kind) =>
          setState(() => _openErrands.add(kind as _ErrandKind)),
      items: [
        for (final kind in _ErrandKind.values)
          if (byKind[kind] case final todos?)
            UnrollingIcon(
              id: kind,
              icon: kind.icon,
              label: kind.label,
              title: kind.title,
              colors: kind.colors,
              count: todos.where((t) => !t.isCompleted).length,
              card: _ErrandsCard(
                kind: kind,
                todos: todos,
                onClose: () => setState(() => _openErrands.remove(kind)),
                onToggle: _toggleTodo,
                onEdit: _editTodo,
                onTogglePin: _togglePin,
              ),
            ),
      ],
    );
  }

  /// Errand cards unrolled from their icons. They all roll back up on
  /// leaving the screen; editing a todo doesn't count as leaving.
  final Set<_ErrandKind> _openErrands = {};

  void _collapseErrands() {
    if (!mounted || _openErrands.isEmpty) return;
    setState(_openErrands.clear);
  }

  /// The events card, followed by the events themselves when expanded;
  /// empty when hidden.
  List<Widget> _buildEvents() {
    if (_eventsHidden) return const [];
    final events = _todos.where(_isEvent).toList();
    if (events.isEmpty) return const [];
    return [
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: _EventsCard(
          events: events,
          expanded: _eventsExpanded,
          onToggleExpanded: () =>
              setState(() => _eventsExpanded = !_eventsExpanded),
          categoryColor: (t) => _categoryForTodo(t)?.color,
        ),
      ),
      if (_eventsExpanded)
        for (final todo in events) _buildGroupedItem(todo),
    ];
  }

  Future<void> _toggleCalendarView() async {
    setState(() => _calendarView = !_calendarView);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefCalendar, _calendarView);
  }

  void _openStats() async {
    _collapseErrands();
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const TodoStatsScreen()),
    );
    _screenFocusNode.requestFocus();
  }

  void _openTips() async {
    _collapseErrands();
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => TodoTipsScreen(cards: [
          for (final k in _ErrandKind.values)
            TodoTipsCard(
              title: k.title,
              icon: k.icon,
              colors: k.colors,
              words: k.prefixes,
              example: k.example,
              shownAs: _ErrandKind.itemText(k.example),
            ),
        ]),
      ),
    );
    _screenFocusNode.requestFocus();
  }

  void _openQuizzes() async {
    _collapseErrands();
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const QuizListScreen()),
    );
    DailyNags.instance.refresh();
    _screenFocusNode.requestFocus();
  }

  void _openGym() async {
    _collapseErrands();
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const GymScreen()),
    );
    DailyNags.instance.refresh();
    _screenFocusNode.requestFocus();
  }

  /// Duolingo-style guilt on top of the list: no quiz answered today, no
  /// exercise logged today. Each disappears once done. [inList]: inside a
  /// list that already has the side padding.
  Widget _buildNags({bool inList = false}) {
    final pad = inList ? 0.0 : 20.0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        NagCard.quiz(onTap: _openQuizzes, horizontalPadding: pad),
        NagCard.gym(onTap: _openGym, horizontalPadding: pad),
      ],
    );
  }

  /// Whether the nags scroll as the first item of the list (list, grouped
  /// and search views) rather than sitting fixed above the content.
  bool get _nagsInList {
    if (_isLoading || _isAdding || _todos.isEmpty) return false;
    final searching =
        _searchVisible && _searchController.text.trim().isNotEmpty;
    if (_calendarView && !searching) return false;
    return !searching || _visibleTodos.isNotEmpty;
  }

  /// What scrolls above the todos: the nags, the errand icons, then the events.
  Widget _buildListHeader({bool withEvents = true}) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildNags(inList: true),
        if (withEvents) _buildErrands(),
        if (withEvents) ..._buildEvents(),
      ],
    );
  }

  Future<void> _toggleGroupByCategory() async {
    setState(() => _groupByCategory = !_groupByCategory);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefGroupByCategory, _groupByCategory);
  }

  Future<void> _saveGroupOrder() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_prefGroupOrder, _groupOrder);
  }

  /// Saved order pruned to existing categories, with new categories
  /// appended and "Sem categoria" defaulting to the bottom.
  List<String> _effectiveGroupOrder() {
    final known = <String>{
      for (final c in _categories) c.id,
      _uncategorizedKey,
    };
    final order = _groupOrder.where(known.contains).toList();
    for (final c in _categories) {
      if (!order.contains(c.id)) order.add(c.id);
    }
    if (!order.contains(_uncategorizedKey)) {
      order.add(_uncategorizedKey);
    }
    return order;
  }

  /// Todos shown in the list: everything, or the search matches (by
  /// title or category name) while the search bar is open.
  List<Todo> get _visibleTodos {
    final query = _searchController.text.trim().toLowerCase();
    if (!_searchVisible || query.isEmpty) return _todos;
    return _todos.where((t) {
      final cat = _categoryForTodo(t);
      return t.title.toLowerCase().contains(query) ||
          (cat?.name.toLowerCase().contains(query) ?? false);
    }).toList();
  }

  void _toggleSearch() {
    setState(() {
      _searchVisible = !_searchVisible;
      if (!_searchVisible) _searchController.clear();
    });
    if (_searchVisible) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _searchFocusNode.requestFocus();
      });
    } else {
      _screenFocusNode.requestFocus();
    }
  }

  void _toggleGroupCollapsed(String key) {
    setState(() {
      if (_collapsedGroups.contains(key)) {
        _collapsedGroups.remove(key);
      } else {
        _collapsedGroups.add(key);
      }
    });
  }

  /// "comprar leite" goes to the shopping list as "Leite", not to the
  /// todos.
  static final _buyPattern = RegExp(
    r'^comprar\s+(.+)$',
    caseSensitive: false,
    dotAll: true,
  );

  Future<void> _addTodo() async {
    final title = _textController.text.trim();
    if (title.isEmpty) return;
    _textController.clear();
    final buy = _buyPattern.firstMatch(title)?.group(1)?.trim();
    if (buy != null && buy.isNotEmpty) {
      final item = buy[0].toUpperCase() + buy.substring(1);
      await ListsRepository.instance.addShoppingItem(item);
      if (!mounted) return;
      showToast('"$item" adicionado à lista de compras');
      return;
    }
    await _repo.addTodo(title);
  }

  Future<void> _toggleTodo(Todo todo) async {
    await _repo.toggleTodo(todo.id, !todo.isCompleted);
  }

  /// Holding a todo: adds or removes its "@today" pin.
  Future<void> _togglePin(Todo todo) async {
    final pin = !todo.isToday;
    HapticFeedback.mediumImpact();
    await _repo.setToday(todo.id, pin);
    showToast(pin ? 'Fixado no topo por hoje' : 'Não está mais fixado');
  }

  /// In-place edits from the card itself (e.g. ticking a checklist item on
  /// a "levar" card) — the repo change listener reloads the list.
  Future<void> _updateTitle(Todo todo, String title) async {
    await _repo.updateTodoTitle(todo.id, title);
  }

  Future<void> _deleteTodo(Todo todo) async {
    // Archive instead of delete: the row is kept in the database. (On a
    // todo someone else tagged us on, this removes our tag instead.)
    await _repo.archiveTodo(todo);
  }

  void _onReorder(int oldIndex, int newIndex) {
    setState(() {
      if (newIndex > oldIndex) newIndex--;
      final shown = _listTodos.toList();
      final item = shown.removeAt(oldIndex);
      shown.insert(newIndex, item);
      // Hidden events keep their own slots; the visible ones are re-dealt
      // around them.
      final shownIds = shown.map((t) => t.id).toSet();
      var next = 0;
      _todos = [
        for (final t in _todos)
          if (shownIds.contains(t.id)) shown[next++] else t,
      ];
    });
    _repo.reorderTodos(_todos.map((t) => t.id).toList());
  }

  void _startAdding() {
    setState(() => _isAdding = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _focusNode.requestFocus();
    });
  }

  void _saveAndStopAdding() {
    final title = _textController.text.trim();
    if (title.isNotEmpty) _addTodo();
    _textController.clear();
    setState(() => _isAdding = false);
    _screenFocusNode.requestFocus();
  }

  // --- Categorize overlay ---

  void _startCategorize(Todo todo) {
    if (_categories.isEmpty) return;
    setState(() => _categorizingTodo = todo);
  }

  void _onCategorizeDragUpdate(Offset globalPos) {
    _overlayKey.currentState?.updateDrag(globalPos);
  }

  void _onCategorizeDragEnd(Offset globalPos) {
    _overlayKey.currentState?.endDrag(globalPos);
  }

  void _assignCategory(CategoryBase? category) {
    final todo = _categorizingTodo;
    if (todo == null) return;
    _repo.updateTodoCategory(todo.id, category?.id);
    _dismissCategorize();
  }

  void _dismissCategorize() {
    setState(() => _categorizingTodo = null);
  }

  /// Dropped on the overlay title instead of a category: moves the todo
  /// to the front of the list (and persists the new order) rather than
  /// categorizing it.
  void _moveCategorizingTodoToTop() {
    final todo = _categorizingTodo;
    if (todo == null) return;
    setState(() {
      _todos.removeWhere((t) => t.id == todo.id);
      _todos.insert(0, todo);
      _categorizingTodo = null;
    });
    _repo.reorderTodos(_todos.map((t) => t.id).toList());
  }

  /// Dropped on the strip at the bottom of the overlay: sends the todo to
  /// the end of the list (and persists the new order).
  void _moveCategorizingTodoToBottom() {
    final todo = _categorizingTodo;
    if (todo == null) return;
    setState(() {
      _todos.removeWhere((t) => t.id == todo.id);
      _todos.add(todo);
      _categorizingTodo = null;
    });
    _repo.reorderTodos(_todos.map((t) => t.id).toList());
  }

  Future<void> _editTodo(Todo todo) async {
    // A pin for today shows up as "@today" in the editor; deleting it
    // there unpins (see TodoRepository.editTodo).
    final initial =
        todo.isToday ? TodoTags.withToday(todo.title) : todo.title;
    final newTitle = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) =>
            _EditTodoScreen(
              initialTitle: initial,
              contacts: _contacts,
              todoId: todo.id,
            ),
      ),
    );
    _screenFocusNode.requestFocus();
    final title = newTitle?.trim();
    if (title == null || title.isEmpty || title == initial) return;
    // The repo change listener reloads the list.
    await _repo.editTodo(todo, title);
  }

  Future<void> _recordVoiceNote() async {
    final saved = await VoiceRecorderSheet.show(context);
    _screenFocusNode.requestFocus();
    if (saved != true || !mounted) return;
    showToast('Nota de voz salva - será transcrita no PC', actionLabel: 'Ver', onAction: _openVoiceNotes);
  }

  void _openVoiceNotes() async {
    _collapseErrands();
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const VoiceNotesScreen()),
    );
    _screenFocusNode.requestFocus();
  }

  void _openClipboard() async {
    _collapseErrands();
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const ClipboardScreen()),
    );
    _screenFocusNode.requestFocus();
  }

  void _openEditCategories() async {
    _collapseErrands();
    await Navigator.push(
      context,
      MaterialPageRoute(
          builder: (_) =>
              EditCategoriesScreen(store: TodoCategoryStore())),
    );
    _loadAll();
    _screenFocusNode.requestFocus();
  }

  /// Pills under a card: the "@today" pin, and who it's shared with: the
  /// tagged people on our own todos, or who tagged us on theirs. Null when
  /// there's nothing to show.
  Widget? _badgesForTodo(Todo todo) {
    final mine = todo.userId == SupabaseService.currentUser?.id;
    final badges = <Widget>[
      if (todo.isToday) const _TodoBadge(icon: Icons.today, label: 'Hoje'),
      if (mine)
        for (final c in TodoTags.taggedContacts(todo.title, _contacts))
          _TodoBadge(
            icon: Icons.person_outline,
            label: c.nickname,
            faded: !c.hasAccount,
          )
      else
        _TodoBadge(
          icon: Icons.people_outline,
          label: switch (_contacts
              .where((c) => c.contactUserId == todo.userId)
              .firstOrNull) {
            final c? => 'de ${c.nickname}',
            null => 'Compartilhada',
          },
        ),
    ];
    if (badges.isEmpty) return null;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Wrap(spacing: 6, runSpacing: 6, children: badges),
    );
  }

  TodoCategory? _categoryForTodo(Todo todo) {
    if (todo.categoryId == null) return null;
    try {
      return _categories.firstWhere((c) => c.id == todo.categoryId);
    } catch (_) {
      return null;
    }
  }

  // --- Build ---

  @override
  Widget build(BuildContext context) {
    if (_showHome && _isAuthenticated) {
      return HomeItemsScreen(
        onShowTodos: () => setState(() => _showHome = false),
        onOpenVoiceNotes: _openVoiceNotes,
      );
    }
    return Scaffold(
      backgroundColor: AppTheme.creamBackground,
      body: Focus(
        focusNode: _screenFocusNode,
        autofocus: true,
        onKeyEvent: _handleScreenKeyEvent,
        child: SafeArea(
          child: Stack(
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildHeader(),
                  if (_isAuthenticated && _searchVisible)
                    _buildSearchBar(),
                  if (_isAuthenticated && !_isAdding && !_nagsInList)
                    _buildNags(),
                  Expanded(child: _buildContent()),
                ],
              ),
              if (_categorizingTodo != null) _buildCategorizeOverlay(),
            ],
          ),
        ),
      ),
      floatingActionButton:
          _isAuthenticated && !_isAdding && _categorizingTodo == null
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FloatingActionButton.small(
                      heroTag: 'todo_clipboard_fab',
                      tooltip: 'Área de transferência compartilhada',
                      onPressed: _openClipboard,
                      child: const Icon(Icons.content_paste_go),
                    ),
                    const SizedBox(height: 12),
                    // Recordings are files on disk; no web support.
                    if (!kIsWeb) ...[
                      FloatingActionButton.small(
                        heroTag: 'todo_voice_fab',
                        tooltip: 'Gravar nota de voz',
                        onPressed: _recordVoiceNote,
                        child: const Icon(Icons.mic),
                      ),
                      const SizedBox(height: 12),
                    ],
                    FloatingActionButton(
                      // Unique tag: the other tabs' FABs coexist in the
                      // IndexedStack and default hero tags would clash.
                      heroTag: 'todo_fab',
                      onPressed: _startAdding,
                      child: const Icon(Icons.add),
                    ),
                  ],
                )
              : null,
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
                Text('Afazeres', style: AppTheme.headingLarge),
                const SizedBox(height: 4),
                Text(
                  _surpriseDescription,
                  style: AppTheme.bodyText
                      .copyWith(color: AppTheme.mediumBrown),
                ),
              ],
            ),
          ),
          if (_isAuthenticated) ...[
            IconButton(
              tooltip: 'Coisas da casa',
              icon: Icon(Icons.home_outlined, color: AppTheme.darkBrown),
              onPressed: () => setState(() {
                _isAdding = false;
                _categorizingTodo = null;
                _openErrands.clear();
                _showHome = true;
              }),
            ),
            IconButton(
              tooltip: 'Buscar',
              icon: Icon(
                Icons.search,
                color: _searchVisible
                    ? AppTheme.primaryOrange
                    : AppTheme.darkBrown,
              ),
              onPressed: _toggleSearch,
            ),
            if (!kIsWeb)
              ValueListenableBuilder<int>(
                valueListenable: VoiceNoteRepository.instance.pendingCount,
                builder: (_, pending, _) => IconButton(
                  tooltip: 'Notas de voz',
                  icon: Badge(
                    isLabelVisible: pending > 0,
                    label: Text('$pending'),
                    child: Icon(Icons.graphic_eq,
                        color: AppTheme.darkBrown),
                  ),
                  onPressed: _openVoiceNotes,
                ),
              ),
            const SyncIndicator(),
            const SizedBox(width: 4),
          ],
          if (_isAuthenticated)
            PopupMenuButton<String>(
              icon:
                  Icon(Icons.more_vert, color: AppTheme.darkBrown),
              shape: RoundedRectangleBorder(
                borderRadius:
                    BorderRadius.circular(AppTheme.radiusSmall),
              ),
              color: AppTheme.white,
              onSelected: (value) {
                if (value == 'group') _toggleGroupByCategory();
                if (value == 'group_order') _openGroupOrderSheet();
                if (value == 'events') _toggleEventsHidden();
                if (value == 'categories') _openEditCategories();
                if (value == 'calendar') _toggleCalendarView();
                if (value == 'stats') _openStats();
                if (value == 'tips') _openTips();
                if (value == 'widget') TodoWidgetSheet.show(context);
              },
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'calendar',
                  child: Row(
                    children: [
                      Icon(
                        _calendarView
                            ? Icons.view_list_outlined
                            : Icons.calendar_month_outlined,
                        color: AppTheme.primaryOrange,
                        size: 20,
                      ),
                      const SizedBox(width: 12),
                      Text(_calendarView ? 'Ver lista' : 'Ver calendário'),
                    ],
                  ),
                ),
                const PopupMenuItem(
                  value: 'stats',
                  child: Row(
                    children: [
                      Icon(Icons.bar_chart_rounded,
                          color: AppTheme.primaryOrange, size: 20),
                      SizedBox(width: 12),
                      Text('Estatísticas'),
                    ],
                  ),
                ),
                const PopupMenuDivider(),
                PopupMenuItem(
                  value: 'group',
                  child: Row(
                    children: [
                      Icon(
                        _groupByCategory
                            ? Icons.layers_clear_outlined
                            : Icons.layers_outlined,
                        color: AppTheme.primaryOrange,
                        size: 20,
                      ),
                      const SizedBox(width: 12),
                      Text(_groupByCategory
                          ? 'Desagrupar'
                          : 'Agrupar por categoria'),
                    ],
                  ),
                ),
                if (_groupByCategory)
                  const PopupMenuItem(
                    value: 'group_order',
                    child: Row(
                      children: [
                        Icon(Icons.swap_vert,
                            color: AppTheme.primaryOrange,
                            size: 20),
                        SizedBox(width: 12),
                        Text('Ordenar grupos'),
                      ],
                    ),
                  ),
                PopupMenuItem(
                  value: 'events',
                  child: Row(
                    children: [
                      Icon(
                        _eventsHidden
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        color: AppTheme.primaryOrange,
                        size: 20,
                      ),
                      const SizedBox(width: 12),
                      Text(_eventsHidden
                          ? 'Mostrar eventos'
                          : 'Ocultar eventos'),
                    ],
                  ),
                ),
                const PopupMenuItem(
                  value: 'categories',
                  child: Row(
                    children: [
                      Icon(Icons.category_outlined,
                          color: AppTheme.primaryOrange, size: 20),
                      SizedBox(width: 12),
                      Text('Editar Categorias'),
                    ],
                  ),
                ),
                const PopupMenuDivider(),
                if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS)
                  const PopupMenuItem(
                    value: 'widget',
                    child: Row(
                      children: [
                        Icon(Icons.widgets_outlined,
                            color: AppTheme.primaryOrange, size: 20),
                        SizedBox(width: 12),
                        Text('Widget'),
                      ],
                    ),
                  ),
                const PopupMenuItem(
                  value: 'tips',
                  child: Row(
                    children: [
                      Icon(Icons.help_outline_rounded,
                          color: AppTheme.primaryOrange, size: 20),
                      SizedBox(width: 12),
                      Text('Como usar'),
                    ],
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildContent() {
    if (!_isAuthenticated) return _buildSignInPrompt();
    if (_isLoading) {
      return const Center(
        child:
            CircularProgressIndicator(color: AppTheme.primaryOrange),
      );
    }
    if (_isAdding) return _buildAddingView();
    if (_calendarView &&
        !(_searchVisible && _searchController.text.trim().isNotEmpty)) {
      return TodoCalendarView(
        todos: _todos,
        categories: _categories,
        onEdit: _editTodo,
      );
    }
    if (_todos.isEmpty) return _buildEmptyState();
    if (_searchVisible && _searchController.text.trim().isNotEmpty) {
      return _buildSearchResults();
    }
    if (_groupByCategory) return _buildGroupedList();
    return _buildTodoList();
  }

  Widget _buildSearchResults() {
    final visible = _visibleTodos;
    if (visible.isEmpty) return _buildNoSearchResults();
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      children: [
        _buildListHeader(withEvents: false),
        for (final todo in visible) _buildGroupedItem(todo),
      ],
    );
  }

  Widget _buildNoSearchResults() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.search_off,
              size: 64,
              color: AppTheme.primaryOrange.withValues(alpha: 0.3)),
          const SizedBox(height: 16),
          Text('Nenhuma tarefa encontrada',
              style: AppTheme.sectionTitle),
          const SizedBox(height: 8),
          Text('Tente outro termo de busca',
              style: AppTheme.caption),
        ],
      ),
    );
  }

  Widget _buildSearchBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
      child: Container(
        decoration: BoxDecoration(
          color: AppTheme.white,
          borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
          boxShadow: AppTheme.softShadow,
        ),
        child: TextField(
          controller: _searchController,
          focusNode: _searchFocusNode,
          autofocus: true,
          style: AppTheme.bodyText,
          decoration: InputDecoration(
            hintText: 'Buscar por tarefa ou categoria',
            hintStyle: TextStyle(
                color: AppTheme.mediumBrown.withValues(alpha: 0.5)),
            prefixIcon: Icon(Icons.search,
                color: AppTheme.mediumBrown),
            suffixIcon: _searchController.text.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Limpar',
                    icon: Icon(Icons.close,
                        color: AppTheme.mediumBrown),
                    onPressed: () =>
                        setState(_searchController.clear),
                  ),
            border: InputBorder.none,
            contentPadding: const EdgeInsets.symmetric(
                horizontal: 16, vertical: 14),
          ),
          onChanged: (_) => setState(() {}),
        ),
      ),
    );
  }

  Widget _buildSignInPrompt() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color:
                    AppTheme.primaryOrange.withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.lock_outline,
                  size: 48, color: AppTheme.primaryOrange),
            ),
            const SizedBox(height: 24),
            Text('Faça login para ver seus afazeres',
                style: AppTheme.headingMedium,
                textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Text(
              'Vá para a aba Perfil para fazer login ou criar uma conta',
              style: AppTheme.bodyText
                  .copyWith(color: AppTheme.mediumBrown),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.task_alt,
              size: 64,
              color:
                  AppTheme.primaryOrange.withValues(alpha: 0.3)),
          const SizedBox(height: 16),
          Text('All clear!', style: AppTheme.sectionTitle),
          const SizedBox(height: 8),
          Text('Tap + to add a new task',
              style: AppTheme.caption),
        ],
      ),
    );
  }

  Widget _buildAddingView() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Container(
            decoration: BoxDecoration(
              color: AppTheme.white,
              borderRadius:
                  BorderRadius.circular(AppTheme.radiusMedium),
              boxShadow: AppTheme.softShadow,
            ),
            child: TextField(
              controller: _textController,
              focusNode: _focusNode,
              textCapitalization: TextCapitalization.sentences,
              inputFormatters: [_CapitalizeStartFormatter()],
              decoration: InputDecoration(
                hintText: 'O que precisa fazer?',
                hintStyle: TextStyle(
                    color: AppTheme.mediumBrown
                        .withValues(alpha: 0.5)),
                prefixIcon: const Icon(Icons.add_task,
                    color: AppTheme.primaryOrange),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(
                      AppTheme.radiusMedium),
                  borderSide: BorderSide.none,
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(
                      AppTheme.radiusMedium),
                  borderSide: const BorderSide(
                      color: AppTheme.primaryOrange, width: 2),
                ),
                contentPadding: const EdgeInsets.symmetric(
                    horizontal: 16, vertical: 16),
              ),
              onSubmitted: (_) => _saveAndStopAdding(),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
          child: MentionSuggestions(
              controller: _textController, contacts: _contacts),
        ),
        Expanded(
          child: GestureDetector(
            onTap: _saveAndStopAdding,
            behavior: HitTestBehavior.opaque,
            child: const SizedBox.expand(),
          ),
        ),
      ],
    );
  }

  Widget _buildTodoList() {
    final listTodos = _listTodos;
    return ReorderableListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      buildDefaultDragHandles: false,
      proxyDecorator: (child, index, animation) {
        return AnimatedBuilder(
          animation: animation,
          builder: (_, child) => Material(
            color: Colors.transparent,
            elevation: 6,
            borderRadius:
                BorderRadius.circular(AppTheme.radiusMedium),
            child: child,
          ),
          child: child,
        );
      },
      onReorder: _onReorder,
      header: _buildListHeader(),
      itemCount: listTodos.length,
      itemBuilder: (context, index) {
        final todo = listTodos[index];
        final cat = _categoryForTodo(todo);
        return _SwipeableTodoItem(
          key: ValueKey(todo.id),
          todo: todo,
          index: index,
          category: cat,
          accentColor: cat?.color,
          hasCategories: _categories.isNotEmpty,
          footer: _badgesForTodo(todo),
          onToggle: () => _toggleTodo(todo),
          onEdit: () => _editTodo(todo),
          onTogglePin: () => _togglePin(todo),
          onTitleChanged: (title) => _updateTitle(todo, title),
          onDelete: () => _deleteTodo(todo),
          onCategorizeStart: () => _startCategorize(todo),
          onCategorizeDragUpdate: _onCategorizeDragUpdate,
          onCategorizeDragEnd: _onCategorizeDragEnd,
        );
      },
    );
  }

  // --- Grouped view (visual only; stored order is untouched) ---

  Widget _buildGroupedList() {
    final byCategory = <String, List<Todo>>{};
    final uncategorized = <Todo>[];
    for (final todo in _listTodos) {
      if (todo.categoryId != null &&
          _categories.any((c) => c.id == todo.categoryId)) {
        byCategory.putIfAbsent(todo.categoryId!, () => []).add(todo);
      } else {
        uncategorized.add(todo);
      }
    }

    final children = <Widget>[];
    for (final key in _effectiveGroupOrder()) {
      if (key == _uncategorizedKey) {
        if (uncategorized.isNotEmpty) {
          children.add(_buildCategoryGroup(null, uncategorized));
        }
      } else if (byCategory.containsKey(key)) {
        children.add(_buildCategoryGroup(
          _categories.firstWhere((c) => c.id == key),
          byCategory[key]!,
        ));
      }
    }

    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      children: [_buildListHeader(), ...children],
    );
  }

  /// [cat] is null for the "Sem categoria" group.
  Widget _buildCategoryGroup(TodoCategory? cat, List<Todo> items) {
    final key = cat?.id ?? _uncategorizedKey;
    final color = cat?.color ?? AppTheme.mediumBrown;
    final collapsed = _collapsedGroups.contains(key);

    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
        decoration: BoxDecoration(
          color: color.withValues(alpha: cat == null ? 0.05 : 0.08),
          borderRadius:
              BorderRadius.circular(AppTheme.radiusLarge),
          border: Border.all(
              color:
                  color.withValues(alpha: cat == null ? 0.2 : 0.35)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _toggleGroupCollapsed(key),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 2, 12),
                child: Row(
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: cat?.color ??
                            AppTheme.mediumBrown
                                .withValues(alpha: 0.4),
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        cat?.name ?? 'Sem categoria',
                        style: AppTheme.caption.copyWith(
                            fontSize: 13,
                            color: AppTheme.darkBrown),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (collapsed) ...[
                      Text('${items.length}',
                          style: AppTheme.caption),
                      const SizedBox(width: 4),
                    ],
                    AnimatedRotation(
                      turns: collapsed ? -0.25 : 0,
                      duration: const Duration(milliseconds: 200),
                      child: Icon(
                        Icons.expand_more,
                        size: 20,
                        color: AppTheme.mediumBrown
                            .withValues(alpha: 0.6),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeInOut,
              alignment: Alignment.topCenter,
              child: collapsed
                  ? const SizedBox(width: double.infinity)
                  : Column(
                      children: [
                        // The tinted card already shows the category,
                        // so items skip their color stripe here.
                        for (final todo in items)
                          _buildGroupedItem(todo, inGroup: true),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  void _openGroupOrderSheet() {
    final order = _effectiveGroupOrder();

    String nameFor(String key) => key == _uncategorizedKey
        ? 'Sem categoria'
        : _categories.firstWhere((c) => c.id == key).name;
    Color colorFor(String key) => key == _uncategorizedKey
        ? AppTheme.mediumBrown.withValues(alpha: 0.4)
        : _categories.firstWhere((c) => c.id == key).color;

    showModalBottomSheet(
      context: context,
      backgroundColor: AppTheme.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
            top: Radius.circular(AppTheme.radiusLarge)),
      ),
      builder: (_) => StatefulBuilder(
        builder: (context, setSheetState) {
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 20, 8, 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Ordem dos grupos',
                      style: AppTheme.sectionTitle),
                  const SizedBox(height: 4),
                  Text('Arraste para reordenar',
                      style: AppTheme.caption),
                  const SizedBox(height: 8),
                  Flexible(
                    child: ReorderableListView(
                      shrinkWrap: true,
                      buildDefaultDragHandles: false,
                      onReorder: (oldIndex, newIndex) {
                        if (newIndex > oldIndex) newIndex--;
                        final item = order.removeAt(oldIndex);
                        order.insert(newIndex, item);
                        setSheetState(() {});
                        // Rebuilds the list behind the sheet too.
                        setState(
                            () => _groupOrder = List.of(order));
                        _saveGroupOrder();
                      },
                      children: [
                        for (int i = 0; i < order.length; i++)
                          ListTile(
                            key: ValueKey(order[i]),
                            dense: true,
                            leading: Container(
                              width: 14,
                              height: 14,
                              decoration: BoxDecoration(
                                color: colorFor(order[i]),
                                shape: BoxShape.circle,
                              ),
                            ),
                            title: Text(
                              nameFor(order[i]),
                              style: TextStyle(
                                color: AppTheme.darkBrown,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            trailing: ReorderableDragStartListener(
                              index: i,
                              child: Icon(
                                Icons.drag_indicator,
                                color: AppTheme.mediumBrown
                                    .withValues(alpha: 0.3),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildGroupedItem(Todo todo, {bool inGroup = false}) {
    return _SwipeableTodoItem(
      key: ValueKey(todo.id),
      todo: todo,
      index: 0,
      category: inGroup ? null : _categoryForTodo(todo),
      accentColor: _categoryForTodo(todo)?.color,
      hasCategories: _categories.isNotEmpty,
      footer: _badgesForTodo(todo),
      canReorder: false,
      onToggle: () => _toggleTodo(todo),
      onEdit: () => _editTodo(todo),
      onTogglePin: () => _togglePin(todo),
      onTitleChanged: (title) => _updateTitle(todo, title),
      onDelete: () => _deleteTodo(todo),
      onCategorizeStart: () => _startCategorize(todo),
      onCategorizeDragUpdate: _onCategorizeDragUpdate,
      onCategorizeDragEnd: _onCategorizeDragEnd,
    );
  }

  // --- Categorize overlay ---

  Widget _buildCategorizeOverlay() {
    return CategorizeOverlay(
      key: _overlayKey,
      categories: _categories,
      itemLabel: _categorizingTodo == null
          ? ''
          : TodoCard.parse(_categorizingTodo!.title).summary,
      onAssign: _assignCategory,
      onDismiss: _dismissCategorize,
      onMoveToTop: _moveCategorizingTodoToTop,
      onMoveToBottom: _moveCategorizingTodoToBottom,
    );
  }
}

// ---------------------------------------------------------------------------
// Swipeable todo item with drag handle, left-delete, right-categorize
// ---------------------------------------------------------------------------

class _SwipeableTodoItem extends StatelessWidget {
  final Todo todo;
  final int index;
  final TodoCategory? category;
  final bool hasCategories;

  /// Shown under the content (see _badgesForTodo).
  final Widget? footer;
  final VoidCallback onToggle;
  final VoidCallback onEdit;
  final VoidCallback onTogglePin;
  final ValueChanged<String> onTitleChanged;
  final VoidCallback onDelete;
  final VoidCallback onCategorizeStart;
  final ValueChanged<Offset> onCategorizeDragUpdate;
  final ValueChanged<Offset> onCategorizeDragEnd;
  final bool canReorder;

  /// The todo's category color, even when [category] is left out (inside
  /// a category group): urgency decorations take it instead of their
  /// default amber/orange/red.
  final Color? accentColor;

  const _SwipeableTodoItem({
    super.key,
    required this.todo,
    required this.index,
    required this.category,
    required this.hasCategories,
    this.footer,
    required this.onToggle,
    required this.onEdit,
    required this.onTogglePin,
    required this.onTitleChanged,
    required this.onDelete,
    required this.onCategorizeStart,
    required this.onCategorizeDragUpdate,
    required this.onCategorizeDragEnd,
    this.canReorder = true,
    this.accentColor,
  });

  @override
  Widget build(BuildContext context) {
    return SwipeActionCard(
      canCategorize: hasCategories,
      onDelete: onDelete,
      onCategorizeStart: onCategorizeStart,
      onCategorizeDragUpdate: onCategorizeDragUpdate,
      onCategorizeDragEnd: onCategorizeDragEnd,
      child: _buildCard(context),
    );
  }

  Widget _buildCard(BuildContext context) {
    final cat = category;
    final card = TodoCard.parse(todo.title);
    final urgency = todo.isCompleted ? 0 : card.urgency;

    final cardWidget = ClipRRect(
      borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
      child: Container(
        decoration: BoxDecoration(
          color: urgency == 0
              ? AppTheme.white
              : Color.lerp(
                  AppTheme.white,
                  _urgencyPalette(urgency, accentColor)[0],
                  0.05 + 0.03 * urgency),
          borderRadius:
              BorderRadius.circular(AppTheme.radiusMedium),
          boxShadow: AppTheme.softShadow,
        ),
        child: IntrinsicHeight(
          child: Row(
            children: [
              if (cat != null)
                Container(width: 4, color: cat.color),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 12, vertical: 12),
                  // Stack rather than a plain Row so the drag handle
                  // (a Positioned with top/bottom pinned) can stretch to
                  // match whatever height the checkbox+title row ends up
                  // needing, without that height being decided in a
                  // circular way (Positioned children are ignored for
                  // intrinsic-size purposes, unlike a Row child would be).
                  child: Stack(
                    children: [
                      // Top-aligned so the checkbox stays level with the
                      // first line instead of drifting down as the card
                      // grows; the paddings below center it on that line.
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Checkbox
                          GestureDetector(
                            onTap: onToggle,
                            child: Container(
                              margin: EdgeInsets.only(
                                  top: _TodoCardBody.checkboxTopPadding(
                                      card.kind)),
                              width: 28,
                              height: 28,
                              decoration: BoxDecoration(
                                color: todo.isCompleted
                                    ? AppTheme.primaryOrange
                                    : AppTheme.primaryOrange
                                        .withValues(alpha: 0.1),
                                borderRadius:
                                    BorderRadius.circular(8),
                                border: todo.isCompleted
                                    ? null
                                    : Border.all(
                                        color: AppTheme.borderOrange,
                                        width: 2),
                              ),
                              child: todo.isCompleted
                                  ? const Icon(Icons.check,
                                      size: 18, color: Colors.white)
                                  : null,
                            ),
                          ),
                          const SizedBox(width: 12),
                          // Content (tap to edit). Markdown for plain
                          // todos, a richer layout for the other kinds —
                          // see [_TodoCardBody]. Right padding reserves
                          // room for the drag handle overlaid on top.
                          Expanded(
                            child: Padding(
                              padding: EdgeInsets.only(
                                  top: _TodoCardBody.contentTopPadding(
                                      card.kind),
                                  right: canReorder ? 30 : 0),
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: onEdit,
                                onLongPress: onTogglePin,
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: [
                                    _TodoCardBody(
                                      card: card,
                                      completed: todo.isCompleted,
                                      onChanged: onTitleChanged,
                                      collapsible: true,
                                    ),
                                    ?footer,
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      // Drag handle (manual order only applies to the
                      // ungrouped list). Invisible by design — it still
                      // grabs drags, it just doesn't draw dots over the
                      // title — and pinned top-to-bottom so a multi-line
                      // task can be grabbed from any line, not just the
                      // vertical center.
                      if (canReorder)
                        Positioned(
                          top: 0,
                          bottom: 0,
                          right: 0,
                          child: ReorderableDragStartListener(
                            index: index,
                            child: SizedBox(
                              width: 30,
                              child: Center(
                                child: Icon(
                                  Icons.drag_indicator,
                                  color: Colors.transparent,
                                  size: 22,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return urgency == 0
        ? cardWidget
        : _UrgencyFrame(
            level: urgency, accent: accentColor, child: cardWidget);
  }
}

// ---------------------------------------------------------------------------
// Errand cards + events card
// ---------------------------------------------------------------------------

/// Todos starting with certain words ("achar ...", "levar ...", "mandar
/// mensagem ...") leave the regular list and are gathered into one card
/// per kind on top of it, collapsed to an icon until tapped.
enum _ErrandKind {
  find(
    'Para achar',
    'Achar',
    'ver se tem pilha AA',
    ['achar', 'ver se tem', 'apressar'],
    Icons.travel_explore_rounded,
    [Color(0xFF00897B), Color(0xFF26A69A)],
  ),
  take(
    'Para levar',
    'Levar',
    'levar o guarda-chuva',
    ['levar'],
    Icons.backpack_rounded,
    [Color(0xFF1E88E5), Color(0xFF3949AB)],
  ),
  choose(
    'Para escolher',
    'Escolher',
    'escolher o presente da Ana',
    ['escolher'],
    Icons.fact_check_rounded,
    [Color(0xFF8E24AA), Color(0xFFAB47BC)],
  ),
  message(
    'Mensagens',
    'Mensagens',
    'avisar a Ana do jantar',
    ['mandar mensagem', 'mensagem', 'avisar', 'perguntar', 'explicar'],
    Icons.chat_rounded,
    [Color(0xFF2E7D32), Color(0xFF43A047)],
  ),
  printing(
    'Para imprimir',
    'Imprimir',
    'imprimir o boleto',
    ['imprimir', 'print'],
    Icons.print_rounded,
    [Color(0xFF455A64), Color(0xFF607D8B)],
  ),
  lights(
    'Desligar a luz',
    'Luz',
    'desligar a luz da garagem',
    ['desligar a luz', 'desligar luz'],
    Icons.lightbulb_rounded,
    [Color(0xFFEF6C00), Color(0xFFF9A825)],
  );

  final String title;

  /// Under the collapsed icon.
  final String label;

  /// Shown on the "Como usar" page.
  final String example;
  final List<String> prefixes;
  final IconData icon;
  final List<Color> colors;

  const _ErrandKind(
      this.title, this.label, this.example, this.prefixes, this.icon,
      this.colors);

  /// "achar ...", "Ver se tem ...": the prefix as a whole word, any case.
  static final Map<_ErrandKind, RegExp> _patterns = {
    for (final k in values)
      k: RegExp(
        '^\\s*(?:${k.prefixes.map(RegExp.escape).join('|')})\\b',
        caseSensitive: false,
      ),
  };

  /// Null for anything else. Only plain todos: a "levar" card made with the
  /// editor (front matter) keeps its own layout.
  static _ErrandKind? of(Todo todo) => ofText(todo.title);

  static _ErrandKind? ofText(String title) {
    for (final kind in values) {
      if (_patterns[kind]!.hasMatch(title)) return kind;
    }
    return null;
  }

  /// Verbs that carry meaning the card title doesn't ("avisar" in
  /// "Mensagens"): those todos keep their whole text.
  static const _keepVerb = {'apressar', 'avisar', 'perguntar', 'explicar'};

  /// The title without the verb the card already says ("achar chave" ->
  /// "Chave"), first letter capitalized.
  static String item(Todo todo) => itemText(todo.title);

  static String itemText(String text) {
    final kind = ofText(text);
    final title = text.trim();
    if (kind == null) return title;
    final m = _patterns[kind]!.firstMatch(title)!;
    if (_keepVerb.contains(m.group(0)!.trim().toLowerCase())) return title;
    final rest = title.substring(m.end).replaceFirst(RegExp(r'^[\s:,-]+'), '');
    if (rest.isEmpty) return title;
    return rest[0].toUpperCase() + rest.substring(1);
  }
}

/// One errand group, in the style of the gym/quiz nag cards: title, how
/// many are left and a chevron, with the list below. Tapping the title rolls
/// it back into its icon (see UnrollingIcons); tap an item's circle to tick
/// it off, its text to edit it, hold it to pin it.
class _ErrandsCard extends StatelessWidget {
  final _ErrandKind kind;
  final List<Todo> todos;
  final VoidCallback onClose;
  final ValueChanged<Todo> onToggle;
  final ValueChanged<Todo> onEdit;
  final ValueChanged<Todo> onTogglePin;

  const _ErrandsCard({
    required this.kind,
    required this.todos,
    required this.onClose,
    required this.onToggle,
    required this.onEdit,
    required this.onTogglePin,
  });

  @override
  Widget build(BuildContext context) {
    final pending = todos.where((t) => !t.isCompleted).length;
    // Still to do first; ticked ones stay until archived.
    final sorted = [
      ...todos.where((t) => !t.isCompleted),
      ...todos.where((t) => t.isCompleted),
    ];
    final radius = BorderRadius.circular(UnrollingIcons.cardRadius);
    return Padding(
      padding: const EdgeInsets.only(bottom: UnrollingIcons.cardGap),
      child: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(colors: kind.colors),
          borderRadius: radius,
          boxShadow: [
            BoxShadow(
              color: kind.colors.first.withValues(alpha: 0.3),
              blurRadius: 12,
              offset: const Offset(0, 5),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: radius,
                onTap: onClose,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                  child: Row(
                    children: [
                      Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.18),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(kind.icon, color: Colors.white, size: 20),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          kind.title,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          pending == 0 ? 'Tudo feito' : '$pending',
                          style: TextStyle(
                            color: kind.colors.first,
                            fontWeight: FontWeight.w800,
                            fontSize: 13,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      const Icon(Icons.expand_less_rounded,
                          color: Colors.white),
                    ],
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 0, 14, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [for (final t in sorted) _row(t)],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(Todo todo) {
    final done = todo.isCompleted;
    return Row(
      children: [
        InkResponse(
          onTap: () => onToggle(todo),
          radius: 22,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Icon(
              done
                  ? Icons.check_circle_rounded
                  : Icons.radio_button_unchecked_rounded,
              color: Colors.white.withValues(alpha: done ? 0.7 : 1),
              size: 22,
            ),
          ),
        ),
        Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => onEdit(todo),
            onLongPress: () => onTogglePin(todo),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                _ErrandKind.item(todo),
                style: TextStyle(
                  color: Colors.white.withValues(alpha: done ? 0.6 : 1),
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  decoration: done ? TextDecoration.lineThrough : null,
                  decorationColor: Colors.white70,
                ),
              ),
            ),
          ),
        ),
        if (todo.isToday)
          const Icon(Icons.push_pin_rounded, color: Colors.white, size: 16),
      ],
    );
  }
}

/// The events' title bar. Closed, it previews the [_previewCount] main ones,
/// one line each; tapping anywhere opens or closes it.
class _EventsCard extends StatelessWidget {
  final List<Todo> events;
  final bool expanded;
  final VoidCallback onToggleExpanded;
  final Color? Function(Todo todo)? categoryColor;

  const _EventsCard({
    required this.events,
    required this.expanded,
    required this.onToggleExpanded,
    this.categoryColor,
  });

  static const int _previewCount = 2;

  /// The next events: pending ones from today on, soonest first (undated
  /// after those), the more urgent first within a day. Done and past ones
  /// only fill in when there is nothing better.
  List<Todo> get _mainEvents {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final entries = [
      for (final (i, todo) in events.indexed)
        (index: i, todo: todo, card: TodoCard.parse(todo.title)),
    ];
    DateTime? day(TodoCard c) => c.date == null
        ? null
        : DateTime(c.date!.year, c.date!.month, c.date!.day);
    int rank(Todo t, TodoCard c) {
      if (t.isCompleted) return 3;
      final d = day(c);
      if (d == null) return 1;
      return d.isBefore(today) ? 2 : 0;
    }

    int minutes(TodoCard c) =>
        c.start == null ? -1 : c.start!.hour * 60 + c.start!.minute;

    entries.sort((a, b) {
      final ra = rank(a.todo, a.card);
      var c = ra.compareTo(rank(b.todo, b.card));
      if (c != 0) return c;
      final da = day(a.card), db = day(b.card);
      if (da != null && db != null) {
        // Past events: the most recent first.
        c = ra == 2 ? db.compareTo(da) : da.compareTo(db);
        if (c != 0) return c;
      }
      c = b.card.urgency.compareTo(a.card.urgency);
      if (c != 0) return c;
      c = minutes(a.card).compareTo(minutes(b.card));
      return c != 0 ? c : a.index.compareTo(b.index);
    });
    return [for (final e in entries.take(_previewCount)) e.todo];
  }

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(AppTheme.radiusMedium);
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: AppTheme.white,
        borderRadius: radius,
        boxShadow: AppTheme.softShadow,
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: radius,
          onTap: onToggleExpanded,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.event_outlined,
                        size: 16, color: AppTheme.primaryOrange),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text('Eventos (${events.length})',
                          style: AppTheme.caption.copyWith(
                              fontWeight: FontWeight.w700,
                              color: AppTheme.darkBrown)),
                    ),
                    AnimatedRotation(
                      turns: expanded ? 0.5 : 0,
                      duration: const Duration(milliseconds: 200),
                      child: Icon(Icons.expand_more_rounded,
                          size: 20, color: AppTheme.mediumBrown),
                    ),
                  ],
                ),
                if (!expanded) ...[
                  const SizedBox(height: 4),
                  for (final todo in _mainEvents) _row(todo),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _row(Todo todo) {
    final card = TodoCard.parse(todo.title);
    final date = card.date;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = date == null ? null : DateTime(date.year, date.month, date.day);
    final muted = todo.isCompleted || (day != null && day.isBefore(today));
    final urgency = muted ? 0 : card.urgency;
    final dotColor = urgency > 0
        ? _urgencyPalette(urgency, categoryColor?.call(todo))[0]
        : (muted
            ? AppTheme.mediumBrown.withValues(alpha: 0.5)
            : AppTheme.primaryOrange);
    // Today's events skip the date; a repeating event's date is just its
    // current occurrence.
    final when = [
      if (date != null &&
          day != today &&
          (!card.isRepeating || day!.isAfter(today)))
        _eventDateLabel(date),
      if (card.start != null) TodoCard.formatTime(card.start!),
    ].join(' ');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Container(
            width: 7,
            height: 7,
            decoration:
                BoxDecoration(color: dotColor, shape: BoxShape.circle),
          ),
          const SizedBox(width: 8),
          if (when.isNotEmpty) ...[
            Text(when,
                style: AppTheme.caption.copyWith(
                    fontSize: 12,
                    color: muted
                        ? AppTheme.mediumBrown.withValues(alpha: 0.6)
                        : AppTheme.mediumBrown)),
            const SizedBox(width: 6),
          ],
          Expanded(
            child: Text(
              card.eventDisplayTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: muted ? AppTheme.mediumBrown : AppTheme.darkBrown,
                decoration:
                    todo.isCompleted ? TextDecoration.lineThrough : null,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Urgency ("!" at the end of the text): the more, the louder
// ---------------------------------------------------------------------------

// One per urgency level (index = level - 1); the first color is the main
// tone, also used to tint the card.
const _urgencyColors = <List<Color>>[
  [Color(0xFFFFB300), Color(0xFFFFD54F)], // 1: amber
  [Color(0xFFFF7A00), Color(0xFFFFB74D)], // 2: orange
  [Color(0xFFE53935), Color(0xFFFF6F00)], // 3: red
  [Color(0xFFFF2D87), Color(0xFFFFC400)], // 4: candy
];

/// The two tones of urgency [level] (main, secondary). With a category
/// [accent], every level is built from the category's color: lighter
/// for "!", a light sweep for "!!", a darker pulse for "!!!".
List<Color> _urgencyPalette(int level, Color? accent) {
  if (accent == null) return _urgencyColors[level - 1];
  final hsl = HSLColor.fromColor(accent);
  Color shade(double dl) =>
      hsl.withLightness((hsl.lightness + dl).clamp(0.08, 0.92)).toColor();
  return switch (level) {
    1 => [accent, shade(0.18)],
    2 => [accent, shade(0.22)],
    3 => [accent, shade(-0.18)],
    _ => [accent, shade(0.25)],
  };
}

/// Border + glow around an urgent card: calm amber for "!", sliding orange
/// for "!!", pulsing red for "!!!" and a spinning rainbow candy frame with
/// a heartbeat for "!!!!".
class _UrgencyFrame extends StatefulWidget {
  final int level; // 1..4
  final Widget child;

  /// Category color: the frame is drawn in it instead of the defaults.
  final Color? accent;

  const _UrgencyFrame({required this.level, required this.child, this.accent});

  @override
  State<_UrgencyFrame> createState() => _UrgencyFrameState();
}

class _UrgencyFrameState extends State<_UrgencyFrame>
    with SingleTickerProviderStateMixin {
  static const _candy = [
    Color(0xFFFF2D87),
    Color(0xFFFF7A00),
    Color(0xFFFFD600),
    Color(0xFF3DDC84),
    Color(0xFF29B6F6),
    Color(0xFFAB47BC),
    Color(0xFFFF2D87),
  ];

  late final AnimationController _controller =
      AnimationController(vsync: this, duration: _durationFor(widget.level));

  static Duration _durationFor(int level) => Duration(
      milliseconds: switch (level) { 2 => 2400, 3 => 900, _ => 3000 });

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(covariant _UrgencyFrame old) {
    super.didUpdateWidget(old);
    if (old.level != widget.level) {
      _controller.duration = _durationFor(widget.level);
      _sync();
    }
  }

  void _sync() {
    if (widget.level >= 2) {
      _controller.repeat(reverse: widget.level == 3);
    } else {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final level = widget.level;
    final accent = widget.accent;
    final colors = _urgencyPalette(level, accent);
    // "!!!!" with a category: its own color spinning through lighter and
    // darker tones instead of the rainbow.
    final candy = accent == null
        ? _candy
        : [
            accent,
            colors[1],
            accent,
            HSLColor.fromColor(accent)
                .withLightness(
                    (HSLColor.fromColor(accent).lightness - 0.15)
                        .clamp(0.08, 0.92))
                .toColor(),
            accent,
          ];
    final radius = BorderRadius.circular(AppTheme.radiusMedium + 3);
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) {
        final t = _controller.value;
        // 0 -> 1 -> 0 over one cycle, for the looping (non-reversed) levels.
        final tri = t < 0.5 ? t * 2 : 2 - t * 2;
        final Gradient gradient;
        final double glow;
        switch (level) {
          case 4:
            gradient = SweepGradient(
              colors: candy,
              transform: GradientRotation(t * 2 * pi),
            );
            glow = 10 + 8 * tri;
          case 3:
            gradient = LinearGradient(colors: [
              Color.lerp(colors[0], colors[1], t)!,
              Color.lerp(colors[1], colors[0], t)!,
            ]);
            glow = 6 + 14 * t;
          case 2:
            gradient = LinearGradient(
              begin: Alignment(-1 + 2 * t, -1),
              end: Alignment(1 + 2 * t, 1),
              colors: [colors[0], colors[1], colors[0]],
            );
            glow = 6;
          default:
            gradient = LinearGradient(colors: colors);
            glow = 0;
        }
        final glowColor = level == 4 && accent == null
            ? HSVColor.fromAHSV(1, (t * 360) % 360, 0.7, 1).toColor()
            : colors[0];
        final framed = Container(
          padding: EdgeInsets.all(level == 1 ? 2 : 3),
          decoration: BoxDecoration(
            gradient: gradient,
            borderRadius: radius,
            boxShadow: glow == 0
                ? null
                : [
                    BoxShadow(
                      color: glowColor.withValues(alpha: 0.45),
                      blurRadius: glow,
                    ),
                  ],
          ),
          child: child,
        );
        return level == 4
            ? Transform.scale(scale: 1 + 0.012 * tri, child: framed)
            : framed;
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Markdown styling shared by the card preview and the fullscreen editor
// ---------------------------------------------------------------------------

/// Links: orange and underlined (still struck through when done).
TextStyle _linkStyle(TextStyle base) => base.copyWith(
      color: base.decoration == TextDecoration.lineThrough
          ? base.color
          : AppTheme.primaryOrange,
      decoration: TextDecoration.combine(
          [base.decoration ?? TextDecoration.none, TextDecoration.underline]),
      decorationColor: base.decoration == TextDecoration.lineThrough
          ? base.color
          : AppTheme.primaryOrange,
    );

/// Builds on the theme defaults (so paddings/decorations the package
/// expects are never null) and overrides just the bits that need to match
/// [base] — the same style the plain-text title used to render with.
MarkdownStyleSheet _todoMarkdownStyleSheet(
    BuildContext context, TextStyle base) {
  final strikethrough = TextDecoration.combine(
      [base.decoration ?? TextDecoration.none, TextDecoration.lineThrough]);
  return MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
    p: base,
    a: _linkStyle(base),
    listBullet: base,
    blockSpacing: 4,
    listIndent: 20,
    pPadding: EdgeInsets.zero,
    checkbox: base.copyWith(color: AppTheme.primaryOrange),
    strong: base.copyWith(fontWeight: FontWeight.bold),
    em: base.copyWith(fontStyle: FontStyle.italic),
    del: base.copyWith(decoration: strikethrough),
    blockquote: base.copyWith(fontStyle: FontStyle.italic),
    code: base.copyWith(
      fontFamily: 'monospace',
      fontSize: (base.fontSize ?? 16) - 1,
      backgroundColor: AppTheme.lightPeach,
    ),
  );
}

// ---------------------------------------------------------------------------
// Card content per kind (plain todo, "levar", event)
// ---------------------------------------------------------------------------

const _weekdaysPt = ['seg', 'ter', 'qua', 'qui', 'sex', 'sáb', 'dom'];
const _monthsPt = [
  'jan', 'fev', 'mar', 'abr', 'mai', 'jun',
  'jul', 'ago', 'set', 'out', 'nov', 'dez',
];

/// Human label for an event's date, relative when it's close: "Hoje",
/// "Amanhã", otherwise e.g. "sáb, 3 out".
String _eventDateLabel(DateTime date) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(date.year, date.month, date.day);
  final diff = day.difference(today).inDays;
  if (diff == 0) return 'Hoje';
  if (diff == 1) return 'Amanhã';
  if (diff == -1) return 'Ontem';
  final label = '${_weekdaysPt[date.weekday - 1]}, ${date.day} '
      '${_monthsPt[date.month - 1]}';
  return date.year == now.year ? label : '$label ${date.year}';
}

/// What goes inside a todo card next to the checkbox. Shared by the list
/// and the editor's preview so both always look the same.
class _TodoCardBody extends StatelessWidget {
  final TodoCard card;
  final bool completed;

  /// Receives the card's full new text when a checklist item on a "levar"
  /// card is ticked in place. Null makes the checklist read-only.
  final ValueChanged<String>? onChanged;

  /// Clamps a long plain todo to [_collapsedLines] lines with a
  /// "Ler mais" toggle (the list); the editor preview shows it whole.
  final bool collapsible;

  const _TodoCardBody({
    required this.card,
    required this.completed,
    this.onChanged,
    this.collapsible = false,
  });

  static const int _collapsedLines = 3;

  static final _checkItem = RegExp(r'^(\s*)[-*+] \[([ xX])\] ?(.*)$');

  /// Height of the event date badge, the tallest first row of any kind.
  static const double _badgeHeight = 44;

  /// Lines the list's 28px checkbox up with the middle of the first row:
  /// a line of text or the place pills sit inside the checkbox's height,
  /// while the event badge is taller, so the checkbox moves down instead.
  static double checkboxTopPadding(TodoKind kind) =>
      kind == TodoKind.event ? (_badgeHeight - 28) / 2 : 0;

  static double contentTopPadding(TodoKind kind) {
    switch (kind) {
      case TodoKind.todo:
        return 4;
      case TodoKind.move:
        return 2;
      case TodoKind.event:
        return 0;
    }
  }

  /// Body indents: "levar" items line up with the place pill's dot, event
  /// notes with the title next to the date badge.
  static const double _moveBodyIndent = 4;
  static const double _eventBodyIndent = 56;

  TextStyle get _baseStyle => TextStyle(
        fontSize: 16,
        color: completed ? AppTheme.mediumBrown : AppTheme.darkBrown,
        decoration: completed ? TextDecoration.lineThrough : null,
        fontWeight: FontWeight.w500,
      );

  @override
  Widget build(BuildContext context) {
    switch (card.kind) {
      case TodoKind.todo:
        final body = _markdown(
            context, TodoCard.hideFinalDot(card.body), _baseStyle);
        if (!collapsible) return body;
        // Height of N lines in the body's style, at the user's text scale.
        final painter = TextPainter(
          text: TextSpan(
              text: List.filled(_collapsedLines, 'A').join('\n'),
              style: _baseStyle),
          textDirection: TextDirection.ltr,
          textScaler: MediaQuery.textScalerOf(context),
        )..layout();
        final maxHeight = painter.height;
        painter.dispose();
        return _ReadMore(
          // Re-collapse when the text changes, not on every rebuild.
          key: ValueKey(card.body),
          maxHeight: maxHeight,
          child: body,
        );
      case TodoKind.move:
        return _buildMove(context);
      case TodoKind.event:
        return _buildEvent(context);
    }
  }

  Widget _markdown(BuildContext context, String data, TextStyle style) {
    return MarkdownBody(
      data: data,
      selectable: false,
      softLineBreak: true,
      styleSheet: _todoMarkdownStyleSheet(context, style),
      onTapLink: (text, href, _) => Links.showActions(context, href ?? text),
    );
  }

  // --- Move ---

  Widget _buildMove(BuildContext context) {
    final lines = card.body.split('\n');
    var total = 0;
    var done = 0;
    for (final line in lines) {
      final m = _checkItem.firstMatch(line);
      if (m == null) continue;
      total++;
      if (m.group(2) != ' ') done++;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Flexible(child: _PlacePill(name: card.from)),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: 6),
              child: Icon(Icons.arrow_forward,
                  size: 16, color: AppTheme.mediumBrown),
            ),
            Flexible(child: _PlacePill(name: card.to)),
            if (total > 0) ...[
              const SizedBox(width: 8),
              Text('$done/$total', style: AppTheme.caption),
            ],
          ],
        ),
        if (card.body.trim().isNotEmpty) ...[
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.only(left: _moveBodyIndent),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: _buildChecklist(context, lines),
            ),
          ),
        ],
      ],
    );
  }

  /// Checklist lines become tappable rows; everything in between is still
  /// rendered as markdown, in the order it was written.
  List<Widget> _buildChecklist(BuildContext context, List<String> lines) {
    final base = _baseStyle.copyWith(fontSize: 15);
    final children = <Widget>[];
    final pending = <String>[];

    void flush() {
      final text = pending.join('\n').trim();
      if (text.isNotEmpty) children.add(_markdown(context, text, base));
      pending.clear();
    }

    for (var i = 0; i < lines.length; i++) {
      final m = _checkItem.firstMatch(lines[i]);
      if (m == null) {
        pending.add(lines[i]);
        continue;
      }
      flush();
      final checked = m.group(2) != ' ';
      final lineIndex = i;
      children.add(GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onChanged == null
            ? null
            : () => onChanged!(_toggleLine(lineIndex)),
        child: Padding(
          padding: EdgeInsets.only(
              left: m.group(1)!.length * 8.0, top: 3, bottom: 3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                checked ? Icons.check_box : Icons.check_box_outline_blank,
                size: 20,
                color: AppTheme.primaryOrange,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _markdown(
                  context,
                  m.group(3)!,
                  checked
                      ? base.copyWith(
                          color: AppTheme.mediumBrown,
                          decoration: TextDecoration.lineThrough)
                      : base,
                ),
              ),
            ],
          ),
        ),
      ));
    }
    flush();
    return children;
  }

  String _toggleLine(int index) {
    final lines = card.body.split('\n');
    lines[index] = lines[index].replaceFirstMapped(
        RegExp(r'\[([ xX])\]'), (m) => m.group(1) == ' ' ? '[x]' : '[ ]');
    return TodoCard(kind: card.kind, meta: card.meta, body: lines.join('\n'))
        .serialize();
  }

  // --- Event ---

  Widget _buildEvent(BuildContext context) {
    final date = card.date;
    final start = card.start;
    final end = card.end;
    final now = DateTime.now();
    final isPast = date != null &&
        DateTime(date.year, date.month, date.day)
            .isBefore(DateTime(now.year, now.month, now.day));
    final accent = completed || isPast
        ? AppTheme.mediumBrown.withValues(alpha: 0.6)
        : AppTheme.primaryOrange;

    // A repeating event's date is just its current occurrence; only a
    // postponed one is worth showing.
    final when = [
      if (date != null &&
          (!card.isRepeating ||
              DateTime(date.year, date.month, date.day).isAfter(
                  DateTime(now.year, now.month, now.day))))
        _eventDateLabel(date),
      if (card.isDaily) 'Todo dia',
      if (card.isMonthly) 'Todo mês, dia ${card.monthDay}',
      if (start != null)
        end != null
            ? '${TodoCard.formatTime(start)} – ${TodoCard.formatTime(end)}'
            : TodoCard.formatTime(start),
    ].join(' · ');
    // Untitled event: the first line of the content becomes the title and
    // the remaining lines stay as the content.
    var title = TodoCard.hideFinalDot(card.eventTitle);
    var body = TodoCard.hideFinalDot(card.body.trim());
    if (title.isEmpty) {
      final lines = body.split('\n');
      final firstIdx = lines.indexWhere((l) => l.trim().isNotEmpty);
      if (firstIdx == -1) {
        title = 'Evento sem título';
      } else {
        title = TodoCard.hideFinalDot(lines[firstIdx].trim());
        body = lines.sublist(firstIdx + 1).join('\n').trim();
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 44,
              height: _badgeHeight,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
                border: Border.all(color: accent.withValues(alpha: 0.5)),
              ),
              child: date == null
                  ? Icon(Icons.event_outlined, color: accent, size: 22)
                  : Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          _monthsPt[date.month - 1].toUpperCase(),
                          style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: accent),
                        ),
                        Text(
                          '${date.day}',
                          style: TextStyle(
                              fontSize: 18,
                              height: 1.1,
                              fontWeight: FontWeight.w700,
                              color: accent),
                        ),
                      ],
                    ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style:
                        _baseStyle.copyWith(fontWeight: FontWeight.w700),
                  ),
                  if (when.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(when,
                        style: AppTheme.caption.copyWith(fontSize: 13)),
                  ],
                ],
              ),
            ),
          ],
        ),
        if (body.isNotEmpty) ...[
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.only(left: _eventBodyIndent),
            child: _markdown(
              context,
              body,
              _baseStyle.copyWith(fontSize: 14, fontWeight: FontWeight.w400),
            ),
          ),
        ],
      ],
    );
  }
}

/// Small pill under a todo card: "Hoje", a tagged person, who shared it.
class _TodoBadge extends StatelessWidget {
  final IconData icon;
  final String label;

  /// For a tagged contact with no account (the tag isn't shared).
  final bool faded;

  const _TodoBadge({
    required this.icon,
    required this.label,
    this.faded = false,
  });

  @override
  Widget build(BuildContext context) {
    final color = faded ? AppTheme.mediumBrown : AppTheme.primaryOrange;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: faded ? 0.06 : 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: faded ? AppTheme.mediumBrown : AppTheme.darkBrown,
            ),
          ),
        ],
      ),
    );
  }
}

/// A place on a "levar" card, colored from its name like a category.
class _PlacePill extends StatelessWidget {
  final String name;

  const _PlacePill({required this.name});

  @override
  Widget build(BuildContext context) {
    final color = TodoCard.placeColor(name);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              name.isEmpty ? '?' : name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: AppTheme.darkBrown,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Fullscreen editor for a todo (any kind)
// ---------------------------------------------------------------------------

/// Fullscreen editor for a todo. Unlike the single-line quick-add field,
/// Return inserts a newline here instead of submitting. The kind's fields
/// (places, event date/time) sit above the markdown body; converting to
/// another kind only swaps those fields — the body is kept as-is. Pops with
/// the full serialized text (see [TodoCard]), or null when cancelled.
class _EditTodoScreen extends StatefulWidget {
  final String initialTitle;

  /// For "@" autocomplete in the body.
  final List<Contact> contacts;

  /// Passed on to the TIL screen ("TIL" button).
  final String? todoId;

  const _EditTodoScreen({
    required this.initialTitle,
    this.contacts = const [],
    this.todoId,
  });

  @override
  State<_EditTodoScreen> createState() => _EditTodoScreenState();
}

class _EditTodoScreenState extends State<_EditTodoScreen> {
  static TextStyle get _baseStyle => TextStyle(
    fontSize: 16,
    color: AppTheme.darkBrown,
    fontWeight: FontWeight.w500,
    height: 1.4,
  );

  late TodoKind _kind;
  late final TextEditingController _controller;
  // Every kind's fields live for the whole session, so flipping between
  // kinds while editing doesn't lose what was typed; only the current
  // kind's fields are saved.
  late final TextEditingController _fromController;
  late final TextEditingController _toController;
  late final TextEditingController _eventTitleController;
  DateTime? _date;
  TimeOfDay? _start;
  TimeOfDay? _end;
  // Repeats every day ("@daily") or every month until deleted (see
  // TodoDaily).
  bool _daily = false;
  bool _monthly = false;
  // The day a monthly event repeats on; follows the date when it's
  // picked, but not a rollover's date (a 31st rolled into the 1st).
  int? _monthDay;
  bool _showPreview = false;

  @override
  void initState() {
    super.initState();
    final card = TodoCard.parse(widget.initialTitle);
    _kind = card.kind;
    _controller = TextEditingController(text: card.body);
    _fromController = TextEditingController(text: card.from);
    _toController = TextEditingController(text: card.to);
    _eventTitleController = TextEditingController(text: card.eventTitle);
    _date = card.date;
    _start = card.start;
    _end = card.end;
    _daily = card.isDaily;
    _monthly = card.isMonthly;
    _monthDay = card.monthDay;
  }

  @override
  void dispose() {
    _controller.dispose();
    _fromController.dispose();
    _toController.dispose();
    _eventTitleController.dispose();
    super.dispose();
  }

  TodoCard get _card {
    final Map<String, String> meta;
    switch (_kind) {
      case TodoKind.todo:
        meta = const {};
      case TodoKind.move:
        meta = {'from': _fromController.text, 'to': _toController.text};
      case TodoKind.event:
        meta = {
          'title': _eventTitleController.text,
          if (_date != null) 'date': TodoCard.formatDate(_date!),
          if (_start != null) 'start': TodoCard.formatTime(_start!),
          if (_end != null) 'end': TodoCard.formatTime(_end!),
          if (_daily) 'repeat': 'daily',
          if (_monthly) ...{
            'repeat': 'monthly',
            'monthday': '${_monthDay ?? _date?.day ?? DateTime.now().day}',
          },
        };
    }
    return TodoCard(kind: _kind, meta: meta, body: _controller.text);
  }

  void _convertTo(TodoKind kind) {
    setState(() {
      _kind = kind;
      if (kind == TodoKind.event && _date == null) {
        final now = DateTime.now();
        _date = DateTime(now.year, now.month, now.day);
        _start ??= TimeOfDay(hour: (now.hour + 1) % 24, minute: 0);
      }
    });
  }

  String get _screenTitle {
    switch (_kind) {
      case TodoKind.todo:
        return 'Editar tarefa';
      case TodoKind.move:
        return 'Editar itens a levar';
      case TodoKind.event:
        return 'Editar evento';
    }
  }

  /// Wraps the current selection in [marker] (or inserts an empty pair at
  /// the cursor when nothing is selected), e.g. `**` for bold.
  void _wrapSelection(String marker) {
    final text = _controller.text;
    final sel = _controller.selection;
    final start = sel.start < 0 ? text.length : sel.start;
    final end = sel.end < 0 ? text.length : sel.end;
    final selected = text.substring(start, end);
    final newText = text.replaceRange(start, end, '$marker$selected$marker');
    _controller.value = TextEditingValue(
      text: newText,
      selection: selected.isEmpty
          ? TextSelection.collapsed(offset: start + marker.length)
          : TextSelection(
              baseOffset: start,
              extentOffset: start + marker.length * 2 + selected.length),
    );
  }

  static final _listMarker =
      RegExp(r'^(\s*)(?:[-*+] \[[ xX]\] |[-*+] |\d+[.)] )');

  /// Toggles [prefix] (`- ` bullet or `- [ ] ` checklist) on the line the
  /// cursor is on, or on every line of the selection: pressing it again
  /// removes it, and a line that already has the other kind of list
  /// marker is converted instead of getting a second one.
  void _insertLinePrefix(String prefix) {
    final text = _controller.text;
    final sel = _controller.selection;
    final a = sel.start < 0 ? text.length : sel.start;
    final b = sel.end < 0 ? text.length : sel.end;
    final from = a < b ? a : b;
    final to = a < b ? b : a;
    final blockStart = from == 0 ? 0 : text.lastIndexOf('\n', from - 1) + 1;
    var blockEnd = text.indexOf('\n', to < blockStart ? blockStart : to);
    if (blockEnd < 0) blockEnd = text.length;

    final lines = text.substring(blockStart, blockEnd).split('\n');
    // Removed only when every line already has exactly this marker.
    final allHave = lines.every((l) {
      final m = _listMarker.firstMatch(l);
      return m != null &&
          m.group(0)!.substring(m.group(1)!.length) == prefix;
    });
    final out = <String>[];
    for (final l in lines) {
      final m = _listMarker.firstMatch(l);
      final indent = m?.group(1) ?? RegExp(r'^\s*').stringMatch(l)!;
      final rest = m == null ? l.substring(indent.length) : l.substring(m.end);
      out.add(allHave ? '$indent$rest' : '$indent$prefix$rest');
    }
    final replaced = out.join('\n');
    _controller.value = TextEditingValue(
      text: text.replaceRange(blockStart, blockEnd, replaced),
      selection:
          TextSelection.collapsed(offset: blockStart + replaced.length),
    );
  }

  /// Empties the body (the event's notes), with an undo in case it was
  /// a mis-tap — nothing is saved until "Salvar" anyway.
  void _clearNotes() {
    final previous = _controller.value;
    if (previous.text.isEmpty) return;
    _controller.clear();
    showToast('Notas apagadas', actionLabel: 'Desfazer', onAction: () => _controller.value = previous);
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _date ?? now,
      firstDate: DateTime(now.year - 5),
      lastDate: DateTime(now.year + 10),
    );
    if (picked == null) return;
    setState(() {
      _date = picked;
      _monthDay = picked.day;
    });
  }

  Future<void> _pickTime({required bool end}) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: (end ? _end ?? _start : _start) ?? TimeOfDay.now(),
    );
    if (picked == null) return;
    setState(() {
      if (end) {
        _end = picked;
      } else {
        _start = picked;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.creamBackground,
      appBar: AppBar(
        backgroundColor: AppTheme.creamBackground,
        elevation: 0,
        foregroundColor: AppTheme.darkBrown,
        leading: IconButton(
          icon: const Icon(Icons.close),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(_screenTitle),
        actions: [
          // Turns what's typed into a shareable TIL picture.
          IconButton(
            icon: const Icon(Icons.auto_awesome_outlined),
            tooltip: 'Virar TIL',
            onPressed: () {
              final text = TodoTags.stripToday(_controller.text).trim();
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) =>
                      TilScreen(initialText: text, todoId: widget.todoId),
                ),
              );
            },
          ),
          IconButton(
            icon: Icon(_showPreview
                ? Icons.edit_outlined
                : Icons.visibility_outlined),
            tooltip: _showPreview ? 'Editar' : 'Visualizar',
            onPressed: () => setState(() => _showPreview = !_showPreview),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, _card.serialize()),
            child: const Text(
              'Salvar',
              style: TextStyle(
                  color: AppTheme.primaryOrange,
                  fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: _showPreview ? _buildPreview() : _buildEditor(),
        ),
      ),
    );
  }

  Widget _buildPreview() {
    final card = _card;
    final isEmpty = card.kind == TodoKind.todo && card.body.trim().isEmpty;
    return SingleChildScrollView(
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppTheme.white,
          borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
          boxShadow: AppTheme.softShadow,
        ),
        child: _TodoCardBody(
          card: isEmpty
              ? const TodoCard(
                  kind: TodoKind.todo, body: '_Nada para mostrar_')
              : card,
          completed: false,
          // Ticking items in the preview edits the body being written.
          onChanged: (text) => setState(
              () => _controller.text = TodoCard.parse(text).body),
        ),
      ),
    );
  }

  Widget _buildEditor() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            _buildConvertButton(),
            const SizedBox(width: 8),
            _EditorToolbarButton(
              icon: Icons.format_bold,
              tooltip: 'Negrito',
              onPressed: () => _wrapSelection('**'),
            ),
            _EditorToolbarButton(
              icon: Icons.format_italic,
              tooltip: 'Itálico',
              onPressed: () => _wrapSelection('*'),
            ),
            _EditorToolbarButton(
              icon: Icons.format_list_bulleted,
              tooltip: 'Lista',
              onPressed: () => _insertLinePrefix('- '),
            ),
            _EditorToolbarButton(
              icon: Icons.check_box_outlined,
              tooltip: 'Checklist',
              onPressed: () => _insertLinePrefix('- [ ] '),
            ),
            if (_kind == TodoKind.event)
              _EditorToolbarButton(
                icon: Icons.delete_sweep_outlined,
                tooltip: 'Apagar notas',
                onPressed: _clearNotes,
              ),
          ],
        ),
        if (_kind == TodoKind.move) ...[
          const SizedBox(height: 12),
          _buildMoveFields(),
        ],
        if (_kind == TodoKind.event) ...[
          const SizedBox(height: 12),
          _buildEventFields(),
        ],
        const SizedBox(height: 8),
        MentionSuggestions(
            controller: _controller, contacts: widget.contacts),
        Expanded(
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppTheme.white,
              borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
              boxShadow: AppTheme.softShadow,
            ),
            child: TextField(
              controller: _controller,
              autofocus: _kind == TodoKind.todo,
              maxLines: null,
              expands: true,
              textAlignVertical: TextAlignVertical.top,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              textCapitalization: TextCapitalization.sentences,
              inputFormatters: [
                _ListContinuationFormatter(),
                _CapitalizeStartFormatter(),
              ],
              style: _baseStyle,
              decoration: InputDecoration(
                border: InputBorder.none,
                isCollapsed: true,
                hintText: switch (_kind) {
                  TodoKind.todo => null,
                  TodoKind.move => '- [ ] O que levar',
                  TodoKind.event => 'Notas',
                },
                hintStyle: _baseStyle.copyWith(
                    color: AppTheme.mediumBrown.withValues(alpha: 0.5)),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// "Tarefa ▾" chip: shows the current kind and converts to another.
  Widget _buildConvertButton() {
    return PopupMenuButton<TodoKind>(
      tooltip: 'Converter para',
      onSelected: _convertTo,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
      ),
      color: AppTheme.white,
      itemBuilder: (_) => [
        for (final kind in TodoKind.values)
          PopupMenuItem(
            value: kind,
            child: Row(
              children: [
                Icon(kind.icon, color: AppTheme.primaryOrange, size: 20),
                const SizedBox(width: 12),
                Expanded(child: Text(kind.label)),
                if (kind == _kind)
                  Icon(Icons.check,
                      color: AppTheme.mediumBrown, size: 18),
              ],
            ),
          ),
      ],
      child: Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: AppTheme.primaryOrange.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(_kind.icon, color: AppTheme.primaryOrange, size: 18),
            const SizedBox(width: 6),
            Text(
              _kind.label,
              style: TextStyle(
                color: AppTheme.darkBrown,
                fontWeight: FontWeight.w600,
              ),
            ),
            Icon(Icons.arrow_drop_down, color: AppTheme.mediumBrown),
          ],
        ),
      ),
    );
  }

  Widget _buildMoveFields() {
    return Row(
      children: [
        Expanded(child: _buildPlaceField(_fromController, 'De')),
        IconButton(
          tooltip: 'Inverter',
          icon: Icon(Icons.swap_horiz, color: AppTheme.mediumBrown),
          onPressed: () => setState(() {
            final from = _fromController.text;
            _fromController.text = _toController.text;
            _toController.text = from;
          }),
        ),
        Expanded(child: _buildPlaceField(_toController, 'Para')),
      ],
    );
  }

  Widget _buildPlaceField(TextEditingController controller, String label) {
    return _fieldBox(
      TextField(
        controller: controller,
        textCapitalization: TextCapitalization.sentences,
        inputFormatters: [_CapitalizeStartFormatter()],
        style: _baseStyle,
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          border: InputBorder.none,
          isDense: true,
          hintText: label,
          hintStyle: _baseStyle.copyWith(
              color: AppTheme.mediumBrown.withValues(alpha: 0.5)),
          prefixIconConstraints:
              const BoxConstraints(minWidth: 22, minHeight: 10),
          prefixIcon: Align(
            alignment: Alignment.centerLeft,
            widthFactor: 1,
            child: Container(
              width: 10,
              height: 10,
              margin: const EdgeInsets.only(right: 8),
              decoration: BoxDecoration(
                color: TodoCard.placeColor(controller.text),
                shape: BoxShape.circle,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEventFields() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _fieldBox(
          TextField(
            controller: _eventTitleController,
            autofocus: _eventTitleController.text.isEmpty,
            textCapitalization: TextCapitalization.sentences,
            inputFormatters: [_CapitalizeStartFormatter()],
            style: _baseStyle.copyWith(fontWeight: FontWeight.w700),
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              border: InputBorder.none,
              isDense: true,
              hintText: 'Título do evento',
              hintStyle: _baseStyle.copyWith(
                  color: AppTheme.mediumBrown.withValues(alpha: 0.5)),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _MetaButton(
              icon: Icons.calendar_today_outlined,
              label: _date == null ? 'Data' : _eventDateLabel(_date!),
              onTap: _pickDate,
            ),
            _MetaButton(
              icon: Icons.schedule,
              label: _start == null
                  ? 'Início'
                  : TodoCard.formatTime(_start!),
              onTap: () => _pickTime(end: false),
              onClear: _start == null
                  ? null
                  : () => setState(() => _start = null),
            ),
            _MetaButton(
              icon: Icons.schedule_outlined,
              label: _end == null
                  ? 'Fim (opcional)'
                  : 'até ${TodoCard.formatTime(_end!)}',
              onTap: () => _pickTime(end: true),
              onClear:
                  _end == null ? null : () => setState(() => _end = null),
            ),
            FilterChip(
              avatar: Icon(Icons.repeat,
                  size: 18,
                  color: _daily ? Colors.white : AppTheme.primaryOrange),
              label: const Text('Todo dia'),
              selected: _daily,
              showCheckmark: false,
              selectedColor: AppTheme.primaryOrange,
              labelStyle: TextStyle(
                color: _daily ? Colors.white : AppTheme.darkBrown,
                fontWeight: FontWeight.w600,
              ),
              backgroundColor: AppTheme.white,
              side: BorderSide(color: AppTheme.borderOrange),
              onSelected: (v) => setState(() {
                _daily = v;
                if (v) _monthly = false;
                // Comes back at its start time, so give it one.
                if (v) _start ??= TodoDaily.defaultStart;
              }),
            ),
            FilterChip(
              avatar: Icon(Icons.event_repeat,
                  size: 18,
                  color: _monthly ? Colors.white : AppTheme.primaryOrange),
              label: Text(_monthly
                  ? 'Todo mês, dia ${_monthDay ?? _date?.day ?? '?'}'
                  : 'Todo mês'),
              selected: _monthly,
              showCheckmark: false,
              selectedColor: AppTheme.primaryOrange,
              labelStyle: TextStyle(
                color: _monthly ? Colors.white : AppTheme.darkBrown,
                fontWeight: FontWeight.w600,
              ),
              backgroundColor: AppTheme.white,
              side: BorderSide(color: AppTheme.borderOrange),
              onSelected: (v) => setState(() {
                _monthly = v;
                if (!v) return;
                _daily = false;
                // Repeats on the day of its date (pick another date to
                // change it).
                final now = DateTime.now();
                _date ??= DateTime(now.year, now.month, now.day);
                _monthDay = _date!.day;
                _start ??= TodoDaily.defaultStart;
              }),
            ),
          ],
        ),
      ],
    );
  }

  Widget _fieldBox(Widget child) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppTheme.white,
        borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
        boxShadow: AppTheme.softShadow,
      ),
      child: child,
    );
  }
}

/// Tappable field for a picked value (date, time), with an optional clear.
class _MetaButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final VoidCallback? onClear;

  const _MetaButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppTheme.white,
      borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.fromLTRB(12, 8, onClear == null ? 12 : 4, 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: AppTheme.primaryOrange),
              const SizedBox(width: 6),
              Text(label,
                  style: TextStyle(
                      color: AppTheme.darkBrown,
                      fontWeight: FontWeight.w500)),
              if (onClear != null)
                GestureDetector(
                  onTap: onClear,
                  child: Padding(
                    padding: EdgeInsets.only(left: 4),
                    child: Icon(Icons.close,
                        size: 16, color: AppTheme.mediumBrown),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EditorToolbarButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  const _EditorToolbarButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: IconButton(
        icon: Icon(icon, color: AppTheme.mediumBrown),
        tooltip: tooltip,
        onPressed: onPressed,
        style: IconButton.styleFrom(
          backgroundColor: AppTheme.white,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppTheme.radiusSmall)),
        ),
      ),
    );
  }
}

/// Return at the end of a list item starts the next one (`- `, `- [ ] `,
/// `1. `); Return on an empty item ends the list instead.
/// Capitalizes a letter typed at the start of the text, of a line, or of
/// a list item ("- [ ] ", "- ", "1. "). TextCapitalization.sentences is
/// only a hint to the on-screen keyboard: a hardware keyboard (iPad,
/// desktop) ignores it, and after an inserted "- [ ] " even the on-screen
/// one sees the middle of a line.
class _CapitalizeStartFormatter extends TextInputFormatter {
  static final _linePrefix =
      RegExp(r'^\s*(?:[-*+] \[[ xX]\] |[-*+] |\d+[.)] )?$');

  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue oldValue, TextEditingValue newValue) {
    final sel = newValue.selection;
    final text = newValue.text;
    // Only a single character typed at the cursor, not a paste or a
    // keyboard's word replacement.
    if (!sel.isCollapsed || text.length != oldValue.text.length + 1) {
      return newValue;
    }
    final pos = sel.baseOffset;
    if (pos < 1 || pos > text.length) return newValue;
    if (text.substring(0, pos - 1) + text.substring(pos) != oldValue.text) {
      return newValue;
    }
    final ch = text[pos - 1];
    final upper = ch.toUpperCase();
    if (upper == ch) return newValue; // not a lowercase letter
    final lineStart = pos < 2 ? 0 : text.lastIndexOf('\n', pos - 2) + 1;
    if (!_linePrefix.hasMatch(text.substring(lineStart, pos - 1))) {
      return newValue;
    }
    return newValue.copyWith(text: text.replaceRange(pos - 1, pos, upper));
  }
}

class _ListContinuationFormatter extends TextInputFormatter {
  static final _marker =
      RegExp(r'^(\s*)(?:([-*+]) \[[ xX]\] |([-*+]) |(\d+)([.)]) )');

  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue oldValue, TextEditingValue newValue) {
    final sel = newValue.selection;
    final text = newValue.text;
    if (!sel.isCollapsed || text.length != oldValue.text.length + 1) {
      return newValue;
    }
    final pos = sel.baseOffset;
    if (pos < 1 || text[pos - 1] != '\n') return newValue;
    // Only a lone newline typed at the cursor, not a paste.
    if (text.substring(0, pos - 1) + text.substring(pos) != oldValue.text) {
      return newValue;
    }
    final lineStart = pos - 1 == 0 ? 0 : text.lastIndexOf('\n', pos - 2) + 1;
    final line = text.substring(lineStart, pos - 1);
    final m = _marker.firstMatch(line);
    if (m == null) return newValue;

    if (line.substring(m.end).trim().isEmpty) {
      // Empty item: drop the marker and the new line, ending the list.
      return TextEditingValue(
        text: text.substring(0, lineStart) + text.substring(pos),
        selection: TextSelection.collapsed(offset: lineStart),
      );
    }
    final indent = m.group(1)!;
    final String next;
    if (m.group(4) != null) {
      next = '$indent${int.parse(m.group(4)!) + 1}${m.group(5)} ';
    } else if (m.group(2) != null) {
      next = '$indent${m.group(2)} [ ] ';
    } else {
      next = '$indent${m.group(3)} ';
    }
    return TextEditingValue(
      text: text.replaceRange(pos, pos, next),
      selection: TextSelection.collapsed(offset: pos + next.length),
    );
  }
}

// ---------------------------------------------------------------------------
// "Ler mais" for long todos
// ---------------------------------------------------------------------------

/// Shows [child] clipped to [maxHeight] with a "Ler mais" toggle under it,
/// only when it is actually taller than that (measured after layout, so
/// it works for any markdown, not just plain text).
class _ReadMore extends StatefulWidget {
  final double maxHeight;
  final Widget child;

  const _ReadMore({super.key, required this.maxHeight, required this.child});

  @override
  State<_ReadMore> createState() => _ReadMoreState();
}

class _ReadMoreState extends State<_ReadMore> {
  bool _expanded = false;
  bool _overflows = false;

  void _onOverflowChanged(bool overflows) {
    if (overflows == _overflows) return;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted && overflows != _overflows) {
        setState(() => _overflows = overflows);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_expanded)
          widget.child
        else
          _MaxHeightClip(
            maxHeight: widget.maxHeight,
            onOverflowChanged: _onOverflowChanged,
            child: widget.child,
          ),
        if (_overflows || _expanded)
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 2),
              child: Text(
                _expanded ? 'Ler menos' : 'Ler mais',
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.primaryOrange,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Lays its child out at full height but sizes itself to at most
/// [maxHeight], clipping the rest, and reports whether it had to.
class _MaxHeightClip extends SingleChildRenderObjectWidget {
  final double maxHeight;
  final ValueChanged<bool> onOverflowChanged;

  const _MaxHeightClip({
    required this.maxHeight,
    required this.onOverflowChanged,
    super.child,
  });

  @override
  _RenderMaxHeightClip createRenderObject(BuildContext context) =>
      _RenderMaxHeightClip(maxHeight, onOverflowChanged);

  @override
  void updateRenderObject(
      BuildContext context, _RenderMaxHeightClip renderObject) {
    renderObject
      ..maxHeight = maxHeight
      ..onOverflowChanged = onOverflowChanged;
  }
}

class _RenderMaxHeightClip extends RenderProxyBox {
  _RenderMaxHeightClip(this._maxHeight, this.onOverflowChanged);

  /// Paragraph spacing can push three short paragraphs a few pixels past
  /// three lines; that much is shown whole instead of cut.
  static const double _slack = 10;

  double _maxHeight;
  set maxHeight(double value) {
    if (value == _maxHeight) return;
    _maxHeight = value;
    markNeedsLayout();
  }

  ValueChanged<bool> onOverflowChanged;
  bool _overflows = false;

  double _clamp(double h) => h > _maxHeight + _slack ? _maxHeight : h;

  @override
  double computeMinIntrinsicHeight(double width) =>
      _clamp(super.computeMinIntrinsicHeight(width));

  @override
  double computeMaxIntrinsicHeight(double width) =>
      _clamp(super.computeMaxIntrinsicHeight(width));

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final c = child;
    if (c == null) return constraints.smallest;
    final s = c.getDryLayout(
        constraints.copyWith(minHeight: 0, maxHeight: double.infinity));
    return constraints.constrain(Size(s.width, _clamp(s.height)));
  }

  @override
  void performLayout() {
    final c = child;
    if (c == null) {
      size = constraints.smallest;
      return;
    }
    c.layout(constraints.copyWith(minHeight: 0, maxHeight: double.infinity),
        parentUsesSize: true);
    final h = c.size.height;
    _overflows = h > _maxHeight + _slack;
    size = constraints.constrain(Size(c.size.width, _clamp(h)));
    onOverflowChanged(_overflows);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null) return;
    if (_overflows) {
      context.pushClipRect(
          needsCompositing, offset, Offset.zero & size, super.paint);
    } else {
      super.paint(context, offset);
    }
  }
}
