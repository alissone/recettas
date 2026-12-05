import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:webview_flutter/webview_flutter.dart';

import '../app_theme.dart';
import '../models/purchase.dart';
import '../models/purchase_category.dart';
import '../services/lists_repository.dart';
import '../services/report_generator.dart';
import '../services/report_pdf.dart';
import '../services/supabase_service.dart';
import '../utils/platform.dart';
import '../widgets/html_frame.dart';

/// Monthly expense report: the HTML built by ReportGenerator rendered in
/// a WebView. On desktop (no webview_flutter implementation) offers to
/// open the report in the default browser instead.
class ReportScreen extends StatefulWidget {
  const ReportScreen({super.key});

  @override
  State<ReportScreen> createState() => _ReportScreenState();
}

class _ReportScreenState extends State<ReportScreen> {
  static const _monthNames = [
    'Janeiro',
    'Fevereiro',
    'Março',
    'Abril',
    'Maio',
    'Junho',
    'Julho',
    'Agosto',
    'Setembro',
    'Outubro',
    'Novembro',
    'Dezembro',
  ];

  /// Chart.js source, loaded once per app run.
  static String? _chartJs;

  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);
  bool _isLoading = true;
  bool _isEmpty = false;
  String? _error;
  String? _html;
  Uint8List? _pdf;
  bool _isBusy = false;
  WebViewController? _controller;

  static bool get _webViewSupported => hasWebView;

  String get _monthLabel =>
      '${_monthNames[_month.month - 1]} ${_month.year}';

  static String _dateString(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  @override
  void initState() {
    super.initState();
    if (_webViewSupported) {
      _controller = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setBackgroundColor(const Color(0xFFCCCCCC));
    }
    _load();
  }

  void _changeMonth(int delta) {
    setState(() => _month = DateTime(_month.year, _month.month + delta));
    _load();
  }

  Future<void> _load() async {
    if (SupabaseService.currentUser == null) {
      setState(() {
        _isLoading = false;
        _error = 'Entre na sua conta para gerar relatórios.';
      });
      return;
    }
    setState(() {
      _isLoading = true;
      _isEmpty = false;
      _error = null;
      _pdf = null;
    });
    try {
      _chartJs ??= await rootBundle.loadString('assets/chart.min.js');
      final results = await Future.wait([
        ListsRepository.instance.getPurchases(
          fromDate: _dateString(_month),
          toDateExclusive:
              _dateString(DateTime(_month.year, _month.month + 1)),
        ),
        ListsRepository.instance.getCategories(),
      ]);
      if (!mounted) return;
      final purchases = results[0] as List<Purchase>;
      if (purchases.isEmpty) {
        setState(() {
          _isLoading = false;
          _isEmpty = true;
        });
        return;
      }
      _html = ReportGenerator.buildMonthlyReport(
        month: _month,
        purchases: purchases,
        categories: results[1] as List<PurchaseCategory>,
        chartJs: _chartJs!,
      );
      await _controller?.loadHtmlString(_html!);
      if (mounted) setState(() => _isLoading = false);
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _error = 'Erro ao gerar relatório: $e';
        });
      }
    }
  }

  /// Desktop fallback: write the HTML to a temp file and open it in the
  /// default browser (where it can also be printed / saved as PDF).
  Future<void> _openInBrowser() async {
    final html = _html;
    if (html == null) return;
    final path = '${Directory.systemTemp.path}'
        '${Platform.pathSeparator}relatorio_'
        '${_dateString(_month).substring(0, 7)}.html';
    await File(path).writeAsString(html);
    if (Platform.isWindows) {
      await Process.run('cmd', ['/c', 'start', '', path]);
    } else if (Platform.isMacOS) {
      await Process.run('open', [path]);
    } else {
      await Process.run('xdg-open', [path]);
    }
  }

  /// Builds the PDF once per loaded report. printing's HTML converter runs
  /// with JavaScript off on mobile, so there the live WebView (where Chart.js
  /// has already drawn) is snapshotted first: canvases become <img>s and
  /// scripts are dropped. Windows' headless Edge runs the scripts itself.
  Future<Uint8List> _buildPdf() async {
    var html = _html!;
    final controller = _controller;
    if (controller != null && !Platform.isWindows) {
      const js = r'''
(function () {
  var src = document.querySelectorAll('canvas');
  var root = document.documentElement.cloneNode(true);
  var dst = root.querySelectorAll('canvas');
  for (var i = 0; i < dst.length; i++) {
    var img = document.createElement('img');
    img.src = src[i].toDataURL('image/png');
    img.setAttribute('style', dst[i].getAttribute('style') || '');
    img.style.width = src[i].clientWidth + 'px';
    img.style.height = src[i].clientHeight + 'px';
    dst[i].parentNode.replaceChild(img, dst[i]);
  }
  root.querySelectorAll('script').forEach(function (s) { s.remove(); });
  return '<!DOCTYPE html>' + root.outerHTML;
})()
''';
      var result =
          (await controller.runJavaScriptReturningResult(js)).toString();
      // Android returns the string JSON-encoded; iOS/macOS return it raw.
      while (result.startsWith('"')) {
        result = jsonDecode(result) as String;
      }
      html = result;
    }
    return ReportPdf.fromHtml(html);
  }

  Future<void> _withPdf(Future<void> Function(Uint8List pdf) action) async {
    if (_html == null) return;
    setState(() => _isBusy = true);
    try {
      _pdf ??= await _buildPdf();
      await action(_pdf!);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Falha ao gerar o PDF: $e')));
      }
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  String get _fileName => 'relatorio_gastos_'
      '${_dateString(_month).substring(0, 7)}';

  /// Web: the browser prints the report frame (and saves it as PDF).
  void _print() => kIsWeb
      ? HtmlFrame.printLast()
      : _withPdf((pdf) => ReportPdf.printPdf(pdf, _fileName));

  void _save() => _withPdf((pdf) async {
        final path = await ReportPdf.savePdf(pdf, _fileName);
        if (path != null && mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('PDF salvo em $path')));
        }
      });

  @override
  Widget build(BuildContext context) {
    final hasReport = !_isLoading && _error == null && !_isEmpty && _html != null;
    return Scaffold(
      backgroundColor: AppTheme.creamBackground,
      appBar: AppBar(
        backgroundColor: AppTheme.creamBackground,
        foregroundColor: AppTheme.darkBrown,
        elevation: 0,
        title: const Text('Relatório de gastos',
            style: TextStyle(fontWeight: FontWeight.bold)),
        actions: [
          if (_isBusy)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: AppTheme.primaryOrange),
              ),
            )
          else if (hasReport) ...[
            IconButton(
              onPressed: _print,
              icon: const Icon(Icons.print_outlined),
              tooltip: 'Imprimir',
            ),
            if (!kIsWeb)
              IconButton(
                onPressed: _save,
                icon: const Icon(Icons.picture_as_pdf_outlined),
                tooltip: 'Salvar / compartilhar PDF',
              ),
          ],
        ],
      ),
      body: Column(
        children: [
          _buildMonthSelector(),
          Expanded(child: _buildBody()),
        ],
      ),
    );
  }

  Widget _buildMonthSelector() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
      child: Container(
        decoration: BoxDecoration(
          color: AppTheme.white,
          borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
          boxShadow: AppTheme.softShadow,
        ),
        child: Row(
          children: [
            IconButton(
              icon: const Icon(Icons.chevron_left,
                  color: AppTheme.mediumBrown),
              onPressed: _isLoading ? null : () => _changeMonth(-1),
            ),
            Expanded(
              child: Text(
                _monthLabel,
                textAlign: TextAlign.center,
                style: AppTheme.sectionTitle,
              ),
            ),
            IconButton(
              icon: const Icon(Icons.chevron_right,
                  color: AppTheme.mediumBrown),
              onPressed: _isLoading ? null : () => _changeMonth(1),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_isLoading) {
      return const Center(
        child: CircularProgressIndicator(color: AppTheme.primaryOrange),
      );
    }
    if (_error != null) return _buildMessage(Icons.error_outline, _error!);
    if (_isEmpty) {
      return _buildMessage(
          Icons.receipt_long_outlined, 'Sem compras em $_monthLabel.');
    }
    if (kIsWeb) return HtmlFrame(html: _html!);
    if (_controller != null) return WebViewWidget(controller: _controller!);

    // Desktop: no webview implementation, open externally.
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('Relatório de $_monthLabel gerado.',
              style: AppTheme.bodyText),
          const SizedBox(height: 16),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.primaryOrange,
              foregroundColor: Colors.white,
            ),
            onPressed: _openInBrowser,
            icon: const Icon(Icons.open_in_browser),
            label: const Text('Abrir no navegador'),
          ),
        ],
      ),
    );
  }

  Widget _buildMessage(IconData icon, String text) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: AppTheme.mediumBrown),
            const SizedBox(height: 12),
            Text(text,
                textAlign: TextAlign.center, style: AppTheme.bodyText),
          ],
        ),
      ),
    );
  }
}
