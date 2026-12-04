import 'dart:async';

import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../models/shopping_forecast.dart';
import '../services/lists_repository.dart';
import '../services/shopping_forecast_repository.dart';
import '../utils/brl.dart';
import '../utils/dates.dart';

/// "Previsão de compras": from the last 60 days of expenses, how long each
/// product lasts and whether it has probably run out. The report is made by
/// the transcriber worker on the PC (local model), so "Atualizar" needs the
/// PC on; the last report stays visible meanwhile.
class ShoppingForecastScreen extends StatefulWidget {
  const ShoppingForecastScreen({super.key});

  @override
  State<ShoppingForecastScreen> createState() => _ShoppingForecastScreenState();
}

class _ShoppingForecastScreenState extends State<ShoppingForecastScreen> {
  final _repo = ShoppingForecastRepository.instance;

  StreamSubscription<List<ShoppingForecast>>? _sub;
  List<ShoppingForecast> _rows = [];
  Object? _streamError;
  bool _loading = true;
  bool _requesting = false;
  String? _prunedFor;

  /// Products added to the shopping list from this screen.
  final Set<String> _added = {};
  final Set<String> _expanded = {};

  static const _statusColors = {
    ForecastStatus.acabou: Color(0xFFD64545),
    ForecastStatus.acabando: Color(0xFFE6A23C),
    ForecastStatus.naLista: Color(0xFF4A7BD0),
    ForecastStatus.tem: Color(0xFF4C9A5B),
    ForecastStatus.umaVez: Color(0xFF9E9E9E),
  };

  @override
  void initState() {
    super.initState();
    _sub = _repo.watch().listen(
      (rows) {
        if (!mounted) return;
        setState(() {
          _rows = rows;
          _streamError = null;
          _loading = false;
        });
        _pruneOld();
      },
      onError: (Object e) {
        if (!mounted) return;
        setState(() {
          _streamError = e;
          _loading = false;
        });
      },
    );
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  ShoppingForecast? get _pending =>
      _rows.where((r) => r.isBusy).firstOrNull;

  ShoppingForecast? get _report => _rows
      .where((r) => r.status == ForecastRequestStatus.done)
      .firstOrNull;

  /// The newest row, if it failed (shown above the last good report).
  ShoppingForecast? get _failed {
    final first = _rows.firstOrNull;
    return first != null &&
            first.status == ForecastRequestStatus.error &&
            first.errorMessage != 'Cancelado'
        ? first
        : null;
  }

  void _pruneOld() {
    final report = _report;
    if (report == null || _pending != null || _rows.length < 2) return;
    if (_prunedFor == report.id) return;
    _prunedFor = report.id;
    _repo.prune(report.id).catchError((_) {});
  }

  void _toast(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _request() async {
    setState(() => _requesting = true);
    try {
      await _repo.request();
    } catch (e) {
      if (mounted) _toast('Não deu para pedir a previsão: $e');
    } finally {
      if (mounted) setState(() => _requesting = false);
    }
  }

  Future<void> _addToList(ForecastProduct p) async {
    await ListsRepository.instance.addShoppingItem(p.name);
    if (!mounted) return;
    setState(() => _added.add(p.name));
    _toast('${p.name} adicionado à lista de compras');
  }

  // --- Build ---

  @override
  Widget build(BuildContext context) {
    final busy = _pending != null || _requesting;
    return Scaffold(
      backgroundColor: AppTheme.creamBackground,
      appBar: AppBar(
        backgroundColor: AppTheme.creamBackground,
        foregroundColor: AppTheme.darkBrown,
        elevation: 0,
        title: const Text('Previsão de compras'),
        actions: [
          IconButton(
            tooltip: 'Atualizar com os gastos de hoje',
            onPressed: busy ? null : _request,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(
          child: CircularProgressIndicator(color: AppTheme.primaryOrange));
    }
    if (_streamError != null && _rows.isEmpty) {
      return _message(
        Icons.cloud_off,
        'Não deu para carregar',
        'Sem internet, ou a migração 053_shopping_forecasts.sql ainda não '
            'foi rodada no Supabase.\n\n$_streamError',
      );
    }
    final report = _report;
    final children = <Widget>[
      if (_pending != null) _pendingBanner(_pending!),
      if (_failed != null) _errorBanner(_failed!),
    ];
    if (report == null) {
      if (_pending == null) {
        children.add(_message(
          Icons.insights,
          'Nenhuma previsão ainda',
          'O PC lê os gastos dos últimos 60 dias, junta as variações de '
              'cada produto e estima quanto tempo cada um dura.',
          action: FilledButton.icon(
            onPressed: _requesting ? null : _request,
            style: FilledButton.styleFrom(
                backgroundColor: AppTheme.primaryOrange),
            icon: const Icon(Icons.play_arrow),
            label: const Text('Gerar previsão'),
          ),
        ));
      }
      return ListView(padding: const EdgeInsets.all(16), children: children);
    }

    children.add(_reportHeader(report));
    final byStatus = <ForecastStatus, List<ForecastProduct>>{};
    for (final p in report.products) {
      byStatus.putIfAbsent(p.status, () => []).add(p);
    }
    for (final status in ForecastStatus.values) {
      final items = byStatus[status];
      if (items == null || items.isEmpty) continue;
      if (status == ForecastStatus.umaVez) {
        children.add(_onceSection(items));
      } else {
        children.add(_sectionTitle(status, items.length));
        children.addAll(items.map(_productCard));
      }
    }
    if (report.listWithoutHistory.isNotEmpty) {
      children.add(Padding(
        padding: const EdgeInsets.fromLTRB(4, 20, 4, 4),
        child: Text(
          'Na lista e sem compra nos últimos ${report.days} dias: '
          '${report.listWithoutHistory.join(', ')}.',
          style: AppTheme.caption.copyWith(fontWeight: FontWeight.normal),
        ),
      ));
    }
    children.add(const SizedBox(height: 32));
    return ListView(padding: const EdgeInsets.all(16), children: children);
  }

  Widget _message(IconData icon, String title, String body, {Widget? action}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 60, horizontal: 24),
      child: Column(
        children: [
          Icon(icon, size: 56, color: AppTheme.primaryOrange),
          const SizedBox(height: 16),
          Text(title, style: AppTheme.sectionTitle, textAlign: TextAlign.center),
          const SizedBox(height: 8),
          Text(body, style: AppTheme.bodyText, textAlign: TextAlign.center),
          if (action != null) ...[const SizedBox(height: 20), action],
        ],
      ),
    );
  }

  Widget _banner({
    required Color color,
    required Widget leading,
    required String text,
    Widget? trailing,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
      ),
      child: Row(
        children: [
          leading,
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: AppTheme.bodyText.copyWith(fontSize: 14))),
          if (trailing != null) trailing,
        ],
      ),
    );
  }

  Widget _pendingBanner(ShoppingForecast f) => _banner(
        color: AppTheme.primaryOrange,
        leading: const SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(
              strokeWidth: 2, color: AppTheme.primaryOrange),
        ),
        text: f.status == ForecastRequestStatus.processing
            ? 'Gerando no PC… (nomes novos passam pelo modelo local)'
            : 'Aguardando o PC — o worker do transcriber precisa estar ligado.',
        trailing: TextButton(
          onPressed: () => _repo.cancel(f.id),
          child: const Text('Cancelar'),
        ),
      );

  Widget _errorBanner(ShoppingForecast f) => _banner(
        color: const Color(0xFFD64545),
        leading: const Icon(Icons.error_outline, color: Color(0xFFD64545)),
        text: 'A última atualização falhou: ${f.errorMessage ?? 'erro'}',
      );

  Widget _reportHeader(ShoppingForecast r) {
    final when = r.generatedAt ?? r.createdAt;
    int count(ForecastStatus s) =>
        r.products.where((p) => p.status == s).length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Gerada em ${formatDayMonth(when)} às '
            '${when.hour.toString().padLeft(2, '0')}:'
            '${when.minute.toString().padLeft(2, '0')} · '
            '${r.expensesRead} gastos dos últimos ${r.days} dias',
            style: AppTheme.caption,
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final s in [
                ForecastStatus.acabou,
                ForecastStatus.acabando,
                ForecastStatus.tem
              ])
                _pill('${count(s)} ${s.label.toLowerCase()}', _statusColors[s]!),
            ],
          ),
        ],
      ),
    );
  }

  Widget _pill(String text, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(text,
            style: TextStyle(
                color: color, fontSize: 12, fontWeight: FontWeight.w600)),
      );

  Widget _sectionTitle(ForecastStatus s, int n) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
        child: Row(
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                  color: _statusColors[s], shape: BoxShape.circle),
            ),
            const SizedBox(width: 8),
            Text('${s.label} ($n)', style: AppTheme.sectionTitle),
          ],
        ),
      );

  String _whenLeft(ForecastProduct p) {
    final d = p.daysLeft;
    if (d == null) return 'última compra ${formatDayMonth(p.lastBought)}';
    if (d < 0) {
      return 'acabou por volta de ${formatDayMonth(p.runsOutOn!)} '
          '(há ${-d} ${-d == 1 ? 'dia' : 'dias'})';
    }
    if (d == 0) return 'deve acabar hoje';
    return 'acaba por volta de ${formatDayMonth(p.runsOutOn!)} '
        '(em $d ${d == 1 ? 'dia' : 'dias'})';
  }

  String _lasts(double days) {
    final s = days == days.roundToDouble()
        ? days.toStringAsFixed(0)
        : days.toStringAsFixed(1).replaceAll('.', ',');
    return 'dura ~$s ${days == 1 ? 'dia' : 'dias'}';
  }

  Widget _productCard(ForecastProduct p) {
    final expanded = _expanded.contains(p.name);
    final canAdd = p.status != ForecastStatus.naLista;
    final added = _added.contains(p.name);
    final details = [
      if (p.lastsDays != null) _lasts(p.lastsDays!),
      _whenLeft(p),
    ].join(' · ');
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 0,
      color: AppTheme.white,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTheme.radiusSmall)),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.radiusSmall),
        onTap: () => setState(() =>
            expanded ? _expanded.remove(p.name) : _expanded.add(p.name)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(p.name, style: AppTheme.valueBold),
                        const SizedBox(height: 2),
                        Text(details,
                            style: AppTheme.bodyText
                                .copyWith(fontSize: 13, height: 1.3)),
                        if (p.inKitchen != null)
                          Text(
                              'Tinha na cozinha em ${formatDayMonth(p.inKitchen!)}',
                              style: AppTheme.caption),
                      ],
                    ),
                  ),
                  if (canAdd)
                    IconButton(
                      tooltip: added ? 'Adicionado' : 'Adicionar à lista',
                      onPressed: added ? null : () => _addToList(p),
                      icon: Icon(
                        added ? Icons.check : Icons.add_shopping_cart,
                        color: added ? Colors.green : AppTheme.primaryOrange,
                      ),
                    ),
                ],
              ),
              if (expanded) ...[
                const SizedBox(height: 8),
                Text(
                  '${p.purchases} compras · ${p.units} unidades · '
                  '${formatBrl(p.spent)}',
                  style: AppTheme.caption,
                ),
                const SizedBox(height: 4),
                Text('Datas: ${p.dates.map(formatDayMonth).join(', ')}',
                    style: AppTheme.bodyText.copyWith(fontSize: 13)),
                if (p.variations.length > 1)
                  Text('Nomes juntados: ${p.variations.join(' · ')}',
                      style: AppTheme.bodyText.copyWith(fontSize: 13)),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _onceSection(List<ForecastProduct> items) {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 4),
          title: Text('${ForecastStatus.umaVez.label} (${items.length})',
              style: AppTheme.sectionTitle),
          subtitle: const Text('Sem dados para estimar quanto duram',
              style: AppTheme.caption),
          children: items.map(_productCard).toList(),
        ),
      ),
    );
  }
}
