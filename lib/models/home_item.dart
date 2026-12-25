import 'dart:convert';

import 'package:flutter/material.dart';

/// What a home item asks for (home_items.kind).
enum HomeKind {
  fazer('Fazer', 'O que tem para fazer?', Icons.handyman_outlined),
  achar('Achar', 'O que você precisa achar?', Icons.search),
  guardar('Guardar', 'O que está fora do lugar?', Icons.inventory_2_outlined);

  final String label;
  final String hint;
  final IconData icon;
  const HomeKind(this.label, this.hint, this.icon);

  static HomeKind fromKey(Object? key) =>
      values.firstWhere((k) => k.name == key, orElse: () => fazer);
}

/// Something to do, find or put away at home (home_items, migration 065).
/// Rooms and categories are plain names: the defaults below plus whatever
/// is in use. Same defaults as transcriber/home_agent.py.
class HomeItem {
  static const wholeHouse = 'Casa toda';

  static const defaultRooms = [
    'Cozinha',
    'Sala',
    'Quarto',
    'Banheiro',
    'Lavanderia',
    'Escritório',
    'Garagem',
    'Quintal',
    wholeHouse,
  ];

  static const noCategory = 'Outros';

  static const defaultCategories = [
    'Elétrica',
    'Encanamento',
    'Comida',
    'Limpeza',
    'Organização',
    'Conserto',
    'Pintura',
    'Móveis',
    'Jardim',
    noCategory,
  ];

  final String id;
  final String userId;
  final String title;
  final HomeKind kind;

  /// Empty: no room. [wholeHouse]: every room.
  final List<String> rooms;
  final String? category;
  final DateTime? doneAt;
  final DateTime? archivedAt;
  final String? voiceNoteId;
  final DateTime createdAt;
  final DateTime updatedAt;

  const HomeItem({
    required this.id,
    required this.userId,
    required this.title,
    this.kind = HomeKind.fazer,
    this.rooms = const [],
    this.category,
    this.doneAt,
    this.archivedAt,
    this.voiceNoteId,
    required this.createdAt,
    required this.updatedAt,
  });

  bool get isDone => doneAt != null;

  String get categoryName =>
      (category ?? '').trim().isEmpty ? noCategory : category!;

  /// Whether it belongs in [room]'s list; null is every room.
  bool isIn(String? room) =>
      room == null || rooms.contains(room) || rooms.contains(wholeHouse);

  HomeItem copyWith({
    String? title,
    HomeKind? kind,
    List<String>? rooms,
    String? category,
    DateTime? Function()? doneAt,
    DateTime? Function()? archivedAt,
    DateTime? updatedAt,
  }) {
    return HomeItem(
      id: id,
      userId: userId,
      title: title ?? this.title,
      kind: kind ?? this.kind,
      rooms: rooms ?? this.rooms,
      category: category ?? this.category,
      doneAt: doneAt == null ? this.doneAt : doneAt(),
      archivedAt: archivedAt == null ? this.archivedAt : archivedAt(),
      voiceNoteId: voiceNoteId,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  factory HomeItem.fromJson(Map<String, dynamic> json) {
    DateTime? date(String key) =>
        json[key] == null ? null : DateTime.parse(json[key] as String);
    final created = date('created_at') ?? DateTime.now().toUtc();
    return HomeItem(
      id: json['id'] as String,
      userId: json['user_id'] as String,
      title: json['title'] as String,
      kind: HomeKind.fromKey(json['kind']),
      rooms: [for (final r in (json['rooms'] as List?) ?? const []) '$r'],
      category: json['category'] as String?,
      doneAt: date('done_at'),
      archivedAt: date('archived_at'),
      voiceNoteId: json['voice_note_id'] as String?,
      createdAt: created,
      updatedAt: date('updated_at') ?? created,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'user_id': userId,
        'title': title,
        'kind': kind.name,
        'rooms': rooms,
        'category': category,
        'done_at': doneAt?.toUtc().toIso8601String(),
        'archived_at': archivedAt?.toUtc().toIso8601String(),
        'voice_note_id': voiceNoteId,
        'created_at': createdAt.toUtc().toIso8601String(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
      };

  /// Local cache row (LocalDb.home_items): the item as JSON, plus whether
  /// it still has to be sent to the server.
  Map<String, dynamic> toDb({required bool dirty}) => {
        'id': id,
        'user_id': userId,
        'data': jsonEncode(toJson()),
        'updated_at': updatedAt.toUtc().toIso8601String(),
        'dirty': dirty ? 1 : 0,
      };

  factory HomeItem.fromDb(Map<String, dynamic> row) =>
      HomeItem.fromJson(jsonDecode(row['data'] as String));

  /// [defaults] plus the names in use, without repeating one that only
  /// differs in case.
  static List<String> mergeNames(
      List<String> defaults, Iterable<String?> used) {
    final byKey = {for (final n in defaults) n.toLowerCase(): n};
    for (final name in used) {
      final n = (name ?? '').trim();
      if (n.isNotEmpty) byKey.putIfAbsent(n.toLowerCase(), () => n);
    }
    return byKey.values.toList();
  }

  /// [items] by category: the default order first, then the user's own,
  /// with "Outros" last.
  static List<(String, List<HomeItem>)> byCategory(Iterable<HomeItem> items) {
    final names = mergeNames(
        defaultCategories, items.map((i) => i.categoryName))
      ..remove(noCategory)
      ..add(noCategory);
    return [
      for (final name in names)
        if (items
                .where((i) =>
                    i.categoryName.toLowerCase() == name.toLowerCase())
                .toList()
            case final group when group.isNotEmpty)
          (name, group),
    ];
  }

  static (IconData, Color) categoryStyle(String category) =>
      switch (category) {
        'Elétrica' => (Icons.bolt, const Color(0xFFFFB74D)),
        'Encanamento' => (Icons.plumbing, const Color(0xFF64B5F6)),
        'Comida' => (Icons.restaurant, const Color(0xFFE57373)),
        'Limpeza' => (
            Icons.cleaning_services_outlined,
            const Color(0xFF4DB6AC)
          ),
        'Organização' => (Icons.shelves, const Color(0xFFBA68C8)),
        'Conserto' => (Icons.build_outlined, const Color(0xFFFF8C42)),
        'Pintura' => (Icons.format_paint_outlined, const Color(0xFFF06292)),
        'Móveis' => (Icons.chair_outlined, const Color(0xFFA1887F)),
        'Jardim' => (Icons.grass, const Color(0xFF81C784)),
        _ => (Icons.label_outline, const Color(0xFF90A4AE)),
      };
}
