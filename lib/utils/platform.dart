import 'package:flutter/foundation.dart';

/// Platform checks that are safe on the web build too: dart:io's
/// `Platform.isX` throws in a browser, so code that runs there goes
/// through these instead.

/// webview_flutter has an implementation (not on web, Windows or Linux).
bool get hasWebView =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.macOS);
