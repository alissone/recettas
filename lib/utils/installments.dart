/// Installment purchases ("Sofá sala 1/10"): adding one in the app also
/// adds the following installments, one a month, with the same value
/// (ListsRepository.addPurchase).
///
/// Same rule as scripts/gerar_parcelas.py, which did it once for the old
/// purchases (keep the two in step).
library;

/// The installment n/m at the end of a name, optionally followed by the
/// people, as the standard names put them: "Academia 7/12 (Carol)".
final _installment =
    RegExp(r'^(.*?)\s*\b(\d{1,2})\s*/\s*(\d{1,2})(\s*\([^)]*\))?\s*$');

class Installment {
  /// The name around the installment: "Academia" and "(Carol)".
  final String before;
  final String after;
  final int number;
  final int total;

  const Installment(this.before, this.number, this.total, this.after);

  /// The installment of [item], or null when its name doesn't end in
  /// one (n/m with 1 <= n <= m, m >= 2; "presente 25/12" is a date).
  static Installment? parse(String item) {
    final m = _installment.firstMatch(item);
    if (m == null) return null;
    final n = int.parse(m.group(2)!);
    final total = int.parse(m.group(3)!);
    if (n < 1 || n > total || total < 2) return null;
    return Installment(
      m.group(1)!.trim(),
      n,
      total,
      (m.group(4) ?? '').trim(),
    );
  }

  /// The same name with installment [k]: "Academia 8/12 (Carol)".
  String title(int k) =>
      [before, '$k/$total', after].where((s) => s.isNotEmpty).join(' ');

  /// Whether [other] is an installment of the same purchase: same name
  /// (ignoring case and spaces) and the same number of installments.
  bool sameAs(Installment other) =>
      total == other.total &&
      _norm(before) == _norm(other.before) &&
      _norm(after) == _norm(other.after);

  static String _norm(String s) =>
      s.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).join(' ');
}

/// Same day [months] later, or the month's last day when it is shorter
/// (Jan 31 + 1 -> Feb 28). Dates as yyyy-MM-dd.
String addMonths(String isoDate, int months) {
  final d = DateTime.parse(isoDate);
  final first = DateTime(d.year, d.month + months, 1);
  final lastDay = DateTime(first.year, first.month + 1, 0).day;
  final day = d.day > lastDay ? lastDay : d.day;
  return '${first.year.toString().padLeft(4, '0')}-'
      '${first.month.toString().padLeft(2, '0')}-'
      '${day.toString().padLeft(2, '0')}';
}

/// The installments to add after [item] bought on [date]: (title, date)
/// for every k in n+1..m whose title isn't among [existing] (the owner's
/// other purchase names), so a list already filled in isn't doubled.
List<(String, String)> followingInstallments(
  String item,
  String date,
  Iterable<String> existing,
) {
  final base = Installment.parse(item);
  if (base == null || base.number >= base.total) return const [];
  final have = <int>{};
  for (final name in existing) {
    final other = Installment.parse(name);
    if (other != null && other.sameAs(base)) have.add(other.number);
  }
  return [
    for (var k = base.number + 1; k <= base.total; k++)
      if (!have.contains(k)) (base.title(k), addMonths(date, k - base.number)),
  ];
}
