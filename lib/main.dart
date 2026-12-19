import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'app_theme.dart';
import 'screens/home_shell.dart' show HomeShell, homeShellKey;
import 'services/bot_chat_repository.dart';
import 'services/chat_notifier.dart';
import 'services/deep_link_service.dart';
import 'services/incoming_files_service.dart';
import 'services/lists_repository.dart';
import 'services/local_db.dart';
import 'services/share_intake.dart';
import 'services/theme_controller.dart';
import 'services/todo_repository.dart';
import 'services/voice_agent_notifier.dart';
import 'services/voice_note_repository.dart';
import 'widgets/app_banner.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  LocalDb.initPlatform();

  await Supabase.initialize(
    url: 'https://jixjuabvprbyupmaqtma.supabase.co',
    publishableKey: 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImppeGp1YWJ2cHJieXVwbWFxdG1hIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODE2NTE1MDgsImV4cCI6MjA5NzIyNzUwOH0.RSCK1BMUSA_6M3THDOVnJQzP9RpcPspCL75R7UcBnbk',
  );

  // Before the first frame, so a dark-mode user never sees a light flash.
  await ThemeController.instance.init();

  await TodoRepository.instance.init();
  // Gastos + Compras: same offline-first cache, own queue.
  await ListsRepository.instance.init();

  // "Resumir meus afazeres" in the assistant chat reads the same local
  // cache (and order) as the Afazeres tab.
  BotChatRepository.loadTodos = () async => (
        await TodoRepository.instance.getTodos(),
        await TodoRepository.instance.getCategories(),
      );
  // Undoing something the assistant created (or it adding todos,
  // shopping items or gastos): pull the server's lists again.
  BotChatRepository.refreshLists = () => Future.wait([
        TodoRepository.instance.sync(),
        ListsRepository.instance.sync(),
      ]);

  // Recordings live on disk, which the web build doesn't have.
  if (!kIsWeb) unawaited(VoiceNoteRepository.instance.init());

  // Snackbar/dialog for what the local assistant did with a voice note,
  // wherever the user is in the app.
  if (!kIsWeb) unawaited(VoiceAgentNotifier.instance.init());

  // Android share sheet -> Arquivos (iOS goes through IncomingFilesService).
  unawaited(ShareIntake.instance.init());

  // Subscribes to the chat inbox for the whole session: the unread
  // badge and the in-app banner have to work before the Chat tab is
  // ever opened. Not awaited - a slow network must not hold up the
  // first frame.
  unawaited(ChatNotifier.instance.init());

  // A file shared into Recettas launches the app, so the queue has to be
  // picked up at startup and not only when Arquivos is opened.
  unawaited(IncomingFilesService.instance.init());

  // "Abrir no Recettas" links from the Discord notifications (061).
  unawaited(DeepLinkService.instance.init());

  runApp(const RecettasApp());
}

class RecettasApp extends StatelessWidget {
  const RecettasApp({super.key});

  @override
  Widget build(BuildContext context) {
    // Rebuilt when the light/dark choice changes; the rest of the tree
    // is refreshed by ThemeController itself.
    return ListenableBuilder(
      listenable: ThemeController.instance,
      builder: (context, _) => MaterialApp(
      scaffoldMessengerKey: kIsWeb ? null : ShareIntake.instance.messengerKey,
      navigatorKey: kIsWeb ? null : ShareIntake.instance.navigatorKey,
      title: 'Recettas',
      theme: AppTheme.themeData,
      home: HomeShell(key: homeShellKey),
      debugShowCheckedModeBanner: false,
      // Status bar icons for screens without an AppBar (AppBars set
      // their own from their background).
      builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
        value: AppTheme.isDark
            ? SystemUiOverlayStyle.light
            : SystemUiOverlayStyle.dark,
        // The notification balloon sits above every route (AppBanner).
        child: AppBannerHost(child: child!),
      ),
      ),
    );
  }
}
