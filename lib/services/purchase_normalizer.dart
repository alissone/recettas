import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

/// Standard purchase names (Compras > Padronizar nomes): the products in
/// assets/purchase_names.json, matched by regex, so the same thing bought
/// under six descriptions ("Leite em Po CCGL", "leite em pó 200g", ...)
/// gets one name.
///
/// The item is folded (lowercase, no accents), and its count ("2 pães",
/// "x4", "dois"), installment ("7/12") and people (Carol, Alisson, Alice)
/// are set aside before matching; they come back after the name:
/// "2 pães Carol" -> "Pão x2 (Carol)". The first product with a matching
/// pattern wins; an item no product matches is left as it is.
///
/// Same algorithm as scripts/purchase_names.py (keep the two in step): the
/// PC worker uses it on receipt items and scripts/padronizar_gastos.py on
/// old purchases.
class PurchaseNormalizer {
  PurchaseNormalizer._(this._products);

  static const asset = 'assets/purchase_names.json';

  final List<_Product> _products;

  static PurchaseNormalizer? _instance;

  static Future<PurchaseNormalizer> load() async =>
      _instance ??= PurchaseNormalizer.fromJson(
          jsonDecode(await rootBundle.loadString(asset)));

  factory PurchaseNormalizer.fromJson(Map<String, dynamic> json) =>
      PurchaseNormalizer._([
        for (final p in json['produtos'] as List)
          _Product(
            p['nome'] as String,
            [for (final rx in p['padroes'] as List) RegExp(rx as String)],
            size: p['tamanho'] == null ? null : measure(p['tamanho']),
            ifWeight: p['se_peso'],
            ifVolume: p['se_volume'],
          ),
      ]);

  /// Number of standard products.
  int get length => _products.length;

  /// The standard name for [item], or null when no product matches.
  String? normalize(String item) {
    final found = resolve(item);
    if (found == null) return null;
    final (name, qty, installment, people) = found;
    final b = StringBuffer(name);
    if (qty > 1) b.write(' x$qty');
    if (installment != null) b.write(' $installment');
    if (people.isNotEmpty) b.write(' (${people.join(', ')})');
    return b.toString();
  }

  /// The standard product for an already folded key, or null.
  String? product(String key) {
    for (final p in _products) {
      if (p.patterns.any((rx) => rx.hasMatch(key))) return p.name;
    }
    return null;
  }

  /// (product, count, installment, people), or null. A weight/volume in
  /// the name picks the product's form (leite 1l / leite 400g) and counts
  /// packages: "leite 2l" -> ("Leite", 2, ...).
  (String, int, String?, List<String>)? resolve(String item) {
    var (key, qty, installment, people) = split(item);
    var name = product(key);
    if (name == null) return null;
    final byName = {for (final p in _products) p.name: p};
    var rule = byName[name]!;
    final size = measure(fold(item));
    if (size != null && rule.size != null && size.$2 != rule.size!.$2) {
      final other = size.$2 == 'g' ? rule.ifWeight : rule.ifVolume;
      if (other != null && byName.containsKey(other)) {
        name = other;
        rule = byName[other]!;
      }
    }
    if (size != null && rule.size != null && size.$2 == rule.size!.$2) {
      final ratio = size.$1 / rule.size!.$1;
      if (ratio >= 2 && (ratio - ratio.round()).abs() < 1e-6) {
        qty *= ratio.round();
      }
    }
    return (name, qty, installment, people);
  }

  static final _measure = RegExp(
      r'(?<![\d/.,])(\d+(?:[.,]\d+)?)\s*(kg|gr?|ml|lt?|litros?)\b');

  /// The first weight/volume in a folded text, in g or ml:
  /// "leite 1,5l" -> (1500, 'ml'), "400g leite" -> (400, 'g').
  static (double, String)? measure(String text) {
    final m = _measure.firstMatch(text);
    if (m == null) return null;
    var value = double.parse(m.group(1)!.replaceAll(',', '.'));
    final unit = m.group(2)!;
    if (const {'kg', 'l', 'lt', 'litro', 'litros'}.contains(unit)) {
      value *= 1000;
    }
    return (value, const {'kg', 'g', 'gr'}.contains(unit) ? 'g' : 'ml');
  }

  static const _from = 'áàâãäéèêëíìîïóòôõöúùûüçñ';
  static const _to = 'aaaaaeeeeiiiiooooouuuucn';
  static const _people = {
    'carol': 'Carol',
    'alisson': 'Alisson',
    'alice': 'Alice',
  };
  static const _wordCounts = {
    'dois': 2, 'duas': 2, 'tres': 3, 'quatro': 4, 'cinco': 5, 'seis': 6, //
    'dez': 10,
  };
  static const _units = r'(kg|g|l|ml|m|mm|cm|m2|litros?|un|und)\b';

  /// Lowercase, no accents, only letters/digits/space and / . , + % -.
  static String fold(String text) {
    final b = StringBuffer();
    for (final ch in text.toLowerCase().split('')) {
      final i = _from.indexOf(ch);
      b.write(i >= 0 ? _to[i] : ch);
    }
    return _squash(
        b.toString().replaceAll(RegExp(r'[^a-z0-9/.,+% -]'), ' '));
  }

  static String _squash(String s) =>
      s.split(' ').where((w) => w.isNotEmpty).join(' ');

  /// (key, count, installment, people) of a purchase name.
  static (String, int, String?, List<String>) split(String item) {
    var key = fold(item);
    final people = <String>[];
    for (final w in key.split(' ')) {
      final p = _people[w];
      if (p != null && !people.contains(p)) people.add(p);
    }
    // "academia alisson e carol" -> "academia"
    key = _squash(key.replaceAll(
        RegExp(r'\b(?:e\s+)?(?:carol|alisson|alice)\b'), ' '));

    String? installment;
    var m = RegExp(r'\b(\d{1,2})/(\d{1,2})\b').firstMatch(key);
    if (m != null && int.parse(m.group(1)!) <= int.parse(m.group(2)!)) {
      installment = '${int.parse(m.group(1)!)}/${int.parse(m.group(2)!)}';
      key = (key.substring(0, m.start) + key.substring(m.end)).trim();
    }

    var qty = 1;
    m = RegExp('^(\\d{1,3})\\+?\\s+(?!$_units)').firstMatch(key);
    if (m != null) {
      qty = int.parse(m.group(1)!);
      key = key.substring(m.end);
    } else {
      final space = key.indexOf(' ');
      if (space > 0) {
        final n = _wordCounts[key.substring(0, space)];
        if (n != null) {
          qty = n;
          key = key.substring(space + 1);
        }
      }
    }
    // A leading weight/volume says nothing about the product: "800g sabão
    // em pó".
    key = key.replaceFirst(
        RegExp(r'^\d+(?:[.,]\d+)?\s*(?:kg|g|ml|l|litros?)\s+(?:de\s+)?'), '');
    m = RegExp(r'(?:\bx\s*(\d{1,2})\b|\b(\d{1,2})x\b)').firstMatch(key);
    if (m != null) {
      qty = int.parse(m.group(1) ?? m.group(2)!);
      key = (key.substring(0, m.start) + key.substring(m.end)).trim();
    }
    // A unit left at the end, as receipts print it: "tomate kg".
    key = _squash(key)
        .replaceFirst(RegExp(r'(?: (?:kg|un|und|pct|pc))+$'), '');
    return (key, qty < 1 ? 1 : qty, installment, people);
  }
}

class _Product {
  final String name;
  final List<RegExp> patterns;

  /// Standard package ("tamanho"), in g or ml.
  final (double, String)? size;

  /// The product when the name carries the other measure ("se_peso",
  /// "se_volume"): "leite 400g" is powdered milk.
  final String? ifWeight;
  final String? ifVolume;

  _Product(this.name, this.patterns, {this.size, this.ifWeight, this.ifVolume});
}
