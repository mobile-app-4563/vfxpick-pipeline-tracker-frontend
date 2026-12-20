import 'package:flutter/material.dart';

/// How a column's values are parsed, validated, sorted and edited.
enum SheetColumnType {
  /// Free text.
  text,

  /// Whole numbers (e.g. Frames).
  integer,

  /// Decimal numbers (e.g. man-days).
  decimal,

  /// Calendar dates, stored as ISO `yyyy-MM-dd` strings.
  date,

  /// A value picked from a list (type-ahead dropdown editor).
  select,
}

/// One row of a [SheetGrid]. [values] is keyed by [SheetColumn.key].
///
/// Values are stored canonically: text/select as [String], integer as [int],
/// decimal as [double], date as an ISO `yyyy-MM-dd` [String], blank as null.
class SheetRow {
  SheetRow({
    required this.id,
    Map<String, Object?>? values,
    this.isDraft = false,
    this.data,
  }) : values = values ?? <String, Object?>{};

  /// Stable identity (the backend id; drafts use a `draft-` prefix).
  final String id;
  final Map<String, Object?> values;

  /// A row added in the grid (paste/fill past the last row) that is not on
  /// the server yet.
  bool isDraft;

  /// Host payload (e.g. the ShotModel the row was built from).
  Object? data;

  /// Drafts only: the row this draft was inserted next to ("Insert row
  /// above/below"). The draft stays on screen at that spot, without shifting
  /// anybody's row numbers, until the host saves it. Null = at the end (of
  /// its group, when the grid is grouped).
  String? anchorId;

  /// Drafts only: true when inserted above [anchorId], false when below.
  bool anchorAbove = false;

  Object? operator [](String key) => values[key];
}

/// One line of the grid's body: a group header (e.g. a package) or a data
/// row. Rows index [SheetController.viewRows].
@immutable
class SheetDisplayItem {
  const SheetDisplayItem.header(this.groupKey) : row = -1;
  const SheetDisplayItem.row(this.row, this.groupKey);

  /// Index into the view rows; -1 for a header.
  final int row;

  /// The group this line belongs to (null = ungrouped row).
  final String? groupKey;

  bool get isHeader => row < 0;
}

/// What a group header shows.
@immutable
class SheetGroupLabel {
  const SheetGroupLabel({required this.title, this.subtitle});
  final String title;
  final String? subtitle;
}

/// An extra entry in the grid's right-click menu for a row (e.g. "Insert
/// row above"). Built by the host for the clicked row and column.
@immutable
class SheetRowAction {
  const SheetRowAction({
    required this.label,
    required this.icon,
    required this.onSelected,
    this.enabled = true,
    this.danger = false,
    this.shortcut = '',
  });

  final String label;
  final IconData icon;
  final VoidCallback onSelected;
  final bool enabled;
  final bool danger;
  final String shortcut;
}

typedef SheetRowPredicate = bool Function(SheetRow row);
typedef SheetOptionsBuilder = List<String> Function(SheetRow row);
typedef SheetCellStyler = SheetCellStyle? Function(SheetRow row, Object? value);
typedef SheetFormatter = String Function(Object? value);
typedef SheetValidator = String? Function(Object? value, SheetRow row);

/// Conditional formatting for one cell.
@immutable
class SheetCellStyle {
  const SheetCellStyle({
    this.background,
    this.foreground,
    this.pill = false,
    this.bold = false,
    this.tooltip,
  });

  final Color? background;
  final Color? foreground;

  /// Draw the value as a rounded status pill instead of plain text.
  final bool pill;
  final bool bold;

  /// Extra explanation shown in the status bar (e.g. "ETA overdue").
  final String? tooltip;
}

/// Static definition of a grid column. Layout (order, width, visibility,
/// pinning) lives in [SheetController], so definitions can be rebuilt freely.
@immutable
class SheetColumn {
  const SheetColumn({
    required this.key,
    required this.label,
    this.type = SheetColumnType.text,
    this.width = 120,
    this.minWidth = 48,
    this.editable = true,
    this.editableWhen,
    this.options = const [],
    this.optionsBuilder,
    this.strictOptions = false,
    this.formatter,
    this.styler,
    this.validator,
    this.hiddenForRoles = const {},
    this.bulkEditable = false,
    this.decimals = 2,
    this.allowNegative = false,
    this.historyKey,
    this.align,
    this.required = false,
    this.pinnedByDefault = false,
  });

  final String key;
  final String label;
  final SheetColumnType type;
  final double width;
  final double minWidth;
  final bool editable;

  /// Narrows [editable] per row (e.g. Shot ID only on new rows).
  final SheetRowPredicate? editableWhen;

  /// Dropdown values for [SheetColumnType.select] (also suggestions for text).
  final List<String> options;
  final SheetOptionsBuilder? optionsBuilder;

  /// When true a select cell only accepts one of [options].
  final bool strictOptions;

  /// Display text for a stored value (defaults to [SheetValues.display]).
  final SheetFormatter? formatter;
  final SheetCellStyler? styler;

  /// Extra validation after type parsing; return an error message or null.
  final SheetValidator? validator;

  /// Roles that do not see this column by default (they can still show it
  /// from the Columns menu).
  final Set<String> hiddenForRoles;

  /// Offered in the Bulk Edit dialog.
  final bool bulkEditable;
  final int decimals;
  final bool allowNegative;

  /// Field name the backend uses in the change history (defaults to [key]).
  final String? historyKey;
  final TextAlign? align;
  final bool required;
  final bool pinnedByDefault;

  bool get isNumeric =>
      type == SheetColumnType.integer || type == SheetColumnType.decimal;

  String get historyField => historyKey ?? key;

  TextAlign get textAlign =>
      align ?? (isNumeric ? TextAlign.right : TextAlign.left);

  bool isEditableFor(SheetRow row) =>
      editable && (editableWhen == null || editableWhen!(row));

  List<String> optionsFor(SheetRow row) =>
      optionsBuilder != null ? optionsBuilder!(row) : options;
}

/// A cell address in the grid's current view: [row] indexes the visible
/// (filtered + sorted) rows, [col] the visible columns (pinned first).
@immutable
class CellRef {
  const CellRef(this.row, this.col);
  final int row;
  final int col;

  @override
  bool operator ==(Object other) =>
      other is CellRef && other.row == row && other.col == col;

  @override
  int get hashCode => Object.hash(row, col);

  @override
  String toString() => 'CellRef($row, $col)';
}

/// An inclusive rectangle of cells.
@immutable
class SheetRange {
  const SheetRange(this.top, this.left, this.bottom, this.right);

  factory SheetRange.fromCorners(CellRef a, CellRef b) => SheetRange(
    a.row < b.row ? a.row : b.row,
    a.col < b.col ? a.col : b.col,
    a.row < b.row ? b.row : a.row,
    a.col < b.col ? b.col : a.col,
  );

  final int top;
  final int left;
  final int bottom;
  final int right;

  int get rowCount => bottom - top + 1;
  int get colCount => right - left + 1;
  int get cellCount => rowCount * colCount;
  bool get isSingleCell => rowCount == 1 && colCount == 1;

  bool contains(int row, int col) =>
      row >= top && row <= bottom && col >= left && col <= right;

  @override
  bool operator ==(Object other) =>
      other is SheetRange &&
      other.top == top &&
      other.left == left &&
      other.bottom == bottom &&
      other.right == right;

  @override
  int get hashCode => Object.hash(top, left, bottom, right);
}

/// Why a batch of changes happened — sent to the backend for the history.
enum SheetChangeSource { edit, paste, fill, bulk, replace, undo, redo, clear }

/// One cell going from [oldValue] to [newValue].
@immutable
class SheetCellChange {
  const SheetCellChange({
    required this.rowId,
    required this.key,
    required this.oldValue,
    required this.newValue,
  });

  final String rowId;
  final String key;
  final Object? oldValue;
  final Object? newValue;

  SheetCellChange get inverse => SheetCellChange(
    rowId: rowId,
    key: key,
    oldValue: newValue,
    newValue: oldValue,
  );
}

/// Every cell changed by one user action (an edit, a paste, a fill...).
/// One batch is one undo step.
class SheetChangeBatch {
  SheetChangeBatch({
    required this.source,
    required this.changes,
    this.addedRows = const [],
    String? id,
  }) : id = id ?? _nextBatchId();

  final String id;
  final SheetChangeSource source;
  final List<SheetCellChange> changes;

  /// Draft rows this action created (removed again on undo).
  final List<SheetRow> addedRows;

  static int _counter = 0;
  static String _nextBatchId() =>
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
      '${(_counter++).toRadixString(36)}';
}

/// A cell the host could not save; the grid reverts it.
@immutable
class SheetCommitFailure {
  const SheetCommitFailure(this.rowId, this.key, this.message);
  final String rowId;
  final String key;
  final String message;
}

@immutable
class SheetCommitResult {
  const SheetCommitResult([this.failures = const []]);
  const SheetCommitResult.ok() : failures = const [];
  final List<SheetCommitFailure> failures;
  bool get isOk => failures.isEmpty;
}

enum SheetBlankMode { all, blanksOnly, nonBlanksOnly }

/// Excel-style column filter: value checkboxes, a text condition, a blank
/// mode and (for numbers/dates) a range. All active parts must match.
class SheetFilter {
  SheetFilter({
    this.values,
    this.text = '',
    this.blankMode = SheetBlankMode.all,
    this.from,
    this.to,
    this.min,
    this.max,
  });

  /// Allowed display values; null = all. `''` stands for blank cells.
  Set<String>? values;
  String text;
  SheetBlankMode blankMode;
  DateTime? from;
  DateTime? to;
  num? min;
  num? max;

  bool get isActive =>
      values != null ||
      text.trim().isNotEmpty ||
      blankMode != SheetBlankMode.all ||
      from != null ||
      to != null ||
      min != null ||
      max != null;

  Map<String, dynamic> toJson() => {
    if (values != null) 'values': values!.toList(),
    if (text.isNotEmpty) 'text': text,
    if (blankMode != SheetBlankMode.all) 'blank': blankMode.name,
    if (from != null) 'from': from!.toIso8601String(),
    if (to != null) 'to': to!.toIso8601String(),
    'min': ?min,
    'max': ?max,
  };

  static SheetFilter? fromJson(Object? json) {
    if (json is! Map) return null;
    final values = json['values'];
    return SheetFilter(
      values: values is List ? values.map((e) => e.toString()).toSet() : null,
      text: (json['text'] ?? '').toString(),
      blankMode: SheetBlankMode.values.firstWhere(
        (m) => m.name == json['blank'],
        orElse: () => SheetBlankMode.all,
      ),
      from: DateTime.tryParse((json['from'] ?? '').toString()),
      to: DateTime.tryParse((json['to'] ?? '').toString()),
      min: json['min'] is num ? json['min'] as num : null,
      max: json['max'] is num ? json['max'] as num : null,
    );
  }

  SheetFilter copy() => SheetFilter(
    values: values == null ? null : {...values!},
    text: text,
    blankMode: blankMode,
    from: from,
    to: to,
    min: min,
    max: max,
  );
}

@immutable
class SheetSort {
  const SheetSort(this.key, {this.ascending = true});
  final String key;
  final bool ascending;
}

/// Another user's cursor on the grid (from the presence socket).
@immutable
class RemoteCursor {
  const RemoteCursor({
    required this.connId,
    required this.userId,
    required this.name,
    required this.color,
    this.rowId,
    this.field,
    this.editing = false,
  });

  final String connId;
  final String userId;
  final String name;
  final Color color;
  final String? rowId;
  final String? field;
  final bool editing;

  String get initials {
    final parts = name
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first[0].toUpperCase();
    return (parts.first[0] + parts.last[0]).toUpperCase();
  }
}

/// Column layout the user arranged; persisted per user and grid.
class SheetLayout {
  SheetLayout({
    required this.order,
    required this.hidden,
    required this.pinned,
    required this.widths,
  });

  final List<String> order;
  final Set<String> hidden;
  final Set<String> pinned;
  final Map<String, double> widths;

  Map<String, dynamic> toJson() => {
    'order': order,
    'hidden': hidden.toList(),
    'pinned': pinned.toList(),
    'widths': widths,
  };

  static SheetLayout? fromJson(Object? json) {
    if (json is! Map) return null;
    List<String> strings(Object? v) =>
        v is List ? v.map((e) => e.toString()).toList() : <String>[];
    final widths = <String, double>{};
    final rawWidths = json['widths'];
    if (rawWidths is Map) {
      rawWidths.forEach((k, v) {
        if (v is num) widths[k.toString()] = v.toDouble();
      });
    }
    return SheetLayout(
      order: strings(json['order']),
      hidden: strings(json['hidden']).toSet(),
      pinned: strings(json['pinned']).toSet(),
      widths: widths,
    );
  }
}

/// Count / Sum / Average of the selected cells (status bar).
@immutable
class SheetSelectionStats {
  const SheetSelectionStats({
    this.cells = 0,
    this.count = 0,
    this.numericCount = 0,
    this.sum = 0,
  });

  final int cells;

  /// Non-blank cells.
  final int count;
  final int numericCount;
  final double sum;
  double get average => numericCount == 0 ? 0 : sum / numericCount;
}
