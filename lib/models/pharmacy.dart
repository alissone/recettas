import 'package:flutter/material.dart';

/// The account's owner in `person` fields; everyone else is a plain name.
const String kMe = 'Eu';

/// "1,5", "20": up to two decimals, comma, no trailing zeros.
String formatAmount(double v) {
  final s = v.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
  return (s == '-0' ? '0' : s).replaceAll('.', ',');
}

/// "1,5" or "1.5" -> 1.5; null when it isn't a number.
double? parseAmount(String text) =>
    double.tryParse(text.trim().replaceAll(',', '.'));

DateTime? _date(Object? v) =>
    v == null ? null : DateTime.parse(v as String).toLocal();

double? _num(Object? v) => (v as num?)?.toDouble();

/// Something kept in one of the Farmácia tables (migrations 067, 068).
abstract class PharmacyRow {
  String get table;
  String get id;

  /// The row it belongs to, whose pharmacy it goes in.
  String? get parentId;
  Map<String, dynamic> toJson();
}

/// Someone who shares a pharmacy, or asked to (pharmacy_members).
class PharmacyMember {
  final String id;
  final String ownerId;
  final String memberId;
  final String ownerName;
  final String memberName;
  final bool accepted;

  const PharmacyMember({
    required this.id,
    required this.ownerId,
    required this.memberId,
    required this.ownerName,
    required this.memberName,
    required this.accepted,
  });

  factory PharmacyMember.fromJson(Map<String, dynamic> json) => PharmacyMember(
        id: json['id'] as String,
        ownerId: json['owner_id'] as String,
        memberId: json['member_id'] as String,
        ownerName: json['owner_name'] as String,
        memberName: json['member_name'] as String,
        accepted: json['status'] == 'accepted',
      );
}

/// How a medicine comes (medications.form).
enum MedForm {
  comprimido('Comprimido', 'comprimido', 'comprimidos', Icons.medication),
  capsula('Cápsula', 'cápsula', 'cápsulas', Icons.medication),
  liquido('Líquido', 'ml', 'ml', Icons.medication_liquid),
  gotas('Gotas', 'gota', 'gotas', Icons.water_drop_outlined),
  outro('Outro', 'unidade', 'unidades', Icons.medical_services_outlined);

  final String label;

  /// What a dose is counted in.
  final String unit;
  final String units;
  final IconData icon;
  const MedForm(this.label, this.unit, this.units, this.icon);

  /// What the stock is counted in: drops come in a bottle of ml.
  String get stockUnits => this == gotas ? 'ml' : units;

  static MedForm fromKey(Object? key) =>
      values.firstWhere((f) => f.name == key, orElse: () => comprimido);
}

class Medication implements PharmacyRow {
  @override
  final String id;
  final String name;
  final String? activeIngredient;
  final String? strength;
  final MedForm form;
  final double dropsPerMl;
  final double? defaultDose;
  final double? minIntervalHours;
  final double? lowStock;
  final String? leaflet;
  final String? notes;
  final DateTime? archivedAt;
  final DateTime createdAt;

  const Medication({
    required this.id,
    required this.name,
    this.activeIngredient,
    this.strength,
    this.form = MedForm.comprimido,
    this.dropsPerMl = 20,
    this.defaultDose,
    this.minIntervalHours,
    this.lowStock,
    this.leaflet,
    this.notes,
    this.archivedAt,
    required this.createdAt,
  });

  @override
  String get table => 'medications';
  @override
  String? get parentId => null;

  String get label =>
      (strength ?? '').isEmpty ? name : '$name $strength';

  /// A dose (pills, ml, drops) in the stock unit, and back.
  double toStock(double dose) =>
      form == MedForm.gotas ? dose / dropsPerMl : dose;
  double fromStock(double amount) =>
      form == MedForm.gotas ? amount * dropsPerMl : amount;

  /// "2 comprimidos", "20 gotas", from an amount in the stock unit.
  String doseLabel(double amount) {
    final dose = fromStock(amount);
    return '${formatAmount(dose)} ${dose < 1.995 ? form.unit : form.units}';
  }

  /// Whether both have the same drug, so their doses add up.
  bool sameDrug(Medication other) {
    if (other.id == id) return true;
    final mine = (activeIngredient ?? '').trim().toLowerCase();
    return mine.isNotEmpty &&
        mine == (other.activeIngredient ?? '').trim().toLowerCase();
  }

  factory Medication.fromJson(Map<String, dynamic> json) => Medication(
        id: json['id'] as String,
        name: json['name'] as String,
        activeIngredient: json['active_ingredient'] as String?,
        strength: json['strength'] as String?,
        form: MedForm.fromKey(json['form']),
        dropsPerMl: _num(json['drops_per_ml']) ?? 20,
        defaultDose: _num(json['default_dose']),
        minIntervalHours: _num(json['min_interval_hours']),
        lowStock: _num(json['low_stock']),
        leaflet: json['leaflet'] as String?,
        notes: json['notes'] as String?,
        archivedAt: _date(json['archived_at']),
        createdAt: _date(json['created_at'])!,
      );

  @override
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'active_ingredient': activeIngredient,
        'strength': strength,
        'form': form.name,
        'drops_per_ml': dropsPerMl,
        'default_dose': defaultDose,
        'min_interval_hours': minIntervalHours,
        'low_stock': lowStock,
        'leaflet': leaflet,
        'notes': notes,
        'archived_at': archivedAt?.toUtc().toIso8601String(),
        'created_at': createdAt.toUtc().toIso8601String(),
      };
}

/// One box or bottle of a medicine, with its own stock and QR label.
class MedPackage implements PharmacyRow {
  @override
  final String id;
  final String medicationId;

  /// Where it is kept ("Cozinha").
  final String? place;

  /// Midnight of the day printed on the box.
  final DateTime? expiresOn;

  /// Finished or thrown away.
  final DateTime? archivedAt;
  final DateTime createdAt;

  const MedPackage({
    required this.id,
    required this.medicationId,
    this.place,
    this.expiresOn,
    this.archivedAt,
    required this.createdAt,
  });

  @override
  String get table => 'medication_packages';
  @override
  String get parentId => medicationId;

  factory MedPackage.fromJson(Map<String, dynamic> json) => MedPackage(
        id: json['id'] as String,
        medicationId: json['medication_id'] as String,
        place: json['place'] as String?,
        expiresOn: json['expires_on'] == null
            ? null
            : DateTime.parse(json['expires_on'] as String),
        archivedAt: _date(json['archived_at']),
        createdAt: _date(json['created_at'])!,
      );

  @override
  Map<String, dynamic> toJson() => {
        'id': id,
        'medication_id': medicationId,
        'place': place,
        'expires_on': expiresOn?.toIso8601String().substring(0, 10),
        'archived_at': archivedAt?.toUtc().toIso8601String(),
        'created_at': createdAt.toUtc().toIso8601String(),
      };
}

/// What was in a package ('compra') or a recount ('ajuste', can be
/// negative).
class StockMove implements PharmacyRow {
  @override
  final String id;
  final String packageId;
  final double amount;
  final String reason;
  final DateTime createdAt;

  const StockMove({
    required this.id,
    required this.packageId,
    required this.amount,
    this.reason = 'compra',
    required this.createdAt,
  });

  @override
  String get table => 'medication_stock_moves';
  @override
  String get parentId => packageId;

  factory StockMove.fromJson(Map<String, dynamic> json) => StockMove(
        id: json['id'] as String,
        packageId: json['package_id'] as String,
        amount: _num(json['amount'])!,
        reason: json['reason'] as String,
        createdAt: _date(json['created_at'])!,
      );

  @override
  Map<String, dynamic> toJson() => {
        'id': id,
        'package_id': packageId,
        'amount': amount,
        'reason': reason,
        'created_at': createdAt.toUtc().toIso8601String(),
      };
}

class MedDose implements PharmacyRow {
  @override
  final String id;
  final String medicationId;

  /// The package it came out of; null when it wasn't one at home, or was
  /// taken before the package was counted.
  final String? packageId;

  /// [kMe] for the signed-in user's own (PharmacyRepository works it out
  /// from medication_doses.taken_by).
  final String person;
  final DateTime takenAt;

  /// In the stock unit: see [Medication.doseLabel].
  final double amount;
  final String? reason;
  final DateTime createdAt;

  const MedDose({
    required this.id,
    required this.medicationId,
    this.packageId,
    this.person = kMe,
    required this.takenAt,
    required this.amount,
    this.reason,
    required this.createdAt,
  });

  @override
  String get table => 'medication_doses';
  @override
  String get parentId => medicationId;

  factory MedDose.fromJson(Map<String, dynamic> json) => MedDose(
        id: json['id'] as String,
        medicationId: json['medication_id'] as String,
        packageId: json['package_id'] as String?,
        person: json['person'] as String,
        takenAt: _date(json['taken_at'])!,
        amount: _num(json['amount'])!,
        reason: json['reason'] as String?,
        createdAt: _date(json['created_at'])!,
      );

  @override
  Map<String, dynamic> toJson() => {
        'id': id,
        'medication_id': medicationId,
        'package_id': packageId,
        'person': person,
        'taken_at': takenAt.toUtc().toIso8601String(),
        'amount': amount,
        'reason': reason,
        'created_at': createdAt.toUtc().toIso8601String(),
      };
}

/// What a health event is (health_events.kind).
enum HealthKind {
  sintoma('Sintoma', Icons.sick_outlined,
      ['Dor de cabeça', 'Febre', 'Enjoo', 'Tosse', 'Dor no corpo']),
  doenca('Doença', Icons.coronavirus_outlined,
      ['Gripe', 'Resfriado', 'Virose', 'Sinusite', 'Alergia']),
  efeito('Efeito colateral', Icons.warning_amber_outlined,
      ['Sono', 'Enjoo', 'Tontura', 'Dor no estômago', 'Coceira']);

  final String label;
  final IconData icon;
  final List<String> suggestions;
  const HealthKind(this.label, this.icon, this.suggestions);

  static HealthKind fromKey(Object? key) =>
      values.firstWhere((k) => k.name == key, orElse: () => sintoma);
}

const List<String> kSeverities = ['Leve', 'Média', 'Forte'];

class HealthEvent implements PharmacyRow {
  @override
  final String id;
  final String person;
  final HealthKind kind;
  final String title;

  /// 1 to 3, naming [kSeverities].
  final int? severity;
  final DateTime startedAt;

  /// Null: still going on.
  final DateTime? endedAt;
  final String? medicationId;
  final String? notes;
  final DateTime createdAt;

  const HealthEvent({
    required this.id,
    this.person = kMe,
    this.kind = HealthKind.sintoma,
    required this.title,
    this.severity,
    required this.startedAt,
    this.endedAt,
    this.medicationId,
    this.notes,
    required this.createdAt,
  });

  @override
  String get table => 'health_events';

  /// Never in a shared pharmacy: always the account's own.
  @override
  String? get parentId => null;

  HealthEvent ended(DateTime at) =>
      HealthEvent.fromJson({...toJson(), 'ended_at': at.toUtc().toIso8601String()});

  factory HealthEvent.fromJson(Map<String, dynamic> json) => HealthEvent(
        id: json['id'] as String,
        person: json['person'] as String,
        kind: HealthKind.fromKey(json['kind']),
        title: json['title'] as String,
        severity: (json['severity'] as num?)?.toInt(),
        startedAt: _date(json['started_at'])!,
        endedAt: _date(json['ended_at']),
        medicationId: json['medication_id'] as String?,
        notes: json['notes'] as String?,
        createdAt: _date(json['created_at'])!,
      );

  @override
  Map<String, dynamic> toJson() => {
        'id': id,
        'person': person,
        'kind': kind.name,
        'title': title,
        'severity': severity,
        'started_at': startedAt.toUtc().toIso8601String(),
        'ended_at': endedAt?.toUtc().toIso8601String(),
        'medication_id': medicationId,
        'notes': notes,
        'created_at': createdAt.toUtc().toIso8601String(),
      };
}

/// A medicine and the package a dose of it comes from.
typedef DoseSource = ({Medication medication, MedPackage? package});

/// Everything in the Farmácia, with what is worked out from it. Same rules
/// as transcriber/bot_health.py.
class PharmacyData {
  /// Requests to the user's pharmacy and theirs to others included.
  final List<PharmacyMember> members;

  /// Removed ones included: old doses still name them.
  final List<Medication> allMedications;

  /// Finished ones included, oldest first.
  final List<MedPackage> allPackages;
  final List<StockMove> moves;

  /// Newest first.
  final List<MedDose> doses;
  final List<HealthEvent> events;

  /// The signed-in user's account.
  final String? myId;

  const PharmacyData({
    this.myId,
    this.members = const [],
    this.allMedications = const [],
    this.allPackages = const [],
    this.moves = const [],
    this.doses = const [],
    this.events = const [],
  });

  List<Medication> get medications =>
      allMedications.where((m) => m.archivedAt == null).toList()
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  Medication? medication(String? id) =>
      allMedications.where((m) => m.id == id).firstOrNull;

  MedPackage? package(String? id) =>
      allPackages.where((p) => p.id == id).firstOrNull;

  /// The ones still in use, oldest first.
  List<MedPackage> packagesOf(Medication med) => [
        for (final p in allPackages)
          if (p.medicationId == med.id && p.archivedAt == null) p,
      ];

  /// "Caixa 2 · Cozinha". The number counts finished ones too, so a
  /// printed label stays right.
  String packageLabel(MedPackage package) {
    final n = allPackages
            .where((p) => p.medicationId == package.medicationId)
            .toList()
            .indexWhere((p) => p.id == package.id) +
        1;
    final place = (package.place ?? '').trim();
    return place.isEmpty ? 'Caixa $n' : 'Caixa $n · $place';
  }

  /// What is left in the package, in the stock unit. Below zero when more
  /// was taken than was ever in it: the count needs fixing.
  double packageStock(MedPackage package) {
    var total = 0.0;
    for (final m in moves) {
      if (m.packageId == package.id) total += m.amount;
    }
    for (final d in doses) {
      if (d.packageId == package.id) total -= d.amount;
    }
    return total;
  }

  double stockOf(Medication med) =>
      packagesOf(med).fold(0, (total, p) => total + packageStock(p));

  /// The package to use when nobody said which: the first to expire that
  /// still has something, else the newest.
  MedPackage? nextPackage(Medication med) {
    final packages = packagesOf(med);
    final left =
        packages.where((p) => packageStock(p) > 0.0001).toList();
    if (left.isEmpty) return packages.lastOrNull;
    final far = DateTime(9999);
    return left.reduce((a, b) =>
        (b.expiresOn ?? far).isBefore(a.expiresOn ?? far) ? b : a);
  }

  /// What a scanned label stands for. A finished package gives way to the
  /// medicine's next one, so a vitamins label outlives the bottles; in a
  /// [group] so does an empty one. Null: not in this pharmacy.
  DoseSource? sourceFor(String packageId, {bool group = false}) {
    final scanned = package(packageId);
    final med = medication(scanned?.medicationId);
    if (scanned == null || med == null || med.archivedAt != null) return null;
    final usable = scanned.archivedAt == null &&
        (!group || packageStock(scanned) > 0.0001);
    return (medication: med, package: usable ? scanned : nextPackage(med));
  }

  /// [kMe] first, then the people who share the pharmacy and the names in
  /// use.
  List<String> get people {
    final byKey = {kMe.toLowerCase(): kMe};
    for (final name in [
      for (final m in members)
        if (m.accepted) m.memberId == myId ? m.ownerName : m.memberName,
      ...doses.map((d) => d.person),
      ...events.map((e) => e.person),
    ]) {
      byKey.putIfAbsent(name.toLowerCase(), () => name);
    }
    return byKey.values.toList();
  }

  /// The person's last dose of [med] up to [at], or of another medicine
  /// with the same active ingredient. [except]: the dose being edited.
  MedDose? lastDose(Medication med, String person,
      {required DateTime at, String? except}) {
    MedDose? last;
    for (final d in doses) {
      if (d.id == except || d.person != person || d.takenAt.isAfter(at)) {
        continue;
      }
      if (last != null && !d.takenAt.isAfter(last.takenAt)) continue;
      final other = medication(d.medicationId);
      if (other != null && med.sameDrug(other)) last = d;
    }
    return last;
  }

  /// When [person] may take [med] again, if a dose at [at] is too early.
  /// The stricter of the two medicines' intervals counts.
  DateTime? tooEarlyUntil(Medication med, String person,
      {required DateTime at, String? except}) {
    final last = lastDose(med, person, at: at, except: except);
    if (last == null) return null;
    final hours = [
      med.minIntervalHours ?? 0,
      medication(last.medicationId)?.minIntervalHours ?? 0,
    ].reduce((a, b) => a > b ? a : b);
    final until = last.takenAt.add(Duration(minutes: (hours * 60).round()));
    return until.isAfter(at) ? until : null;
  }
}
