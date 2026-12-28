import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recettas/models/pharmacy.dart';
import 'package:recettas/widgets/pharmacy_sheets.dart';

final created = DateTime(2026, 12, 1);

Medication med(String id,
        {MedForm form = MedForm.comprimido,
        String? ingredient,
        double? interval}) =>
    Medication(
      id: id,
      name: id,
      form: form,
      activeIngredient: ingredient,
      minIntervalHours: interval,
      createdAt: created,
    );

MedDose dose(String medId, DateTime at,
        {String person = kMe, double amount = 1, String? from}) =>
    MedDose(
      id: '$medId-$at-$person',
      medicationId: medId,
      packageId: from,
      person: person,
      takenAt: at,
      amount: amount,
      createdAt: created,
    );

MedPackage pack(String id, String medId,
        {int day = 1, DateTime? expires, bool finished = false, String? place}) =>
    MedPackage(
      id: id,
      medicationId: medId,
      place: place,
      expiresOn: expires,
      archivedAt: finished ? created : null,
      createdAt: DateTime(2026, 12, day),
    );

StockMove move(String packageId, double amount) => StockMove(
    id: '$packageId-$amount',
    packageId: packageId,
    amount: amount,
    createdAt: created);

void main() {
  test('amounts read and write with a comma', () {
    expect(formatAmount(20), '20');
    expect(formatAmount(0), '0');
    expect(formatAmount(1.5), '1,5');
    expect(formatAmount(100), '100');
    expect(parseAmount(' 1,5 '), 1.5);
    expect(parseAmount('dois'), isNull);
  });

  test('each package has its own stock, whoever takes from it', () {
    final a = med('a');
    final kitchen = pack('a1', 'a', place: 'Cozinha');
    final bag = pack('a2', 'a', day: 2);
    final data = PharmacyData(
      allMedications: [a, med('b')],
      allPackages: [kitchen, bag, pack('b1', 'b')],
      moves: [move('a1', 20), move('a1', -2), move('a2', 10), move('b1', 5)],
      doses: [
        dose('a', DateTime(2026, 12, 2), amount: 2, from: 'a1'),
        dose('a', DateTime(2026, 12, 3), person: 'Ana', from: 'a1'),
        dose('a', DateTime(2026, 12, 4), person: 'Ana', from: 'a2'),
        dose('a', DateTime(2026, 11, 2)), // out of no package
      ],
    );
    expect(data.packageStock(kitchen), 15);
    expect(data.packageStock(bag), 9);
    expect(data.stockOf(a), 24);
    expect(data.packageLabel(kitchen), 'Caixa 1 · Cozinha');
    expect(data.packageLabel(bag), 'Caixa 2');
  });

  test('a label gives way to the next package when its own is finished', () {
    final data = PharmacyData(
      allMedications: [med('a'), med('b')],
      allPackages: [
        pack('old', 'a', finished: true),
        pack('late', 'a', day: 2, expires: DateTime(2028)),
        pack('soon', 'a', day: 3, expires: DateTime(2027)),
        pack('empty', 'a', day: 4),
        pack('b1', 'b', finished: true),
      ],
      moves: [move('old', 3), move('late', 5), move('soon', 5)],
    );
    String? used(String id, {bool group = false}) =>
        data.sourceFor(id, group: group)?.package?.id;
    expect(used('late'), 'late');
    expect(used('old'), 'soon');
    expect(used('empty'), 'empty'); // in hand: the count is what's off
    expect(used('empty', group: true), 'soon');
    expect(data.sourceFor('b1')!.medication.id, 'b');
    expect(used('b1'), isNull);
    expect(data.sourceFor('unknown'), isNull);
    // Finished ones still count for the number on the label.
    expect(data.packageLabel(data.package('late')!), 'Caixa 2');
  });

  test('the people who share the pharmacy can be picked', () {
    PharmacyMember member(String id, String name, {bool accepted = true}) =>
        PharmacyMember(
            id: id,
            ownerId: 'me',
            memberId: id,
            ownerName: 'Dono',
            memberName: name,
            accepted: accepted);
    final members = [
      member('ana', 'Ana'),
      member('bia', 'Bia', accepted: false)
    ];
    expect(PharmacyData(myId: 'me', members: members).people, [kMe, 'Ana']);
    expect(PharmacyData(myId: 'ana', members: [members.first]).people,
        [kMe, 'Dono']);
  });

  test('drops are taken out of a bottle in ml', () {
    final m = med('gotas', form: MedForm.gotas);
    expect(m.toStock(40), 2);
    expect(m.doseLabel(m.toStock(40)), '40 gotas');
    expect(m.doseLabel(m.toStock(1)), '1 gota');
  });

  test('too early: same person, same ingredient, stricter interval', () {
    final a = med('a', ingredient: 'Dipirona', interval: 6);
    final b = med('b', ingredient: 'dipirona ');
    final c = med('c', ingredient: 'Paracetamol', interval: 6);
    final ten = DateTime(2026, 12, 2, 10);
    final data = PharmacyData(
        allMedications: [a, b, c], doses: [dose('a', ten)]);
    final noon = DateTime(2026, 12, 2, 12);
    final four = DateTime(2026, 12, 2, 16);
    expect(data.tooEarlyUntil(a, kMe, at: noon), four);
    expect(data.tooEarlyUntil(b, kMe, at: noon), four);
    expect(data.tooEarlyUntil(c, kMe, at: noon), isNull);
    expect(data.tooEarlyUntil(a, 'Ana', at: noon), isNull);
    expect(data.tooEarlyUntil(a, kMe, at: four), isNull);
    expect(
        data.tooEarlyUntil(a, kMe, at: noon, except: data.doses.first.id),
        isNull);
  });

  test('rows survive a round trip', () {
    final m = Medication.fromJson({
      'id': 'm1',
      'name': 'Dipirona',
      'strength': '500 mg',
      'form': 'gotas',
      'drops_per_ml': 20,
      'leaflet': 'POSOLOGIA',
      'created_at': '2026-12-24T10:00:00+00:00',
    });
    expect(Medication.fromJson(m.toJson()).toJson(), m.toJson());
    final p = pack('p1', 'm1', place: 'Bolsa', expires: DateTime(2027, 5, 31));
    expect(MedPackage.fromJson(p.toJson()).toJson(), p.toJson());
    expect(p.toJson()['expires_on'], '2027-05-31');
    final d = dose('m1', created, from: 'p1');
    expect(MedDose.fromJson(d.toJson()).toJson(), d.toJson());
    final e = HealthEvent(
        id: 'e1',
        title: 'Febre',
        kind: HealthKind.doenca,
        severity: 2,
        startedAt: created,
        createdAt: created);
    final ended = e.ended(DateTime(2026, 12, 3));
    expect(ended.endedAt, DateTime(2026, 12, 3));
    expect(HealthEvent.fromJson(ended.toJson()).toJson(), ended.toJson());
  });

  Future<void> open(WidgetTester tester, Future<void> Function(BuildContext) f) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
              onPressed: () => f(context), child: const Text('abrir')),
        ),
      ),
    ));
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
  }

  testWidgets('dose sheet warns when it is too early and still saves',
      (tester) async {
    final a = med('Dipirona', interval: 6);
    final data = PharmacyData(allMedications: [
      a
    ], allPackages: [
      pack('p1', 'Dipirona'),
      pack('p2', 'Dipirona', place: 'Bolsa'),
    ], moves: [
      move('p1', 10),
      move('p2', 10),
    ], doses: [
      dose('Dipirona', DateTime.now().subtract(const Duration(hours: 1)),
          person: 'Ana')
    ]);
    MedDose? saved;
    await open(tester, (context) async =>
        saved = await DoseSheet.show(context,
            data: data, medication: a, package: data.package('p2')));
    expect(find.textContaining('Cedo demais'), findsNothing);
    await tester.tap(find.text('Ana'));
    await tester.pump();
    expect(find.textContaining('Cedo demais'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, '0,5');
    await tester.pump();
    await tester.ensureVisible(find.text('Salvar'));
    await tester.tap(find.text('Salvar'));
    await tester.pumpAndSettle();
    expect(saved!.person, 'Ana');
    expect(saved!.amount, 0.5);
    expect(saved!.packageId, 'p2');
  });

  testWidgets('side effect names the medicine', (tester) async {
    final data = PharmacyData(allMedications: [med('Dipirona')]);
    HealthEvent? saved;
    await open(tester, (context) async =>
        saved = await HealthEventSheet.show(context, data: data));
    await tester.tap(find.text('Efeito colateral'));
    await tester.pump();
    await tester.tap(find.text('Tontura'));
    await tester.pump();
    await tester.tap(find.text('Dipirona'));
    await tester.pump();
    await tester.ensureVisible(find.text('Salvar'));
    await tester.tap(find.text('Salvar'));
    await tester.pumpAndSettle();
    expect(saved!.kind, HealthKind.efeito);
    expect(saved!.title, 'Tontura');
    expect(saved!.medicationId, 'Dipirona');
    expect(saved!.endedAt, isNull);
  });

  testWidgets('medicine sheet fits a small screen', (tester) async {
    await open(tester, (context) => MedicationSheet.show(context));
    await tester.tap(find.text('Gotas'));
    await tester.pump();
    expect(find.text('Quanto tem nela (ml)'), findsOneWidget);
    expect(find.text('Dose usual (gotas)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
