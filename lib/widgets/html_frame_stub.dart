import 'package:flutter/widgets.dart';

/// Native stand-in for the web-only [HtmlFrame]; see html_frame.dart.
class HtmlFrame extends StatelessWidget {
  final String html;

  const HtmlFrame({super.key, required this.html});

  /// Opens the browser's print dialog for the last frame shown.
  static void printLast() =>
      throw UnsupportedError('HtmlFrame is only available on the web');

  @override
  Widget build(BuildContext context) =>
      throw UnsupportedError('HtmlFrame is only available on the web');
}
