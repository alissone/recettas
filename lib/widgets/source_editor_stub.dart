import 'package:flutter/widgets.dart';

import 'source_editor_api.dart';

export 'source_editor_api.dart';

/// Only the web build has the code editor.
const bool kSourceEditorAvailable = false;

class SourceEditor extends StatelessWidget {
  final TextEditingController text;
  final SourceEditorController controller;
  final bool vim;
  final String placeholder;
  final VoidCallback? onSave;
  final VoidCallback? onQuit;

  const SourceEditor({
    super.key,
    required this.text,
    required this.controller,
    this.vim = false,
    this.placeholder = '',
    this.onSave,
    this.onQuit,
  });

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
