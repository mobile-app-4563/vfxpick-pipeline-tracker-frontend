// Reads `text/html` from the clipboard where the platform allows it (web);
// elsewhere returns null and the grid falls back to plain text.
export 'sheet_clipboard_html_stub.dart'
    if (dart.library.js_interop) 'sheet_clipboard_html_web.dart';
