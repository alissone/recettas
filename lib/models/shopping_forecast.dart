/// Where a product stands, as computed by scripts/previsao_compras.py.
enum ForecastStatus {
  acabou('Provavelmente acabou'),
  acabando('Acabando'),
  naLista('Já está na lista'),
  tem('Ainda deve ter'),
  umaVez('Comprado 1 vez só');

  final String label;
  const ForecastStatus(this.label);

  static ForecastStatus parse(String? v) => switch (v) {
        'acabou' => acabou,
        'acabando' => acabando,
        'na_lista' => naLista,
        'tem' => tem,
        _ => umaVez,
      };
}

/// One product of the report: its purchases in the window and when it
/// should run out.
class ForecastProduct {
  final String name;
  final ForecastStatus status;
  final int purchases;
  final int units;

  /// Median days between purchases; null when bought once.
  final double? lastsDays;
  final DateTime lastBought;
  final DateTime? runsOutOn;
  final int? daysLeft;
  final double spent;

  /// Day it was seen in the kitchen (pantry_items), if recently.
  final DateTime? inKitchen;
  final List<String> variations;
  final List<DateTime> dates;

  ForecastProduct({
    required this.name,
    required this.status,
    required this.purchases,
    required this.units,
    this.lastsDays,
    required this.lastBought,
    this.runsOutOn,
    this.daysLeft,
    required this.spent,
    this.inKitchen,
    required this.variations,
    required this.dates,
  });

  static DateTime? _date(dynamic v) => v == null ? null : DateTime.parse(v);

  factory ForecastProduct.fromJson(Map<String, dynamic> j) => ForecastProduct(
        name: j['produto'] ?? '',
        status: ForecastStatus.parse(j['status']),
        purchases: (j['compras'] as num?)?.toInt() ?? 0,
        units: (j['unidades'] as num?)?.toInt() ?? 0,
        lastsDays: (j['dura_dias'] as num?)?.toDouble(),
        lastBought: DateTime.parse(j['ultima']),
        runsOutOn: _date(j['acaba_em']),
        daysLeft: (j['dias_restantes'] as num?)?.toInt(),
        spent: (j['gasto'] as num?)?.toDouble() ?? 0,
        inKitchen: _date(j['cozinha']),
        variations: List<String>.from(j['variacoes'] ?? const []),
        dates: [for (final d in j['datas'] ?? const []) DateTime.parse(d)],
      );
}

enum ForecastRequestStatus { requested, processing, done, error }

/// A row of shopping_forecasts (migration 053): a report request the PC
/// worker fills in.
class ShoppingForecast {
  final String id;
  final ForecastRequestStatus status;
  final int days;
  final String? model;
  final String? errorMessage;
  final DateTime createdAt;
  final DateTime? generatedAt;
  final int expensesRead;
  final List<ForecastProduct> products;

  /// On the shopping list but not bought in the window.
  final List<String> listWithoutHistory;

  ShoppingForecast({
    required this.id,
    required this.status,
    required this.days,
    this.model,
    this.errorMessage,
    required this.createdAt,
    this.generatedAt,
    this.expensesRead = 0,
    this.products = const [],
    this.listWithoutHistory = const [],
  });

  bool get isBusy =>
      status == ForecastRequestStatus.requested ||
      status == ForecastRequestStatus.processing;

  factory ShoppingForecast.fromJson(Map<String, dynamic> json) {
    final report = json['report'] as Map<String, dynamic>?;
    return ShoppingForecast(
      id: json['id'],
      status: ForecastRequestStatus.values.firstWhere(
          (s) => s.name == json['status'],
          orElse: () => ForecastRequestStatus.error),
      days: (json['days'] as num?)?.toInt() ?? 60,
      model: json['model'],
      errorMessage: json['error_message'],
      createdAt: DateTime.parse(json['created_at']).toLocal(),
      generatedAt: report?['gerado_em'] == null
          ? null
          : DateTime.parse(report!['gerado_em']).toLocal(),
      expensesRead: (report?['gastos'] as num?)?.toInt() ?? 0,
      products: [
        for (final p in report?['produtos'] ?? const [])
          ForecastProduct.fromJson(Map<String, dynamic>.from(p)),
      ],
      listWithoutHistory:
          List<String>.from(report?['lista_sem_historico'] ?? const []),
    );
  }
}
