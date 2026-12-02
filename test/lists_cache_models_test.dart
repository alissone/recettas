import 'package:flutter_test/flutter_test.dart';
import 'package:recettas/models/purchase.dart';
import 'package:recettas/models/purchase_category.dart';
import 'package:recettas/models/shopping_item.dart';

/// The offline cache (ListsRepository) stores these models in SQLite;
/// a row must come back as the same model.
void main() {
  test('Purchase survives a local cache round trip', () {
    final p = Purchase.fromJson({
      'id': 'p1',
      'user_id': 'u1',
      'purchase_date': '2026-11-30',
      'item': 'Café',
      'valor': '12.50',
      'local': 'Padaria',
      'category_id': 'c1',
      'receipt_job_id': null,
      'created_at': '2026-11-30T10:00:00+00:00',
    });
    final back = Purchase.fromDb(p.toDb());
    expect(back.id, 'p1');
    expect(back.valor, 12.5);
    expect(back.local, 'Padaria');
    expect(back.categoryId, 'c1');
    expect(back.purchaseDate, '2026-11-30');
    expect(back.createdAt, p.createdAt);
  });

  test('ShoppingItem stores is_purchased as 0/1', () {
    final item = ShoppingItem(
      id: 's1',
      userId: 'u1',
      item: 'Leite',
      isPurchased: true,
      purchaseId: 'p1',
      purchasedAt: DateTime.utc(2026, 12, 1, 9),
    );
    final row = item.toDb();
    expect(row['is_purchased'], 1);
    final back = ShoppingItem.fromDb(row);
    expect(back.isPurchased, isTrue);
    expect(back.purchaseId, 'p1');
    expect(back.purchasedAt, DateTime.utc(2026, 12, 1, 9));
    expect(ShoppingItem.fromDb({...row, 'is_purchased': 0}).isPurchased,
        isFalse);
  });

  test('PurchaseCategory survives a local cache round trip', () {
    const c = PurchaseCategory(
        id: 'c1', userId: 'u1', name: 'Mercado', colorValue: 0xFF00FF00);
    final back = PurchaseCategory.fromDb(c.toDb());
    expect(back.name, 'Mercado');
    expect(back.colorValue, 0xFF00FF00);
  });
}
