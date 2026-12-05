import 'dart:js_interop';

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

/// Shows [html] in an <iframe srcdoc>, so its scripts (Chart.js) run and
/// the browser can print it - its print dialog also saves as PDF.
class HtmlFrame extends StatelessWidget {
  final String html;

  const HtmlFrame({super.key, required this.html});

  /// The frame on screen; reports show one at a time.
  static web.HTMLIFrameElement? _last;

  /// Prints the report on screen, charts already drawn.
  static void printLast() => _last?.contentWindow?.print();

  @override
  Widget build(BuildContext context) {
    return HtmlElementView.fromTagName(
      // A new report replaces the element rather than reloading it.
      key: ValueKey(html.hashCode),
      tagName: 'iframe',
      onElementCreated: (element) {
        final frame = element as web.HTMLIFrameElement;
        frame.style
          ..border = 'none'
          ..width = '100%'
          ..height = '100%'
          ..backgroundColor = '#CCCCCC';
        frame.srcdoc = html.toJS;
        _last = frame;
      },
    );
  }
}
