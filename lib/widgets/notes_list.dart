import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../models/note.dart';
import '../screens/chat_list_screen.dart' show formatChatStamp;
import '../screens/note_screen.dart';
import '../services/notes_repository.dart';

/// The notes half of the Chat tab: search, a starred filter, and the
/// notes, newest edit first.
class NotesList extends StatefulWidget {
  const NotesList({super.key});

  @override
  State<NotesList> createState() => _NotesListState();
}

class _NotesListState extends State<NotesList> {
  final _query = TextEditingController();
  bool _starredOnly = false;

  @override
  void initState() {
    super.initState();
    NotesRepository.instance.watch();
    _query.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  List<Note> _filter(List<Note> all) {
    final words = _query.text.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
    return [
      for (final n in all)
        if ((!_starredOnly || n.starred) &&
            words.every((w) => '${n.title}\n${n.body}'.toLowerCase().contains(w)))
          n,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final repo = NotesRepository.instance;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _query,
                  decoration: InputDecoration(
                    hintText: 'Buscar nas notas',
                    prefixIcon: const Icon(Icons.search, size: 20),
                    isDense: true,
                    filled: true,
                    fillColor: AppTheme.white,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilterChip(
                label: const Text('Estrela'),
                avatar: Icon(
                  _starredOnly ? Icons.star_rounded : Icons.star_border_rounded,
                  size: 18,
                  color: const Color(0xFFE9B949),
                ),
                showCheckmark: false,
                selected: _starredOnly,
                onSelected: (v) => setState(() => _starredOnly = v),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListenableBuilder(
            listenable: Listenable.merge([repo.notes, repo.error]),
            builder: (context, _) {
              if (repo.error.value != null && repo.notes.value.isEmpty) {
                return _placeholder(Icons.error_outline, 'Notas indisponíveis', repo.error.value!);
              }
              final notes = _filter(repo.notes.value);
              if (notes.isEmpty) {
                return repo.notes.value.isEmpty
                    ? _placeholder(
                        Icons.sticky_note_2_outlined,
                        'Nenhuma nota ainda',
                        'Toque em + para escrever. Marque com estrela o que o '
                            'assistente deve consultar quando você perguntar algo.',
                      )
                    : _placeholder(Icons.search_off, 'Nada encontrado', '');
              }
              return ListView.builder(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 96),
                itemCount: notes.length,
                itemBuilder: (context, i) => _tile(notes[i]),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _tile(Note n) {
    final preview = n.preview;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: AppTheme.white,
        borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
        boxShadow: AppTheme.softShadow,
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => NoteScreen(note: n)),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(n.displayTitle,
                          style: AppTheme.valueBold,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis),
                      if (preview.isNotEmpty && preview != n.displayTitle) ...[
                        const SizedBox(height: 3),
                        Text(
                          preview,
                          style: AppTheme.caption.copyWith(fontWeight: FontWeight.w400),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ],
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(formatChatStamp(n.updatedAt),
                        style: AppTheme.caption.copyWith(fontWeight: FontWeight.w500)),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: n.starred ? 'Tirar estrela' : 'Marcar com estrela',
                      icon: Icon(
                        n.starred ? Icons.star_rounded : Icons.star_border_rounded,
                        color: n.starred ? const Color(0xFFE9B949) : AppTheme.mediumBrown,
                        size: 20,
                      ),
                      onPressed: () =>
                          NotesRepository.instance.update(n, starred: !n.starred),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _placeholder(IconData icon, String title, String body) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 64, color: AppTheme.primaryOrange.withValues(alpha: 0.4)),
            const SizedBox(height: 16),
            Text(title, style: AppTheme.sectionTitle),
            if (body.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(body,
                  textAlign: TextAlign.center,
                  style: AppTheme.caption.copyWith(fontWeight: FontWeight.w400)),
            ],
          ],
        ),
      ),
    );
  }
}

/// "Salvar em nota" on a chat message: a new note with the text, or the
/// text appended to an existing one.
Future<void> saveTextToNote(BuildContext context, String text) async {
  final repo = NotesRepository.instance..watch();
  final messenger = ScaffoldMessenger.of(context);
  final navigator = Navigator.of(context);
  final picked = await showModalBottomSheet<Object>(
    context: context,
    backgroundColor: AppTheme.creamBackground,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(AppTheme.radiusLarge)),
    ),
    builder: (context) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.7),
        child: ValueListenableBuilder<List<Note>>(
          valueListenable: repo.notes,
          builder: (context, notes, _) => ListView(
            shrinkWrap: true,
            children: [
              const SizedBox(height: 8),
              ListTile(
                leading: const Icon(Icons.note_add_outlined),
                title: const Text('Nova nota'),
                onTap: () => Navigator.pop(context, 'new'),
              ),
              if (notes.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                  child: Text('ACRESCENTAR AO FIM DE',
                      style: AppTheme.caption.copyWith(
                          fontSize: 11, letterSpacing: 1, fontWeight: FontWeight.w700)),
                ),
              for (final n in notes.take(30))
                ListTile(
                  leading: Icon(
                    n.starred ? Icons.star_rounded : Icons.sticky_note_2_outlined,
                    color: n.starred ? const Color(0xFFE9B949) : null,
                  ),
                  title: Text(n.displayTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                  onTap: () => Navigator.pop(context, n),
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    ),
  );
  if (picked == null) return;
  try {
    if (picked == 'new') {
      await navigator.push(
        MaterialPageRoute(builder: (_) => NoteScreen(initialBody: text.trim())),
      );
      return;
    }
    final note = await repo.append(picked as Note, text);
    messenger.showSnackBar(SnackBar(
      content: Text('Acrescentado a "${note.displayTitle}"'),
      action: SnackBarAction(
        label: 'Abrir',
        onPressed: () => navigator.push(
          MaterialPageRoute(builder: (_) => NoteScreen(note: note)),
        ),
      ),
    ));
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('Não foi possível salvar: $e')));
  }
}
