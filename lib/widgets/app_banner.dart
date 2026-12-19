import 'dart:async';
import 'package:flutter/material.dart';
import '../app_theme.dart';

/// One notice for the top-of-screen balloon (see [AppBannerHost]).
class AppBannerData {
  AppBannerData({
    required this.title,
    this.body = '',
    this.icon = Icons.info_outline,
    this.iconColor,
    this.backgroundColor,
    this.titleColor,
    this.bodyColor,
    this.onTap,
    this.actionLabel,
    this.onAction,
  }) : id = _nextId++;

  static int _nextId = 0;

  /// Distinguishes two notices with the same text, so the second one
  /// still animates in.
  final int id;
  final String title;
  final String body;
  final IconData icon;
  final Color? iconColor;
  // Null = the current theme's surface/text colors, resolved at paint
  // time so a banner follows a light/dark switch.
  final Color? backgroundColor;
  final Color? titleColor;
  final Color? bodyColor;
  final VoidCallback? onTap;
  final String? actionLabel;
  final VoidCallback? onAction;
}

/// App-wide notification balloon. It is drawn above the Navigator (see
/// [AppBannerHost] in MaterialApp.builder), so it shows on every screen,
/// pushed routes and sheets included. Replaces SnackBars app-wide.
class AppBanner {
  AppBanner._();

  static final ValueNotifier<AppBannerData?> current = ValueNotifier(null);
  static Timer? _timer;

  static void show({
    required String title,
    String body = '',
    IconData icon = Icons.info_outline,
    Color? iconColor,
    Color? backgroundColor,
    Color? titleColor,
    Color? bodyColor,
    Duration duration = const Duration(seconds: 4),
    VoidCallback? onTap,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    _timer?.cancel();
    current.value = AppBannerData(
      title: title,
      body: body,
      icon: icon,
      iconColor: iconColor,
      backgroundColor: backgroundColor,
      titleColor: titleColor,
      bodyColor: bodyColor,
      onTap: onTap,
      actionLabel: actionLabel,
      onAction: onAction,
    );
    _timer = Timer(duration, dismiss);
  }

  static void dismiss() {
    _timer?.cancel();
    _timer = null;
    current.value = null;
  }
}

const _errorPrefixes = [
  'falha',
  'erro',
  'não foi possível',
  'não deu',
  'não consegui',
  'sem conexão',
  'sem histórico',
];

/// Short notice in the app's balloon style (the old SnackBar call sites).
///
/// "Prefix: detail" messages are split into a bold title and a body
/// line. Messages starting with "Falha", "Erro", "Não foi possível"…
/// get the red error icon unless [error] says otherwise.
void showToast(
  String message, {
  String? body,
  IconData? icon,
  bool? error,
  bool success = false,
  String? actionLabel,
  VoidCallback? onAction,
  VoidCallback? onTap,
  Duration? duration,
}) {
  var title = message.trim();
  var detail = body ?? '';
  if (body == null) {
    final cut = title.indexOf(': ');
    if (cut > 0 && cut <= 48) {
      detail = title.substring(cut + 2).trim();
      title = title.substring(0, cut);
    }
  }
  final lower = message.trimLeft().toLowerCase();
  final isError = error ?? _errorPrefixes.any(lower.startsWith);
  AppBanner.show(
    title: title,
    body: detail,
    icon: icon ??
        (isError
            ? Icons.error_outline
            : success
                ? Icons.check_circle_outline
                : Icons.info_outline),
    iconColor: isError
        ? Colors.red
        : success
            ? Colors.green.shade600
            : null,
    actionLabel: actionLabel,
    onAction: onAction,
    onTap: onTap,
    duration: duration ??
        Duration(seconds: actionLabel != null || isError ? 6 : 4),
  );
}

/// Stacks the balloon over the whole app. Used in MaterialApp.builder.
class AppBannerHost extends StatelessWidget {
  const AppBannerHost({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        child,
        ValueListenableBuilder<AppBannerData?>(
          valueListenable: AppBanner.current,
          builder: (context, data, _) => AnimatedSwitcher(
            duration: const Duration(milliseconds: 300),
            transitionBuilder: (child, animation) => SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, -1),
                end: Offset.zero,
              ).animate(CurvedAnimation(
                  parent: animation, curve: Curves.easeOutCubic)),
              child: FadeTransition(opacity: animation, child: child),
            ),
            child: data != null
                ? _BannerCard(key: ValueKey(data.id), data: data)
                : const SizedBox.shrink(key: ValueKey('_banner_empty')),
          ),
        ),
      ],
    );
  }
}

class _BannerCard extends StatelessWidget {
  const _BannerCard({super.key, required this.data});

  final AppBannerData data;

  @override
  Widget build(BuildContext context) {
    final iconColor = data.iconColor ?? AppTheme.primaryOrange;
    final bodyColor = data.bodyColor ?? AppTheme.mediumBrown;
    return Align(
      alignment: Alignment.topCenter,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Material(
            elevation: 6,
            borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
            color: data.backgroundColor ?? AppTheme.white,
            child: InkWell(
              // Null for the plain notices; a chat banner opens the
              // conversation it announced.
              onTap: data.onTap,
              borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: iconColor.withValues(alpha: 0.15),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(data.icon, color: iconColor, size: 20),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            data.title,
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 14,
                              color: data.titleColor ?? AppTheme.darkBrown,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (data.body.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              data.body,
                              style: TextStyle(fontSize: 13, color: bodyColor),
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (data.actionLabel != null) ...[
                      const SizedBox(width: 4),
                      TextButton(
                        onPressed: () {
                          AppBanner.dismiss();
                          data.onAction?.call();
                        },
                        style: TextButton.styleFrom(
                          foregroundColor: AppTheme.primaryOrange,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: const Size(0, 32),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: Text(data.actionLabel!,
                            style:
                                const TextStyle(fontWeight: FontWeight.w600)),
                      ),
                    ],
                    const SizedBox(width: 4),
                    GestureDetector(
                      onTap: AppBanner.dismiss,
                      behavior: HitTestBehavior.opaque,
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(Icons.close, size: 18, color: bodyColor),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
