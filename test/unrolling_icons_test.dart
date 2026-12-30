import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recettas/widgets/unrolling_icons.dart';

void main() {
  late Set<Object> open;
  late StateSetter rebuild;

  Widget app({int count = 6}) => MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(builder: (context, setState) {
            rebuild = setState;
            return ListView(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              children: [
                UnrollingIcons(
                  open: open,
                  onOpen: (id) => setState(() => open.add(id)),
                  items: [
                    for (var i = 0; i < count; i++)
                      UnrollingIcon(
                        id: i,
                        icon: Icons.print,
                        label: 'Mensagens$i',
                        title: 'Título $i',
                        colors: const [Colors.teal, Colors.green],
                        count: i,
                        card: Padding(
                          padding: const EdgeInsets.only(
                              bottom: UnrollingIcons.cardGap),
                          child: GestureDetector(
                            onTap: () => setState(() => open.remove(i)),
                            child: Container(
                              height: 100,
                              color: Colors.teal,
                              child: Text('card $i'),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const Text('below'),
              ],
            );
          }),
        ),
      );

  setUp(() => open = {});

  testWidgets('starts as one row of icons, even on a small phone',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app());

    expect(tester.takeException(), isNull);
    expect(find.textContaining('card'), findsNothing);
    final tops = {
      for (var i = 0; i < 6; i++)
        tester.getTopLeft(find.text('Mensagens$i')).dy.round(),
    };
    expect(tops, hasLength(1));
    expect(tester.getTopRight(find.text('Mensagens5')).dx,
        lessThanOrEqualTo(300));
  });

  testWidgets('tapping unrolls the card gradually; closing restores the row',
      (tester) async {
    await tester.pumpWidget(app());
    double below() => tester.getTopLeft(find.text('below')).dy;
    final closed = below();

    await tester.tap(find.text('Mensagens2'));
    await tester.pump();
    await tester.pump(UnrollingIcons.duration ~/ 2);
    expect(find.text('card 2'), findsOneWidget);
    expect(below(), greaterThan(closed));
    expect(below(), lessThan(closed + 112));
    await tester.pumpAndSettle();
    expect(below(), closed + 112);
    final card = find.ancestor(
        of: find.text('card 2'), matching: find.byType(Container));
    expect(tester.getSize(card.first).width, 760);

    await tester.tap(find.text('card 2'));
    await tester.pumpAndSettle();
    expect(find.text('card 2'), findsNothing);
    expect(below(), closed);
  });

  testWidgets('the row goes away with everything open, and all can close',
      (tester) async {
    await tester.pumpWidget(app(count: 2));
    final closed = tester.getTopLeft(find.text('below')).dy;
    await tester.tap(find.text('Mensagens0'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mensagens1'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('below')).dy, 224);

    rebuild(() => open.clear());
    await tester.pumpAndSettle();
    expect(find.textContaining('card'), findsNothing);
    expect(tester.getTopLeft(find.text('below')).dy, closed);
  });
}
