import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// The clipboard's `text/html` (e.g. a table copied from an e-mail), or null
/// when there is none or the browser refuses (Firefox, denied permission).
Future<String?> readClipboardHtml() async {
  try {
    final items = await web.window.navigator.clipboard.read().toDart;
    for (final item in items.toDart) {
      final types = item.types.toDart.map((t) => t.toDart).toList();
      if (!types.contains('text/html')) continue;
      final blob = await item.getType('text/html').toDart;
      final text = await blob.text().toDart;
      return text.toDart;
    }
  } catch (_) {
    // Unsupported or permission denied: plain text is used instead.
  }
  return null;
}
