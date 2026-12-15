import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:recettas/services/purchase_normalizer.dart';

void main() {
  final n = PurchaseNormalizer.fromJson(
      jsonDecode(File(PurchaseNormalizer.asset).readAsStringSync()));

  test('same product under different descriptions', () {
    for (final item in [
      'Leite em Po CCGL',
      'leite em pó 200g',
      'Leite 400g',
      'LEITE EM PO',
    ]) {
      expect(n.normalize(item), 'Leite em pó', reason: item);
    }
    expect(n.normalize('Coca-Cola Zero 2 litros'), 'Coca-Cola Zero');
    expect(n.normalize('refrigerante Pepsi 1L'), 'Pepsi');
    expect(n.normalize('Leite condensado'), 'Leite condensado');
    expect(n.normalize('leite 1 litro'), 'Leite');
  });

  test('keeps count, installment and people', () {
    expect(n.normalize('2 pães'), 'Pão x2');
    expect(n.normalize('Dois pães'), 'Pão x2');
    expect(n.normalize('miojo x4'), 'Miojo x4');
    expect(n.normalize('absorvente Carol'), 'Absorvente (Carol)');
    expect(n.normalize('academia Alisson Carol'), 'Academia (Alisson, Carol)');
    expect(n.normalize('parcela academia 7/12'), 'Academia 7/12');
  });

  test('milk: volume is liquid (1 L), weight is powder (400 g)', () {
    expect(n.normalize('leite 1l'), 'Leite');
    expect(n.normalize('leite 2l'), 'Leite x2');
    expect(n.normalize('400g leite'), 'Leite em pó');
    expect(n.normalize('leite ninho 800g'), 'Leite em pó x2');
    expect(n.normalize('leite em po 800 g'), 'Leite em pó x2');
    expect(n.normalize('2 leite 1l'), 'Leite x2');
    expect(n.normalize('Leite condensado 395g'), 'Leite condensado');
  });

  test('a weight is not a count', () {
    expect(n.normalize('1 kg de coxa de frango'), 'Coxa de frango');
    expect(n.normalize('800g sabão em pó'), 'Sabão em pó');
  });

  test('unknown items are left alone', () {
    expect(n.normalize('parafusos telhado'), isNull);
    expect(n.normalize('Triologia Senhor dos Anéis'), isNull);
  });
}
