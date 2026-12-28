import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recettas/models/pharmacy.dart';
import 'package:recettas/screens/pharmacy_labels_screen.dart';
import 'package:recettas/services/pharmacy_labels.dart';
import 'package:recettas/widgets/pharmacy_sheets.dart';

String uuid(int n) =>
    '3f2b8c1e-9a4d-4e2f-8b7a-${n.toString().padLeft(12, '0')}';

Medication med(int n, String name,
        {double? dose, MedForm form = MedForm.comprimido}) =>
    Medication(
      id: uuid(n),
      name: name,
      form: form,
      defaultDose: dose,
      createdAt: DateTime(2026, 12, 1),
    );

/// The package 100 + n of medicine n.
MedPackage pack(int n) => MedPackage(
      id: uuid(100 + n),
      medicationId: uuid(n),
      place: 'Cozinha',
      expiresOn: DateTime(2027, 5, 31),
      createdAt: DateTime(2026, 12, 1),
    );

PharmacyData house(List<Medication> meds) => PharmacyData(
    allMedications: meds,
    allPackages: [for (var i = 0; i < meds.length; i++) pack(i)]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a label link reads back as its packages', () {
    for (final ids in [
      [uuid(1)],
      [uuid(1), uuid(2)],
    ]) {
      expect(PharmacyLabels.parse(PharmacyLabels.link(ids)), ids);
    }
  });

  test('the label tells packages apart', () {
    final m = med(0, 'Dipirona');
    final label = PharmacyLabel.of(house([m]), m, pack(0));
    expect(label.title, 'Dipirona');
    expect(label.detail, 'Caixa 1 · Cozinha · val. 05/2027');
    expect(label.packageIds, [uuid(100)]);
  });

  test('other codes are not labels', () {
    for (final text in [
      null,
      '',
      'https://example.com',
      'recettas://dose/',
      'recettas://dose/abc',
      'recettas://dose/${uuid(1)},abc',
      'recettas://chat/${uuid(1)}',
      '%%%',
    ]) {
      expect(PharmacyLabels.parse(text), isNull, reason: '$text');
    }
  });

  test('makes a PDF, over several pages and with the largest group',
      () async {
    final meds = [for (var i = 0; i < 30; i++) med(i, 'Vitamina ação nº $i')];
    final data = house(meds);
    final bytes = await PharmacyLabels.pdf([
      for (var i = 0; i < 30; i++) PharmacyLabel.of(data, meds[i], pack(i)),
      PharmacyLabel(
        'Vitaminas',
        meds.map((m) => m.name).join(', '),
        [for (var i = 0; i < PharmacyLabels.maxTogether; i++) pack(i).id],
      ),
    ]);
    final text = latin1.decode(bytes);
    expect(text, startsWith('%PDF-'));
    // 31 labels, nine to a page.
    expect(RegExp(r'/Type\s*/Page\b').allMatches(text).length, 4);
  });

  testWidgets('group sheet saves the ticked ones with their amounts',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final meds = [
      med(1, 'Vitamina D', dose: 2),
      med(2, 'Magnésio'),
      med(3, 'Ômega 3'),
    ];
    List<MedDose>? saved;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async => saved = await GroupDoseSheet.show(context,
                data: PharmacyData(allMedications: meds),
                sources: [
                  for (final (i, m) in meds.indexed)
                    (medication: m, package: i == 2 ? null : pack(i + 1)),
                ]),
            child: const Text('abrir'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Checkbox).at(1));
    await tester.enterText(find.byType(TextField).at(2), '3');
    await tester.pump();
    await tester.ensureVisible(find.text('Salvar'));
    await tester.tap(find.text('Salvar'));
    await tester.pumpAndSettle();
    expect(saved!.map((d) => (d.medicationId, d.packageId, d.amount)),
        [(uuid(1), uuid(101), 2.0), (uuid(3), null, 3.0)]);
  });

  testWidgets('labels screen: at most ten in one code', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: PharmacyLabelsScreen(
          data: house([for (var i = 0; i < 11; i++) med(i, 'V$i')])),
    ));
    ElevatedButton button() =>
        tester.widget(find.bySubtype<ElevatedButton>());
    expect(button().onPressed, isNull);
    await tester.tap(find.text('Todos'));
    await tester.pump();
    expect(button().onPressed, isNotNull);
    await tester.tap(find.text('Um QR só para todos'));
    await tester.pump();
    expect(find.textContaining('No máximo 10'), findsOneWidget);
    expect(button().onPressed, isNull);
  });
}
