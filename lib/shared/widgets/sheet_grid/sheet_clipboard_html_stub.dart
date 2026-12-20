import 'sheet_clipboard_target.dart';

/// Non-web builds cannot read HTML from the clipboard.
Future<String?> readClipboardHtml() async => null;

/// Non-web builds have no browser clipboard events; the grid uses the
/// platform clipboard directly.
const bool hasClipboardEvents = false;

void setClipboardTarget(SheetClipboardTarget? target) {}

SheetClipboardTarget? get clipboardTarget => null;
