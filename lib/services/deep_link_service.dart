import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart' show Icons;
import 'package:supabase_flutter/supabase_flutter.dart' show Supabase;

import '../models/bot_chat.dart';
import '../models/chat.dart';
import '../screens/home_shell.dart' show homeShellKey;
import 'chat_notifier.dart';
import 'pharmacy_labels.dart';
import 'supabase_service.dart';

/// Opens a chat from a link, e.g. the "Abrir no Recettas" link in the
/// Discord notifications (migration 061):
///
///   `recettas://chat/ROOM_ID`     person-to-person chat
///   `recettas://bot/BOT_CHAT_ID`  assistant chat
///   `recettas://dose/PACKAGE_ID,...`  a Farmácia QR label (PharmacyLabels)
///
/// The Discord link goes to web/abrir.html, which launches one of these
/// in the installed app, or else opens the web build as
/// `/?chat=<id>` / `/?bot=<id>`, read here from the page address.
class DeepLinkService {
  DeepLinkService._();
  static final instance = DeepLinkService._();

  StreamSubscription<Uri>? _sub;

  Future<void> init() async {
    if (kIsWeb) {
      _handle(Uri.base);
      return;
    }
    try {
      final links = AppLinks();
      // A link that launched the app arrives here; one that arrives
      // while it runs comes through the stream.
      final initial = await links.getInitialLink();
      if (initial != null) _handle(initial);
      _sub = links.uriLinkStream.listen(_handle, onError: (_) {});
    } catch (_) {
      // Platforms without the plugin (desktop builds) simply ignore links.
    }
  }

  void dispose() => _sub?.cancel();

  /// (kind, id) from either form, or null for unrelated links (the
  /// Supabase auth callbacks also come through app_links).
  static (String, String)? parse(Uri uri) {
    String? kind;
    String? id;
    if (uri.scheme == 'recettas') {
      kind = uri.host;
      id = uri.pathSegments.isNotEmpty ? uri.pathSegments.first : null;
    } else {
      final q = uri.queryParameters;
      if (q['chat'] != null) {
        kind = 'chat';
        id = q['chat'];
      } else if (q['bot'] != null) {
        kind = 'bot';
        id = q['bot'];
      }
    }
    final uuid = RegExp(r'^[0-9a-fA-F-]{36}$');
    if ((kind == 'chat' || kind == 'bot') && id != null && uuid.hasMatch(id)) {
      return (kind!, id);
    }
    return null;
  }

  Future<void> _handle(Uri uri) async {
    final target = parse(uri);
    final doseFor = PharmacyLabels.parse(uri.toString());
    if (target == null && doseFor == null) return;
    // The shell may not be built yet on a cold start.
    for (var i = 0; i < 50 && homeShellKey.currentState == null; i++) {
      await Future.delayed(const Duration(milliseconds: 100));
    }
    final shell = homeShellKey.currentState;
    if (shell == null) return;
    if (SupabaseService.currentUser == null) {
      shell.showBanner(
        title: 'Entre na sua conta',
        body: 'Depois de entrar, abra o link de novo.',
        icon: Icons.lock_outline,
      );
      return;
    }
    if (target == null) {
      shell.openPharmacy(doseFor!);
      return;
    }
    try {
      final (kind, id) = target;
      if (kind == 'chat') {
        shell.openChat(await _room(id));
      } else {
        final row = await Supabase.instance.client
            .from('bot_chats')
            .select()
            .eq('id', id)
            .single();
        shell.openBotChat(BotChat.fromJson(row));
      }
    } catch (_) {
      shell.showBanner(
        title: 'Conversa não encontrada',
        body: 'Ela pode ter sido apagada.',
        icon: Icons.error_outline,
      );
    }
  }

  /// The inbox copy when it is loaded (it has the partner's name), or a
  /// fresh read.
  Future<ChatRoom> _room(String id) async {
    for (var i = 0; i < 30; i++) {
      for (final room in ChatNotifier.instance.rooms.value) {
        if (room.id == id) return room;
      }
      await Future.delayed(const Duration(milliseconds: 100));
    }
    final row = await Supabase.instance.client
        .from('chat_rooms')
        .select()
        .eq('id', id)
        .single();
    final room = ChatRoom.fromJson(row);
    final partner = room.partnerEmail(SupabaseService.currentEmail ?? '');
    try {
      final names = await SupabaseService.getChatPartnerNames({partner});
      return room.withPartnerName(names[partner]);
    } catch (_) {
      return room;
    }
  }
}
