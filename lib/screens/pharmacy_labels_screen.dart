import 'package:flutter/material.dart';
import 'package:printing/printing.dart';

import '../app_theme.dart';
import '../models/pharmacy.dart';
import '../services/pharmacy_labels.dart';
import '../widgets/app_banner.dart';

/// Picks packages and makes a PDF with their QR codes: one each, or a
/// single one for things always taken together, like vitamins.
class PharmacyLabelsScreen extends StatefulWidget {
  final PharmacyData data;

  /// Ticked from the start.
  final MedPackage? selected;

  const PharmacyLabelsScreen({super.key, required this.data, this.selected});

  @override
  State<PharmacyLabelsScreen> createState() => _PharmacyLabelsScreenState();
}

class _PharmacyLabelsScreenState extends State<PharmacyLabelsScreen> {
  late final _packages = [
    for (final m in widget.data.medications)
      for (final p in widget.data.packagesOf(m)) (m, p),
  ];
  late final _selected = {?widget.selected?.id};
  final _name = TextEditingController(text: 'Vitaminas');
  bool _together = false;
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  List<(Medication, MedPackage)> get _chosen => [
        for (final (m, p) in _packages)
          if (_selected.contains(p.id)) (m, p),
      ];

  bool get _tooMany =>
      _together && _selected.length > PharmacyLabels.maxTogether;

  Future<void> _make({required bool share}) async {
    final chosen = _chosen;
    final name = _name.text.trim();
    setState(() => _busy = true);
    try {
      final bytes = await PharmacyLabels.pdf(_together
          ? [
              PharmacyLabel(
                name.isEmpty ? 'Tomar junto' : name,
                {for (final (m, _) in chosen) m.name}.join(', '),
                [for (final (_, p) in chosen) p.id],
              )
            ]
          : [
              for (final (m, p) in chosen) PharmacyLabel.of(widget.data, m, p)
            ]);
      if (share) {
        await Printing.sharePdf(bytes: bytes, filename: 'farmacia_qr.pdf');
      } else {
        await Printing.layoutPdf(
            name: 'farmacia_qr', onLayout: (_) async => bytes);
      }
    } catch (e) {
      showToast('Não deu para gerar o PDF', body: '$e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final all = _selected.length == _packages.length;
    final ready = _selected.isNotEmpty && !_tooMany && !_busy;
    return Scaffold(
      backgroundColor: AppTheme.creamBackground,
      appBar: AppBar(
        title: const Text('Etiquetas QR'),
        actions: [
          TextButton(
            onPressed: () => setState(() {
              _selected.clear();
              if (!all) _selected.addAll(_packages.map((r) => r.$2.id));
            }),
            child: Text(all ? 'Limpar' : 'Todos'),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 16),
        children: [
          for (final (m, p) in _packages)
            CheckboxListTile(
              value: _selected.contains(p.id),
              activeColor: AppTheme.primaryOrange,
              secondary: Icon(m.form.icon, color: AppTheme.primaryOrange),
              title: Text(m.label, style: AppTheme.bodyText),
              subtitle: Text(widget.data.packageLabel(p),
                  style: AppTheme.caption),
              onChanged: (v) => setState(() =>
                  v == true ? _selected.add(p.id) : _selected.remove(p.id)),
            ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
              20, 8, 20, 12 + MediaQuery.viewInsetsOf(context).bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('Um QR só para todos', style: AppTheme.bodyText),
                subtitle: Text('Para o que se toma junto, como vitaminas',
                    style: AppTheme.caption),
                value: _together,
                activeThumbColor: AppTheme.primaryOrange,
                onChanged: (v) => setState(() => _together = v),
              ),
              if (_together)
                TextField(
                  controller: _name,
                  textCapitalization: TextCapitalization.sentences,
                  decoration:
                      const InputDecoration(labelText: 'Nome na etiqueta'),
                ),
              if (_tooMany)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    'No máximo ${PharmacyLabels.maxTogether} no mesmo QR.',
                    style:
                        AppTheme.caption.copyWith(color: Colors.red.shade400),
                  ),
                ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: ready ? () => _make(share: true) : null,
                      icon: const Icon(Icons.ios_share, size: 18),
                      label: const Text('PDF'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: ready ? () => _make(share: false) : null,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppTheme.primaryOrange,
                        foregroundColor: Colors.white,
                      ),
                      icon: const Icon(Icons.print_outlined, size: 18),
                      label: const Text('Imprimir'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
