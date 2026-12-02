class Purchase {
  final String id;
  final String userId;

  /// Data in YYYY-MM-DD format (matches the `date` column).
  final String purchaseDate;
  final String item;

  /// Valor in BRL.
  final double valor;
  final String? local;

  /// Importância (purchase category).
  final String? categoryId;
  final String? receiptJobId;
  final DateTime? createdAt;

  Purchase({
    required this.id,
    required this.userId,
    required this.purchaseDate,
    required this.item,
    required this.valor,
    this.local,
    this.categoryId,
    this.receiptJobId,
    this.createdAt,
  });

  factory Purchase.fromJson(Map<String, dynamic> json) {
    return Purchase(
      id: json['id'],
      userId: json['user_id'],
      purchaseDate: json['purchase_date'] ?? '',
      item: json['item'] ?? '',
      valor: double.tryParse(json['valor'].toString()) ?? 0,
      local: json['local'],
      categoryId: json['category_id'],
      receiptJobId: json['receipt_job_id'],
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'])
          : null,
    );
  }

  /// Row for the local SQLite cache (see ListsRepository).
  Map<String, dynamic> toDb() => {
        'id': id,
        'user_id': userId,
        'purchase_date': purchaseDate,
        'item': item,
        'valor': valor,
        'local': local,
        'category_id': categoryId,
        'receipt_job_id': receiptJobId,
        'created_at': createdAt?.toUtc().toIso8601String(),
      };

  factory Purchase.fromDb(Map<String, dynamic> row) {
    return Purchase(
      id: row['id'],
      userId: row['user_id'],
      purchaseDate: row['purchase_date'] ?? '',
      item: row['item'] ?? '',
      valor: (row['valor'] as num?)?.toDouble() ?? 0,
      local: row['local'],
      categoryId: row['category_id'],
      receiptJobId: row['receipt_job_id'],
      createdAt: row['created_at'] != null
          ? DateTime.tryParse(row['created_at'])
          : null,
    );
  }
}
