import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../models/home_item.dart';

typedef HomeItemDraft = ({
  String title,
  HomeKind kind,
  List<String> rooms,
  String category,
});

/// Adds or edits a home item: text, kind, rooms (any number) and category.
/// Pops the [HomeItemDraft], or null when dismissed.
class HomeItemSheet extends StatefulWidget {
  final String? title;
  final HomeKind kind;
  final List<String> rooms;
  final String? category;

  /// Their rooms and categories are offered along with the defaults.
  final List<HomeItem> knownItems;

  const HomeItemSheet({
    super.key,
    this.title,
    this.kind = HomeKind.fazer,
    this.rooms = const [],
    this.category,
    this.knownItems = const [],
  });

  static Future<HomeItemDraft?> show(
    BuildContext context, {
    String? title,
    HomeKind kind = HomeKind.fazer,
    List<String> rooms = const [],
    String? category,
    List<HomeItem> knownItems = const [],
  }) {
    return showModalBottomSheet<HomeItemDraft>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppTheme.creamBackground,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(AppTheme.radiusLarge)),
      ),
      builder: (_) => HomeItemSheet(
        title: title,
        kind: kind,
        rooms: rooms,
        category: category,
        knownItems: knownItems,
      ),
    );
  }

  @override
  State<HomeItemSheet> createState() => _HomeItemSheetState();
}

class _HomeItemSheetState extends State<HomeItemSheet> {
  late final _title = TextEditingController(text: widget.title);
  late HomeKind _kind = widget.kind;
  late final List<String> _rooms = [...widget.rooms];
  late String _category = widget.category ?? HomeItem.noCategory;
  late final List<String> _allRooms = HomeItem.mergeNames(
    HomeItem.defaultRooms,
    [...widget.knownItems.expand((i) => i.rooms), ...widget.rooms],
  );
  late final List<String> _allCategories = HomeItem.mergeNames(
    HomeItem.defaultCategories,
    [...widget.knownItems.map((i) => i.category), widget.category],
  );

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  void _toggleRoom(String room) {
    setState(() {
      if (_rooms.remove(room)) return;
      // The whole house already covers every room, and the other way round.
      if (room == HomeItem.wholeHouse) {
        _rooms.clear();
      } else {
        _rooms.remove(HomeItem.wholeHouse);
      }
      _rooms.add(room);
    });
  }

  Future<String?> _askName(String title) async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('Adicionar'),
          ),
        ],
      ),
    );
    final trimmed = name?.trim() ?? '';
    return trimmed.isEmpty ? null : trimmed;
  }

  /// [name] as already spelled in [list], adding it when it's new.
  String _spelling(List<String> list, String name) => list.firstWhere(
        (n) => n.toLowerCase() == name.toLowerCase(),
        orElse: () {
          list.add(name);
          return name;
        },
      );

  Future<void> _newRoom() async {
    final name = await _askName('Novo cômodo');
    if (name == null || !mounted) return;
    final room = _spelling(_allRooms, name);
    if (_rooms.contains(room)) return;
    _toggleRoom(room);
  }

  Future<void> _newCategory() async {
    final name = await _askName('Nova categoria');
    if (name == null || !mounted) return;
    setState(() => _category = _spelling(_allCategories, name));
  }

  void _save() {
    final title = _title.text.trim();
    if (title.isEmpty) return;
    Navigator.pop<HomeItemDraft>(context, (
      title: title,
      kind: _kind,
      rooms: _rooms,
      category: _category,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.title != null;
    Widget label(String text) => Padding(
          padding: const EdgeInsets.only(top: 16, bottom: 8),
          child: Text(text, style: AppTheme.caption),
        );
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
          20, 20, 20, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _title,
            autofocus: !editing,
            minLines: 1,
            maxLines: 4,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _save(),
            style: AppTheme.bodyText,
            decoration: InputDecoration(
              hintText: _kind.hint,
              filled: true,
              fillColor: AppTheme.white,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          label('Tipo'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final k in HomeKind.values)
                HomeChoiceChip(
                  label: k.label,
                  icon: k.icon,
                  selected: _kind == k,
                  onTap: () => setState(() => _kind = k),
                ),
            ],
          ),
          label('Cômodos (um ou mais)'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final r in _allRooms)
                HomeChoiceChip(
                  label: r,
                  selected: _rooms.contains(r),
                  onTap: () => _toggleRoom(r),
                ),
              HomeChoiceChip(
                  label: 'Novo cômodo', icon: Icons.add, onTap: _newRoom),
            ],
          ),
          label('Categoria'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final c in _allCategories)
                HomeChoiceChip(
                  label: c,
                  icon: HomeItem.categoryStyle(c).$1,
                  selected: _category == c,
                  onTap: () => setState(() => _category = c),
                ),
              HomeChoiceChip(
                  label: 'Nova categoria',
                  icon: Icons.add,
                  onTap: _newCategory),
            ],
          ),
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: _save,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primaryOrange,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              child: Text(editing ? 'Salvar' : 'Adicionar'),
            ),
          ),
        ],
      ),
    );
  }
}

/// The selectable pill used for kinds, rooms and categories.
class HomeChoiceChip extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool selected;
  final VoidCallback onTap;

  const HomeChoiceChip({
    super.key,
    required this.label,
    this.icon,
    this.selected = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final color = selected ? Colors.white : AppTheme.lightBrown;
    return ChoiceChip(
      label: Text(label),
      avatar: icon == null ? null : Icon(icon, size: 16, color: color),
      selected: selected,
      showCheckmark: false,
      onSelected: (_) => onTap(),
      labelStyle: TextStyle(color: color, fontSize: 13),
      backgroundColor: AppTheme.white,
      selectedColor: AppTheme.primaryOrange,
      side: BorderSide(color: AppTheme.borderOrange),
      visualDensity: VisualDensity.compact,
    );
  }
}
