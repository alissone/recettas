import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recettas/models/til_card.dart';
import 'package:recettas/screens/til_screen.dart';

const _example =
    "Fun Fact: None of the Fast and Furious movies pass the Bechdel test.\n"
    "\n"
    "Funner Fact: None of Jane Austen's written works pass the reverse "
    "Bechdel test (where two male named characters have a conversation "
    "that isn't about a woman).";

void main() {
  group('parseTil', () {
    test('splits paragraphs and pulls out kickers', () {
      final blocks = parseTil(_example);
      expect(blocks, hasLength(2));
      expect(blocks[0].label, 'Fun Fact');
      expect(
        blocks[0].body,
        'None of the Fast and Furious movies pass the Bechdel test.',
      );
      expect(blocks[1].label, 'Funner Fact');
      expect(blocks[1].body, startsWith("None of Jane Austen's"));
    });

    test('single line breaks split when there are no blank lines', () {
      final blocks = parseTil('A: one\nB: two');
      expect(blocks, [const TilBlock('A', 'one'), const TilBlock('B', 'two')]);
    });

    test('no kicker for long lead-ins, URLs or plain text', () {
      expect(parseTil('See https://example.com for more').single.label, isNull);
      expect(
        parseTil(
          'This is a long sentence that happens to have: a colon',
        ).single.label,
        isNull,
      );
      expect(
        parseTil('Just a fact.').single,
        const TilBlock(null, 'Just a fact.'),
      );
      expect(parseTil('  \n '), isEmpty);
    });
  });

  test('guessLang', () {
    expect(guessLang(_example), 'en');
    expect(
      guessLang(
        'Nenhum filme de Velozes e Furiosos passa no teste de Bechdel.',
      ),
      'pt',
    );
  });

  testWidgets('card renders every theme and shape without overflow', (
    tester,
  ) async {
    for (final theme in tilThemes) {
      for (final aspect in [1.0, 9 / 16, 16 / 9]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Center(
              child: SizedBox(
                width: 360,
                height: 360 / aspect,
                child: TilCardView(
                  text: _example,
                  note:
                      'The Bechdel test asks whether two named women talk '
                      'about something other than a man.',
                  theme: theme,
                ),
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull, reason: '${theme.id} $aspect');
      }
    }
  });
}
