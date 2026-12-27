import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_theme.dart';
import '../models/chat.dart';
import '../screens/chat_list_screen.dart' show ChatAvatar;
import '../services/chat_notifier.dart';
import '../services/cloud_file_repository.dart';
import '../services/supabase_service.dart';
import 'notes_list.dart';
import 'app_banner.dart';

/// Long-press menu of a chat bubble (person or assistant): copy the text,
/// forward it to someone in the inbox or, with [onDelete], delete it
/// (the chats only archive it, migration 057).
Future<void> showMessageActions(
  BuildContext context, {
  required String text,
  ChatMessage? fileMessage,
  String? excludeRoomId,
  Future<void> Function()? onDelete,
}) async {
  final hasText = fileMessage == null && text.trim().isNotEmpty;
  final action = await showModalBottomSheet<String>(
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
          const SizedBox(height: 8),
          if (hasText)
            ListTile(
              leading: const Icon(Icons.copy_rounded),
              title: const Text('Copiar'),
              onTap: () => Navigator.pop(context, 'copy'),
            ),
          if (hasText)
            ListTile(
              leading: const Icon(Icons.text_fields_rounded),
              title: const Text('Selecionar texto'),
              onTap: () => Navigator.pop(context, 'select'),
            ),
          if (hasText)
            ListTile(
              leading: const Icon(Icons.sticky_note_2_outlined),
              title: const Text('Salvar em nota'),
              onTap: () => Navigator.pop(context, 'note'),
            ),
          if (hasText || fileMessage != null)
            ListTile(
              leading: const Icon(Icons.forward_rounded),
              title: const Text('Encaminhar'),
              onTap: () => Navigator.pop(context, 'forward'),
            ),
          if (onDelete != null)
            ListTile(
              leading: Icon(
                Icons.delete_outline_rounded,
                color: Colors.red.shade700,
              ),
              title: Text(
                'Apagar mensagem',
                style: TextStyle(color: Colors.red.shade700),
              ),
              onTap: () => Navigator.pop(context, 'delete'),
            ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
  if (action == null || !context.mounted) return;
  if (action == 'copy') {
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) _snack(context, 'Copiado');
    return;
  }
  if (action == 'select') {
    await showSelectableText(context, text);
    return;
  }
  if (action == 'note') {
    await saveTextToNote(context, text);
    return;
  }
  if (action == 'delete') {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Apagar mensagem?'),
        content: const Text('Ela some da conversa.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red.shade700),
            child: const Text('Apagar'),
          ),
        ],
      ),
    );
    if (sure != true || !context.mounted) return;
    try {
      await onDelete!();
    } catch (e) {
      if (context.mounted) _snack(context, 'Não foi possível apagar: $e');
    }
    return;
  }
  await forwardMessage(
    context,
    text: text,
    fileMessage: fileMessage,
    excludeRoomId: excludeRoomId,
  );
}

/// Full-screen view of a message where any part of the text can be selected
/// (the bubbles themselves use long-press for the actions menu).
Future<void> showSelectableText(BuildContext context, String text) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (context) => Scaffold(
        backgroundColor: AppTheme.creamBackground,
        appBar: AppBar(
          title: const Text('Selecionar texto'),
          actions: [
            IconButton(
              tooltip: 'Copiar tudo',
              icon: const Icon(Icons.copy_rounded),
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: text));
                if (context.mounted) _snack(context, 'Copiado');
              },
            ),
          ],
        ),
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: SelectableText(
              text,
              style: TextStyle(
                fontSize: 16,
                height: 1.4,
                color: AppTheme.darkBrown,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Picks a person from the inbox and sends them [text] (or, for a file
/// message, a copy of the file).
Future<void> forwardMessage(
  BuildContext context, {
  required String text,
  ChatMessage? fileMessage,
  String? excludeRoomId,
}) async {
  final myEmail = SupabaseService.currentEmail ?? '';
  final rooms = ChatNotifier.instance.rooms.value
      .where((r) => r.id != excludeRoomId)
      .toList();
  if (rooms.isEmpty) {
    _snack(context, 'Nenhuma conversa com pessoas para encaminhar.');
    return;
  }
  final room = await showModalBottomSheet<ChatRoom>(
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
      initialChildSize: 0.5,
      maxChildSize: 0.9,
      builder: (context, scroll) => ListView(
        controller: scroll,
        padding: const EdgeInsets.fromLTRB(12, 16, 12, 16),
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: Text('Encaminhar para', style: AppTheme.sectionTitle),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
            child: Text(
              fileMessage?.fileName ?? text.trim().replaceAll('\n', ' '),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: AppTheme.caption.copyWith(fontWeight: FontWeight.w400),
            ),
          ),
          for (final r in rooms)
            ListTile(
              leading: ChatAvatar(label: r.partnerLabel(myEmail), size: 38),
              title: Text(
                r.partnerLabel(myEmail),
                style: AppTheme.valueBold,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: r.partnerName == null
                  ? null
                  : Text(r.partnerEmail(myEmail), style: AppTheme.caption),
              trailing: const Icon(
                Icons.send_rounded,
                color: AppTheme.primaryOrange,
              ),
              onTap: () => Navigator.pop(context, r),
            ),
        ],
      ),
    ),
  );
  if (room == null || !context.mounted) return;
  try {
    if (fileMessage != null && fileMessage.hasFile) {
      final bytes = await CloudFileRepository.instance.downloadChatAttachment(
        fileMessage.filePath!,
      );
      await CloudFileRepository.instance.sendChatAttachment(
        roomId: room.id,
        name: fileMessage.fileName!,
        bytes: bytes,
        mimeType: fileMessage.fileMime,
      );
    } else {
      await SupabaseService.sendChatMessage(room.id, text);
    }
    if (context.mounted) {
      _snack(context, 'Encaminhado para ${room.partnerLabel(myEmail)}');
    }
  } catch (e) {
    if (context.mounted) _snack(context, 'Não foi possível encaminhar: $e');
  }
}

void _snack(BuildContext context, String message) {
  showToast(message);
}
