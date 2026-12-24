import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../app_theme.dart';

/// Runs [pick] with a loading dialog behind the gallery. iOS closes the
/// gallery at once and only then downloads photos kept in iCloud, which
/// can take a while; a second pick meanwhile would cancel the first.
/// Null when the user gave up waiting.
Future<List<XFile>?> whilePreparingPhotos(
  BuildContext context,
  Future<List<XFile>> Function() pick,
) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  var cancelled = false;
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => PopScope(
      canPop: false,
      child: AlertDialog(
        backgroundColor: AppTheme.creamBackground,
        content: const Row(
          children: [
            SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: 16),
            Expanded(
              child: Text(
                'Preparando fotos...\n'
                'As que estão no iCloud são baixadas antes.',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              if (cancelled) return;
              cancelled = true;
              navigator.pop();
            },
            child: const Text('Cancelar'),
          ),
        ],
      ),
    ),
  );
  try {
    final files = await pick();
    return cancelled ? null : files;
  } catch (_) {
    if (cancelled) return null;
    rethrow;
  } finally {
    if (!cancelled && navigator.mounted) navigator.pop();
  }
}
