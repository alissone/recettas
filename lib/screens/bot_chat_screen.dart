import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_theme.dart';
import '../models/bot_chat.dart';
import '../services/bot_chat_repository.dart';
import '../utils/dates.dart';
import '../widgets/bot_voice.dart';
import '../widgets/bot_rich_text.dart';
import '../widgets/forward_sheet.dart';
import '../widgets/preparing_photos.dart';
import 'chat_list_screen.dart' show formatChatTime;
import '../widgets/app_banner.dart';

/// A one-tap question. [todos]: attach the todo list as the app shows it
/// (the model could fetch it, but this is its exact order and faster).
class _QuickAction {
  final String label;
  final IconData icon;
  final String prompt;
  final bool todos;

  /// A button the PC runs itself instead of a prompt. Claude Code chats:
  /// 'commit', 'deploy', 'rollback', 'restart' (transcriber/code_chat.py);
  /// assistant chats: 'full_review' (transcriber/full_review.py).
  final String? op;

  const _QuickAction(
    this.label,
    this.icon,
    this.prompt, {
    this.todos = false,
    this.op,
  });
}

/// Buttons of a Claude Code chat (migration 062). The prompts go to
/// Claude Code on the PC; the ops are run by the worker, never by Claude.
const _codeActions = [
  _QuickAction('Commit + push', Icons.cloud_upload_outlined, '', op: 'commit'),
  _QuickAction(
    'Publicar o site',
    Icons.rocket_launch_outlined,
    '',
    op: 'deploy',
  ),
  _QuickAction('Voltar versão do site', Icons.history, '', op: 'rollback'),
  _QuickAction('Reiniciar o worker', Icons.restart_alt, '', op: 'restart'),
  _QuickAction(
    'O que mudou?',
    Icons.difference_outlined,
    'O que mudou desde o último commit? Resuma em poucas linhas, '
        'por arquivo, sem mostrar o diff inteiro.',
  ),
  _QuickAction(
    'Rodar o analyze',
    Icons.rule,
    'Rode flutter analyze e corrija os problemas que forem do código '
        'que mudou.',
  ),
  _QuickAction(
    'O que você pode fazer?',
    Icons.help_outline,
    'O que você consegue fazer neste chat? Seja breve.',
  ),
];

/// Suggestions of what the assistant can do (its tools live in
/// transcriber/bot_tools.py); the first ones also sit above the composer.
const _quickActions = [
  _QuickAction(
    'O que você sabe fazer?',
    Icons.auto_awesome_outlined,
    'O que você sabe fazer? Me mostre organizado por área, com exemplos.',
  ),
  _QuickAction('Análise completa', Icons.manage_search, '', op: 'full_review'),
  _QuickAction(
    'Resumir afazeres de hoje',
    Icons.summarize_outlined,
    'Faça um resumo rápido dos meus afazeres para hoje.',
    todos: true,
  ),
  _QuickAction(
    'Quais são minhas prioridades?',
    Icons.flag_outlined,
    'Quais são minhas prioridades agora? Me diga por onde começar.',
    todos: true,
  ),
  _QuickAction(
    'Analisar remédios e sintomas',
    Icons.medication_outlined,
    'Olhe minha farmácia: remédios em casa, doses e sintomas dos últimos 90 '
        'dias. Tem algum padrão, efeito colateral provável ou algo para eu '
        'ficar de olho?',
  ),
  _QuickAction(
    'Notícias de hoje',
    Icons.newspaper_outlined,
    'Quais as notícias de hoje?',
  ),
  _QuickAction(
    'O que eu cozinho hoje?',
    Icons.restaurant_outlined,
    'Olha o que tem na cozinha e me sugere o que cozinhar hoje.',
  ),
  _QuickAction(
    'Hábitos que faltam hoje',
    Icons.task_alt,
    'Quais dos meus hábitos ainda faltam hoje?',
  ),
  _QuickAction(
    'Meu sono na semana',
    Icons.bedtime_outlined,
    'Como foi meu sono nos últimos 7 dias? Mostre num gráfico.',
  ),
  _QuickAction(
    'Reuniões de ontem',
    Icons.groups_outlined,
    'O que ficou combinado nas minhas últimas reuniões? Quais os itens de ação?',
  ),
  _QuickAction(
    'Criar um documento',
    Icons.description_outlined,
    'Quero criar um documento em PDF. Me pergunte sobre o quê e o que ele deve ter.',
  ),
  _QuickAction(
    'Criar uma apresentação',
    Icons.slideshow_outlined,
    'Quero criar uma apresentação de slides. Me pergunte o tema e o público.',
  ),
];

/// One conversation with the local assistant. Like ChatRoomScreen, the
/// messages stream in from Supabase: sending is an insert, and the reply
/// shows up when the PC worker writes it - even if the app was closed in
/// the meantime.
class BotChatScreen extends StatefulWidget {
  final BotChat chat;

  const BotChatScreen({super.key, required this.chat});

  @override
  State<BotChatScreen> createState() => _BotChatScreenState();
}

class _BotChatScreenState extends State<BotChatScreen> {
  final _repo = BotChatRepository.instance;

  StreamSubscription<List<BotMessage>>? _subscription;
  List<BotMessage> _messages = [];
  bool _loading = true;
  String? _error;
  bool _sending = false;
  late String _title = widget.chat.title;
  late SttEngine _stt = widget.chat.stt;
  String? _voiceRequest;
  String? _autoPlayReply;
  DateTime? _voiceSentAt;
  late String _voice = widget.chat.ttsVoice;
  late String _model = BotModel.byId(widget.chat.model).id;

  bool get _isCode => widget.chat.isCode;
  List<_QuickAction> get _actions => _isCode ? _codeActions : _quickActions;

  /// PC worker heartbeat (migration 057). Unknown = no warning.
  bool _pcKnown = false;
  DateTime? _pcSeen;
  Timer? _pcTimer;

  static const _listTools = {
    'add_todos',
    'create_event',
    'complete_todo',
    'pin_todo',
    'move_todo',
    'archive_todo',
    'edit_todo',
    'merge_todos',
    'add_shopping_items',
    'add_expenses',
  };

  @override
  void initState() {
    super.initState();
    // The PC names a new chat after its first answer: show it here too.
    _repo.chats.addListener(_onChatsChanged);
    // The model is one choice for the whole app (migration 050).
    _repo.assistantModel().then((m) {
      if (m != null && mounted) setState(() => _model = BotModel.byId(m).id);
    });
    unawaited(_refreshPc());
    _pcTimer = Timer.periodic(const Duration(seconds: 30), (_) => _refreshPc());
    _subscription = _repo
        .streamMessages(widget.chat.id)
        .listen(
          (messages) {
            if (!mounted) return;
            // A new reply that changed todos, Compras or Gastos: let the
            // offline-first lists pull it now instead of on their next sync.
            final known = {for (final m in _messages) m.id};
            final touched = messages.any(
              (m) =>
                  !_loading &&
                  !known.contains(m.id) &&
                  m.actions.any((a) => _listTools.contains(a.tool)),
            );
            if (touched) unawaited(BotChatRepository.refreshLists());
            // Only auto-play the live response to a recording sent here.
            _autoPlayReply = null;
            if (_voiceRequest != null && messages.isNotEmpty) {
              final last = messages.last;
              final fresh =
                  DateTime.now().difference(_voiceSentAt!) <
                  const Duration(minutes: 2);
              if (!fresh ||
                  (last.isMine && last.id != _voiceRequest) ||
                  (last.id == _voiceRequest && last.status == 'error')) {
                _voiceRequest = null;
              } else if (!last.isMine &&
                  last.hasAudio &&
                  messages.length >= 2 &&
                  messages[messages.length - 2].id == _voiceRequest) {
                _voiceRequest = null;
                if (ModalRoute.of(context)?.isCurrent == true &&
                    WidgetsBinding.instance.lifecycleState ==
                        AppLifecycleState.resumed) {
                  _autoPlayReply = last.id;
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (_autoPlayReply == last.id) _autoPlayReply = null;
                  });
                }
              }
            }
            setState(() {
              _messages = messages;
              _loading = false;
              _error = null;
            });
          },
          onError: (Object e) {
            if (!mounted) return;
            setState(() {
              _loading = false;
              _error = '$e';
            });
          },
        );
  }

  @override
  void dispose() {
    _repo.chats.removeListener(_onChatsChanged);
    _pcTimer?.cancel();
    _subscription?.cancel();
    super.dispose();
  }

  void _onChatsChanged() {
    final chat = _repo.chats.value
        .where((c) => c.id == widget.chat.id)
        .firstOrNull;
    if (chat != null && chat.title != _title && mounted) {
      setState(() => _title = chat.title);
    }
  }

  // --- PC status ---

  bool get _pcOnline => !_pcKnown || BotChatRepository.isOnline(_pcSeen);

  Future<void> _refreshPc() async {
    try {
      final s = await _repo.pcLastSeen();
      if (!mounted) return;
      setState(() {
        _pcKnown = s.known;
        _pcSeen = s.lastSeen;
      });
    } catch (_) {
      // No internet: sending fails anyway, with its own message.
    }
  }

  /// "PC offline · visto há 2 h".
  String _pcLabel() {
    if (_pcOnline) return 'PC online';
    final seen = _pcSeen;
    if (seen == null) return 'PC offline';
    final ago = DateTime.now().difference(seen);
    final when = ago.inMinutes < 60
        ? '${ago.inMinutes} min'
        : ago.inHours < 48
        ? '${ago.inHours} h'
        : '${ago.inDays} dias';
    return 'PC offline · visto há $when';
  }

  /// Checks the PC right before sending; offline, asks whether to queue
  /// the message anyway (it is answered when the PC comes back).
  Future<bool> _confirmPc() async {
    await _refreshPc();
    if (_pcOnline || !mounted) return true;
    final send = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppTheme.creamBackground,
        title: Text('O PC está offline', style: AppTheme.sectionTitle),
        content: Text(
          '${_pcLabel()}.\n\nA mensagem fica na fila e é respondida '
          'quando o PC voltar.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Enviar assim mesmo'),
          ),
        ],
      ),
    );
    return send == true;
  }

  // --- Actions ---

  Future<void> _sendVoice(Uint8List bytes, double seconds) async {
    _voiceRequest = await _repo.sendVoice(widget.chat.id, bytes, seconds);
    _voiceSentAt = DateTime.now();
    // The recording is already gone from the composer, so just warn.
    await _refreshPc();
    if (!_pcOnline) {
      _snack('${_pcLabel()}: a resposta vem quando ele voltar.');
    }
  }

  /// Photo button: camera, gallery, or a receipt to save in Compras
  /// (the assistant's save_receipt, same reading as Compras > Cupons).
  Future<bool> _attach(String typed) async {
    if (_sending) return false;
    final kind = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppTheme.creamBackground,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('Tirar foto'),
              subtitle: const Text('O assistente vê e responde sobre ela'),
              onTap: () => Navigator.pop(context, 'camera'),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Escolher da galeria'),
              subtitle: const Text('Até 4 fotos'),
              onTap: () => Navigator.pop(context, 'gallery'),
            ),
            ListTile(
              leading: const Icon(Icons.receipt_long_outlined),
              title: const Text('Cupom fiscal'),
              subtitle: const Text('Fotografa e salva os itens em Compras'),
              onTap: () => Navigator.pop(context, 'receipt'),
            ),
          ],
        ),
      ),
    );
    if (kind == null || !mounted) return false;
    final picker = ImagePicker();
    final List<XFile> files;
    try {
      if (kind == 'gallery') {
        final picked = await whilePreparingPhotos(
          context,
          () => picker.pickMultiImage(
            maxWidth: 1600,
            maxHeight: 1600,
            imageQuality: 85,
            limit: 4,
          ),
        );
        if (picked == null) return false;
        files = picked;
      } else {
        final file = await picker.pickImage(
          source: ImageSource.camera,
          maxWidth: 1600,
          maxHeight: 1600,
          imageQuality: 85,
        );
        files = [?file];
      }
    } catch (e) {
      _snack('Não foi possível abrir a câmera/galeria: $e');
      return false;
    }
    if (files.isEmpty || !mounted) return false;
    final photos = <Uint8List>[];
    Object? readError;
    // One unreadable photo doesn't stop the rest, and is reported.
    for (final f in files.take(4)) {
      try {
        photos.add(await f.readAsBytes());
      } catch (e) {
        readError = e;
      }
    }
    if (!mounted) return false;
    if (readError != null) {
      _snack('Não foi possível ler todas as fotos: $readError');
    }
    if (photos.isEmpty) return false;
    final caption = await showDialog<String>(
      context: context,
      builder: (context) => _PhotoSendDialog(
        photos: photos,
        caption: typed.isNotEmpty
            ? typed
            : kind == 'receipt'
            ? 'Salva este cupom fiscal nas compras.'
            : '',
      ),
    );
    if (caption == null || !mounted) return false;
    setState(() => _sending = true);
    try {
      if (!await _confirmPc()) return false;
      await _repo.sendPhotos(widget.chat.id, photos, caption);
      return true;
    } catch (e) {
      _snack('Não foi possível enviar (rodou a migração 059?): $e');
      return false;
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _pickStt() async {
    final picked = await showModalBottomSheet<SttEngine>(
      context: context,
      backgroundColor: AppTheme.creamBackground,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.radiusLarge),
        ),
      ),
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(20, 20, 20, 4),
              child: Text(
                'Transcrição dos seus áudios',
                style: AppTheme.sectionTitle,
              ),
            ),
            for (final e in SttEngine.values)
              ListTile(
                leading: Icon(
                  e == _stt
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  color: e == _stt
                      ? AppTheme.primaryOrange
                      : AppTheme.mediumBrown,
                ),
                title: Text(e.label),
                subtitle: Text(e.hint),
                onTap: () => Navigator.pop(context, e),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (picked == null || picked == _stt) return;
    final before = _stt;
    setState(() => _stt = picked);
    try {
      await _repo.setStt(widget.chat.id, picked);
    } catch (e) {
      if (mounted) setState(() => _stt = before);
      _snack('Não foi possível mudar (rodou a migração 048?): $e');
    }
  }

  Future<void> _pickModel() async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppTheme.creamBackground,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.radiusLarge),
        ),
      ),
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(20, 20, 20, 4),
                child: Text(
                  'Modelo do assistente',
                  style: AppTheme.sectionTitle,
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(
                  'Vale para o app todo: este chat, o assistente das notas '
                  'de voz e os botões delas (resumo, compras, gastos, '
                  'cozinha) e as respostas a recrutador. Os locais rodam no '
                  'seu PC; o Claude usa a API. Se o escolhido não subir (ou '
                  'sem internet, no caso do Claude), responde o 9B.',
                  style: AppTheme.caption.copyWith(fontWeight: FontWeight.w400),
                ),
              ),
              for (final m in BotModel.all)
                ListTile(
                  leading: Icon(
                    m.id == _model
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    color: m.id == _model
                        ? AppTheme.primaryOrange
                        : AppTheme.mediumBrown,
                  ),
                  title: Text(m.name),
                  subtitle: Text(m.hint),
                  onTap: () => Navigator.pop(context, m.id),
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
    if (picked == null || picked == _model) return;
    final before = _model;
    setState(() => _model = picked);
    try {
      await _repo.setModel(widget.chat.id, picked);
    } catch (e) {
      if (mounted) setState(() => _model = before);
      _snack('Não foi possível mudar (rodou a migração 050?): $e');
    }
  }

  Future<void> _editBriefing() async {
    final current = await _repo.briefingSettings();
    if (!mounted) return;
    if (current == null) {
      _snack('Rode a migração 051 para ligar o resumo da manhã.');
      return;
    }
    var on = current.time != null;
    var time = current.time ?? '07:00';
    var review = current.review;
    final save = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: AppTheme.creamBackground,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.radiusLarge),
        ),
      ),
      builder: (context) => StatefulBuilder(
        builder: (context, setSheet) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(20, 20, 20, 4),
                child: Text('Resumo da manhã', style: AppTheme.sectionTitle),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(
                  'O PC manda, na conversa "Resumo do dia", um resumo falado: '
                  'agenda e prioridades, hábitos, sono, pendências das '
                  'reuniões e notícias. Usa o modelo escolhido aqui.',
                  style: AppTheme.caption.copyWith(fontWeight: FontWeight.w400),
                ),
              ),
              SwitchListTile(
                value: on,
                activeThumbColor: AppTheme.primaryOrange,
                title: const Text('Todo dia'),
                onChanged: (v) => setSheet(() => on = v),
              ),
              ListTile(
                enabled: on,
                leading: const Icon(Icons.schedule),
                title: const Text('Horário'),
                trailing: Text(time, style: AppTheme.sectionTitle),
                onTap: () async {
                  final parts = time.split(':');
                  final picked = await showTimePicker(
                    context: context,
                    initialTime: TimeOfDay(
                      hour: int.parse(parts[0]),
                      minute: int.parse(parts[1]),
                    ),
                  );
                  if (picked != null) {
                    setSheet(
                      () => time =
                          '${picked.hour.toString().padLeft(2, '0')}:'
                          '${picked.minute.toString().padLeft(2, '0')}',
                    );
                  }
                },
              ),
              SwitchListTile(
                value: review,
                activeThumbColor: AppTheme.primaryOrange,
                title: const Text('Revisão semanal (domingo)'),
                subtitle: const Text(
                  'Os afazeres parados há mais de 3 semanas, com uma sugestão '
                  'para cada; responda que ele apaga, fixa ou agenda.',
                ),
                onChanged: on ? (v) => setSheet(() => review = v) : null,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                child: Row(
                  children: [
                    TextButton.icon(
                      onPressed: () async {
                        Navigator.pop(context, false);
                        try {
                          await _repo.requestBriefingNow();
                          _snack('Pedido enviado: chega em "Resumo do dia".');
                        } catch (e) {
                          _snack('Não foi possível pedir: $e');
                        }
                      },
                      icon: const Icon(Icons.send_outlined),
                      label: const Text('Enviar agora'),
                    ),
                    const Spacer(),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: AppTheme.primaryOrange,
                      ),
                      onPressed: () => Navigator.pop(context, true),
                      child: const Text('Salvar'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (save != true) return;
    try {
      await _repo.saveBriefing(time: on ? time : null, review: on && review);
      _snack(on ? 'Resumo todo dia às $time' : 'Resumo da manhã desligado');
    } catch (e) {
      _snack('Não foi possível salvar: $e');
    }
  }

  Future<void> _pickVoice() async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppTheme.creamBackground,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.radiusLarge),
        ),
      ),
      builder: (context) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        maxChildSize: 0.9,
        builder: (context, scroll) => ListView(
          controller: scroll,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(20, 20, 20, 4),
              child: Text(
                'Voz do assistente (Kokoro)',
                style: AppTheme.sectionTitle,
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                'Usada quando você manda um áudio: a resposta volta falada. '
                'Escolha uma voz do idioma em que você conversa.',
                style: AppTheme.caption.copyWith(fontWeight: FontWeight.w400),
              ),
            ),
            for (final v in KokoroVoice.all)
              ListTile(
                leading: Icon(
                  v.id == _voice
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  color: v.id == _voice
                      ? AppTheme.primaryOrange
                      : AppTheme.mediumBrown,
                ),
                title: Text(v.name),
                subtitle: Text(
                  '${v.language} · ${v.female ? 'feminina' : 'masculina'}',
                ),
                onTap: () => Navigator.pop(context, v.id),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (picked == null || picked == _voice) return;
    final before = _voice;
    setState(() => _voice = picked);
    try {
      await _repo.setVoice(widget.chat.id, picked);
    } catch (e) {
      if (mounted) setState(() => _voice = before);
      _snack('Não foi possível mudar (rodou a migração 048?): $e');
    }
  }

  Future<void> _quick(_QuickAction action) async {
    if (_sending) return;
    if (action.op != null) {
      await _codeOp(action.op!);
      return;
    }
    if (!action.todos) {
      await _post(action.prompt);
      return;
    }
    setState(() => _sending = true);
    String snapshot;
    try {
      snapshot = await _repo.todoSnapshot();
    } catch (e) {
      if (mounted) setState(() => _sending = false);
      _snack('Não foi possível ler os afazeres: $e');
      return;
    }
    if (mounted) setState(() => _sending = false);
    await _post(action.prompt, context: snapshot);
  }

  Future<bool> _post(String text, {String? context}) async {
    if (_sending) return false;
    setState(() => _sending = true);
    try {
      if (!await _confirmPc()) return false;
      await _repo.send(widget.chat.id, text, context: context);
      return true;
    } catch (e) {
      _snack('Não foi possível enviar: $e');
      return false;
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  // --- Claude Code ops (migration 062) ---

  Future<void> _codeOp(String op) async {
    switch (op) {
      case 'commit':
        final message = await _askCommitMessage();
        if (message == null) return;
        await _postOp(
          message.isEmpty
              ? 'Commit + push (mensagem automática)'
              : 'Commit + push: $message',
          {'op': 'commit', 'message': message.isEmpty ? null : message},
        );
      case 'deploy':
        if (!await _confirm(
          'Publicar o site?',
          'O PC compila a versão web com o código como está agora '
              '(inclusive mudanças sem commit) e publica no Firebase. '
              'Leva alguns minutos.',
          'Publicar',
        )) {
          return;
        }
        await _postOp('Publicar o site', {'op': 'deploy'});
      case 'rollback':
        final deploy = await _pickDeploy();
        if (deploy == null) return;
        await _postOp('Voltar o site para ${_deployLabel(deploy)}', {
          'op': 'rollback',
          'version': deploy.version,
        });
      case 'restart':
        if (!await _confirm(
          'Reiniciar o worker?',
          'O PC termina o que estiver fazendo, fecha o worker e abre de '
              'novo com o código como está agora. Ele avisa aqui quando '
              'voltar.',
          'Reiniciar',
        )) {
          return;
        }
        await _postOp('Reiniciar o worker', {'op': 'restart'});
      case 'full_review':
        // The PC gathers it all and asks a model with room for it.
        await _postOp(
          'Análise completa: todos os meus afazeres em aberto e as reuniões '
          'de hoje e do dia anterior',
          {'op': 'full_review'},
        );
    }
  }

  Future<void> _postOp(String label, Map<String, dynamic> op) async {
    if (_sending) return;
    setState(() => _sending = true);
    try {
      if (!await _confirmPc()) return;
      await _repo.sendCodeOp(widget.chat.id, label, op);
    } catch (e) {
      _snack('Não foi possível enviar: $e');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<bool> _confirm(String title, String body, String yes) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppTheme.creamBackground,
        title: Text(title, style: AppTheme.sectionTitle),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(yes),
          ),
        ],
      ),
    );
    return ok == true;
  }

  /// null = cancelled, '' = let Claude write it.
  Future<String?> _askCommitMessage() async {
    final controller = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppTheme.creamBackground,
        title: Text('Commit + push', style: AppTheme.sectionTitle),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Todas as mudanças do repositório vão num commit, enviado '
              'para o GitHub. Deixe em branco para o Claude escrever a '
              'mensagem.',
              style: AppTheme.caption.copyWith(fontWeight: FontWeight.w400),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              autofocus: true,
              maxLines: 3,
              minLines: 1,
              textCapitalization: TextCapitalization.none,
              decoration: const InputDecoration(
                hintText: 'Mensagem do commit (opcional)',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('Commit'),
          ),
        ],
      ),
    );
    controller.dispose();
    return result;
  }

  /// "15/12 20:28".
  static String _dayTime(DateTime d) =>
      '${formatDayMonth(d)} ${formatChatTime(d)}';

  static String _deployLabel(WebDeploy d) {
    final when = _dayTime(d.deployedAt);
    final commit = d.commitSha == null ? '' : ' (${d.commitSha})';
    return 'a versão de $when$commit';
  }

  Future<WebDeploy?> _pickDeploy() async {
    List<WebDeploy> deploys;
    try {
      deploys = await _repo.webDeploys();
    } catch (e) {
      _snack('Não foi possível ler as versões (rodou a migração 062?): $e');
      return null;
    }
    if (!mounted) return null;
    if (deploys.length < 2) {
      _snack('Ainda não há versão anterior registrada para voltar.');
      return null;
    }
    final live = deploys.first.version;
    final picked = await showModalBottomSheet<WebDeploy>(
      context: context,
      backgroundColor: AppTheme.creamBackground,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.radiusLarge),
        ),
      ),
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 4),
                child: Text(
                  'Voltar versão do site',
                  style: AppTheme.sectionTitle,
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(
                  'Põe no ar uma versão já publicada, em segundos, sem '
                  'compilar de novo. O código no PC não muda.',
                  style: AppTheme.caption.copyWith(fontWeight: FontWeight.w400),
                ),
              ),
              for (final d in deploys)
                ListTile(
                  enabled: d.version != live,
                  leading: Icon(
                    d.version == live
                        ? Icons.public
                        : d.source == 'rollback'
                        ? Icons.history
                        : Icons.rocket_launch_outlined,
                    color: d.version == live
                        ? AppTheme.primaryOrange
                        : AppTheme.mediumBrown,
                  ),
                  title: Text(
                    _dayTime(d.deployedAt) +
                        (d.version == live ? ' · no ar' : ''),
                  ),
                  subtitle: Text(
                    [
                      if (d.commitSha != null)
                        '${d.commitSha} ${d.commitSubject ?? ''}'.trim()
                      else
                        'publicado fora do app',
                      if (d.dirty) '+ mudanças sem commit',
                      if (d.source == 'rollback') 'volta de versão',
                    ].join(' · '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () => Navigator.pop(context, d),
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
    if (picked == null || !mounted) return null;
    final ok = await _confirm(
      'Voltar o site?',
      'O site passa a mostrar ${_deployLabel(picked)}.',
      'Voltar',
    );
    return ok ? picked : null;
  }

  Future<void> _rename() async {
    final controller = TextEditingController(text: _title);
    final title = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppTheme.creamBackground,
        title: Text('Nome da conversa', style: AppTheme.sectionTitle),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
          onSubmitted: (v) => Navigator.pop(context, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('Salvar'),
          ),
        ],
      ),
    );
    if (title == null || title.isEmpty || title == _title) return;
    try {
      await _repo.renameChat(widget.chat.id, title);
      if (mounted) setState(() => _title = title);
    } catch (e) {
      _snack('Não foi possível renomear: $e');
    }
  }

  Future<void> _delete() async {
    final ok = await confirmDeleteBotChat(context, _title);
    if (!ok) return;
    try {
      await _repo.deleteChat(widget.chat.id);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      _snack('Não foi possível apagar: $e');
    }
  }

  void _snack(String message) {
    if (!mounted) return;
    showToast(message);
  }

  void _showContext(BotMessage message) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.creamBackground,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.radiusLarge),
        ),
      ),
      builder: (context) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        maxChildSize: 0.9,
        builder: (context, scroll) => ListView(
          controller: scroll,
          padding: const EdgeInsets.all(20),
          children: [
            Text(
              'Enviado junto para o assistente',
              style: AppTheme.sectionTitle,
            ),
            const SizedBox(height: 12),
            SelectableText(
              message.context ?? '',
              style: AppTheme.bodyText.copyWith(fontSize: 14, height: 1.4),
            ),
          ],
        ),
      ),
    );
  }

  // --- Build ---

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.creamBackground,
      appBar: AppBar(
        titleSpacing: 0,
        title: Row(
          children: [
            const BotAvatar(size: 34),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _title,
                    style: AppTheme.sectionTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (_pcKnown)
                    GestureDetector(
                      onTap: _refreshPc,
                      child: Row(
                        children: [
                          Icon(
                            Icons.circle,
                            size: 8,
                            color: _pcOnline
                                ? Colors.green.shade600
                                : Colors.red.shade400,
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              _pcLabel(),
                              style: AppTheme.caption.copyWith(fontSize: 11),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          PopupMenuButton<String>(
            color: AppTheme.white,
            onSelected: (v) => switch (v) {
              'model' => _pickModel(),
              'stt' => _pickStt(),
              'voice' => _pickVoice(),
              'briefing' => _editBriefing(),
              'rename' => _rename(),
              _ => _delete(),
            },
            itemBuilder: (_) => [
              if (!_isCode) ...[
                PopupMenuItem(
                  value: 'model',
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.memory_outlined),
                    title: const Text('Modelo'),
                    subtitle: Text(BotModel.byId(_model).name),
                  ),
                ),
                PopupMenuItem(
                  value: 'stt',
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.hearing_outlined),
                    title: const Text('Transcrição'),
                    subtitle: Text(_stt.label),
                  ),
                ),
                PopupMenuItem(
                  value: 'voice',
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.record_voice_over_outlined),
                    title: const Text('Voz do assistente'),
                    subtitle: Text(KokoroVoice.byId(_voice).name),
                  ),
                ),
                const PopupMenuItem(
                  value: 'briefing',
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.wb_sunny_outlined),
                    title: Text('Resumo da manhã'),
                  ),
                ),
                const PopupMenuDivider(),
              ],
              const PopupMenuItem(value: 'rename', child: Text('Renomear')),
              const PopupMenuItem(
                value: 'delete',
                child: Text('Apagar conversa'),
              ),
            ],
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(child: _buildMessages()),
            // The new-chat grid already shows them all.
            if (_messages.isNotEmpty) _buildQuickActions(),
            _buildComposer(),
          ],
        ),
      ),
    );
  }

  Widget _buildMessages() {
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(color: AppTheme.primaryOrange),
      );
    }
    if (_error != null) {
      return _placeholder(
        Icons.cloud_off_outlined,
        'Não foi possível carregar',
        _error!,
      );
    }
    if (_messages.isEmpty) return _buildSuggestions();

    // Oldest first with day markers, then reversed so the list sticks to
    // the newest message.
    final items = <Object>[];
    DateTime? day;
    for (final m in _messages) {
      final d = DateTime(m.createdAt.year, m.createdAt.month, m.createdAt.day);
      if (day != d) items.add(day = d);
      items.add(m);
    }
    // The newest question still waiting gets a "typing" bubble.
    final waiting = _messages.where((m) => m.isMine && m.isWaiting);
    String? preview;
    if (waiting.isNotEmpty && _messages.last.isMine) {
      final last = waiting.last;
      preview = last.replyPreview;
      items.add(
        last.isTranscribing && last.status == 'processing'
            ? 'transcribing'
            : last.status!,
      );
    }

    final reversed = items.reversed.toList();
    return ListView.builder(
      reverse: true,
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      itemCount: reversed.length,
      itemBuilder: (context, i) {
        final item = reversed[i];
        if (item is DateTime) return _DayPill(date: item);
        if (item is String) return _Typing(status: item, preview: preview);
        final m = item as BotMessage;
        return _BotBubble(
          key: ValueKey(m.id),
          message: m,
          resolveUrl: _repo.audioUrl,
          autoPlay: _autoPlayReply == m.id,
          onShowContext: () => _showContext(m),
          onRetry: () => _repo
              .retry(m.id)
              .catchError(
                (Object e) => _snack('Não foi possível tentar de novo: $e'),
              ),
          onDelete: () => _repo.archiveMessage(m.id),
          onCancel: () => _repo
              .cancel(m.id)
              .catchError(
                (Object e) => _snack('Não foi possível cancelar: $e'),
              ),
        );
      },
    );
  }

  Widget _buildQuickActions() {
    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
        children: [
          for (final a in _actions)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ActionChip(
                avatar: Icon(a.icon, size: 18, color: AppTheme.primaryOrange),
                label: Text(a.label),
                labelStyle: AppTheme.caption.copyWith(
                  color: AppTheme.darkBrown,
                  fontWeight: FontWeight.w600,
                ),
                backgroundColor: AppTheme.white,
                side: BorderSide(color: AppTheme.lightPeach),
                shape: const StadiumBorder(),
                onPressed: _sending ? null : () => _quick(a),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildComposer() {
    return BotComposer(
      busy: _sending,
      onSendText: (text) => _post(text),
      onSendVoice: _sendVoice,
      onAttach: _isCode ? null : _attach,
    );
  }

  /// New chat: what the assistant can do, one tap each.
  Widget _buildSuggestions() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 16),
      children: [
        Icon(
          _isCode ? Icons.terminal : Icons.smart_toy_outlined,
          size: 48,
          color: AppTheme.primaryOrange.withValues(alpha: 0.5),
        ),
        const SizedBox(height: 10),
        Text(
          _isCode ? 'Claude Code no PC' : 'Como posso ajudar?',
          textAlign: TextAlign.center,
          style: AppTheme.sectionTitle,
        ),
        const SizedBox(height: 6),
        Text(
          _isCode
              ? 'Peça mudanças no app: o Claude Code edita o código do '
                    'Recettas no seu PC e a resposta aparece aqui enquanto '
                    'ele trabalha. Commit, publicar e voltar versão são '
                    'botões, feitos pelo PC.'
              : 'Pergunte qualquer coisa, peça para anotar algo ou toque numa '
                    'sugestão. Quem responde é o seu PC; a conversa fica salva.',
          textAlign: TextAlign.center,
          style: AppTheme.caption.copyWith(fontWeight: FontWeight.w400),
        ),
        const SizedBox(height: 18),
        LayoutBuilder(
          builder: (context, box) {
            final w = (box.maxWidth - 10) / 2;
            return Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final a in _actions)
                  SizedBox(
                    width: w,
                    child: Material(
                      color: AppTheme.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: BorderSide(color: AppTheme.lightPeach),
                      ),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: _sending ? null : () => _quick(a),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Row(
                            children: [
                              Icon(a.icon, color: AppTheme.primaryOrange),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  a.label,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: AppTheme.darkBrown,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _placeholder(IconData icon, String title, String body) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 64,
              color: AppTheme.primaryOrange.withValues(alpha: 0.4),
            ),
            const SizedBox(height: 16),
            Text(title, style: AppTheme.sectionTitle),
            const SizedBox(height: 8),
            Text(
              body,
              textAlign: TextAlign.center,
              style: AppTheme.caption.copyWith(fontWeight: FontWeight.w400),
            ),
          ],
        ),
      ),
    );
  }
}

/// Asks before deleting a bot chat; true to go ahead.
Future<bool> confirmDeleteBotChat(BuildContext context, String title) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      backgroundColor: AppTheme.creamBackground,
      title: Text('Apagar conversa?', style: AppTheme.sectionTitle),
      content: Text('"$title" e todas as mensagens dela serão apagadas.'),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancelar'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Apagar', style: TextStyle(color: Colors.red)),
        ),
      ],
    ),
  );
  return ok ?? false;
}

/// Round robot badge, the bot's counterpart to ChatAvatar.
class BotAvatar extends StatelessWidget {
  final double size;
  final IconData icon;

  const BotAvatar({
    super.key,
    this.size = 44,
    this.icon = Icons.smart_toy_outlined,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: const BoxDecoration(
        gradient: AppTheme.primaryGradient,
        shape: BoxShape.circle,
      ),
      child: Icon(icon, color: Colors.white, size: size * 0.55),
    );
  }
}

class _DayPill extends StatelessWidget {
  final DateTime date;

  const _DayPill({required this.date});

  @override
  Widget build(BuildContext context) {
    final t = today();
    final label = date == t
        ? 'Hoje'
        : date == t.subtract(const Duration(days: 1))
        ? 'Ontem'
        : date.year == t.year
        ? formatDayMonth(date)
        : '${formatDayMonth(date)}/${date.year}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          decoration: BoxDecoration(
            color: AppTheme.lightPeach,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Text(label, style: AppTheme.caption.copyWith(fontSize: 11)),
        ),
      ),
    );
  }
}

/// Left-side bubble while the PC works on the newest question.
class _Typing extends StatelessWidget {
  final String status;

  final String? preview;
  const _Typing({required this.status, this.preview});

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: AppTheme.white,
          borderRadius: BorderRadius.circular(16),
          boxShadow: AppTheme.softShadow,
        ),
        child: preview?.isNotEmpty == true
            ? Text(preview!)
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: AppTheme.primaryOrange,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    switch (status) {
                      'transcribing' => 'Transcrevendo seu áudio...',
                      'processing' => 'Pensando...',
                      _ => 'Aguardando o PC responder...',
                    },
                    style: AppTheme.caption.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

/// A document or deck the reply carries; tap opens it (signed URL, in the
/// browser / PDF viewer).
class _AttachmentChip extends StatefulWidget {
  final BotAttachment file;

  const _AttachmentChip({required this.file});

  @override
  State<_AttachmentChip> createState() => _AttachmentChipState();
}

class _AttachmentChipState extends State<_AttachmentChip> {
  bool _opening = false;

  static const _icons = {
    'pdf': Icons.picture_as_pdf_outlined,
    'html': Icons.language,
    'json': Icons.data_object,
  };

  Future<void> _open() async {
    setState(() => _opening = true);
    try {
      final url = await BotChatRepository.instance.fileUrl(widget.file.path);
      final ok = await launchUrl(
        Uri.parse(url),
        mode: LaunchMode.externalApplication,
      );
      if (!ok) throw 'nenhum app abriu o arquivo';
    } catch (e) {
      if (mounted) {
        showToast('Não deu para abrir: $e');
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final f = widget.file;
    return ActionChip(
      onPressed: _opening ? null : _open,
      avatar: _opening
          ? const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(
              _icons[f.format] ?? Icons.attach_file,
              size: 18,
              color: AppTheme.primaryOrange,
            ),
      label: Text(
        f.version > 1 ? '${f.name} · v${f.version}' : f.name,
        overflow: TextOverflow.ellipsis,
      ),
      labelStyle: TextStyle(
        fontSize: 12,
        color: AppTheme.darkBrown,
        fontWeight: FontWeight.w600,
      ),
      backgroundColor: AppTheme.creamBackground,
      side: BorderSide(color: AppTheme.lightPeach),
      shape: const StadiumBorder(),
    );
  }
}

/// One thing a reply saved in the app ("Afazer: Comprar pilhas"), with
/// Desfazer.
class _ActionLine extends StatefulWidget {
  final BotMessage reply;
  final BotAction action;

  const _ActionLine({required this.reply, required this.action});

  @override
  State<_ActionLine> createState() => _ActionLineState();
}

class _ActionLineState extends State<_ActionLine> {
  bool _busy = false;

  static const _icons = {
    'add_todos': Icons.check_box_outlined,
    'create_event': Icons.event_outlined,
    'add_shopping_items': Icons.shopping_cart_outlined,
    'add_expenses': Icons.payments_outlined,
    'log_sleep': Icons.bedtime_outlined,
    'save_pantry': Icons.kitchen_outlined,
    'log_habit': Icons.task_alt,
    'log_weight': Icons.monitor_weight_outlined,
    'log_meter': Icons.speed_outlined,
    'log_dose': Icons.medication_outlined,
    'log_health_event': Icons.monitor_heart_outlined,
    'end_health_event': Icons.healing_outlined,
    'save_medication': Icons.medication_outlined,
    'complete_todo': Icons.check_circle_outline,
    'pin_todo': Icons.push_pin_outlined,
    'move_todo': Icons.swap_vert,
    'archive_todo': Icons.delete_outline,
    'edit_todo': Icons.edit_outlined,
    'merge_todos': Icons.merge,
    'save_note': Icons.sticky_note_2_outlined,
    'append_note': Icons.playlist_add,
  };

  Future<void> _undo() async {
    setState(() => _busy = true);
    try {
      await BotChatRepository.instance.undoAction(widget.reply, widget.action);
    } catch (e) {
      if (mounted) {
        showToast('Não deu para desfazer: $e');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.action;
    final undone = a.isUndone;
    return Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.fromLTRB(8, 2, 2, 2),
      decoration: BoxDecoration(
        color: AppTheme.creamBackground,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            _icons[a.tool] ?? Icons.bolt_outlined,
            size: 16,
            color: undone ? AppTheme.mediumBrown : AppTheme.primaryOrange,
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              a.summary,
              style: TextStyle(
                fontSize: 13,
                color: undone ? AppTheme.mediumBrown : AppTheme.darkBrown,
                decoration: undone ? TextDecoration.lineThrough : null,
              ),
            ),
          ),
          if (a.isDone)
            _busy
                ? const Padding(
                    padding: EdgeInsets.all(10),
                    child: SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                : TextButton(
                    onPressed: _undo,
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      foregroundColor: AppTheme.primaryOrange,
                    ),
                    child: const Text('Desfazer'),
                  )
          else
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              child: Text(
                undone ? 'desfeito' : 'erro',
                style: TextStyle(fontSize: 11, color: AppTheme.mediumBrown),
              ),
            ),
        ],
      ),
    );
  }
}

class _BotBubble extends StatelessWidget {
  final BotMessage message;
  final VoidCallback onShowContext;
  final VoidCallback onRetry;
  final VoidCallback onCancel;
  final Future<void> Function() onDelete;
  final Future<String> Function(String path) resolveUrl;

  final bool autoPlay;

  const _BotBubble({
    required this.autoPlay,
    super.key,
    required this.message,
    required this.resolveUrl,
    required this.onShowContext,
    required this.onRetry,
    required this.onCancel,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final mine = message.isMine;
    final textColor = mine ? Colors.white : AppTheme.darkBrown;
    final style = TextStyle(fontSize: 15, height: 1.35, color: textColor);

    final canCopy =
        message.content.trim().isNotEmpty && !message.isTranscribing;
    final bubble = Container(
      margin: const EdgeInsets.only(bottom: 4),
      // Keep room on the right for the copy button.
      padding: EdgeInsets.fromLTRB(14, 10, canCopy ? 34 : 14, 8),
      constraints: BoxConstraints(
        maxWidth: MediaQuery.of(context).size.width * (mine ? 0.75 : 0.85),
      ),
      decoration: BoxDecoration(
        gradient: mine ? AppTheme.primaryGradient : null,
        color: mine ? null : AppTheme.white,
        borderRadius: BorderRadius.only(
          topLeft: const Radius.circular(16),
          topRight: const Radius.circular(16),
          bottomLeft: Radius.circular(mine ? 16 : 4),
          bottomRight: Radius.circular(mine ? 4 : 16),
        ),
        boxShadow: AppTheme.softShadow,
      ),
      child: Column(
        crossAxisAlignment: mine
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (message.hasContext)
            GestureDetector(
              onTap: onShowContext,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.checklist_rounded,
                      size: 15,
                      color: textColor.withValues(alpha: 0.85),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      'Afazeres anexados',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        decoration: TextDecoration.underline,
                        decorationColor: textColor.withValues(alpha: 0.6),
                        color: textColor.withValues(alpha: 0.85),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (message.hasImages) ...[
            _PhotoStrip(paths: message.imagePaths),
            const SizedBox(height: 6),
          ],
          if (message.hasAudio) ...[
            VoicePlayer(
              path: message.audioPath!,
              autoPlay: autoPlay,
              seconds: message.audioSeconds,
              mine: mine,
              resolveUrl: resolveUrl,
            ),
            const SizedBox(height: 4),
          ],
          if (mine && message.hasAudio)
            // The transcript under the audio, as soon as the PC has it.
            Text(
              message.isTranscribing
                  ? (message.status == 'error' ? '' : 'Transcrevendo...')
                  : message.content,
              style: style.copyWith(
                fontSize: 13,
                fontStyle: message.isTranscribing
                    ? FontStyle.italic
                    : FontStyle.normal,
                color: Colors.white.withValues(alpha: 0.9),
              ),
            )
          else if (mine && message.content.isNotEmpty)
            Text(message.content, style: style)
          else if (mine)
            const SizedBox.shrink()
          else
            // Markdown plus ```chart / ```stats blocks.
            BotRichText(text: message.content, style: style),
          if (!mine && message.actions.isNotEmpty)
            for (final a in message.actions)
              _ActionLine(reply: message, action: a),
          if (!mine && message.attachments.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final f in message.attachments) _AttachmentChip(file: f),
                ],
              ),
            ),
          const SizedBox(height: 3),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!mine && message.model != null)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Text(
                    BotModel.byId(message.model).name,
                    style: TextStyle(fontSize: 10, color: AppTheme.mediumBrown),
                  ),
                ),
              Text(
                formatChatTime(message.createdAt),
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w500,
                  color: mine
                      ? Colors.white.withValues(alpha: 0.85)
                      : AppTheme.mediumBrown,
                ),
              ),
            ],
          ),
        ],
      ),
    );

    final text = message.content.trim();
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Column(
        crossAxisAlignment: mine
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        children: [
          GestureDetector(
            onLongPress: () =>
                showMessageActions(context, text: text, onDelete: onDelete),
            child: canCopy
                ? Stack(
                    children: [
                      bubble,
                      Positioned(
                        top: 4,
                        right: 4,
                        child: _CopyReplyButton(
                          text: message.content,
                          color: mine
                              ? Colors.white.withValues(alpha: 0.85)
                              : AppTheme.mediumBrown,
                        ),
                      ),
                    ],
                  )
                : bubble,
          ),
          if (mine && message.status == 'error') _errorLine(),
          if (mine && message.isWaiting) _waitingLine(),
        ],
      ),
    );
  }

  Widget _errorLine() {
    final cancelled = message.errorMessage == 'Cancelado';
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              cancelled
                  ? 'Cancelado'
                  : 'Sem resposta: ${message.errorMessage ?? 'erro'}',
              style: AppTheme.caption.copyWith(
                fontSize: 11,
                color: cancelled ? AppTheme.mediumBrown : Colors.red.shade700,
              ),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          TextButton(
            onPressed: onRetry,
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              foregroundColor: AppTheme.primaryOrange,
            ),
            child: const Text('Tentar de novo'),
          ),
        ],
      ),
    );
  }

  Widget _waitingLine() {
    return TextButton(
      onPressed: onCancel,
      style: TextButton.styleFrom(
        visualDensity: VisualDensity.compact,
        foregroundColor: AppTheme.mediumBrown,
      ),
      child: const Text('Cancelar', style: TextStyle(fontSize: 12)),
    );
  }
}

/// Copy icon in the top-right corner of a message bubble.
class _CopyReplyButton extends StatefulWidget {
  final String text;
  final Color color;

  const _CopyReplyButton({required this.text, required this.color});

  @override
  State<_CopyReplyButton> createState() => _CopyReplyButtonState();
}

class _CopyReplyButtonState extends State<_CopyReplyButton> {
  bool _copied = false;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.text));
    if (!mounted) return;
    setState(() => _copied = true);
    await Future<void>.delayed(const Duration(seconds: 2));
    if (mounted) setState(() => _copied = false);
  }

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: _copied ? 'Copiado' : 'Copiar',
      child: InkResponse(
        onTap: _copy,
        radius: 18,
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Icon(
            _copied ? Icons.check_rounded : Icons.copy_rounded,
            size: 16,
            color: _copied ? Colors.green.shade600 : widget.color,
          ),
        ),
      ),
    );
  }
}

/// Photos of a message (migration 059): thumbnails, tap for full screen.
class _PhotoStrip extends StatelessWidget {
  final List<String> paths;

  const _PhotoStrip({required this.paths});

  @override
  Widget build(BuildContext context) {
    final size = paths.length == 1 ? 200.0 : 96.0;
    return Wrap(
      spacing: 4,
      runSpacing: 4,
      children: [
        for (final p in paths)
          FutureBuilder<String>(
            future: BotChatRepository.instance.imageUrl(p),
            builder: (context, snap) {
              final url = snap.data;
              return GestureDetector(
                onTap: url == null ? null : () => _open(context, url),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                    width: size,
                    height: size,
                    color: Colors.black12,
                    child: url == null
                        ? (snap.hasError
                              ? const Icon(Icons.broken_image_outlined)
                              : const Center(
                                  child: SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  ),
                                ))
                        : Image.network(
                            url,
                            fit: BoxFit.cover,
                            errorBuilder: (_, _, _) =>
                                const Icon(Icons.broken_image_outlined),
                          ),
                  ),
                ),
              );
            },
          ),
      ],
    );
  }

  void _open(BuildContext context, String url) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) => Scaffold(
          backgroundColor: Colors.black,
          appBar: AppBar(
            backgroundColor: Colors.black,
            foregroundColor: Colors.white,
          ),
          body: Center(
            child: InteractiveViewer(maxScale: 5, child: Image.network(url)),
          ),
        ),
      ),
    );
  }
}

/// Preview of the photos about to be sent, with an optional caption.
/// Pops the caption ('' for none), or null when cancelled.
class _PhotoSendDialog extends StatefulWidget {
  final List<Uint8List> photos;
  final String caption;

  const _PhotoSendDialog({required this.photos, required this.caption});

  @override
  State<_PhotoSendDialog> createState() => _PhotoSendDialogState();
}

class _PhotoSendDialogState extends State<_PhotoSendDialog> {
  late final _controller = TextEditingController(text: widget.caption);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final single = widget.photos.length == 1;
    return AlertDialog(
      backgroundColor: AppTheme.creamBackground,
      title: Text(
        single ? 'Enviar foto' : 'Enviar ${widget.photos.length} fotos',
        style: AppTheme.sectionTitle,
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final p in widget.photos)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: Image.memory(
                      p,
                      width: single ? 220 : 100,
                      height: single ? 220 : 100,
                      fit: BoxFit.cover,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _controller,
              minLines: 1,
              maxLines: 4,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                hintText: 'Pergunte algo sobre a foto (opcional)',
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        FilledButton.icon(
          onPressed: () => Navigator.pop(context, _controller.text.trim()),
          icon: const Icon(Icons.send, size: 18),
          label: const Text('Enviar'),
        ),
      ],
    );
  }
}
