import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'sheet_clipboard_target.dart';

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

/// Web builds route Ctrl+C / Ctrl+X / Ctrl+V through the browser's copy,
/// cut and paste events (see [SheetClipboardTarget]).
const bool hasClipboardEvents = true;

SheetClipboardTarget? _target;
bool _installed = false;

SheetClipboardTarget? get clipboardTarget => _target;

/// The grid that should answer clipboard events (null = none).
void setClipboardTarget(SheetClipboardTarget? target) {
  _target = target;
  if (_installed || target == null) return;
  _installed = true;
  web.document.addEventListener(
    'copy',
    ((web.Event e) => _onCopy(e as web.ClipboardEvent, cut: false)).toJS,
  );
  web.document.addEventListener(
    'cut',
    ((web.Event e) => _onCopy(e as web.ClipboardEvent, cut: true)).toJS,
  );
  web.document.addEventListener(
    'paste',
    ((web.Event e) => _onPaste(e as web.ClipboardEvent)).toJS,
  );
}

void _onCopy(web.ClipboardEvent event, {required bool cut}) {
  final data = event.clipboardData;
  final payload = _target?.onClipboardCopy(cut: cut);
  if (data == null || payload == null) return;
  data.setData('text/plain', payload.text);
  data.setData('text/html', payload.html);
  event.preventDefault();
}

void _onPaste(web.ClipboardEvent event) {
  final target = _target;
  if (target == null) return;
  final data = event.clipboardData;
  final text = data?.getData('text/plain');
  final html = data?.getData('text/html');
  if (target.onClipboardPaste(
    text == null || text.isEmpty ? null : text,
    html == null || html.isEmpty ? null : html,
  )) {
    event.preventDefault();
  }
}
