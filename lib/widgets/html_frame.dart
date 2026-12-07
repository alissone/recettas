// Renders a generated HTML report inside the page on the web build, where
// webview_flutter has no implementation. Native builds get a stub that is
// never used: they show the report in a WebView instead.
export 'html_frame_stub.dart'
    if (dart.library.js_interop) 'html_frame_web.dart';
