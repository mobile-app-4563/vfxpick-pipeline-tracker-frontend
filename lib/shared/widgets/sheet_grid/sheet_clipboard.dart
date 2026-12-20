import 'package:flutter/services.dart';

import 'sheet_clipboard_html.dart';

/// Reads and writes the system clipboard in the formats spreadsheets use.
///
/// * Excel and Google Sheets put tab-separated text on the clipboard; cells
///   holding a tab, newline or quote are wrapped in double quotes.
/// * Tables copied from web pages / HTML e-mail often carry only the HTML;
///   on web builds that is read as `text/html` and its first `<table>` used.
class SheetClipboard {
  SheetClipboard._();

  /// The cells this app copied last (and their TSV). Used when the system
  /// clipboard cannot be read (permission denied, plain-http host), so
  /// copy → paste between grid cells always works.
  static List<List<String>>? _lastCopied;
  static String? _lastCopiedTsv;

  static void remember(List<List<String>> matrix) {
    _lastCopied = [for (final r in matrix) [...r]];
    _lastCopiedTsv = toTsv(matrix);
  }

  /// The clipboard as a matrix of cell texts, or null when it is empty.
  static Future<List<List<String>>?> read() async {
    String? plain;
    try {
      plain = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    } catch (_) {
      plain = null;
    }
    String? html;
    if (plain == null || !plain.contains('\t')) html = await readClipboardHtml();
    return fromClipboard(plain, html) ?? _lastCopied;
  }

  /// Turns clipboard [plain] text / [html] into cells (null when empty).
  static List<List<String>>? fromClipboard(String? plain, String? html) {
    if (plain != null && plain == _lastCopiedTsv && _lastCopied != null) {
      return _lastCopied; // our own copy: exact cells, no re-parsing
    }
    if (plain != null && plain.contains('\t')) return parseTsv(plain);
    // No tabs: maybe a table from a web page or e-mail.
    if (html != null && html.toLowerCase().contains('<table')) {
      final table = parseHtmlTable(html);
      if (table != null && table.isNotEmpty) return table;
    }
    if (plain == null || plain.isEmpty) return null;
    return parseTsv(plain);
  }

  static Future<void> write(List<List<String>> matrix) {
    remember(matrix);
    return Clipboard.setData(ClipboardData(text: toTsv(matrix)));
  }

  /// [matrix] as an HTML table, so Excel / Sheets paste it as cells.
  static String toHtml(List<List<String>> matrix) {
    String esc(String v) => v
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll('\n', '<br>');
    final rows = matrix
        .map((r) => '<tr>${r.map((c) => '<td>${esc(c)}</td>').join()}</tr>')
        .join();
    return '<table>$rows</table>';
  }

  /// Tab-separated text → rows of cells, honouring Excel's quoting.
  static List<List<String>> parseTsv(String text) {
    final rows = <List<String>>[];
    var row = <String>[];
    final cell = StringBuffer();
    var inQuotes = false;
    var atCellStart = true;
    final s = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

    void endCell() {
      row.add(cell.toString());
      cell.clear();
      atCellStart = true;
    }

    void endRow() {
      endCell();
      rows.add(row);
      row = <String>[];
    }

    for (var i = 0; i < s.length; i++) {
      final ch = s[i];
      if (inQuotes) {
        if (ch == '"') {
          if (i + 1 < s.length && s[i + 1] == '"') {
            cell.write('"');
            i++;
          } else {
            inQuotes = false;
          }
        } else {
          cell.write(ch);
        }
        continue;
      }
      if (ch == '"' && atCellStart) {
        inQuotes = true;
        atCellStart = false;
      } else if (ch == '\t') {
        endCell();
      } else if (ch == '\n') {
        endRow();
      } else {
        cell.write(ch);
        atCellStart = false;
      }
    }
    // Excel ends with a newline; don't turn it into an empty last row.
    if (cell.isNotEmpty || row.isNotEmpty) endRow();
    return rows;
  }

  static String toTsv(List<List<String>> matrix) {
    String quote(String v) {
      if (v.contains('\t') || v.contains('\n') || v.contains('"')) {
        return '"${v.replaceAll('"', '""')}"';
      }
      return v;
    }

    return matrix.map((r) => r.map(quote).join('\t')).join('\n');
  }

  /// The first `<table>` in [html] as rows of cell texts (colspan cells are
  /// followed by blanks so columns stay aligned).
  static List<List<String>>? parseHtmlTable(String html) {
    final table = RegExp(
      r'<table[\s\S]*?</table>',
      caseSensitive: false,
    ).firstMatch(html);
    if (table == null) return null;
    final rows = <List<String>>[];
    final rowPattern = RegExp(r'<tr[\s\S]*?</tr>', caseSensitive: false);
    final cellPattern = RegExp(
      r'<t([dh])([^>]*)>([\s\S]*?)</t\1>',
      caseSensitive: false,
    );
    final colspanPattern = RegExp(
      r'''colspan\s*=\s*["']?(\d+)''',
      caseSensitive: false,
    );
    for (final tr in rowPattern.allMatches(table[0]!)) {
      final cells = <String>[];
      for (final td in cellPattern.allMatches(tr[0]!)) {
        cells.add(_htmlToText(td[3]!));
        final span = int.tryParse(colspanPattern.firstMatch(td[2]!)?[1] ?? '');
        if (span != null && span > 1) {
          for (var i = 1; i < span; i++) {
            cells.add('');
          }
        }
      }
      if (cells.isNotEmpty) rows.add(cells);
    }
    return rows;
  }

  static String _htmlToText(String fragment) {
    var text = fragment
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'<[^>]+>'), '');
    text = text
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'");
    text = text.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
      final code = int.tryParse(m[1]!);
      return code == null ? m[0]! : String.fromCharCode(code);
    });
    // &amp; last so "&amp;lt;" stays "&lt;".
    text = text.replaceAll('&amp;', '&');
    return text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }
}
