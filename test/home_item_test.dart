import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recettas/models/home_item.dart';
import 'package:recettas/widgets/home_item_sheet.dart';

HomeItem item(String title,
        {List<String> rooms = const [], String? category}) =>
    HomeItem(
      id: title,
      userId: 'u1',
      title: title,
      rooms: rooms,
      category: category,
      createdAt: DateTime.utc(2026, 12, 25),
      updatedAt: DateTime.utc(2026, 12, 25),
    );

void main() {
  test('survives a local cache round trip', () {
    final i = HomeItem.fromJson({
      'id': 'h1',
      'user_id': 'u1',
      'title': 'Chave do portão',
      'kind': 'achar',
      'rooms': ['Sala', 'Quarto'],
      'category': 'Outros',
      'done_at': '2026-12-25T10:00:00+00:00',
      'archived_at': null,
      'voice_note_id': 'v1',
      'created_at': '2026-12-24T10:00:00+00:00',
      'updated_at': '2026-12-25T10:00:00+00:00',
    });
    final back = HomeItem.fromDb(i.toDb(dirty: true));
    expect(back.toJson(), i.toJson());
    expect(back.kind, HomeKind.achar);
    expect(back.isDone, isTrue);
    expect(back.copyWith(doneAt: () => null).isDone, isFalse);
  });

  test('whole-house items show in every room', () {
    expect(item('a', rooms: ['Casa toda']).isIn('Sala'), isTrue);
    expect(item('a', rooms: ['Sala', 'Quarto']).isIn('Quarto'), isTrue);
    expect(item('a', rooms: ['Sala']).isIn('Cozinha'), isFalse);
    expect(item('a').isIn('Cozinha'), isFalse);
    expect(item('a').isIn(null), isTrue);
  });

  test('groups by category: defaults, own ones, Outros last', () {
    final groups = HomeItem.byCategory([
      item('sem'),
      item('piscina', category: 'Piscina'),
      item('torneira', category: 'Encanamento'),
      item('tomada', category: 'elétrica'),
    ]);
    expect(groups.map((g) => g.$1),
        ['Elétrica', 'Encanamento', 'Piscina', 'Outros']);
  });

  testWidgets('sheet returns kind, several rooms and category',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    HomeItemDraft? draft;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async => draft =
                await HomeItemSheet.show(context, rooms: ['Casa toda']),
            child: const Text('abrir'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Trocar tomada');
    await tester.tap(find.text('Sala')); // replaces "Casa toda"
    await tester.tap(find.text('Quarto'));
    await tester.tap(find.text('Elétrica'));
    await tester.pump();
    await tester.ensureVisible(find.text('Adicionar'));
    await tester.tap(find.text('Adicionar'));
    await tester.pumpAndSettle();
    expect(draft!.title, 'Trocar tomada');
    expect(draft!.kind, HomeKind.fazer);
    expect(draft!.rooms, ['Sala', 'Quarto']);
    expect(draft!.category, 'Elétrica');
  });
}
