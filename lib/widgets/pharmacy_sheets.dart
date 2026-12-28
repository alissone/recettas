import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_theme.dart';
import '../models/pharmacy.dart';
import '../services/pharmacy_repository.dart';
import '../utils/dates.dart';
import 'app_banner.dart';
import 'home_item_sheet.dart' show HomeChoiceChip;

/// "hoje 14:30", "ontem 08:00", "05/03 21:15" (with the year when it's
/// another one).
String formatMoment(DateTime d) {
  final time = '${d.hour.toString().padLeft(2, '0')}:'
      '${d.minute.toString().padLeft(2, '0')}';
  return '${formatDayWord(d)} $time';
}

String formatDayWord(DateTime d) {
  final now = today();
  final day = DateTime(d.year, d.month, d.day);
  if (day == now) return 'hoje';
  if (day == DateTime(now.year, now.month, now.day - 1)) return 'ontem';
  return formatDayMonth(d) + (d.year == now.year ? '' : '/${d.year}');
}

Future<T?> _showSheet<T>(BuildContext context, Widget sheet) =>
    showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppTheme.creamBackground,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(AppTheme.radiusLarge)),
      ),
      builder: (_) => sheet,
    );

InputDecoration _fieldDecoration(String label, {String? hint}) =>
    InputDecoration(
      labelText: label,
      hintText: hint,
      filled: true,
      fillColor: AppTheme.white,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
        borderSide: BorderSide.none,
      ),
    );

/// The common frame: title, fields, save button.
class _SheetFrame extends StatelessWidget {
  final String title;
  final List<Widget> children;
  final VoidCallback? onSave;

  const _SheetFrame(
      {required this.title, required this.children, required this.onSave});

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
          20, 20, 20, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: AppTheme.sectionTitle),
          const SizedBox(height: 12),
          ...children,
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: onSave,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primaryOrange,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              child: const Text('Salvar'),
            ),
          ),
        ],
      ),
    );
  }
}

Widget _label(String text) => Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 8),
      child: Text(text, style: AppTheme.caption),
    );

Widget _chips(List<Widget> children) =>
    Wrap(spacing: 8, runSpacing: 8, children: children);

Widget _amountField(TextEditingController controller, String label,
        {ValueChanged<String>? onChanged, bool autofocus = false}) =>
    TextField(
      controller: controller,
      autofocus: autofocus,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      onChanged: onChanged,
      decoration: _fieldDecoration(label),
    );

/// The names in use plus "Outra pessoa".
class _PersonPicker extends StatelessWidget {
  final List<String> people;
  final String selected;
  final ValueChanged<String> onChanged;

  const _PersonPicker({
    required this.people,
    required this.selected,
    required this.onChanged,
  });

  Future<void> _new(BuildContext context) async {
    final name = await askText(context, 'Quem?');
    if (name == null) return;
    // As already spelled, when it's someone known.
    onChanged(people.firstWhere((p) => p.toLowerCase() == name.toLowerCase(),
        orElse: () => name));
  }

  @override
  Widget build(BuildContext context) {
    return _chips([
      for (final p in {...people, selected})
        HomeChoiceChip(
            label: p, selected: p == selected, onTap: () => onChanged(p)),
      HomeChoiceChip(
          label: 'Outra pessoa', icon: Icons.add, onTap: () => _new(context)),
    ]);
  }
}

/// Asks for one line of text; null when dismissed or empty.
Future<String?> askText(BuildContext context, String title,
    {bool number = false, String? message}) async {
  final controller = TextEditingController();
  final text = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (message != null) Text(message),
          TextField(
            controller: controller,
            autofocus: true,
            keyboardType: number
                ? const TextInputType.numberWithOptions(decimal: true)
                : null,
            textCapitalization: TextCapitalization.words,
            onSubmitted: (v) => Navigator.pop(context, v),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, controller.text),
          child: const Text('OK'),
        ),
      ],
    ),
  );
  final trimmed = text?.trim() ?? '';
  return trimmed.isEmpty ? null : trimmed;
}

/// Day, then time. Never in the future: these are things that happened.
Future<DateTime?> _pickMoment(BuildContext context, DateTime current) async {
  final now = DateTime.now();
  final day = await showDatePicker(
    context: context,
    initialDate: current.isAfter(now) ? now : current,
    firstDate: DateTime(2000),
    lastDate: now,
  );
  if (day == null || !context.mounted) return null;
  final time = await showTimePicker(
      context: context, initialTime: TimeOfDay.fromDateTime(current));
  if (time == null) return null;
  final picked =
      DateTime(day.year, day.month, day.day, time.hour, time.minute);
  return picked.isAfter(now) ? now : picked;
}

class _MomentButton extends StatelessWidget {
  final DateTime value;
  final ValueChanged<DateTime> onChanged;

  const _MomentButton({required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      onPressed: () async {
        final picked = await _pickMoment(context, value);
        if (picked != null) onChanged(picked);
      },
      style: OutlinedButton.styleFrom(
        foregroundColor: AppTheme.lightBrown,
        side: BorderSide(color: AppTheme.borderOrange),
      ),
      icon: const Icon(Icons.schedule, size: 18),
      label: Text(formatMoment(value)),
    );
  }
}

// --- Medicine ---

/// Adds or edits a medicine; a new one also takes the count at home.
class MedicationSheet extends StatefulWidget {
  final Medication? existing;

  const MedicationSheet({super.key, this.existing});

  static Future<void> show(BuildContext context, {Medication? existing}) =>
      _showSheet(context, MedicationSheet(existing: existing));

  @override
  State<MedicationSheet> createState() => _MedicationSheetState();
}

class _MedicationSheetState extends State<MedicationSheet> {
  /// Anvisa's search for leaflets sent in by the manufacturers.
  static const _leafletSearch = 'https://consultas.anvisa.gov.br/#/bulario/';

  late final Medication? _old = widget.existing;
  late MedForm _form = _old?.form ?? MedForm.comprimido;
  DateTime? _expires;
  late final _name = TextEditingController(text: _old?.name);
  late final _ingredient = TextEditingController(text: _old?.activeIngredient);
  late final _strength = TextEditingController(text: _old?.strength);
  late final _drops =
      TextEditingController(text: formatAmount(_old?.dropsPerMl ?? 20));
  late final _dose = _number(_old?.defaultDose);
  late final _interval = _number(_old?.minIntervalHours);
  late final _low = _number(_old?.lowStock);
  late final _leaflet = TextEditingController(text: _old?.leaflet);
  late final _notes = TextEditingController(text: _old?.notes);
  final _stock = TextEditingController();
  final _place = TextEditingController();

  static TextEditingController _number(double? v) =>
      TextEditingController(text: v == null ? '' : formatAmount(v));

  @override
  void dispose() {
    for (final c in [
      _name, _ingredient, _strength, _drops, _dose, _interval, _low, //
      _leaflet, _notes, _stock, _place,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  static String? _text(TextEditingController c) =>
      c.text.trim().isEmpty ? null : c.text.trim();

  /// Above zero, or null.
  static double? _positive(TextEditingController c) {
    final v = parseAmount(c.text);
    return v != null && v > 0 ? v : null;
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) return;
    final low = parseAmount(_low.text);
    final med = Medication(
      id: _old?.id ?? PharmacyRepository.newId(),
      name: name,
      activeIngredient: _text(_ingredient),
      strength: _text(_strength),
      form: _form,
      dropsPerMl: _positive(_drops) ?? 20,
      defaultDose: _positive(_dose),
      minIntervalHours: _positive(_interval),
      lowStock: low != null && low >= 0 ? low : null,
      leaflet: _text(_leaflet),
      notes: _text(_notes),
      createdAt: _old?.createdAt ?? DateTime.now(),
    );
    final stock = _positive(_stock);
    final place = _text(_place);
    Navigator.pop(context);
    await PharmacyRepository.instance.save(med);
    if (_old == null && (stock != null || place != null || _expires != null)) {
      await _addPackage(med, stock: stock, place: place, expires: _expires);
    }
  }

  @override
  Widget build(BuildContext context) {
    const gap = SizedBox(height: 10);
    return _SheetFrame(
      title: _old == null ? 'Novo remédio' : 'Editar remédio',
      onSave: _save,
      children: [
        TextField(
          controller: _name,
          autofocus: _old == null,
          textCapitalization: TextCapitalization.sentences,
          decoration: _fieldDecoration('Nome', hint: 'Dipirona'),
        ),
        gap,
        Row(children: [
          Expanded(
            child: TextField(
              controller: _strength,
              decoration: _fieldDecoration('Concentração', hint: '500 mg'),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: _ingredient,
              textCapitalization: TextCapitalization.sentences,
              decoration: _fieldDecoration('Princípio ativo'),
            ),
          ),
        ]),
        // Changing it later would change what the saved amounts mean.
        if (_old == null) ...[
          _label('Forma'),
          _chips([
            for (final f in MedForm.values)
              HomeChoiceChip(
                label: f.label,
                icon: f.icon,
                selected: _form == f,
                onTap: () => setState(() => _form = f),
              ),
          ]),
          if (_form == MedForm.gotas) ...[
            gap,
            _amountField(_drops, 'Gotas por ml (veja na bula)'),
          ],
          _label('Primeira caixa ou frasco (depois dá para pôr outras)'),
          _amountField(_stock, 'Quanto tem nela (${_form.stockUnits})'),
          gap,
          _placeField(_place),
          gap,
          _ExpiryPicker(
            value: _expires,
            onChanged: (d) => setState(() => _expires = d),
          ),
          gap,
        ],
        gap,
        Row(children: [
          Expanded(
              child: _amountField(_dose, 'Dose usual (${_form.units})')),
          const SizedBox(width: 10),
          Expanded(child: _amountField(_interval, 'Intervalo mínimo (h)')),
        ]),
        gap,
        _amountField(_low, 'Avisar quando restar (${_form.stockUnits})'),
        _label('Bula do fabricante (o assistente consulta)'),
        TextField(
          controller: _leaflet,
          minLines: 2,
          maxLines: 6,
          decoration: _fieldDecoration('Cole o texto da bula'),
        ),
        TextButton.icon(
          onPressed: () => launchUrl(Uri.parse(_leafletSearch),
              mode: LaunchMode.externalApplication),
          icon: const Icon(Icons.open_in_new, size: 16),
          label: const Text('Procurar no bulário da Anvisa'),
        ),
        TextField(
          controller: _notes,
          minLines: 1,
          maxLines: 4,
          textCapitalization: TextCapitalization.sentences,
          decoration: _fieldDecoration('Observações'),
        ),
      ],
    );
  }
}

// --- Package ---

/// Saves a new package with what is in it.
Future<MedPackage> _addPackage(Medication med,
    {double? stock, String? place, DateTime? expires}) async {
  final repo = PharmacyRepository.instance;
  final package = MedPackage(
    id: PharmacyRepository.newId(),
    medicationId: med.id,
    place: place,
    expiresOn: expires,
    createdAt: DateTime.now(),
  );
  await repo.save(package);
  if (stock != null) await repo.moveStock(package, stock, 'compra');
  return package;
}

Widget _placeField(TextEditingController controller) => TextField(
      controller: controller,
      textCapitalization: TextCapitalization.sentences,
      decoration: _fieldDecoration('Onde fica', hint: 'Cozinha, bolsa...'),
    );

class _ExpiryPicker extends StatelessWidget {
  final DateTime? value;
  final ValueChanged<DateTime?> onChanged;

  const _ExpiryPicker({required this.value, required this.onChanged});

  Future<void> _pick(BuildContext context) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: value ?? today(),
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked != null) onChanged(picked);
  }

  @override
  Widget build(BuildContext context) {
    final date = value;
    return _chips([
      HomeChoiceChip(
        label: date == null
            ? 'Validade'
            : 'Vence em ${formatDayMonth(date)}/${date.year}',
        icon: Icons.event_outlined,
        onTap: () => _pick(context),
      ),
      if (date != null)
        HomeChoiceChip(label: 'Limpar', onTap: () => onChanged(null)),
    ]);
  }
}

/// Another box or bottle of a medicine, or an existing one's place and
/// expiry date (its count is fixed with "Corrigir contagem").
class PackageSheet extends StatefulWidget {
  final Medication medication;
  final MedPackage? existing;

  const PackageSheet({super.key, required this.medication, this.existing});

  /// Pops the saved package.
  static Future<MedPackage?> show(BuildContext context,
          {required Medication medication, MedPackage? existing}) =>
      _showSheet(
          context, PackageSheet(medication: medication, existing: existing));

  @override
  State<PackageSheet> createState() => _PackageSheetState();
}

class _PackageSheetState extends State<PackageSheet> {
  late final MedPackage? _old = widget.existing;
  late DateTime? _expires = _old?.expiresOn;
  late final _place = TextEditingController(text: _old?.place);
  final _stock = TextEditingController();
  bool _saving = false;

  @override
  void dispose() {
    _place.dispose();
    _stock.dispose();
    super.dispose();
  }

  double? get _amount {
    final v = parseAmount(_stock.text);
    return v != null && v > 0 ? v : null;
  }

  Future<void> _save() async {
    if (_saving) return; // a second tap would add a second box
    _saving = true;
    final navigator = Navigator.of(context);
    final place = _place.text.trim().isEmpty ? null : _place.text.trim();
    final old = _old;
    final MedPackage package;
    if (old == null) {
      package = await _addPackage(widget.medication,
          stock: _amount, place: place, expires: _expires);
    } else {
      package = MedPackage(
        id: old.id,
        medicationId: old.medicationId,
        place: place,
        expiresOn: _expires,
        createdAt: old.createdAt,
      );
      await PharmacyRepository.instance.save(package);
    }
    if (mounted) navigator.pop(package);
  }

  @override
  Widget build(BuildContext context) {
    const gap = SizedBox(height: 10);
    final med = widget.medication;
    return _SheetFrame(
      title: _old == null ? 'Nova caixa de ${med.name}' : med.label,
      onSave: _old == null && _amount == null ? null : _save,
      children: [
        if (_old == null) ...[
          _amountField(_stock, 'Quanto tem nela (${med.form.stockUnits})',
              autofocus: true, onChanged: (_) => setState(() {})),
          gap,
        ],
        _placeField(_place),
        gap,
        _ExpiryPicker(
          value: _expires,
          onChanged: (d) => setState(() => _expires = d),
        ),
      ],
    );
  }
}

// --- Dose ---

/// Who took what, how much and when.
class DoseSheet extends StatefulWidget {
  final PharmacyData data;
  final Medication? medication;

  /// Whose label was scanned; null: the medicine's next one.
  final MedPackage? package;
  final MedDose? existing;
  final String person;

  const DoseSheet({
    super.key,
    required this.data,
    this.medication,
    this.package,
    this.existing,
    this.person = kMe,
  });

  /// Pops the dose to save.
  static Future<MedDose?> show(
    BuildContext context, {
    required PharmacyData data,
    Medication? medication,
    MedPackage? package,
    MedDose? existing,
    String person = kMe,
  }) =>
      _showSheet(
          context,
          DoseSheet(
              data: data,
              medication: medication,
              package: package,
              existing: existing,
              person: person));

  @override
  State<DoseSheet> createState() => _DoseSheetState();
}

class _DoseSheetState extends State<DoseSheet> {
  late final MedDose? _old = widget.existing;
  late Medication? _med =
      widget.medication ?? widget.data.medication(_old?.medicationId);
  late String _person = _old?.person ?? widget.person;
  late DateTime _takenAt = _old?.takenAt ?? DateTime.now();
  late MedPackage? _package = _old != null
      ? widget.data.package(_old.packageId)
      : widget.package ?? (_med == null ? null : widget.data.nextPackage(_med!));
  late final _amount = TextEditingController(text: _initialAmount());
  late final _reason = TextEditingController(text: _old?.reason);

  String _initialAmount() {
    final med = _med;
    if (_old != null && med != null) {
      return formatAmount(med.fromStock(_old.amount));
    }
    return _usualDose(med);
  }

  static String _usualDose(Medication? med) => med?.defaultDose != null
      ? formatAmount(med!.defaultDose!)
      : (med?.form == MedForm.gotas || med?.form == MedForm.liquido)
          ? ''
          : '1';

  @override
  void dispose() {
    _amount.dispose();
    _reason.dispose();
    super.dispose();
  }

  void _setTime(DateTime at) => setState(() {
        _takenAt = at;
        // Taken before the package was counted: already not in the count.
        if (_old == null && at.isBefore(_package?.createdAt ?? at)) {
          _package = null;
        }
      });

  double? get _dose {
    final v = parseAmount(_amount.text);
    return v != null && v > 0 ? v : null;
  }

  void _save() {
    final med = _med;
    final dose = _dose;
    if (med == null || dose == null) return;
    Navigator.pop(
      context,
      MedDose(
        id: _old?.id ?? PharmacyRepository.newId(),
        medicationId: med.id,
        packageId: _package?.id,
        person: _person,
        takenAt: _takenAt,
        amount: med.toStock(dose),
        reason: _reason.text.trim().isEmpty ? null : _reason.text.trim(),
        createdAt: _old?.createdAt ?? DateTime.now(),
      ),
    );
  }

  String? _warning(Medication med) {
    final until = widget.data
        .tooEarlyUntil(med, _person, at: _takenAt, except: _old?.id);
    if (until == null) return null;
    final last = widget.data
        .lastDose(med, _person, at: _takenAt, except: _old?.id)!;
    final name = widget.data.medication(last.medicationId)?.name ?? med.name;
    return 'Cedo demais: $_person tomou $name ${formatMoment(last.takenAt)}. '
        'Pelo intervalo cadastrado, a próxima é ${_soon(until)}.';
  }

  static String _soon(DateTime d) {
    final now = today();
    final time = formatMoment(d).split(' ').last;
    final day = DateTime(d.year, d.month, d.day);
    if (day == now) return 'hoje às $time';
    if (day == DateTime(now.year, now.month, now.day + 1)) {
      return 'amanhã às $time';
    }
    return '${formatDayMonth(d)} às $time';
  }

  @override
  Widget build(BuildContext context) {
    final med = _med;
    final warning = med == null ? null : _warning(med);
    return _SheetFrame(
      title: _old == null ? 'Registrar dose' : 'Editar dose',
      onSave: med == null || _dose == null ? null : _save,
      children: [
        if (widget.medication == null && _old == null)
          _chips([
            for (final m in widget.data.medications)
              HomeChoiceChip(
                label: m.label,
                icon: m.form.icon,
                selected: med?.id == m.id,
                onTap: () => setState(() {
                  _med = m;
                  _amount.text = _usualDose(m);
                  _package = widget.data.nextPackage(m);
                }),
              ),
          ])
        else
          Text(med?.label ?? '', style: AppTheme.valueBold),
        _label('Quem tomou'),
        _PersonPicker(
          people: widget.data.people,
          selected: _person,
          onChanged: (p) => setState(() => _person = p),
        ),
        _label('Quando'),
        _MomentButton(value: _takenAt, onChanged: _setTime),
        const SizedBox(height: 12),
        _amountField(
          _amount,
          'Quantidade${med == null ? '' : ' (${med.form.units})'}',
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _reason,
          textCapitalization: TextCapitalization.sentences,
          decoration:
              _fieldDecoration('Para quê? (opcional)', hint: 'Dor de cabeça'),
        ),
        if (med != null) ...[
          _label('De qual caixa'),
          _chips([
            for (final p in [
              ...widget.data.packagesOf(med),
              // The finished one an old dose came from.
              if (_package case final p? when p.archivedAt != null) p,
            ])
              HomeChoiceChip(
                label: '${widget.data.packageLabel(p)} '
                    '(${formatAmount(widget.data.packageStock(p))})',
                selected: _package?.id == p.id,
                onTap: () => setState(() => _package = p),
              ),
            HomeChoiceChip(
              label: 'Não descontar',
              selected: _package == null,
              onTap: () => setState(() => _package = null),
            ),
          ]),
        ],
        if (warning != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(warning,
                style: AppTheme.caption.copyWith(color: Colors.red.shade400)),
          ),
      ],
    );
  }
}

/// Several medicines taken at once, from a label that has them all: untick
/// what was skipped, adjust the amounts, save.
class GroupDoseSheet extends StatefulWidget {
  final PharmacyData data;

  /// One per medicine.
  final List<DoseSource> sources;

  const GroupDoseSheet({super.key, required this.data, required this.sources});

  /// Pops the doses to save.
  static Future<List<MedDose>?> show(
    BuildContext context, {
    required PharmacyData data,
    required List<DoseSource> sources,
  }) =>
      _showSheet(context, GroupDoseSheet(data: data, sources: sources));

  @override
  State<GroupDoseSheet> createState() => _GroupDoseSheetState();
}

class _GroupDoseSheetState extends State<GroupDoseSheet> {
  late final _taken = {for (final s in widget.sources) s.medication.id};
  late final _amounts = {
    for (final s in widget.sources)
      s.medication.id: TextEditingController(
          text: _DoseSheetState._usualDose(s.medication)),
  };
  String _person = kMe;
  DateTime _takenAt = DateTime.now();

  @override
  void dispose() {
    for (final c in _amounts.values) {
      c.dispose();
    }
    super.dispose();
  }

  List<DoseSource> get _chosen => widget.sources
      .where((s) => _taken.contains(s.medication.id))
      .toList();

  double? _dose(Medication m) {
    final v = parseAmount(_amounts[m.id]!.text);
    return v != null && v > 0 ? v : null;
  }

  void _save() {
    final now = DateTime.now();
    Navigator.pop(context, [
      for (final (medication: m, package: p) in _chosen)
        MedDose(
          id: PharmacyRepository.newId(),
          medicationId: m.id,
          // Taken before it was counted: already not in the count.
          packageId:
              p == null || _takenAt.isBefore(p.createdAt) ? null : p.id,
          person: _person,
          takenAt: _takenAt,
          amount: m.toStock(_dose(m)!),
          createdAt: now,
        ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final chosen = _chosen;
    final early = [
      for (final s in chosen)
        if (widget.data.tooEarlyUntil(s.medication, _person, at: _takenAt) !=
            null)
          s.medication.name,
    ];
    return _SheetFrame(
      title: 'Registrar doses',
      onSave: chosen.isEmpty || chosen.any((s) => _dose(s.medication) == null)
          ? null
          : _save,
      children: [
        for (final (medication: m, package: p) in widget.sources)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                Checkbox(
                  value: _taken.contains(m.id),
                  activeColor: AppTheme.primaryOrange,
                  onChanged: (v) => setState(() =>
                      v == true ? _taken.add(m.id) : _taken.remove(m.id)),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(m.label, style: AppTheme.bodyText),
                      if (p != null)
                        Text(widget.data.packageLabel(p),
                            style: AppTheme.caption),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 120,
                  child: _amountField(_amounts[m.id]!, m.form.units,
                      onChanged: (_) => setState(() {})),
                ),
              ],
            ),
          ),
        _label('Quem tomou'),
        _PersonPicker(
          people: widget.data.people,
          selected: _person,
          onChanged: (p) => setState(() => _person = p),
        ),
        _label('Quando'),
        _MomentButton(
          value: _takenAt,
          onChanged: (d) => setState(() => _takenAt = d),
        ),
        if (early.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              'Cedo demais pelo intervalo cadastrado: ${early.join(', ')}.',
              style: AppTheme.caption.copyWith(color: Colors.red.shade400),
            ),
          ),
      ],
    );
  }
}

// --- Who shares the pharmacy ---

class PharmacyMembersSheet extends StatelessWidget {
  const PharmacyMembersSheet({super.key});

  static Future<void> show(BuildContext context) =>
      _showSheet(context, const PharmacyMembersSheet());

  Future<void> _run(Future<void> Function() change) async {
    try {
      await change();
    } catch (e) {
      showToast('Não deu certo', body: '$e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final repo = PharmacyRepository.instance;
    Widget row(PharmacyMember m, String text, List<Widget> actions) => Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Row(children: [
            Expanded(child: Text(text, style: AppTheme.bodyText)),
            ...actions,
          ]),
        );
    TextButton remove(PharmacyMember m, String label) => TextButton(
        onPressed: () => _run(() => repo.removeMember(m)), child: Text(label));
    return ValueListenableBuilder<PharmacyData>(
      valueListenable: repo.data,
      builder: (context, data, _) => SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Quem usa a farmácia', style: AppTheme.sectionTitle),
            const SizedBox(height: 8),
            Text(
              'Para entrar, a pessoa lê a etiqueta QR de uma caixa no app '
              'dela e você aceita aqui. Ela vê remédios, caixas e doses de '
              'todos; sintomas e doenças continuam só de cada um.',
              style: AppTheme.caption,
            ),
            const SizedBox(height: 12),
            if (data.members.isEmpty)
              Text('Só você por enquanto.', style: AppTheme.bodyText),
            for (final m in data.members)
              if (m.memberId == data.myId)
                row(
                  m,
                  m.accepted
                      ? 'Você usa a farmácia de ${m.ownerName}'
                      : 'Esperando ${m.ownerName} aceitar',
                  [remove(m, m.accepted ? 'Sair' : 'Cancelar')],
                )
              else if (m.accepted)
                row(m, m.memberName, [remove(m, 'Remover')])
              else
                row(m, '${m.memberName} quer entrar', [
                  remove(m, 'Recusar'),
                  TextButton(
                    onPressed: () => _run(() => repo.accept(m)),
                    child: const Text('Aceitar'),
                  ),
                ]),
          ],
        ),
      ),
    );
  }
}

// --- Symptoms, illnesses, side effects ---

class HealthEventSheet extends StatefulWidget {
  final PharmacyData data;
  final HealthEvent? existing;
  final String person;

  const HealthEventSheet(
      {super.key, required this.data, this.existing, this.person = kMe});

  /// Pops the event to save.
  static Future<HealthEvent?> show(
    BuildContext context, {
    required PharmacyData data,
    HealthEvent? existing,
    String person = kMe,
  }) =>
      _showSheet(context,
          HealthEventSheet(data: data, existing: existing, person: person));

  @override
  State<HealthEventSheet> createState() => _HealthEventSheetState();
}

class _HealthEventSheetState extends State<HealthEventSheet> {
  late final HealthEvent? _old = widget.existing;
  late HealthKind _kind = _old?.kind ?? HealthKind.sintoma;
  late String _person = _old?.person ?? widget.person;
  late int? _severity = _old?.severity;
  late DateTime _startedAt = _old?.startedAt ?? DateTime.now();
  late DateTime? _endedAt = _old?.endedAt;
  late String? _medicationId = _old?.medicationId;
  late final _title = TextEditingController(text: _old?.title);
  late final _notes = TextEditingController(text: _old?.notes);

  @override
  void dispose() {
    _title.dispose();
    _notes.dispose();
    super.dispose();
  }

  /// Names already used for this kind, then the usual ones.
  List<String> get _suggestions {
    final byKey = <String, String>{};
    for (final t in [
      ...widget.data.events.where((e) => e.kind == _kind).map((e) => e.title),
      ..._kind.suggestions,
    ]) {
      byKey.putIfAbsent(t.toLowerCase(), () => t);
    }
    return byKey.values.take(8).toList();
  }

  void _save() {
    final title = _title.text.trim();
    if (title.isEmpty) return;
    final ended = _endedAt;
    Navigator.pop(
      context,
      HealthEvent(
        id: _old?.id ?? PharmacyRepository.newId(),
        person: _person,
        kind: _kind,
        title: title,
        severity: _severity,
        startedAt: _startedAt,
        endedAt:
            ended != null && ended.isBefore(_startedAt) ? _startedAt : ended,
        medicationId: _kind == HealthKind.efeito ? _medicationId : null,
        notes: _notes.text.trim().isEmpty ? null : _notes.text.trim(),
        createdAt: _old?.createdAt ?? DateTime.now(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return _SheetFrame(
      title: _old == null ? 'O que aconteceu?' : 'Editar registro',
      onSave: _title.text.trim().isEmpty ? null : _save,
      children: [
        _chips([
          for (final k in HealthKind.values)
            HomeChoiceChip(
              label: k.label,
              icon: k.icon,
              selected: _kind == k,
              onTap: () => setState(() => _kind = k),
            ),
        ]),
        const SizedBox(height: 12),
        TextField(
          controller: _title,
          textCapitalization: TextCapitalization.sentences,
          onChanged: (_) => setState(() {}),
          decoration: _fieldDecoration('O quê?'),
        ),
        const SizedBox(height: 8),
        _chips([
          for (final s in _suggestions)
            HomeChoiceChip(
              label: s,
              selected: _title.text.trim().toLowerCase() == s.toLowerCase(),
              onTap: () => setState(() => _title.text = s),
            ),
        ]),
        if (_kind == HealthKind.efeito) ...[
          _label('De qual remédio?'),
          _chips([
            for (final m in widget.data.allMedications)
              if (m.archivedAt == null || m.id == _medicationId)
                HomeChoiceChip(
                  label: m.label,
                  selected: _medicationId == m.id,
                  onTap: () => setState(() =>
                      _medicationId = _medicationId == m.id ? null : m.id),
                ),
          ]),
        ],
        _label('Quem'),
        _PersonPicker(
          people: widget.data.people,
          selected: _person,
          onChanged: (p) => setState(() => _person = p),
        ),
        _label('Intensidade'),
        _chips([
          for (final (i, s) in kSeverities.indexed)
            HomeChoiceChip(
              label: s,
              selected: _severity == i + 1,
              onTap: () => setState(
                  () => _severity = _severity == i + 1 ? null : i + 1),
            ),
        ]),
        _label('Começou'),
        _MomentButton(
          value: _startedAt,
          onChanged: (d) => setState(() => _startedAt = d),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('Já passou', style: AppTheme.bodyText),
          value: _endedAt != null,
          activeThumbColor: AppTheme.primaryOrange,
          onChanged: (v) =>
              setState(() => _endedAt = v ? DateTime.now() : null),
        ),
        if (_endedAt != null)
          _MomentButton(
            value: _endedAt!,
            onChanged: (d) => setState(() => _endedAt = d),
          ),
        const SizedBox(height: 12),
        TextField(
          controller: _notes,
          minLines: 1,
          maxLines: 4,
          textCapitalization: TextCapitalization.sentences,
          decoration: _fieldDecoration('Observações'),
        ),
      ],
    );
  }
}
