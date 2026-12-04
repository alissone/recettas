import 'dart:convert';

import 'todo_tags.dart';

class Todo {
  final String id;
  final String userId;
  final String title;
  final bool isCompleted;
  final String? categoryId;
  final int sortOrder;
  final bool isArchived;
  final DateTime? createdAt;
  final DateTime? completedAt;

  /// When it was archived (migration 054). Server reads only: the local
  /// cache never holds archived todos.
  final DateTime? archivedAt;

  /// Accounts tagged on this todo (see [TodoTags]); they see and can tick
  /// it too.
  final List<String> assigneeIds;

  /// Local date (`YYYY-MM-DD`) the todo was pinned with "@today".
  final String? todayOn;

  Todo({
    required this.id,
    required this.userId,
    required this.title,
    this.isCompleted = false,
    this.categoryId,
    this.sortOrder = 0,
    this.isArchived = false,
    this.createdAt,
    this.completedAt,
    this.archivedAt,
    this.assigneeIds = const [],
    this.todayOn,
  });

  /// Pinned to the top for the rest of the day.
  bool get isToday => todayOn != null && todayOn == TodoTags.todayKey();

  factory Todo.fromJson(Map<String, dynamic> json) {
    return Todo(
      id: json['id'],
      userId: json['user_id'],
      title: json['title'],
      isCompleted: json['is_completed'] ?? false,
      categoryId: json['category_id'],
      sortOrder: json['sort_order'] ?? 0,
      isArchived: json['is_archived'] ?? false,
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'])
          : null,
      completedAt: json['completed_at'] != null
          ? DateTime.tryParse(json['completed_at'])
          : null,
      archivedAt: json['archived_at'] != null
          ? DateTime.tryParse(json['archived_at'])
          : null,
      assigneeIds:
          (json['assignee_ids'] as List?)?.cast<String>() ?? const [],
      todayOn: json['today_on'],
    );
  }

  Map<String, dynamic> toDb() => {
        'id': id,
        'user_id': userId,
        'title': title,
        'is_completed': isCompleted ? 1 : 0,
        'category_id': categoryId,
        'sort_order': sortOrder,
        'is_archived': isArchived ? 1 : 0,
        'created_at': createdAt?.toIso8601String(),
        'completed_at': completedAt?.toIso8601String(),
        'assignee_ids': jsonEncode(assigneeIds),
        'today_on': todayOn,
      };

  factory Todo.fromDb(Map<String, dynamic> row) {
    return Todo(
      id: row['id'],
      userId: row['user_id'],
      title: row['title'],
      isCompleted: (row['is_completed'] ?? 0) != 0,
      categoryId: row['category_id'],
      sortOrder: row['sort_order'] ?? 0,
      isArchived: (row['is_archived'] ?? 0) != 0,
      createdAt: row['created_at'] != null
          ? DateTime.tryParse(row['created_at'])
          : null,
      completedAt: row['completed_at'] != null
          ? DateTime.tryParse(row['completed_at'])
          : null,
      assigneeIds: row['assignee_ids'] != null
          ? (jsonDecode(row['assignee_ids']) as List).cast<String>()
          : const [],
      todayOn: row['today_on'],
    );
  }
}
