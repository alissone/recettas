import 'package:flutter/material.dart';

import '../app_theme.dart';

/// One of the to-do list's automatic cards ("Para achar", "Para levar",
/// ...), as the tips page shows it. Built from the list's own definitions
/// (todo_screen.dart's _ErrandKind) so the two can't drift apart.
class TodoTipsCard {
  final String title;
  final IconData icon;
  final List<Color> colors;

  /// The words that send a to-do to this card.
  final List<String> words;

  /// A to-do as typed, and how it shows in the card.
  final String example;
  final String shownAs;

  const TodoTipsCard({
    required this.title,
    required this.icon,
    required this.colors,
    required this.words,
    required this.example,
    required this.shownAs,
  });
}

/// "Como usar" from the to-do list's menu: the automatic cards, "comprar",
/// the @ tags, card types, checklists, gestures and shortcuts.
class TodoTipsScreen extends StatelessWidget {
  final List<TodoTipsCard> cards;

  const TodoTipsScreen({super.key, required this.cards});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.creamBackground,
      appBar: AppBar(
        backgroundColor: AppTheme.creamBackground,
        elevation: 0,
        foregroundColor: AppTheme.darkBrown,
        title: const Text('Como usar os afazeres'),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
        children: [
          const _Section(
            icon: Icons.auto_awesome_rounded,
            title: 'Cartões automáticos',
            children: [
              _Para(
                'Comece um afazer com uma das palavras abaixo e ele sai da '
                'lista comum e vai para o cartão correspondente, no topo da '
                'lista. Maiúscula ou minúscula tanto faz, mas tem que ser a '
                'palavra inteira: "Printar" não conta como "print".',
              ),
              _Bullets([
                'Cada cartão fica recolhido num ícone no topo da lista. Toque '
                    'nele para abrir e no título do cartão para recolher; '
                    'ao sair da tela, todos se recolhem.',
                'Toque no círculo para marcar como feito; no texto, para '
                    'editar.',
                'O número no ícone mostra quantos faltam.',
                'A palavra que o cartão já diz some do item ("achar a chave" '
                    'aparece como "A chave"). "Apressar", "avisar", '
                    '"perguntar" e "explicar" ficam no texto.',
              ]),
            ],
          ),
          for (final card in cards) _CardExample(card: card),
          const SizedBox(height: 8),
          const _Section(
            icon: Icons.shopping_cart_outlined,
            title: 'Direto para Compras',
            children: [
              _Para(
                'Um afazer que começa com "comprar" não vira afazer: o resto '
                'vai para a sua lista de Compras, e um aviso confirma.',
              ),
              _Example(typed: 'comprar leite', result: '"Leite" em Compras'),
            ],
          ),
          const _Section(
            icon: Icons.alternate_email,
            title: 'Marcações com @',
            children: [
              _Example(
                typed: 'Pagar a luz @hoje',
                result: 'Fica fixo no topo até o fim do dia (@today também '
                    'serve)',
              ),
              _Example(
                typed: 'Tomar remédio @diario',
                result: 'Vira um evento que se repete todo dia (@daily '
                    'também serve)',
              ),
              _Example(
                typed: 'Ver o orçamento @ana',
                result: 'Compartilha com o contato de apelido "ana" '
                    '(apelidos em Mais › Pessoas)',
              ),
            ],
          ),
          const _Section(
            icon: Icons.style_outlined,
            title: 'Tipos de cartão',
            children: [
              _Para(
                'Ao editar um afazer, o menu no topo troca o tipo:',
              ),
              _Bullets([
                'Tarefa: texto livre, com markdown e links.',
                'Levar: de um lugar para outro, com a lista do que levar.',
                'Evento: data e horário, podendo se repetir. Eventos ficam '
                    'mais chamativos conforme a data chega.',
              ]),
            ],
          ),
          const _Section(
            icon: Icons.checklist_rounded,
            title: 'Listas dentro do afazer',
            children: [
              _Para(
                'Escreva "- [ ] " no começo da linha para um item marcável '
                '(num cartão Levar, dá para marcar direto na lista, sem '
                'abrir). Ao pular linha a lista continua sozinha, e pular '
                'linha num item vazio termina a lista. "- " e "1. " fazem '
                'listas simples.',
              ),
            ],
          ),
          const _Section(
            icon: Icons.swipe_rounded,
            title: 'Gestos',
            children: [
              _Bullets([
                'Círculo à esquerda: concluir.',
                'Toque no texto: editar. Num link: copiar, abrir ou '
                    'compartilhar.',
                'Segurar: fixa no topo por hoje, como @hoje; segurar de '
                    'novo solta.',
                'Arrastar para a direita: escolher a categoria (solte sobre '
                    'ela).',
                'Arrastar para a esquerda: arquivar.',
                'Alça à direita: mudar a ordem.',
              ]),
            ],
          ),
          const _Section(
            icon: Icons.more_vert,
            title: 'No menu',
            children: [
              _Bullets([
                'Ver calendário ou lista.',
                'Estatísticas do que foi concluído.',
                'Agrupar por categoria (e ordenar os grupos).',
                'Eventos: mostrar completos, num cartão compacto ou '
                    'esconder.',
                'Editar categorias.',
              ]),
            ],
          ),
          const _Section(
            icon: Icons.keyboard_outlined,
            title: 'Atalhos e botões',
            children: [
              _Bullets([
                'Com teclado: Espaço abre um novo afazer, Esc fecha.',
                'Microfone: grava uma nota de voz, que o PC transcreve.',
                'Prancheta: área de transferência compartilhada entre os '
                    'aparelhos.',
                'Os cartões de quiz e academia somem quando você faz o do '
                    'dia.',
              ]),
            ],
          ),
        ],
      ),
    );
  }
}

class _Section extends StatelessWidget {
  final IconData icon;
  final String title;
  final List<Widget> children;

  const _Section({
    required this.icon,
    required this.title,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.white,
        borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
        boxShadow: AppTheme.softShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: AppTheme.primaryOrange, size: 20),
              const SizedBox(width: 8),
              Expanded(child: Text(title, style: AppTheme.sectionTitle)),
            ],
          ),
          const SizedBox(height: 10),
          ...children,
        ],
      ),
    );
  }
}

class _Para extends StatelessWidget {
  final String text;
  const _Para(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(text, style: AppTheme.bodyText.copyWith(height: 1.4)),
    );
  }
}

class _Bullets extends StatelessWidget {
  final List<String> items;
  const _Bullets(this.items);

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final item in items)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.only(top: 7, right: 8),
                  child: Icon(Icons.circle,
                      size: 6, color: AppTheme.primaryOrange),
                ),
                Expanded(
                  child: Text(item,
                      style: AppTheme.bodyText.copyWith(height: 1.4)),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// "typed" → what happens.
class _Example extends StatelessWidget {
  final String typed;
  final String result;
  const _Example({required this.typed, required this.result});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Typed(typed),
          const SizedBox(height: 4),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: EdgeInsets.only(top: 2, right: 6),
                child: Icon(Icons.subdirectory_arrow_right_rounded,
                    size: 16, color: AppTheme.mediumBrown),
              ),
              Expanded(child: Text(result, style: AppTheme.caption)),
            ],
          ),
        ],
      ),
    );
  }
}

/// Text as you'd type it in the add field.
class _Typed extends StatelessWidget {
  final String text;
  const _Typed(this.text);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: AppTheme.creamBackground,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
            color: AppTheme.mediumBrown.withValues(alpha: 0.2)),
      ),
      child: Text(text,
          style: AppTheme.bodyText.copyWith(fontWeight: FontWeight.w600)),
    );
  }
}

/// A card as it looks in the list (open, one item), with its words.
class _CardExample extends StatelessWidget {
  final TodoTipsCard card;
  const _CardExample({required this.card});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        gradient: LinearGradient(colors: card.colors),
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: card.colors.first.withValues(alpha: 0.25),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.18),
                  shape: BoxShape.circle,
                ),
                child: Icon(card.icon, color: Colors.white, size: 19),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  card.title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final w in card.words)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    w,
                    style: TextStyle(
                      color: card.colors.first,
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            'Digite "${card.example}" e aparece:',
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              const Icon(Icons.radio_button_unchecked_rounded,
                  color: Colors.white, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  card.shownAs,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
