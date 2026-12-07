import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/material.dart';
import 'package:web/web.dart' as web;

import 'source_editor_api.dart';

export 'source_editor_api.dart';

const bool kSourceEditorAvailable = true;

// window.RecettasEditor, from web/editor/note_editor.js (built from
// web_editor/src/editor.js), loaded the first time a note is opened.
@JS('RecettasEditor')
external _Api? get _api;

extension type _Api._(JSObject _) implements JSObject {
  external _Handle create(web.HTMLElement parent, String text, _Opts opts);
}

extension type _Opts._(JSObject _) implements JSObject {
  external factory _Opts({
    bool vim,
    String placeholder,
    JSFunction onChange,
    JSFunction onSave,
    JSFunction onQuit,
  });
}

extension type _Handle._(JSObject _) implements JSObject {
  external String getValue();
  external void setValue(String value);
  external void focus();
  external void setVim(bool on);
  external void wrap(String left, String right);
  external void insertBlock(String block, int cursorAt);
  external void destroy();
}

Future<void>? _loading;

Future<void> _loadScript() {
  if (_api != null) return Future.value();
  return _loading ??= () {
    final done = Completer<void>();
    final script = web.HTMLScriptElement()..src = 'editor/note_editor.js';
    script.onload = ((web.Event _) => done.complete()).toJS;
    script.onerror = ((web.Event _) {
      _loading = null;
      done.completeError('editor/note_editor.js não carregou');
    }).toJS;
    web.document.head!.append(script);
    return done.future;
  }();
}

/// CodeMirror in the page, two-way bound to [text]: each keystroke updates
/// the controller (so the preview rebuilds live), and changes made to the
/// controller from Dart are pushed into the editor.
class SourceEditor extends StatefulWidget {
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
  State<SourceEditor> createState() => _SourceEditorState();
}

class _SourceEditorState extends State<SourceEditor> {
  _Handle? _editor;
  bool _fromEditor = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.text.addListener(_pushToEditor);
  }

  @override
  void didUpdateWidget(SourceEditor old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text) {
      old.text.removeListener(_pushToEditor);
      widget.text.addListener(_pushToEditor);
    }
    if (old.vim != widget.vim) _editor?.setVim(widget.vim);
    if (old.controller != widget.controller) _bindController();
  }

  @override
  void dispose() {
    widget.text.removeListener(_pushToEditor);
    widget.controller
      ..onWrap = null
      ..onInsertBlock = null
      ..onFocus = null;
    _editor?.destroy();
    super.dispose();
  }

  void _pushToEditor() {
    if (_fromEditor) return;
    _editor?.setValue(widget.text.text);
  }

  void _bindController() {
    final e = _editor;
    if (e == null) return;
    widget.controller
      ..onWrap = ((l, r) => e.wrap(l, r))
      ..onInsertBlock = ((b, c) => e.insertBlock(b, c))
      ..onFocus = (() => e.focus());
  }

  Future<void> _attach(web.HTMLDivElement div) async {
    try {
      await _loadScript();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
      return;
    }
    if (!mounted || _api == null) return;
    _editor = _api!.create(
      div,
      widget.text.text,
      _Opts(
        vim: widget.vim,
        placeholder: widget.placeholder,
        onChange: ((String value) {
          _fromEditor = true;
          widget.text.text = value;
          _fromEditor = false;
        }).toJS,
        onSave: (() => widget.onSave?.call()).toJS,
        onQuit: (() => widget.onQuit?.call()).toJS,
      ),
    );
    _bindController();
    _editor!.focus();
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      // The bundle didn't load: a plain field still lets you write.
      return TextField(
        controller: widget.text,
        maxLines: null,
        expands: true,
        textAlignVertical: TextAlignVertical.top,
        style: const TextStyle(
          fontFamily: 'monospace',
          fontSize: 14,
          height: 1.5,
        ),
        decoration: InputDecoration(
          border: InputBorder.none,
          helperText: _error,
        ),
      );
    }
    return HtmlElementView.fromTagName(
      tagName: 'div',
      onElementCreated: (Object element) {
        final div = element as web.HTMLDivElement;
        div.style
          ..width = '100%'
          ..height = '100%';
        _attach(div);
      },
    );
  }
}
