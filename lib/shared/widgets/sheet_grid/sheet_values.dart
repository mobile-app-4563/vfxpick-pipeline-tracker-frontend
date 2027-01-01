import '../../../core/utils/excel_date_utils.dart';
import 'sheet_models.dart';

/// Outcome of turning typed/pasted text into a stored cell value.
class SheetParseResult {
  const SheetParseResult.ok(this.value) : error = null;
  const SheetParseResult.error(this.error) : value = null;

  final Object? value;
  final String? error;
  bool get isOk => error == null;
}

/// Parsing, validation, formatting, comparison and fill-series rules shared
/// by the grid controller and its editors.
class SheetValues {
  SheetValues._();

  static const _months = [
    'jan',
    'feb',
    'mar',
    'apr',
    'may',
    'jun',
    'jul',
    'aug',
    'sep',
    'oct',
    'nov',
    'dec',
  ];

  static bool isBlank(Object? value) {
    if (value == null) return true;
    if (value is String) {
      final t = value.trim();
      return t.isEmpty || t == '-' || t == '—';
    }
    return false;
  }

  // ─── Parsing & validation ──────────────────────────────────────────────

  /// Converts user text into the column's stored value, or an error that
  /// says what is wrong ("'abc' is not a whole number").
  static SheetParseResult parse(SheetColumn col, String raw, SheetRow row) {
    final text = raw.trim();
    if (isBlank(text)) {
      if (col.required) {
        return SheetParseResult.error('${col.label} is required');
      }
      return const SheetParseResult.ok(null);
    }
    Object? value;
    switch (col.type) {
      case SheetColumnType.integer:
        final n = num.tryParse(text.replaceAll(',', ''));
        if (n == null || n != n.roundToDouble()) {
          return SheetParseResult.error('"$text" is not a whole number');
        }
        if (n < 0 && !col.allowNegative) {
          return const SheetParseResult.error('Must be zero or more');
        }
        value = n.toInt();
      case SheetColumnType.decimal:
        final n = num.tryParse(text.replaceAll(',', ''));
        if (n == null || n.isNaN || n.isInfinite) {
          return SheetParseResult.error('"$text" is not a number');
        }
        if (n < 0 && !col.allowNegative) {
          return const SheetParseResult.error('Must be zero or more');
        }
        value = _round(n.toDouble(), col.decimals);
      case SheetColumnType.date:
        final d = parseDate(text);
        if (d == null) {
          return SheetParseResult.error(
            '"$text" is not a date (use 13-Dec-2026, 13/12/2026 or 2026-12-13)',
          );
        }
        value = isoDate(d);
      case SheetColumnType.select:
        final options = col.optionsFor(row);
        final match = options.where(
          (o) => o.toLowerCase() == text.toLowerCase(),
        );
        if (match.isNotEmpty) {
          value = match.first;
        } else if (col.strictOptions && options.isNotEmpty) {
          return SheetParseResult.error(
            '"$text" is not a valid ${col.label}',
          );
        } else {
          value = text;
        }
      case SheetColumnType.text:
        value = text;
    }
    final message = col.validator?.call(value, row);
    if (message != null) return SheetParseResult.error(message);
    return SheetParseResult.ok(value);
  }

  static double _round(double v, int decimals) {
    var factor = 1.0;
    for (var i = 0; i < decimals; i++) {
      factor *= 10;
    }
    return (v * factor).roundToDouble() / factor;
  }

  /// Reads a date typed or pasted in the formats teams actually use:
  /// `2026-08-20`, `20/08/2026`, `20-08-26`, `20 Aug 2026`, `Aug 20, 2026`,
  /// and the production template's month-day `Aug-20` (current year).
  static DateTime? parseDate(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return null;

    var m = RegExp(r'^(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})').firstMatch(text);
    if (m != null) {
      return _date(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
    }
    // Day-first numeric (the studio's locale): 20/08/2026, 20-08-26.
    m = RegExp(r'^(\d{1,2})[-/.](\d{1,2})[-/.](\d{2,4})$').firstMatch(text);
    if (m != null) {
      var year = int.parse(m[3]!);
      if (m[3]!.length <= 2) year += year >= 70 ? 1900 : 2000;
      return _date(year, int.parse(m[2]!), int.parse(m[1]!));
    }
    // 20 Aug 2026 / 20-Aug-26
    m = RegExp(
      r'^(\d{1,2})[-/.\s]([A-Za-z]{3,9})[-/.\s,]+(\d{2,4})$',
    ).firstMatch(text);
    if (m != null) {
      final month = _monthIndex(m[2]!);
      if (month != null) {
        var year = int.parse(m[3]!);
        if (m[3]!.length <= 2) year += year >= 70 ? 1900 : 2000;
        return _date(year, month, int.parse(m[1]!));
      }
    }
    // Aug 20, 2026
    m = RegExp(
      r'^([A-Za-z]{3,9})[-/.\s](\d{1,2})[,\s]+(\d{4})$',
    ).firstMatch(text);
    if (m != null) {
      final month = _monthIndex(m[1]!);
      if (month != null) {
        return _date(int.parse(m[3]!), month, int.parse(m[2]!));
      }
    }
    // Aug-20 / 20-Aug (no year): the production template's ETA format.
    final iso = excelEtaToIso(text);
    if (iso != null) return DateTime.tryParse(iso);
    return null;
  }

  static int? _monthIndex(String name) {
    final i = _months.indexOf(name.toLowerCase().substring(0, 3));
    return i < 0 ? null : i + 1;
  }

  static DateTime? _date(int y, int mo, int d) {
    if (mo < 1 || mo > 12 || d < 1 || d > 31 || y < 1900 || y > 2200) {
      return null;
    }
    final date = DateTime(y, mo, d);
    // Reject 31/02 rolling over into March.
    if (date.month != mo || date.day != d) return null;
    return date;
  }

  static String isoDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  static DateTime? asDate(Object? value) {
    if (value == null) return null;
    if (value is DateTime) return value;
    final text = value.toString().trim();
    if (text.isEmpty) return null;
    return DateTime.tryParse(text) ?? parseDate(text);
  }

  /// Range every date picker of the grids offers.
  static final DateTime pickerFirstDate = DateTime(2000);
  static final DateTime pickerLastDate = DateTime(2100);

  /// Day a date picker opens on: [value]'s date, or today. A date outside the
  /// picker's range (a mistyped year) is moved into it, because the picker
  /// refuses to open otherwise.
  static DateTime pickerInitialDate(Object? value) {
    final date = asDate(value) ?? DateTime.now();
    if (date.isBefore(pickerFirstDate)) return pickerFirstDate;
    if (date.isAfter(pickerLastDate)) return pickerLastDate;
    return date;
  }

  static num? asNum(Object? value) {
    if (value == null) return null;
    if (value is num) return value;
    return num.tryParse(value.toString().trim().replaceAll(',', ''));
  }

  // ─── Display ───────────────────────────────────────────────────────────

  /// Text a cell shows (and copies, and filters on).
  static String display(SheetColumn col, Object? value) {
    if (col.formatter != null) return col.formatter!(value);
    if (isBlank(value)) return '';
    switch (col.type) {
      case SheetColumnType.integer:
        final n = asNum(value);
        return n == null ? value.toString() : n.toInt().toString();
      case SheetColumnType.decimal:
        final n = asNum(value);
        return n == null ? value.toString() : formatNumber(n, col.decimals);
      case SheetColumnType.date:
        final d = asDate(value);
        return d == null ? value.toString() : displayDate(d);
      case SheetColumnType.select:
      case SheetColumnType.text:
        return value.toString();
    }
  }

  /// Text the inline editor starts with (dates as DD-MMM-YYYY like the cell
  /// shows them, numbers plain).
  static String editText(SheetColumn col, Object? value) {
    if (isBlank(value)) return '';
    switch (col.type) {
      case SheetColumnType.integer:
      case SheetColumnType.decimal:
        final n = asNum(value);
        return n == null ? value.toString() : formatNumber(n, col.decimals);
      case SheetColumnType.date:
        final d = asDate(value);
        return d == null ? value.toString() : displayDate(d);
      case SheetColumnType.select:
      case SheetColumnType.text:
        return value.toString();
    }
  }

  static String formatNumber(num n, [int decimals = 2]) {
    if (n == n.roundToDouble()) return n.toInt().toString();
    var text = n.toStringAsFixed(decimals);
    if (text.contains('.')) {
      text = text.replaceFirst(RegExp(r'0+$'), '');
      text = text.replaceFirst(RegExp(r'\.$'), '');
    }
    return text;
  }

  /// True when two stored values are the same cell content.
  static bool same(Object? a, Object? b) {
    if (isBlank(a) && isBlank(b)) return true;
    if (isBlank(a) || isBlank(b)) return false;
    final na = asNum(a);
    final nb = asNum(b);
    if (a is num || b is num) {
      if (na != null && nb != null) return (na - nb).abs() < 1e-9;
    }
    return a.toString().trim() == b.toString().trim();
  }

  // ─── Sorting ───────────────────────────────────────────────────────────

  /// Ascending comparison; blanks always sort last (Excel behaviour).
  static int compare(SheetColumn col, Object? a, Object? b) {
    final blankA = isBlank(a);
    final blankB = isBlank(b);
    if (blankA || blankB) {
      if (blankA && blankB) return 0;
      return blankA ? 1 : -1;
    }
    switch (col.type) {
      case SheetColumnType.integer:
      case SheetColumnType.decimal:
        final na = asNum(a);
        final nb = asNum(b);
        if (na != null && nb != null) return na.compareTo(nb);
      case SheetColumnType.date:
        final da = asDate(a);
        final db = asDate(b);
        if (da != null && db != null) return da.compareTo(db);
      case SheetColumnType.select:
      case SheetColumnType.text:
        break;
    }
    return naturalCompare(display(col, a), display(col, b));
  }

  /// Case-insensitive compare where digit runs compare as numbers, so
  /// "SH_9" sorts before "SH_10".
  static int naturalCompare(String a, String b) {
    final ra = RegExp(r'(\d+)|(\D+)').allMatches(a.toLowerCase()).toList();
    final rb = RegExp(r'(\d+)|(\D+)').allMatches(b.toLowerCase()).toList();
    for (var i = 0; i < ra.length && i < rb.length; i++) {
      final x = ra[i][0]!;
      final y = rb[i][0]!;
      final nx = int.tryParse(x);
      final ny = int.tryParse(y);
      final c = (nx != null && ny != null) ? nx.compareTo(ny) : x.compareTo(y);
      if (c != 0) return c;
    }
    return ra.length.compareTo(rb.length);
  }

  // ─── Fill handle ───────────────────────────────────────────────────────

  static final _trailingNumber = RegExp(r'^(.*?)(\d+)(\D*)$');

  /// Values for [count] cells continuing the [seeds] the user dragged from.
  ///
  /// * Dates step by a day (or by the seeds' spacing).
  /// * Text ending in a number ("v003", "SH_010") increments that number,
  ///   keeping its zero padding.
  /// * Numbers: one seed is copied, two or more continue the series
  ///   (1, 3 → 5, 7). [alternate] (Ctrl while dragging) flips this, so a
  ///   single number counts up.
  /// * Anything else repeats the seeds in order.
  ///
  /// [backward] is true when filling up or left: the series runs the other
  /// way from the first seed.
  static List<Object?> fillSeries(
    SheetColumn col,
    List<Object?> seeds,
    int count, {
    bool backward = false,
    bool alternate = false,
  }) {
    if (count <= 0 || seeds.isEmpty) return const [];
    final ordered = backward ? seeds.reversed.toList() : seeds;
    List<Object?> repeat() =>
        List.generate(count, (i) => ordered[i % ordered.length]);

    if (ordered.every(isBlank)) return List.filled(count, null);

    // Dates.
    if (col.type == SheetColumnType.date) {
      final dates = ordered.map(asDate).toList();
      if (dates.every((d) => d != null)) {
        final stepDays = dates.length >= 2
            ? dates.last!.difference(dates[dates.length - 2]!).inDays
            : (backward ? -1 : 1);
        if (alternate) return repeat();
        return List.generate(count, (i) {
          final d = DateTime(
            dates.last!.year,
            dates.last!.month,
            dates.last!.day + stepDays * (i + 1),
          );
          return isoDate(d);
        });
      }
    }

    // Numbers.
    if (col.isNumeric) {
      final nums = ordered.map(asNum).toList();
      if (nums.every((n) => n != null)) {
        final series = (nums.length >= 2) != alternate;
        if (!series) return repeat();
        final step = nums.length >= 2
            ? nums.last! - nums[nums.length - 2]!
            : (backward ? -1 : 1);
        return List.generate(count, (i) {
          final v = nums.last! + step * (i + 1);
          if (col.type == SheetColumnType.integer) return v.round();
          if (!col.allowNegative && v < 0) return 0.0;
          return _round(v.toDouble(), col.decimals);
        });
      }
    }

    // Text ending in a number: versions, shot codes, batch prefixes.
    if (!alternate &&
        (col.type == SheetColumnType.text) &&
        ordered.every((s) => s is String && _trailingNumber.hasMatch(s))) {
      final last = _trailingNumber.firstMatch(ordered.last as String)!;
      final prefix = last[1]!;
      final digits = last[2]!;
      final suffix = last[3]!;
      final start = int.parse(digits);
      var step = backward ? -1 : 1;
      if (ordered.length >= 2) {
        final prev = _trailingNumber.firstMatch(
          ordered[ordered.length - 2] as String,
        )!;
        if (prev[1] == prefix && prev[3] == suffix) {
          step = start - int.parse(prev[2]!);
        }
      }
      return List.generate(count, (i) {
        final n = start + step * (i + 1);
        if (n < 0) return ordered[i % ordered.length];
        return '$prefix${n.toString().padLeft(digits.length, '0')}$suffix';
      });
    }

    return repeat();
  }
}
