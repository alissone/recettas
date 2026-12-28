import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../models/pharmacy.dart';
import '../services/pharmacy_repository.dart';
import '../utils/dates.dart';
import '../utils/platform.dart';
import '../widgets/app_banner.dart';
import '../widgets/home_item_sheet.dart' show HomeChoiceChip;
import '../widgets/pharmacy_sheets.dart';
import 'pharmacy_labels_screen.dart';
import 'qr_dose_scanner_screen.dart';

enum _View {
  remedios('Remédios'),
  doses('Doses'),
  saude('Saúde');

  final String label;
  const _View(this.label);
}

/// "Farmácia": the medicines at home and what is left in each package, who
/// took what and when (shared by the house), and the user's own symptoms,
/// illnesses and side effects. The assistant chat reads and writes the same
/// data (transcriber/bot_health.py).
class PharmacyScreen extends StatefulWidget {
  /// Package ids of a label read by the phone's camera (DeepLinkService):
  /// the dose sheet opens right away.
  final List<String>? doseFor;

  const PharmacyScreen({super.key, this.doseFor});

  @override
  State<PharmacyScreen> createState() => _PharmacyScreenState();
}

class _PharmacyScreenState extends State<PharmacyScreen> {
  /// Warn about the expiry date this long before it.
  static const _expiryWarning = Duration(days: 30);

  final _repo = PharmacyRepository.instance;
  _View _view = _View.remedios;

  /// Null: everyone. Doses and Saúde only.
  String? _person;

  PharmacyData get _data => _repo.data.value;

  @override
  void initState() {
    super.initState();
    final ready = _repo.watch();
    final ids = widget.doseFor;
    if (ids != null) ready.then((_) => _doseFor(ids));
  }

  // --- Actions ---

  Future<void> _scan() async {
    final ids = await Navigator.push<List<String>>(context,
        MaterialPageRoute(builder: (_) => const QrDoseScannerScreen()));
    if (ids != null) await _doseFor(ids);
  }

  /// The dose sheet for a label's package(s).
  Future<void> _doseFor(List<String> ids) async {
    // Not on this phone yet: the sync that opening the screen started may
    // still bring them.
    bool known(String id) => _data.package(id) != null;
    for (var i = 0; i < 25 && mounted && !ids.every(known); i++) {
      await Future.delayed(const Duration(milliseconds: 200));
    }
    if (!mounted) return;
    if (!ids.any(known)) return _askAccess(ids.first);
    final group = ids.length > 1;
    // One per medicine, even if two of its packages are on the label.
    final sources = <String, DoseSource>{};
    var missing = 0;
    for (final id in ids) {
      final source = _data.sourceFor(id, group: group);
      if (source == null) {
        missing++;
      } else {
        sources.putIfAbsent(source.medication.id, () => source);
      }
    }
    if (sources.isEmpty) {
      showToast('Remédio removido',
          body: 'O da etiqueta não está mais na farmácia', error: true);
      return;
    }
    if (missing > 0) {
      showToast('Faltam $missing da etiqueta',
          body: 'Não estão mais na farmácia');
    }
    if (!group) {
      final source = sources.values.single;
      if (_data.package(ids.single)?.archivedAt != null) {
        showToast('Essa caixa já foi encerrada',
            body: 'Confira de qual caixa descontar');
      }
      return _dose(medication: source.medication, package: source.package);
    }
    final doses = await GroupDoseSheet.show(context,
        data: _data, sources: sources.values.toList());
    if (doses == null) return;
    for (final d in doses) {
      await _repo.save(d);
    }
    showToast(
      doses.length == 1 ? 'Dose registrada' : '${doses.length} doses registradas',
      body: doses.first.person,
      success: true,
      actionLabel: 'Desfazer',
      onAction: () async {
        for (final d in doses) {
          await _repo.archive(d);
        }
      },
    );
  }

  /// The label isn't from a pharmacy this user is in: offers to ask.
  Future<void> _askAccess(String packageId) async {
    final ask = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Farmácia de outra pessoa'),
        content: const Text(
            'Esta caixa não está na sua farmácia. Pedir ao dono para usar a '
            'mesma? Vocês verão os remédios e as doses um do outro.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancelar')),
          TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Pedir')),
        ],
      ),
    );
    if (ask != true) return;
    try {
      final status = await _repo.requestAccess(packageId);
      showToast(switch (status) {
        'pending' => 'Pedido enviado: o dono aceita em Farmácia, no ícone '
            'de pessoas. Depois leia a etiqueta de novo.',
        'accepted' => 'Você já usa essa farmácia: leia a etiqueta de novo.',
        _ => 'Etiqueta não encontrada: talvez a caixa tenha sido apagada.',
      });
    } catch (e) {
      showToast('Não deu para pedir', body: '$e', error: true);
    }
  }

  void _labels({MedPackage? only}) {
    if (_data.medications.every((m) => _data.packagesOf(m).isEmpty)) {
      showToast('Cadastre um remédio e uma caixa primeiro');
      return;
    }
    Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => PharmacyLabelsScreen(data: _data, selected: only)));
  }

  Future<void> _newPackage(Medication med) async {
    final package = await PackageSheet.show(context, medication: med);
    if (package == null) return;
    showToast(
      'Caixa adicionada',
      body: '${med.name}, ${_data.packageLabel(package)}',
      success: true,
      actionLabel: 'Etiqueta',
      onAction: () {
        if (mounted) _labels(only: package);
      },
    );
  }

  Future<void> _add() => switch (_view) {
        _View.remedios => MedicationSheet.show(context),
        _View.doses => _dose(),
        _View.saude => _event(),
      };

  Future<void> _dose(
      {Medication? medication, MedPackage? package, MedDose? existing}) async {
    if (_data.medications.isEmpty && existing == null) {
      showToast('Cadastre um remédio primeiro');
      setState(() => _view = _View.remedios);
      return;
    }
    final dose = await DoseSheet.show(
      context,
      data: _data,
      medication: medication,
      package: package,
      existing: existing,
      person: _person ?? kMe,
    );
    if (dose == null) return;
    await _repo.save(dose);
    if (existing != null) return;
    final med = _data.medication(dose.medicationId);
    if (med == null) return;
    showToast(
      'Dose registrada',
      body: '${dose.person}: ${med.name}, ${med.doseLabel(dose.amount)}',
      success: true,
      actionLabel: 'Desfazer',
      onAction: () => _repo.archive(dose),
    );
  }

  Future<void> _event({HealthEvent? existing}) async {
    final event = await HealthEventSheet.show(
      context,
      data: _data,
      existing: existing,
      person: _person ?? kMe,
    );
    if (event != null) await _repo.save(event);
  }

  Future<void> _remove(PharmacyRow row, String what) async {
    await _repo.archive(row);
    showToast(
      'Removido',
      body: what,
      icon: Icons.delete_outline,
      actionLabel: 'Desfazer',
      onAction: () => _repo.save(row),
    );
  }

  Future<double?> _askAmount(String title, String message) async {
    final text = await askText(context, title, number: true, message: message);
    if (text == null) return null;
    final value = parseAmount(text);
    if (value == null || value < 0) {
      showToast('Número inválido', body: text, error: true);
      return null;
    }
    return value;
  }

  Future<void> _recount(Medication med, MedPackage package) async {
    final counted = await _askAmount('Contar ${med.name}',
        '${_data.packageLabel(package)}: quanto tem agora '
        '(${med.form.stockUnits})?');
    if (counted == null) return;
    final diff = counted - _data.packageStock(package);
    if (diff.abs() < 0.0001) return;
    await _repo.moveStock(package, diff, 'ajuste');
  }

  // --- Build ---

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([_repo.data, _repo.missingTable]),
      builder: (context, _) => Scaffold(
        backgroundColor: AppTheme.creamBackground,
        appBar: AppBar(
          title: const Text('Farmácia'),
          actions: [
            IconButton(
              tooltip: 'Quem usa a farmácia',
              icon: Badge(
                // Someone asked to join and is waiting for an answer.
                isLabelVisible: _data.members
                    .any((m) => !m.accepted && m.ownerId == _data.myId),
                child: const Icon(Icons.group_outlined),
              ),
              onPressed: () => PharmacyMembersSheet.show(context),
            ),
            IconButton(
              tooltip: 'Imprimir etiquetas QR',
              icon: const Icon(Icons.print_outlined),
              onPressed: _labels,
            ),
            if (hasQrScanner)
              IconButton(
                tooltip: 'Ler etiqueta QR',
                icon: const Icon(Icons.qr_code_scanner),
                onPressed: _scan,
              ),
          ],
        ),
        floatingActionButton: FloatingActionButton(
          tooltip: switch (_view) {
            _View.remedios => 'Novo remédio',
            _View.doses => 'Registrar dose',
            _View.saude => 'Registrar sintoma ou doença',
          },
          onPressed: _add,
          child: const Icon(Icons.add),
        ),
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_repo.missingTable.value)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                  child: Text(
                    'Farmácia ainda não ativada no servidor: rode a migração '
                    '068 no Supabase. O que você anotar fica guardado neste '
                    'aparelho.',
                    style:
                        AppTheme.caption.copyWith(color: Colors.red.shade400),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: SegmentedButton<_View>(
                  showSelectedIcon: false,
                  segments: [
                    for (final v in _View.values)
                      ButtonSegment(value: v, label: Text(v.label)),
                  ],
                  selected: {_view},
                  onSelectionChanged: (s) => setState(() => _view = s.first),
                  style: SegmentedButton.styleFrom(
                    foregroundColor: AppTheme.mediumBrown,
                    selectedBackgroundColor:
                        AppTheme.primaryOrange.withValues(alpha: 0.15),
                    selectedForegroundColor: AppTheme.primaryOrange,
                    visualDensity: VisualDensity.compact,
                  ),
                ),
              ),
              if (_view != _View.remedios && _data.people.length > 1)
                _buildPeople(),
              Expanded(
                child: RefreshIndicator(
                  color: AppTheme.primaryOrange,
                  onRefresh: _repo.sync,
                  child: _buildList(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPeople() {
    Widget chip(String label, String? person) => Padding(
          padding: const EdgeInsets.only(right: 8),
          child: HomeChoiceChip(
            label: label,
            selected: _person == person,
            onTap: () => setState(() => _person = person),
          ),
        );
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(20, 0, 12, 4),
      child: Row(children: [
        chip('Todos', null),
        for (final p in _data.people) chip(p, p),
      ]),
    );
  }

  Widget _buildList() {
    final rows = switch (_view) {
      _View.remedios => [
          for (final m in _data.medications) ...[
            () => _buildMedication(m),
            for (final p in _data.packagesOf(m)) () => _buildPackage(m, p),
          ],
        ],
      _View.doses => _buildDoses(),
      _View.saude => [
          for (final e in _data.events)
            if (_person == null || e.person == _person) () => _buildEvent(e),
        ],
    };
    return ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 100),
      itemCount: rows.isEmpty ? 1 : rows.length,
      itemBuilder: (_, i) => rows.isEmpty ? _buildEmpty() : rows[i](),
    );
  }

  Widget _buildEmpty() {
    final (icon, title, hint) = switch (_view) {
      _View.remedios => (
          Icons.medication_outlined,
          'Nenhum remédio cadastrado',
          'Toque em + e conte o que tem em casa.'
        ),
      _View.doses => (
          Icons.schedule,
          'Nenhuma dose registrada',
          'Toque em + quando alguém tomar um remédio.'
        ),
      _View.saude => (
          Icons.monitor_heart_outlined,
          'Nada registrado',
          'Anote dores de cabeça, doenças e efeitos colaterais.'
        ),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 16),
      child: Column(
        children: [
          Icon(icon,
              size: 48, color: AppTheme.mediumBrown.withValues(alpha: 0.4)),
          const SizedBox(height: 12),
          Text(title,
              textAlign: TextAlign.center, style: AppTheme.sectionTitle),
          const SizedBox(height: 4),
          Text(hint,
              textAlign: TextAlign.center,
              style: AppTheme.bodyText.copyWith(color: AppTheme.mediumBrown)),
        ],
      ),
    );
  }

  /// A white rounded row; swipe left to remove when [onRemove] is given.
  Widget _buildTile({
    required String id,
    required IconData icon,
    required String title,
    required List<Widget> details,
    required VoidCallback onTap,
    Widget? trailing,
    VoidCallback? onRemove,
  }) {
    final tile = Material(
      color: AppTheme.white,
      borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
          child: Row(
            children: [
              Icon(icon, color: AppTheme.primaryOrange, size: 22),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: AppTheme.valueBold),
                    ...details,
                  ],
                ),
              ),
              ?trailing,
            ],
          ),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: onRemove == null
          ? tile
          : Dismissible(
              key: ValueKey(id),
              direction: DismissDirection.endToStart,
              onDismissed: (_) => onRemove(),
              background: Container(
                alignment: Alignment.centerRight,
                padding: const EdgeInsets.only(right: 20),
                decoration: BoxDecoration(
                  color: Colors.red.shade300,
                  borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
                ),
                child: const Icon(Icons.delete_outline, color: Colors.white),
              ),
              child: tile,
            ),
    );
  }

  Widget _detail(String text, {bool alert = false}) => Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Text(text,
            style: alert
                ? AppTheme.caption.copyWith(color: Colors.red.shade400)
                : AppTheme.caption),
      );

  Widget _buildMedication(Medication med) {
    final stock = _data.stockOf(med);
    final packages = _data.packagesOf(med).length;
    final last =
        _data.doses.where((d) => d.medicationId == med.id).firstOrNull;
    return _buildTile(
      id: med.id,
      icon: med.form.icon,
      title: med.label,
      onTap: () => MedicationSheet.show(context, existing: med),
      details: [
        _detail(
          packages == 0
              ? 'Nenhuma caixa em casa'
              : 'Restam ${formatAmount(stock)} ${med.form.stockUnits}'
                  '${packages > 1 ? ' em $packages caixas' : ''}',
          alert: stock <= (med.lowStock ?? 0),
        ),
        if (last != null)
          _detail('Última: ${last.person}, ${formatMoment(last.takenAt)}'),
      ],
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextButton(
            onPressed: () => _dose(medication: med),
            style: TextButton.styleFrom(
                foregroundColor: AppTheme.primaryOrange),
            child: const Text('Tomar'),
          ),
          PopupMenuButton<VoidCallback>(
            icon: Icon(Icons.more_vert, color: AppTheme.mediumBrown),
            onSelected: (action) => action(),
            itemBuilder: (_) => [
              PopupMenuItem(
                  value: () => _newPackage(med),
                  child: const Text('Nova caixa ou frasco')),
              PopupMenuItem(
                  value: () => _remove(med, med.label),
                  child: const Text('Remover remédio')),
            ],
          ),
        ],
      ),
    );
  }

  /// A box or bottle, indented under its medicine.
  Widget _buildPackage(Medication med, MedPackage package) {
    final stock = _data.packageStock(package);
    final expires = package.expiresOn;
    final expiryDate = expires == null
        ? ''
        : '${formatDayMonth(expires)}/${expires.year}';
    final label = _data.packageLabel(package);
    return Padding(
      padding: const EdgeInsets.only(left: 24),
      child: _buildTile(
        id: package.id,
        icon: Icons.qr_code_2,
        title: label,
        onTap: () =>
            PackageSheet.show(context, medication: med, existing: package),
        details: [
          _detail(
            stock < -0.0001
                ? 'Estoque negativo: conte de novo'
                : 'Restam ${formatAmount(stock)} ${med.form.stockUnits}',
            alert: stock < 0.0001,
          ),
          if (expires != null)
            expires.isBefore(today())
                ? _detail('Vencido em $expiryDate', alert: true)
                : _detail('Vence em $expiryDate',
                    alert: expires.isBefore(today().add(_expiryWarning))),
        ],
        trailing: PopupMenuButton<VoidCallback>(
          icon: Icon(Icons.more_vert, color: AppTheme.mediumBrown),
          onSelected: (action) => action(),
          itemBuilder: (_) => [
            PopupMenuItem(
                value: () => _dose(medication: med, package: package),
                child: const Text('Tomar desta')),
            PopupMenuItem(
                value: () => _labels(only: package),
                child: const Text('Imprimir etiqueta')),
            PopupMenuItem(
                value: () => _recount(med, package),
                child: const Text('Corrigir contagem')),
            PopupMenuItem(
                value: () => _remove(package, '${med.name}, $label'),
                child: const Text('Acabou ou foi descartada')),
          ],
        ),
      ),
    );
  }

  List<Widget Function()> _buildDoses() {
    final rows = <Widget Function()>[];
    String? day;
    for (final d in _data.doses) {
      if (_person != null && d.person != _person) continue;
      final word = formatDayWord(d.takenAt);
      if (word != day) {
        day = word;
        rows.add(() => Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 8),
              child: Text('${word[0].toUpperCase()}${word.substring(1)}',
                  style: AppTheme.valueBold),
            ));
      }
      rows.add(() => _buildDose(d));
    }
    return rows;
  }

  Widget _buildDose(MedDose dose) {
    final med = _data.medication(dose.medicationId);
    final name = med?.label ?? 'Remédio';
    final package = _data.package(dose.packageId);
    return _buildTile(
      id: dose.id,
      icon: med?.form.icon ?? Icons.medication,
      title: name,
      onTap: () => _dose(existing: dose),
      onRemove: () => _remove(dose, '$name, ${dose.person}'),
      details: [
        _detail([
          formatMoment(dose.takenAt).split(' ').last,
          dose.person,
          if (med != null) med.doseLabel(dose.amount),
        ].join(' · ')),
        _detail(package == null
            ? 'Fora do estoque'
            : _data.packageLabel(package)),
        if (dose.reason != null) _detail(dose.reason!),
      ],
    );
  }

  Widget _buildEvent(HealthEvent event) {
    final med = _data.medication(event.medicationId);
    final ended = event.endedAt;
    return _buildTile(
      id: event.id,
      icon: event.kind.icon,
      title: event.title,
      onTap: () => _event(existing: event),
      onRemove: () => _remove(event, '${event.title}, ${event.person}'),
      details: [
        _detail([
          event.person,
          event.kind.label,
          if (event.severity != null) kSeverities[event.severity! - 1],
          if (med != null) med.name,
        ].join(' · ')),
        _detail(ended == null
            ? 'Desde ${formatMoment(event.startedAt)}'
            : 'De ${formatMoment(event.startedAt)} até ${formatMoment(ended)}'),
        if (event.notes != null) _detail(event.notes!),
      ],
      trailing: ended != null
          ? null
          : TextButton(
              onPressed: () => _repo.save(event.ended(DateTime.now())),
              style: TextButton.styleFrom(
                  foregroundColor: AppTheme.primaryOrange),
              child: const Text('Passou'),
            ),
    );
  }
}
