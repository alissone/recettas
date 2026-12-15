import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_theme.dart';
import '../services/widget_service.dart';

/// Afazeres > ⋮ > Widget: the code the iOS widget needs, and how to set
/// it up. See [WidgetService] for why there is a code at all.
class TodoWidgetSheet extends StatefulWidget {
  const TodoWidgetSheet({super.key});

  static Future<void> show(BuildContext context) => showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        builder: (_) => const TodoWidgetSheet(),
      );

  @override
  State<TodoWidgetSheet> createState() => _TodoWidgetSheetState();
}

class _TodoWidgetSheetState extends State<TodoWidgetSheet> {
  String? _token;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load(WidgetService.token);
  }

  Future<void> _load(Future<String> Function() fetch) async {
    setState(() {
      _token = null;
      _error = null;
    });
    try {
      final token = await fetch();
      if (mounted) setState(() => _token = token);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: _token!));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Código copiado')),
    );
  }

  Future<void> _regenerate() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Gerar novo código?'),
        content: const Text(
            'Widgets com o código atual param de mostrar as tarefas até '
            'receberem o novo.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Gerar'),
          ),
        ],
      ),
    );
    if (ok == true) _load(WidgetService.regenerate);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.widgets_outlined,
                    color: AppTheme.primaryOrange),
                const SizedBox(width: 10),
                Text('Widget de tarefas', style: theme.textTheme.titleMedium),
              ],
            ),
            const SizedBox(height: 12),
            const Text(
              'O widget mostra as primeiras tarefas da lista: as fixadas '
              'com @hoje vêm primeiro.\n\n'
              '1. Copie o código abaixo.\n'
              '2. Na tela de início ou de bloqueio, adicione o widget '
              '"Tarefas" do Recettas.\n'
              '3. Toque e segure o widget > Editar widget > cole o código.',
            ),
            const SizedBox(height: 16),
            if (_error != null)
              Text(_error!, style: TextStyle(color: theme.colorScheme.error))
            else if (_token == null)
              const Center(
                child: CircularProgressIndicator(
                    color: AppTheme.primaryOrange),
              )
            else
              SelectableText(
                _token!,
                style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13),
              ),
            const SizedBox(height: 16),
            Row(
              children: [
                TextButton(
                  onPressed: _token == null ? null : _regenerate,
                  child: const Text('Gerar novo'),
                ),
                const Spacer(),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.primaryOrange),
                  onPressed: _token == null ? null : _copy,
                  icon: const Icon(Icons.copy, size: 18),
                  label: const Text('Copiar código'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
