class ShoppingItem {
  final String id;
  final String userId;
  final String item;
  final bool isPurchased;

  /// Gasto created when the item was marked as purchased.
  final String? purchaseId;
  final DateTime? purchasedAt;
  final DateTime? createdAt;

  ShoppingItem({
    required this.id,
    required this.userId,
    required this.item,
    this.isPurchased = false,
    this.purchaseId,
    this.purchasedAt,
    this.createdAt,
  });

  factory ShoppingItem.fromJson(Map<String, dynamic> json) {
    return ShoppingItem(
      id: json['id'],
      userId: json['user_id'],
      item: json['item'] ?? '',
      isPurchased: json['is_purchased'] ?? false,
      purchaseId: json['purchase_id'],
      purchasedAt: json['purchased_at'] != null
          ? DateTime.tryParse(json['purchased_at'])
          : null,
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'])
          : null,
    );
  }

  /// Row for the local SQLite cache (see ListsRepository).
  Map<String, dynamic> toDb() => {
        'id': id,
        'user_id': userId,
        'item': item,
        'is_purchased': isPurchased ? 1 : 0,
        'purchase_id': purchaseId,
        'purchased_at': purchasedAt?.toUtc().toIso8601String(),
        'created_at': createdAt?.toUtc().toIso8601String(),
      };

  factory ShoppingItem.fromDb(Map<String, dynamic> row) {
    return ShoppingItem(
      id: row['id'],
      userId: row['user_id'],
      item: row['item'] ?? '',
      isPurchased: (row['is_purchased'] ?? 0) == 1,
      purchaseId: row['purchase_id'],
      purchasedAt: row['purchased_at'] != null
          ? DateTime.tryParse(row['purchased_at'])
          : null,
      createdAt: row['created_at'] != null
          ? DateTime.tryParse(row['created_at'])
          : null,
    );
  }
}
