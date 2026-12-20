/// The grid that receives the browser's copy / cut / paste events (web).
///
/// Browsers only let a page read the clipboard freely inside a `paste` event
/// (the async Clipboard API needs a permission prompt, and is missing
/// entirely on plain-http intranet hosts). So on web, Ctrl+C / Ctrl+X /
/// Ctrl+V are left to the browser, which fires these events; the focused
/// grid answers them with whole cells.
abstract class SheetClipboardTarget {
  /// Cells to put on the clipboard for a copy ([cut] for Ctrl+X), or null
  /// to let the browser handle the event (e.g. a text field has focus).
  ({String text, String html})? onClipboardCopy({required bool cut});

  /// Paste [text] / [html] from the clipboard into the grid. Return false to
  /// let the browser handle the event.
  bool onClipboardPaste(String? text, String? html);
}
