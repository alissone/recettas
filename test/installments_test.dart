import 'package:flutter_test/flutter_test.dart';
import 'package:recettas/utils/installments.dart';

void main() {
  test('parses the installment at the end of a name', () {
    final a = Installment.parse('Academia 7/12 (Carol)')!;
    expect((a.before, a.number, a.total, a.after), ('Academia', 7, 12, '(Carol)'));
    expect(a.title(8), 'Academia 8/12 (Carol)');
    expect(Installment.parse('presente 25/12'), isNull);
    expect(Installment.parse('pão'), isNull);
    expect(Installment.parse('Peças do carro  1/5')!.title(2), 'Peças do carro 2/5');
  });

  test('adds months, clamping to the end of the month', () {
    expect(addMonths('2026-01-31', 1), '2026-02-28');
    expect(addMonths('2026-11-30', 3), '2027-02-28');
    expect(addMonths('2026-12-14', 1), '2027-01-14');
  });

  test('creates the rest of the installments, skipping existing ones', () {
    expect(followingInstallments('Sofá sala 1/3', '2026-11-06', const []), [
      ('Sofá sala 2/3', '2026-12-06'),
      ('Sofá sala 3/3', '2027-01-06'),
    ]);
    expect(
      followingInstallments('parcela academia 8/12', '2026-12-05', const [
        'parcela academia 9/12',
        'Parcela  Academia 10/12',
      ]),
      [
        ('parcela academia 11/12', '2027-03-05'),
        ('parcela academia 12/12', '2027-04-05'),
      ],
    );
    expect(followingInstallments('fogão 8/8', '2026-11-05', const []), isEmpty);
  });
}
