// Reads `text/html` from the clipboard and receives the browser's copy / cut /
// paste events where the platform allows it (web); elsewhere these are
// no-ops and the grid falls back to the platform clipboard.
export 'sheet_clipboard_target.dart';
export 'sheet_clipboard_html_stub.dart'
    if (dart.library.js_interop) 'sheet_clipboard_html_web.dart';
