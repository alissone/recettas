import 'dart:async';

import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../models/receipt_job.dart';
import '../services/bot_chat_repository.dart';
import '../services/lists_repository.dart';
import '../services/supabase_service.dart';

/// Queue of receipt photos. "Processar" hands one to the PC worker
/// (transcriber/worker.py, receipt_task), which reads it with the local
/// Qwen4 vision model and writes the purchases. The PC isn't always on,
/// so each run is still triggered by hand; the list refreshes itself
/// while a job is waiting or running.
class ReceiptQueueScreen extends StatefulWidget {
  const ReceiptQueueScreen({super.key});

  @override
  State<ReceiptQueueScreen> createState() => _ReceiptQueueScreenState();
}

class _ReceiptQueueScreenState extends State<ReceiptQueueScreen> {
  /// A job "processing" for longer than this was cut off (PC turned off
  /// mid-run): it can be sent again.
  static const _stale = Duration(minutes: 20);

  List<ReceiptJob> _jobs = [];
  bool _isLoading = true;

  bool? _pcOnline; // null = checking
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _load();
    _checkPc();
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  bool _isActive(ReceiptJob j) =>
      j.status == ReceiptJobStatus.requested ||
      (j.status == ReceiptJobStatus.processing && !_isStale(j));

  bool _isStale(ReceiptJob j) =>
      j.updatedAt != null &&
      DateTime.now().difference(j.updatedAt!.toLocal()) > _stale;

  Future<void> _load() async {
    try {
      final before = {for (final j in _jobs) j.id: j.status};
      final jobs = await SupabaseService.getReceiptJobs();
      if (!mounted) return;
      setState(() {
        _jobs = jobs;
        _isLoading = false;
      });
      // A job finished since the last look: its purchases were written
      // on the server, bring them into the local cache.
      final finished = jobs.where((j) =>
          j.status == ReceiptJobStatus.done &&
          before[j.id] != null &&
          before[j.id] != ReceiptJobStatus.done);
      for (final j in finished) {
        unawaited(ListsRepository.instance.sync());
        final n = j.itemsCount ?? 0;
        _snack('$n ${n == 1 ? 'item adicionado' : 'itens adicionados'} às compras',
            success: true);
      }
      _schedulePoll();
    } catch (_) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  /// Re-reads every few seconds while something is waiting on the PC.
  void _schedulePoll() {
    _poll?.cancel();
    if (!_jobs.any(_isActive)) return;
    _poll = Timer(const Duration(seconds: 4), () {
      _load();
      _checkPc();
    });
  }

  Future<void> _checkPc() async {
    final seen = await BotChatRepository.instance.pcLastSeen();
    if (!mounted) return;
    // Before migration 057 nothing is known: don't claim it's offline.
    setState(() => _pcOnline =
        seen.known ? BotChatRepository.isOnline(seen.lastSeen) : true);
  }

  Future<void> _processJob(ReceiptJob job) async {
    try {
      await SupabaseService.requestReceiptJob(job.id);
      if (_pcOnline == false) {
        _snack('PC desligado: o cupom será lido quando ele ligar');
      }
    } catch (e) {
      _snack('Erro ao enviar: $e');
    }
    _load();
  }

  Future<void> _deleteJob(ReceiptJob job) async {
    try {
      await SupabaseService.deleteReceiptJob(job);
    } catch (e) {
      _snack('Erro ao excluir: $e');
    }
    _load();
  }

  void _snack(String message, {bool success = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(message),
      backgroundColor:
          success ? Colors.green.shade600 : AppTheme.snackBar,
    ));
  }

  // --- Build ---

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.creamBackground,
      appBar: AppBar(
        title: const Text('Fila de Cupons'),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => Navigator.pop(context),
        ),
        actions: [
          IconButton(
            tooltip: 'Atualizar',
            icon: const Icon(Icons.refresh),
            onPressed: () {
              _load();
              _checkPc();
            },
          ),
        ],
      ),
      body: Column(
        children: [
          _buildPcCard(),
          Expanded(
            child: _isLoading
                ? const Center(
                    child: CircularProgressIndicator(
                        color: AppTheme.primaryOrange))
                : _jobs.isEmpty
                    ? _buildEmptyState()
                    : RefreshIndicator(
                        color: AppTheme.primaryOrange,
                        onRefresh: _load,
                        child: ListView.builder(
                          padding:
                              const EdgeInsets.fromLTRB(20, 4, 20, 20),
                          itemCount: _jobs.length,
                          itemBuilder: (_, i) => _buildJobCard(_jobs[i]),
                        ),
                      ),
          ),
        ],
      ),
    );
  }

  Widget _buildPcCard() {
    final (color, label) = switch (_pcOnline) {
      null => (AppTheme.mediumBrown, 'verificando...'),
      true => (Colors.green.shade600, 'PC online'),
      false => (Colors.red.shade400, 'PC offline: os cupons esperam ele ligar'),
    };
    return Container(
      margin: const EdgeInsets.fromLTRB(20, 12, 20, 12),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: AppTheme.white,
        borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
        boxShadow: AppTheme.softShadow,
      ),
      child: Row(
        children: [
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Leitura no PC (Qwen4 com visão)',
                    style: AppTheme.caption.copyWith(fontSize: 13)),
                Text(label,
                    style: AppTheme.caption.copyWith(
                        fontWeight: FontWeight.w400, color: color)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.receipt_long_outlined,
              size: 64,
              color: AppTheme.primaryOrange.withValues(alpha: 0.3)),
          const SizedBox(height: 16),
          Text('Fila vazia', style: AppTheme.sectionTitle),
          const SizedBox(height: 8),
          Text('Fotografe um cupom na aba Compras',
              style: AppTheme.caption),
        ],
      ),
    );
  }

  Widget _buildJobCard(ReceiptJob job) {
    final isRunning = _isActive(job);

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.white,
        borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
        boxShadow: AppTheme.softShadow,
      ),
      child: Row(
        children: [
          _statusIcon(job, isRunning),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Cupom ${_formatDate(job.createdAt)}',
                  style: AppTheme.valueBold.copyWith(fontSize: 15),
                ),
                const SizedBox(height: 2),
                Text(
                  _statusLine(job, isRunning),
                  style: AppTheme.caption.copyWith(
                    fontWeight: FontWeight.w400,
                    color: job.status == ReceiptJobStatus.error &&
                            !isRunning
                        ? Colors.red.shade400
                        : AppTheme.mediumBrown,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (!isRunning) ...[
            if (job.status != ReceiptJobStatus.done)
              IconButton(
                tooltip: 'Processar',
                icon: const Icon(Icons.play_circle_outline,
                    color: AppTheme.primaryOrange, size: 26),
                onPressed: () => _processJob(job),
              ),
            IconButton(
              tooltip: 'Excluir',
              icon: Icon(Icons.delete_outline,
                  color: Colors.red.shade300, size: 22),
              onPressed: () => _deleteJob(job),
            ),
          ],
        ],
      ),
    );
  }

  Widget _statusIcon(ReceiptJob job, bool isRunning) {
    if (isRunning) {
      return const SizedBox(
        width: 22,
        height: 22,
        child: CircularProgressIndicator(
            strokeWidth: 2.5, color: AppTheme.primaryOrange),
      );
    }
    final (icon, color) = switch (job.status) {
      ReceiptJobStatus.queued || ReceiptJobStatus.requested => (
          Icons.schedule,
          AppTheme.mediumBrown.withValues(alpha: 0.6)
        ),
      ReceiptJobStatus.processing => (
          Icons.hourglass_top,
          AppTheme.primaryOrange
        ),
      ReceiptJobStatus.done => (Icons.check_circle, Colors.green.shade600),
      ReceiptJobStatus.error => (Icons.error, Colors.red.shade400),
    };
    return Icon(icon, color: color, size: 24);
  }

  String _statusLine(ReceiptJob job, bool isRunning) {
    switch (job.status) {
      case ReceiptJobStatus.queued:
        return 'Na fila: toque em processar';
      case ReceiptJobStatus.requested:
        return _pcOnline == false
            ? 'Aguardando o PC ligar'
            : 'Enviado ao PC, aguardando a vez...';
      case ReceiptJobStatus.processing:
        return isRunning
            ? 'Lendo o cupom no PC...'
            // The PC went off mid-run.
            : 'Interrompido — toque em processar para tentar de novo';
      case ReceiptJobStatus.done:
        final n = job.itemsCount ?? 0;
        final warning = job.errorMessage;
        return 'Concluído • $n ${n == 1 ? 'item' : 'itens'}'
            '${warning != null ? ' • $warning' : ''}';
      case ReceiptJobStatus.error:
        return 'Erro: ${job.errorMessage ?? 'desconhecido'}';
    }
  }

  String _formatDate(DateTime? dt) {
    if (dt == null) return '';
    final local = dt.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(local.day)}/${two(local.month)} '
        '${two(local.hour)}:${two(local.minute)}';
  }
}
