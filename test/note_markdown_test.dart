import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recettas/widgets/note_markdown.dart';

const _sample = '''---
title: Casa
eyebrow: Notas · Casa
meta:
  Status: Ok
---

Intro antes de qualquer título.

## Wi-fi

A senha é ==batata123== e o roteador fica na sala. [Alta]{.hi}

::: tip Dica
Reinicie o roteador se cair. Veja [[Roteador]].
:::

```
::: isto não é um bloco
## nem um título
```

## Contatos

:::: split
::: panel Encanador
- João
:::
::: panel Eletricista
- Maria
:::
::::

::: diagram Fluxo
a -> b
:::

::: purple
Roxo.
:::
''';

void main() {
  test('sections split at top-level headings only', () {
    final doc = parseNote(_sample);
    expect(doc.meta['eyebrow'], 'Notas · Casa');
    expect(doc.meta['meta.Status'], 'Ok');
    expect(doc.sections.length, 3); // intro, Wi-fi, Contatos
    final wifi = doc.sections[1].blocks;
    expect(wifi.whereType<DirectiveBlock>().map((d) => d.name), ['tip']);
    final contatos = doc.sections[2].blocks.whereType<DirectiveBlock>().toList();
    expect(contatos.map((d) => d.name), ['split', 'diagram', 'purple']);
    expect(contatos.first.children.whereType<DirectiveBlock>().length, 2);
  });

  testWidgets('renders callouts, pills, highlights, split and fallbacks', (tester) async {
    String? wiki;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: NoteView(source: _sample, onWikiLink: (t) => wiki = t),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('DICA'), findsOneWidget);
    expect(find.text('Alta'), findsOneWidget);
    expect(find.text('Encanador'), findsOneWidget);
    expect(find.text('Eletricista'), findsOneWidget);
    expect(find.textContaining('só no documento completo'), findsOneWidget);
    expect(find.textContaining('batata123', findRichText: true), findsWidgets);
    expect(find.textContaining('::: isto não é um bloco', findRichText: true), findsOneWidget);
    expect(wiki, isNull);
    expect(wikiLinksToMarkdown('ver [[Roteador da sala|o roteador]]'),
        'ver [o roteador](wiki:Roteador%20da%20sala)');
  });
}
