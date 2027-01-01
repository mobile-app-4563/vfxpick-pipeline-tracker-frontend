import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'sheet_models.dart';
import 'sheet_values.dart';

/// Persists a batch to the backend (or stages it). Cells listed in the
/// result's failures are reverted by the controller.
typedef SheetCommitHandler =
    Future<SheetCommitResult> Function(SheetChangeBatch batch);

/// Creates an empty draft row when a paste/fill runs past the last row.
/// Return null to stop at the last row instead.
typedef SheetDraftRowFactory = SheetRow? Function();

typedef SheetMessageHandler = void Function(String message, {bool error});

/// What a paste/fill/replace did, for the status message.
class SheetApplyReport {
  SheetApplyReport({this.written = 0, this.skippedReadOnly = 0, this.invalid = 0, this.added = 0});
  int written;
  int skippedReadOnly;
  int invalid;
  int added;

  String describe(String verb) {
    final parts = <String>['$verb $written cell(s)'];
    if (added > 0) parts.add('added $added row(s)');
    if (skippedReadOnly > 0) parts.add('$skippedReadOnly read-only skipped');
    if (invalid > 0) parts.add('$invalid invalid skipped');
    return parts.join(' · ');
  }
}

/// All state of a [SheetGrid]: columns & layout, rows, filters, sorting,
/// selection, editing, undo/redo, find/replace and remote presence.
///
/// Edits never write to the backend directly: every change goes through
/// [applyChanges], which records one undo step and hands the batch to
/// [onCommit]. Undo/redo are just more batches, so the server always
/// follows what the user sees.
class SheetController extends ChangeNotifier {
  SheetController({
    required List<SheetColumn> columns,
    this.onCommit,
    this.createDraftRow,
    this.onMessage,
    this.maxUndo = 100,
  }) {
    _setColumnDefs(columns);
    _resetLayoutToDefaults();
  }

  SheetCommitHandler? onCommit;
  SheetDraftRowFactory? createDraftRow;
  SheetMessageHandler? onMessage;
  final int maxUndo;

  /// Host-provided "has an unsaved value" check (amber corner marker).
  bool Function(String rowId, String key)? isDirty;

  /// Keys hidden when there is no saved layout (role defaults).
  Set<String> defaultHidden = const {};

  // ─── Columns & layout ──────────────────────────────────────────────────
  final Map<String, SheetColumn> _colByKey = {};
  List<String> _order = [];
  Set<String> _hidden = {};
  Set<String> _pinned = {};
  final Map<String, double> _widths = {};
  List<SheetColumn>? _visibleCache;

  /// Bumped on every layout change (the grid persists the layout then).
  int layoutRevision = 0;

  void _setColumnDefs(List<SheetColumn> columns) {
    _colByKey
      ..clear()
      ..addEntries(columns.map((c) => MapEntry(c.key, c)));
    _visibleCache = null;
  }

  /// Replace column definitions (e.g. new dropdown options) keeping the
  /// user's layout. New columns are appended.
  void setColumns(List<SheetColumn> columns) {
    _setColumnDefs(columns);
    for (final c in columns) {
      if (!_order.contains(c.key)) _order.add(c.key);
    }
    _order.removeWhere((k) => !_colByKey.containsKey(k));
    _visibleCache = null;
    notifyListeners();
  }

  void _resetLayoutToDefaults() {
    _order = _colByKey.keys.toList();
    _hidden = {...defaultHidden.where(_colByKey.containsKey)};
    _pinned = {
      for (final c in _colByKey.values)
        if (c.pinnedByDefault) c.key,
    };
    _widths.clear();
    _visibleCache = null;
  }

  void resetLayout() {
    _resetLayoutToDefaults();
    _layoutChanged();
  }

  SheetLayout get layout => SheetLayout(
    order: [..._order],
    hidden: {..._hidden},
    pinned: {..._pinned},
    widths: {..._widths},
  );

  void applyLayout(SheetLayout saved) {
    final order = saved.order.where(_colByKey.containsKey).toList();
    for (final k in _colByKey.keys) {
      if (!order.contains(k)) order.add(k);
    }
    _order = order;
    _hidden = saved.hidden.where(_colByKey.containsKey).toSet();
    _pinned = saved.pinned.where(_colByKey.containsKey).toSet();
    _widths
      ..clear()
      ..addAll(saved.widths);
    _visibleCache = null;
    clearSelection(notify: false);
    notifyListeners();
  }

  void _layoutChanged() {
    _visibleCache = null;
    layoutRevision++;
    clearSelection(notify: false);
    notifyListeners();
  }

  /// All columns in the user's order (including hidden ones).
  List<SheetColumn> get allColumns =>
      _order.map((k) => _colByKey[k]!).toList(growable: false);

  /// Visible columns, pinned ones first — the grid's column index space.
  List<SheetColumn> get visibleColumns {
    return _visibleCache ??= [
      for (final k in _order)
        if (!_hidden.contains(k) && _pinned.contains(k)) _colByKey[k]!,
      for (final k in _order)
        if (!_hidden.contains(k) && !_pinned.contains(k)) _colByKey[k]!,
    ];
  }

  int get pinnedCount =>
      visibleColumns.where((c) => _pinned.contains(c.key)).length;

  SheetColumn? column(String key) => _colByKey[key];
  bool isHidden(String key) => _hidden.contains(key);
  bool isPinned(String key) => _pinned.contains(key);

  double widthOf(SheetColumn c) =>
      math.max(c.minWidth, _widths[c.key] ?? c.width);

  void setWidth(String key, double width) {
    final c = _colByKey[key];
    if (c == null) return;
    _widths[key] = width.clamp(c.minWidth, 900).toDouble();
    layoutRevision++;
    notifyListeners();
  }

  void setHidden(String key, bool hidden) {
    if (hidden) {
      // Never hide the last visible column.
      if (visibleColumns.length <= 1 && !_hidden.contains(key)) return;
      _hidden.add(key);
    } else {
      _hidden.remove(key);
    }
    _layoutChanged();
  }

  void showAllColumns() {
    _hidden.clear();
    _layoutChanged();
  }

  void setPinned(String key, bool pinned) {
    pinned ? _pinned.add(key) : _pinned.remove(key);
    _layoutChanged();
  }

  /// Unpin every column, including pinned ones that are hidden. Columns keep
  /// the order the user sees.
  void unpinAll() {
    if (_pinned.isEmpty) return;
    final visualOrder = visibleColumns.map((c) => c.key).toList();
    _order = [
      ...visualOrder,
      ..._order.where((k) => !visualOrder.contains(k)),
    ];
    _pinned = {};
    _layoutChanged();
  }

  /// Pin the first [count] visible columns (Freeze panes) and nothing else.
  void freezeFirst(int count) {
    // Keep the current visual order: pinned first, then the rest.
    final visualOrder = visibleColumns.map((c) => c.key).toList();
    _pinned = visualOrder.take(count).toSet();
    // Move the frozen columns to the front of the order so unpinning later
    // leaves them where the user saw them.
    final rest = _order.where((k) => !_pinned.contains(k)).toList();
    _order = [...visualOrder.take(count), ...rest];
    _layoutChanged();
  }

  /// Move [key] so it sits just before [beforeKey] (null = at the end).
  void moveColumn(String key, String? beforeKey) {
    if (key == beforeKey || !_order.contains(key)) return;
    _order.remove(key);
    final index = beforeKey == null ? -1 : _order.indexOf(beforeKey);
    if (index < 0) {
      _order.add(key);
    } else {
      _order.insert(index, key);
    }
    // Dropping among pinned columns pins it; among scrolling ones unpins.
    if (beforeKey != null) {
      if (_pinned.contains(beforeKey)) {
        _pinned.add(key);
      } else {
        _pinned.remove(key);
      }
    }
    _layoutChanged();
  }

  void reorderColumns(List<String> keys) {
    final valid = keys.where(_colByKey.containsKey).toList();
    for (final k in _order) {
      if (!valid.contains(k)) valid.add(k);
    }
    _order = valid;
    _layoutChanged();
  }

  // ─── Rows ──────────────────────────────────────────────────────────────
  List<SheetRow> _rows = [];
  final Map<String, SheetRow> _byId = {};
  List<SheetRow>? _view;

  /// Rows updated by another user recently (brief highlight).
  final Set<String> _remoteFlash = {};

  List<SheetRow> get rows => _rows;
  SheetRow? rowById(String id) => _byId[id];

  /// Saved rows that pass the column filters, rows of collapsed groups
  /// included (for totals and exports).
  List<SheetRow> get filteredRows =>
      _rows.where((r) => !r.isDraft && _passesFilters(r)).toList();
  List<SheetRow> get drafts => _rows.where((r) => r.isDraft).toList();
  int get totalRowCount => _rows.length;

  /// Load rows from the host. Unsaved draft rows are kept (at their insert
  /// position, or at the end).
  ///
  /// When the set of row ids is unchanged (an in-place refresh after a save)
  /// the current filter/sort order and selection are kept, so rows don't jump
  /// while someone is working. When rows were added or removed (someone
  /// inserted a row above yours), the selection, the open editor and the
  /// copy marker follow their rows by id, so an edit never lands on the row
  /// that slid into its old position.
  void setRows(List<SheetRow> rows) {
    final incoming = {for (final r in rows) r.id};
    final drafts = _rows.where((r) => r.isDraft && !incoming.contains(r.id));
    final next = [...rows, ...drafts];
    final sameIds =
        _view != null &&
        next.length == _rows.length &&
        next.every((r) => _byId.containsKey(r.id));
    if (sameIds) {
      _rows = next;
      _byId
        ..clear()
        ..addEntries(_rows.map((r) => MapEntry(r.id, r)));
      // Swap row objects inside the cached view without re-sorting.
      _view = _view!.map((r) => _byId[r.id] ?? r).toList();
    } else {
      _keepSelectionByRowId(() {
        _rows = next;
        _byId
          ..clear()
          ..addEntries(_rows.map((r) => MapEntry(r.id, r)));
        _invalidateView();
      });
      _checked.removeWhere((id) => !_byId.containsKey(id));
    }
    notifyListeners();
  }

  /// Runs [change] (which reorders/adds/removes view rows) and then points
  /// the selection, the editor and the copy marker back at the same rows.
  void _keepSelectionByRowId(void Function() change) {
    String? idAt(CellRef? ref) => ref == null ? null : rowAt(ref.row)?.id;
    String? keyAt(CellRef? ref) => ref == null ? null : columnAt(ref.col)?.key;
    final anchorId = idAt(_anchor), anchorKey = keyAt(_anchor);
    final focusId = idAt(_focus), focusKey = keyAt(_focus);
    final editId = idAt(_editing), editKey = keyAt(_editing);
    final copy = _copyRange;
    final copyTop = copy == null ? null : rowAt(copy.top)?.id;
    change();
    CellRef? find(String? id, String? key) {
      if (id == null || key == null) return null;
      final r = viewIndexOf(id);
      final c = columnIndexOf(key);
      return r < 0 || c < 0 ? null : CellRef(r, c);
    }

    final focus = find(focusId, focusKey);
    final anchor = find(anchorId, anchorKey);
    _focus = focus;
    _anchor = focus == null ? null : (anchor ?? focus);
    if (_editing != null) {
      final edit = find(editId, editKey);
      if (edit == null) {
        _editing = null;
        _editSeed = null;
        editError = null;
      } else {
        _editing = edit;
      }
    }
    if (copy != null) {
      final top = copyTop == null ? -1 : viewIndexOf(copyTop);
      _copyRange = top < 0
          ? null
          : SheetRange(
              top,
              copy.left,
              math.min(top + copy.rowCount - 1, rowCount - 1),
              copy.right,
            );
    }
  }

  /// Apply a row another user saved, keeping cells in [keepKeys] (this
  /// user's unsaved values) untouched.
  void replaceRowValues(
    String rowId,
    Map<String, Object?> values, {
    Set<String> keepKeys = const {},
  }) {
    final row = _byId[rowId];
    if (row == null) return;
    var changed = false;
    values.forEach((k, v) {
      if (keepKeys.contains(k) || !_colByKey.containsKey(k)) return;
      if (!SheetValues.same(row.values[k], v)) {
        row.values[k] = v;
        changed = true;
      }
    });
    if (!changed) return;
    _remoteFlash.add(rowId);
    Timer(const Duration(seconds: 3), () {
      if (_remoteFlash.remove(rowId)) notifyListeners();
    });
    notifyListeners();
  }

  bool isRemoteFlash(String rowId) => _remoteFlash.contains(rowId);

  /// Put back the server's value of a cell the backend refused, and mark it
  /// with [message] (red corner + status bar). Not an undo step.
  void revertCell(String rowId, String key, Object? value, String message) {
    final row = _byId[rowId];
    if (row == null) return;
    row.values[key] = value;
    _cellErrors['$rowId|$key'] = message;
    notifyListeners();
  }

  /// Clear the "not saved" marker of a cell.
  void clearCellError(String rowId, String key) {
    if (_cellErrors.remove('$rowId|$key') != null) notifyListeners();
  }

  /// Remove rows (e.g. drafts after they were saved).
  void removeRows(Iterable<String> ids) {
    final set = ids.toSet();
    _keepSelectionByRowId(() {
      _rows.removeWhere((r) => set.contains(r.id));
      set.forEach(_byId.remove);
      _invalidateView();
    });
    _checked.removeAll(set);
    notifyListeners();
  }

  /// Add a draft row next to [anchorId] (above or below it), or at the end
  /// of its group / the grid when [anchorId] is null. Nothing is saved and no
  /// other row is renumbered until the host saves the draft. Selects
  /// [focusKey] on the new row.
  SheetRow insertDraft(
    SheetRow draft, {
    String? anchorId,
    bool above = false,
    String? focusKey,
  }) {
    draft
      ..isDraft = true
      ..anchorId = anchorId
      ..anchorAbove = above;
    _rows.add(draft);
    _byId[draft.id] = draft;
    final group = groupOf?.call(draft);
    if (group != null) _collapsed.remove(group);
    _invalidateView();
    final r = viewIndexOf(draft.id);
    final c = focusKey == null ? 0 : math.max(0, columnIndexOf(focusKey));
    if (r >= 0 && colCount > 0) {
      _anchor = _focus = CellRef(r, c);
      _editing = null;
    }
    _undo.add(SheetChangeBatch(
      source: SheetChangeSource.edit,
      changes: [],
      addedRows: [draft],
    ));
    if (_undo.length > maxUndo) _undo.removeAt(0);
    _redo.clear();
    notifyListeners();
    return draft;
  }

  SheetRow? _newDraft() {
    final factory = createDraftRow;
    if (factory == null) return null;
    final row = factory();
    if (row == null) return null;
    row.isDraft = true;
    return row;
  }

  // ─── View: filters + sorting ──────────────────────────────────────────
  final Map<String, SheetFilter> _filters = {};
  final List<SheetSort> _sorts = [];

  Map<String, SheetFilter> get filters => Map.unmodifiable(_filters);
  List<SheetSort> get sorts => List.unmodifiable(_sorts);
  int get activeFilterCount => _filters.values.where((f) => f.isActive).length;

  /// Visible rows: filtered and sorted, minus rows of collapsed groups.
  /// Drafts sit next to the row they were inserted at, else at the bottom
  /// (of their group). Not recomputed by cell edits, so an edited row never
  /// jumps away.
  List<SheetRow> get viewRows {
    if (_view == null) _computeView();
    return _view!;
  }

  /// The body's lines: group headers interleaved with [viewRows]. Without
  /// grouping it is just the rows.
  List<SheetDisplayItem> get displayItems {
    if (_view == null) _computeView();
    return _display!;
  }

  /// Body line of view row [viewRow] (rows sit below their group header).
  int displayIndexOfRow(int viewRow) {
    if (_view == null) _computeView();
    if (viewRow < 0 || viewRow >= _displayOfRow!.length) return viewRow;
    return _displayOfRow![viewRow];
  }

  void _invalidateView() {
    _view = null;
    _display = null;
    _displayOfRow = null;
    _groupRows = null;
    _findMatches = null;
    _copyRange = null;
  }

  /// Re-run filters and sorting over the current values (toolbar "Reapply").
  void reapplyView() {
    _invalidateView();
    clearSelection(notify: false);
    notifyListeners();
  }

  // ─── Groups (e.g. production packages) ─────────────────────────────────
  List<SheetDisplayItem>? _display;
  List<int>? _displayOfRow;
  Map<String, List<SheetRow>>? _groupRows;
  final Set<String> _collapsed = {};

  /// The group a row belongs to (e.g. its package id); null = no group.
  /// Rows arrive from the host already in group order; groups keep that
  /// order and sorting only reorders rows *inside* a group.
  String? Function(SheetRow row)? groupOf;

  /// Header text for a group, given its rows (filtered, collapsed included).
  SheetGroupLabel Function(String key, List<SheetRow> rows)? groupLabel;

  /// Column keys that always sort inside groups, even with [grouping] off
  /// (e.g. S.No, which only means something within its package).
  Set<String> groupScopedSortKeys = const {};

  bool _grouping = true;

  /// Show group headers and keep sorting inside groups.
  bool get grouping => _grouping && groupOf != null;
  set grouping(bool on) {
    if (on == _grouping) return;
    _keepSelectionByRowId(() {
      _grouping = on;
      _invalidateView();
    });
    notifyListeners();
  }

  bool isCollapsed(String key) => _collapsed.contains(key);
  Set<String> get collapsedGroups => Set.unmodifiable(_collapsed);

  /// Rows of a group in the current view order (filters applied; rows of a
  /// collapsed group included).
  List<SheetRow> rowsOfGroup(String key) {
    if (_view == null) _computeView();
    return _groupRows![key] ?? const [];
  }

  SheetGroupLabel labelOfGroup(String key) =>
      groupLabel?.call(key, rowsOfGroup(key)) ?? SheetGroupLabel(title: key);

  void setGroupCollapsed(String key, bool collapsed) {
    if (collapsed == _collapsed.contains(key)) return;
    _keepSelectionByRowId(() {
      collapsed ? _collapsed.add(key) : _collapsed.remove(key);
      _invalidateView();
    });
    notifyListeners();
  }

  void toggleGroup(String key) =>
      setGroupCollapsed(key, !_collapsed.contains(key));

  void setAllGroupsCollapsed(bool collapsed) {
    _keepSelectionByRowId(() {
      if (collapsed) {
        if (_view == null) _computeView();
        _collapsed.addAll(_groupRows!.keys);
      } else {
        _collapsed.clear();
      }
      _invalidateView();
    });
    notifyListeners();
  }

  List<SheetRow> _sorted(List<SheetRow> rows) {
    if (_sorts.isEmpty || rows.length < 2) return rows;
    final indexed = rows.asMap().entries.toList();
    indexed.sort((a, b) {
      for (final s in _sorts) {
        final col = _colByKey[s.key];
        if (col == null) continue;
        final va = a.value.values[s.key];
        final vb = b.value.values[s.key];
        // Blanks last in both directions.
        final blankA = SheetValues.isBlank(va);
        final blankB = SheetValues.isBlank(vb);
        if (blankA != blankB) return blankA ? 1 : -1;
        var c = SheetValues.compare(col, va, vb);
        if (!s.ascending) c = -c;
        if (c != 0) return c;
      }
      return a.key.compareTo(b.key); // stable
    });
    return [for (final e in indexed) e.value];
  }

  /// Sorting runs inside each group (groups keep the host's order) when the
  /// grid is grouped, or when a group-scoped column (S.No) is sorted.
  bool get _sortInsideGroups =>
      groupOf != null &&
      (grouping || _sorts.any((s) => groupScopedSortKeys.contains(s.key)));

  void _computeView() {
    final base = _rows.where((r) => !r.isDraft).where(_passesFilters).toList();
    final group = groupOf;
    List<SheetRow> ordered;
    if (group != null && _sortInsideGroups && _sorts.isNotEmpty) {
      final order = <String?>[];
      final members = <String?, List<SheetRow>>{};
      for (final r in base) {
        final k = group(r);
        members.putIfAbsent(k, () {
          order.add(k);
          return <SheetRow>[];
        }).add(r);
      }
      ordered = [for (final k in order) ..._sorted(members[k]!)];
    } else {
      ordered = _sorted(base);
    }
    ordered = _placeDrafts(ordered);

    final view = <SheetRow>[];
    final display = <SheetDisplayItem>[];
    final displayOfRow = <int>[];
    final groupRows = <String, List<SheetRow>>{};
    final grouped = grouping;
    Object? current = const Object(); // matches no key
    for (final r in ordered) {
      final k = group?.call(r);
      if (k != null) groupRows.putIfAbsent(k, () => []).add(r);
      if (grouped && k != current) {
        current = k;
        if (k != null) display.add(SheetDisplayItem.header(k));
      }
      if (grouped && k != null && _collapsed.contains(k)) continue;
      displayOfRow.add(display.length);
      display.add(SheetDisplayItem.row(view.length, k));
      view.add(r);
    }
    _view = view;
    _display = display;
    _displayOfRow = displayOfRow;
    _groupRows = groupRows;
  }

  /// Put draft rows next to the row they were inserted at; the rest go to
  /// the end of their group, or the end of the grid.
  List<SheetRow> _placeDrafts(List<SheetRow> rows) {
    final drafts = _rows.where((r) => r.isDraft).toList();
    if (drafts.isEmpty) return rows;
    final out = [...rows];
    final group = groupOf;
    for (final d in drafts) {
      final anchor = d.anchorId;
      if (anchor != null) {
        final at = out.indexWhere((r) => r.id == anchor);
        if (at >= 0) {
          if (d.anchorAbove) {
            out.insert(at, d);
          } else {
            var j = at + 1;
            // After earlier drafts inserted below the same row.
            while (j < out.length &&
                out[j].isDraft &&
                out[j].anchorId == anchor &&
                !out[j].anchorAbove) {
              j++;
            }
            out.insert(j, d);
          }
          continue;
        }
      }
      final k = group?.call(d);
      if (k != null) {
        final last = out.lastIndexWhere((r) => group!(r) == k);
        if (last >= 0) {
          out.insert(last + 1, d);
          continue;
        }
      }
      out.add(d);
    }
    return out;
  }

  bool _passesFilters(SheetRow row, {String? exceptKey}) {
    for (final entry in _filters.entries) {
      if (entry.key == exceptKey || !entry.value.isActive) continue;
      final col = _colByKey[entry.key];
      if (col == null) continue;
      if (!_filterMatches(col, entry.value, row.values[entry.key])) {
        return false;
      }
    }
    return true;
  }

  bool _filterMatches(SheetColumn col, SheetFilter f, Object? value) {
    final blank = SheetValues.isBlank(value);
    if (f.blankMode == SheetBlankMode.blanksOnly && !blank) return false;
    if (f.blankMode == SheetBlankMode.nonBlanksOnly && blank) return false;
    final display = SheetValues.display(col, value);
    if (f.values != null && !f.values!.contains(blank ? '' : display)) {
      return false;
    }
    final text = f.text.trim().toLowerCase();
    if (text.isNotEmpty && !display.toLowerCase().contains(text)) {
      return false;
    }
    if (f.from != null || f.to != null) {
      final d = SheetValues.asDate(value);
      if (d == null) return false;
      final day = DateTime(d.year, d.month, d.day);
      if (f.from != null && day.isBefore(f.from!)) return false;
      if (f.to != null && day.isAfter(f.to!)) return false;
    }
    if (f.min != null || f.max != null) {
      final n = SheetValues.asNum(value);
      if (n == null) return false;
      if (f.min != null && n < f.min!) return false;
      if (f.max != null && n > f.max!) return false;
    }
    return true;
  }

  SheetFilter? filterFor(String key) => _filters[key];

  void setFilter(String key, SheetFilter? filter) {
    if (filter == null || !filter.isActive) {
      _filters.remove(key);
    } else {
      _filters[key] = filter;
    }
    _invalidateView();
    clearSelection(notify: false);
    notifyListeners();
  }

  void clearFilters() {
    _filters.clear();
    _invalidateView();
    clearSelection(notify: false);
    notifyListeners();
  }

  /// Distinct display values of [key] among rows passing the OTHER filters
  /// (what Excel lists in a column's filter dropdown). Blank is `''`.
  List<String> distinctValues(String key) {
    final col = _colByKey[key];
    if (col == null) return const [];
    final seen = <String>{};
    for (final r in _rows) {
      if (r.isDraft || !_passesFilters(r, exceptKey: key)) continue;
      final v = r.values[key];
      seen.add(SheetValues.isBlank(v) ? '' : SheetValues.display(col, v));
    }
    final list = seen.toList()
      ..sort((a, b) {
        if (a.isEmpty) return 1;
        if (b.isEmpty) return -1;
        return SheetValues.naturalCompare(a, b);
      });
    return list;
  }

  /// Sort by [key]. With [add] the column becomes an extra sort level
  /// (Shift+click a header); [ascending] null toggles the direction.
  void sortBy(String key, {bool? ascending, bool add = false}) {
    final existing = _sorts.indexWhere((s) => s.key == key);
    final current = existing >= 0 ? _sorts[existing] : null;
    final dir = ascending ?? (current == null ? true : !current.ascending);
    if (add) {
      if (existing >= 0) {
        _sorts[existing] = SheetSort(key, ascending: dir);
      } else {
        _sorts.add(SheetSort(key, ascending: dir));
      }
    } else {
      _sorts
        ..clear()
        ..add(SheetSort(key, ascending: dir));
    }
    _invalidateView();
    clearSelection(notify: false);
    notifyListeners();
  }

  void removeSort(String key) {
    _sorts.removeWhere((s) => s.key == key);
    _invalidateView();
    notifyListeners();
  }

  void clearSort() {
    _sorts.clear();
    _invalidateView();
    clearSelection(notify: false);
    notifyListeners();
  }

  // ─── View state (persisted across reloads) ─────────────────────────────
  /// Column filters, sorting, selection and checked rows, by row id and
  /// column key so they survive a reload that reorders rows.
  Map<String, dynamic> viewStateToJson() {
    String? cellId(CellRef? ref) {
      if (ref == null) return null;
      final row = rowAt(ref.row);
      final col = columnAt(ref.col);
      if (row == null || col == null || row.isDraft) return null;
      return '${row.id}\u0001${col.key}';
    }

    return {
      'filters': {
        for (final e in _filters.entries)
          if (e.value.isActive) e.key: e.value.toJson(),
      },
      'sorts': [
        for (final s in _sorts) {'key': s.key, 'asc': s.ascending},
      ],
      'anchor': cellId(_anchor),
      'focus': cellId(_focus),
      'collapsed': _collapsed.toList(),
      'grouping': _grouping,
      'checked': _checked.where((id) => !(_byId[id]?.isDraft ?? false)).toList(),
    };
  }

  /// Restores filters and sorting at once; selection and checked rows apply
  /// to the rows currently loaded (call again after rows arrive).
  void applyViewState(Map<String, dynamic> json, {bool selection = true}) {
    final filters = json['filters'];
    if (filters is Map) {
      _filters.clear();
      filters.forEach((k, v) {
        final f = SheetFilter.fromJson(v);
        if (f != null && f.isActive && _colByKey.containsKey(k)) {
          _filters[k.toString()] = f;
        }
      });
    }
    final sorts = json['sorts'];
    if (sorts is List) {
      _sorts
        ..clear()
        ..addAll([
          for (final s in sorts)
            if (s is Map && _colByKey.containsKey(s['key']))
              SheetSort(s['key'].toString(), ascending: s['asc'] != false),
        ]);
    }
    final collapsed = json['collapsed'];
    if (collapsed is List) {
      _collapsed
        ..clear()
        ..addAll(collapsed.map((e) => e.toString()));
    }
    if (json['grouping'] is bool) _grouping = json['grouping'] as bool;
    _invalidateView();
    if (selection) restoreSelection(json, notify: false);
    notifyListeners();
  }

  /// Re-selects the saved cells/checked rows that exist in the loaded rows.
  /// Returns true when there were rows to restore into.
  bool restoreSelection(Map<String, dynamic> json, {bool notify = true}) {
    if (_rows.isEmpty) return false;
    CellRef? find(Object? id) {
      if (id is! String) return null;
      final parts = id.split('\u0001');
      if (parts.length != 2) return null;
      final r = viewIndexOf(parts[0]);
      final c = columnIndexOf(parts[1]);
      return r < 0 || c < 0 ? null : CellRef(r, c);
    }

    final focus = find(json['focus']);
    final anchor = find(json['anchor']);
    if (focus != null) {
      _focus = focus;
      _anchor = anchor ?? focus;
    }
    final checked = json['checked'];
    if (checked is List) {
      _checked
        ..clear()
        ..addAll(checked.map((e) => e.toString()).where(_byId.containsKey));
    }
    if (notify) notifyListeners();
    return true;
  }

  /// Re-adds draft rows (unsaved new rows) restored from storage.
  void addDraftRows(List<SheetRow> drafts) {
    for (final d in drafts) {
      if (_byId.containsKey(d.id)) continue;
      d.isDraft = true;
      _rows.add(d);
      _byId[d.id] = d;
    }
    _invalidateView();
    notifyListeners();
  }

  /// Bumped whenever something worth persisting changed (filters, sort,
  /// selection, checks, values).
  int get stateRevision => _stateRevision;
  int _stateRevision = 0;

  @override
  void notifyListeners() {
    _stateRevision++;
    super.notifyListeners();
  }

  // ─── Cell access ───────────────────────────────────────────────────────
  int get rowCount => viewRows.length;
  int get colCount => visibleColumns.length;

  SheetRow? rowAt(int viewRow) =>
      viewRow >= 0 && viewRow < viewRows.length ? viewRows[viewRow] : null;

  SheetColumn? columnAt(int col) =>
      col >= 0 && col < visibleColumns.length ? visibleColumns[col] : null;

  Object? valueAt(int row, int col) {
    final r = rowAt(row);
    final c = columnAt(col);
    if (r == null || c == null) return null;
    return r.values[c.key];
  }

  String displayAt(int row, int col) {
    final c = columnAt(col);
    if (c == null) return '';
    return SheetValues.display(c, valueAt(row, col));
  }

  bool isCellEditable(int row, int col) {
    final r = rowAt(row);
    final c = columnAt(col);
    if (r == null || c == null || readOnly) return false;
    return c.isEditableFor(r);
  }

  /// Whole grid read-only (e.g. Artists).
  bool readOnly = false;

  int viewIndexOf(String rowId) => viewRows.indexWhere((r) => r.id == rowId);
  int columnIndexOf(String key) =>
      visibleColumns.indexWhere((c) => c.key == key);

  // ─── Selection ─────────────────────────────────────────────────────────
  CellRef? _anchor;
  CellRef? _focus;

  CellRef? get anchor => _anchor;
  CellRef? get focusCell => _focus;

  SheetRange? get selection {
    if (_anchor == null || _focus == null) return null;
    return SheetRange.fromCorners(_anchor!, _focus!);
  }

  CellRef _clamp(CellRef ref) => CellRef(
    ref.row.clamp(0, math.max(0, rowCount - 1)),
    ref.col.clamp(0, math.max(0, colCount - 1)),
  );

  void selectCell(CellRef ref, {bool extend = false}) {
    if (rowCount == 0 || colCount == 0) return;
    final c = _clamp(ref);
    if (!extend || _anchor == null) _anchor = c;
    _focus = c;
    notifyListeners();
  }

  void selectRange(CellRef a, CellRef b) {
    if (rowCount == 0 || colCount == 0) return;
    _anchor = _clamp(a);
    _focus = _clamp(b);
    notifyListeners();
  }

  void selectAll() {
    if (rowCount == 0 || colCount == 0) return;
    _anchor = const CellRef(0, 0);
    _focus = CellRef(rowCount - 1, colCount - 1);
    notifyListeners();
  }

  /// Select whole rows [fromRow]..[toRow] (row header click).
  void selectRows(int fromRow, int toRow) {
    if (colCount == 0) return;
    _anchor = _clamp(CellRef(fromRow, 0));
    _focus = _clamp(CellRef(toRow, colCount - 1));
    notifyListeners();
  }

  void clearSelection({bool notify = true}) {
    _anchor = null;
    _focus = null;
    _editing = null;
    if (notify) notifyListeners();
  }

  /// Arrow-key movement. [jump] (Ctrl) goes to the edge of the data block.
  void moveFocus(int dRow, int dCol, {bool extend = false, bool jump = false}) {
    if (rowCount == 0 || colCount == 0) return;
    final current = _focus ?? const CellRef(0, 0);
    var row = current.row;
    var col = current.col;
    if (jump) {
      if (dRow != 0) row = dRow > 0 ? rowCount - 1 : 0;
      if (dCol != 0) col = dCol > 0 ? colCount - 1 : 0;
    } else {
      row += dRow;
      col += dCol;
    }
    selectCell(CellRef(row, col), extend: extend);
  }

  /// Tab / Enter movement inside a multi-cell selection wraps within it
  /// (Excel); otherwise moves normally.
  void advance({required bool horizontal, required bool backward}) {
    final sel = selection;
    final f = _focus;
    if (f == null) return;
    if (sel != null && !sel.isSingleCell) {
      var r = f.row;
      var c = f.col;
      if (horizontal) {
        c += backward ? -1 : 1;
        if (c > sel.right) {
          c = sel.left;
          r = r + 1 > sel.bottom ? sel.top : r + 1;
        } else if (c < sel.left) {
          c = sel.right;
          r = r - 1 < sel.top ? sel.bottom : r - 1;
        }
      } else {
        r += backward ? -1 : 1;
        if (r > sel.bottom) {
          r = sel.top;
          c = c + 1 > sel.right ? sel.left : c + 1;
        } else if (r < sel.top) {
          r = sel.bottom;
          c = c - 1 < sel.left ? sel.right : c - 1;
        }
      }
      _focus = CellRef(r, c);
      notifyListeners();
      return;
    }
    moveFocus(
      horizontal ? 0 : (backward ? -1 : 1),
      horizontal ? (backward ? -1 : 1) : 0,
    );
  }

  // ─── Row checkboxes (bulk edit / delete) ──────────────────────────────
  final Set<String> _checked = {};
  int? _lastCheckedIndex;

  Set<String> get checkedRowIds => Set.unmodifiable(_checked);
  bool isChecked(String id) => _checked.contains(id);

  /// Toggle a row; with [range] (Shift+click) every row between the last
  /// toggled row and this one gets the same state.
  void toggleChecked(int viewRow, {bool range = false}) {
    final row = rowAt(viewRow);
    if (row == null) return;
    final target = !_checked.contains(row.id);
    if (range && _lastCheckedIndex != null) {
      final from = math.min(_lastCheckedIndex!, viewRow);
      final to = math.max(_lastCheckedIndex!, viewRow);
      for (var i = from; i <= to; i++) {
        final r = rowAt(i);
        if (r == null) continue;
        target ? _checked.add(r.id) : _checked.remove(r.id);
      }
    } else {
      target ? _checked.add(row.id) : _checked.remove(row.id);
    }
    _lastCheckedIndex = viewRow;
    notifyListeners();
  }

  bool get allViewRowsChecked =>
      viewRows.isNotEmpty && viewRows.every((r) => _checked.contains(r.id));

  void setAllChecked(bool checked) {
    for (final r in viewRows) {
      checked ? _checked.add(r.id) : _checked.remove(r.id);
    }
    notifyListeners();
  }

  void clearChecked() {
    _checked.clear();
    _lastCheckedIndex = null;
    notifyListeners();
  }

  /// Check the rows covered by the current cell selection.
  void checkSelectedRows() {
    final sel = selection;
    if (sel == null) return;
    for (var r = sel.top; r <= sel.bottom; r++) {
      final row = rowAt(r);
      if (row != null) _checked.add(row.id);
    }
    notifyListeners();
  }

  // ─── Editing ───────────────────────────────────────────────────────────
  CellRef? _editing;
  String? _editSeed;
  bool _editByTyping = false;
  String? editError;

  CellRef? get editing => _editing;
  String? get editSeed => _editSeed;

  /// True when the editor was opened by typing (arrows then commit + move,
  /// like Excel's Enter mode); false after F2/double-click (arrows move the
  /// caret).
  bool get editByTyping => _editByTyping;

  /// Open the inline editor on the focused cell. Returns false when the
  /// cell is read-only or locked by another user.
  bool beginEdit({String? seed}) {
    final f = _focus;
    if (f == null) return false;
    if (!isCellEditable(f.row, f.col)) {
      final col = columnAt(f.col);
      onMessage?.call(
        readOnly
            ? 'This grid is read-only for your role.'
            : '${col?.label ?? 'This column'} is read-only.',
      );
      return false;
    }
    final row = rowAt(f.row)!;
    final col = columnAt(f.col)!;
    final holder = lockedBy(row.id, col.key);
    if (holder != null) {
      onMessage?.call('$holder is editing this cell right now.', error: true);
      return false;
    }
    _anchor = f;
    _editing = f;
    _editSeed = seed;
    _editByTyping = seed != null;
    editError = null;
    notifyListeners();
    return true;
  }

  void cancelEdit() {
    if (_editing == null) return;
    _editing = null;
    _editSeed = null;
    editError = null;
    notifyListeners();
  }

  /// Validate and save the editor's [text]. Returns false (editor stays
  /// open, [editError] set) when the value is invalid.
  bool commitEdit(String text) {
    final e = _editing;
    if (e == null) return true;
    final row = rowAt(e.row);
    final col = columnAt(e.col);
    if (row == null || col == null) {
      cancelEdit();
      return true;
    }
    final parsed = SheetValues.parse(col, text, row);
    if (!parsed.isOk) {
      editError = parsed.error;
      notifyListeners();
      return false;
    }
    _editing = null;
    _editSeed = null;
    editError = null;
    final old = row.values[col.key];
    if (!SheetValues.same(old, parsed.value)) {
      applyChanges([
        SheetCellChange(
          rowId: row.id,
          key: col.key,
          oldValue: old,
          newValue: parsed.value,
        ),
      ], source: SheetChangeSource.edit);
    } else {
      notifyListeners();
    }
    return true;
  }

  // ─── Applying changes, undo / redo ────────────────────────────────────
  final List<SheetChangeBatch> _undo = [];
  final List<SheetChangeBatch> _redo = [];
  final Map<String, String> _cellErrors = {};

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;
  int get undoDepth => _undo.length;

  String? cellError(String rowId, String key) => _cellErrors['$rowId|$key'];

  /// Write [changes] into the rows, record an undo step and commit.
  Future<void> applyChanges(
    List<SheetCellChange> changes, {
    required SheetChangeSource source,
    List<SheetRow> addedRows = const [],
    bool recordUndo = true,
    bool clearRedo = true,
  }) async {
    final effective = changes
        .where((c) => !SheetValues.same(c.oldValue, c.newValue))
        .toList();
    if (effective.isEmpty && addedRows.isEmpty) {
      notifyListeners();
      return;
    }
    for (final c in effective) {
      _byId[c.rowId]?.values[c.key] = c.newValue;
      _cellErrors.remove('${c.rowId}|${c.key}');
    }
    final batch = SheetChangeBatch(
      source: source,
      changes: effective,
      addedRows: addedRows,
    );
    if (recordUndo) {
      _undo.add(batch);
      if (_undo.length > maxUndo) _undo.removeAt(0);
      if (clearRedo) _redo.clear();
    }
    _findMatches = null;
    notifyListeners();
    await _commit(batch);
  }

  Future<void> _commit(SheetChangeBatch batch) async {
    final handler = onCommit;
    if (handler == null || batch.changes.isEmpty) return;
    SheetCommitResult result;
    try {
      result = await handler(batch);
    } catch (e) {
      result = SheetCommitResult([
        for (final c in batch.changes) SheetCommitFailure(c.rowId, c.key, '$e'),
      ]);
    }
    if (result.isOk) return;
    // Revert the cells that failed — unless the user changed them again.
    final failedKeys = <String>{};
    for (final f in result.failures) {
      final change = batch.changes.where(
        (c) => c.rowId == f.rowId && c.key == f.key,
      );
      if (change.isEmpty) continue;
      final row = _byId[f.rowId];
      if (row != null && SheetValues.same(row.values[f.key], change.first.newValue)) {
        row.values[f.key] = change.first.oldValue;
      }
      _cellErrors['${f.rowId}|${f.key}'] = f.message;
      failedKeys.add('${f.rowId}|${f.key}');
    }
    batch.changes.removeWhere((c) => failedKeys.contains('${c.rowId}|${c.key}'));
    if (batch.changes.isEmpty && batch.addedRows.isEmpty) {
      _undo.remove(batch);
      _redo.remove(batch);
    }
    final first = result.failures.first;
    onMessage?.call(
      result.failures.length == 1
          ? 'Not saved: ${first.message}'
          : '${result.failures.length} cell(s) not saved: ${first.message}',
      error: true,
    );
    notifyListeners();
  }

  Future<void> undo() async {
    if (_undo.isEmpty) return;
    final batch = _undo.removeLast();
    // Undoing an add removes the draft rows again.
    if (batch.addedRows.isNotEmpty) {
      final ids = batch.addedRows.map((r) => r.id).toSet();
      _rows.removeWhere((r) => ids.contains(r.id) && r.isDraft);
      ids.forEach(_byId.remove);
      _invalidateView();
    }
    final inverse = batch.changes
        .where((c) => _byId.containsKey(c.rowId))
        .map((c) => c.inverse)
        .toList();
    for (final c in inverse) {
      _byId[c.rowId]!.values[c.key] = c.newValue;
    }
    _redo.add(batch);
    _clampSelection();
    notifyListeners();
    onMessage?.call('Undid ${_describe(batch)}');
    await _commit(SheetChangeBatch(source: SheetChangeSource.undo, changes: inverse));
  }

  Future<void> redo() async {
    if (_redo.isEmpty) return;
    final batch = _redo.removeLast();
    if (batch.addedRows.isNotEmpty) {
      for (final r in batch.addedRows) {
        if (!_byId.containsKey(r.id)) {
          _rows.add(r);
          _byId[r.id] = r;
        }
      }
      _invalidateView();
    }
    for (final c in batch.changes) {
      _byId[c.rowId]?.values[c.key] = c.newValue;
    }
    _undo.add(batch);
    notifyListeners();
    onMessage?.call('Redid ${_describe(batch)}');
    await _commit(
      SheetChangeBatch(source: SheetChangeSource.redo, changes: [...batch.changes]),
    );
  }

  /// Forget history (after a reload replaced every row).
  void clearHistory() {
    _undo.clear();
    _redo.clear();
    notifyListeners();
  }

  String _describe(SheetChangeBatch b) {
    final n = b.changes.length;
    return '${b.source.name} ($n cell${n == 1 ? '' : 's'})';
  }

  void _clampSelection() {
    if (rowCount == 0 || colCount == 0) {
      _anchor = _focus = _editing = null;
      return;
    }
    if (_anchor != null) _anchor = _clamp(_anchor!);
    if (_focus != null) _focus = _clamp(_focus!);
  }

  // ─── Bulk operations ───────────────────────────────────────────────────

  /// Ensure there are view rows up to [viewRow], adding drafts as needed.
  List<SheetRow> _growTo(int viewRow) {
    final added = <SheetRow>[];
    final missing = viewRow - viewRows.length + 1;
    for (var i = 0; i < missing; i++) {
      final draft = _newDraft();
      if (draft == null) break; // host doesn't allow new rows here
      _rows.add(draft);
      _byId[draft.id] = draft;
      added.add(draft);
    }
    // Unanchored drafts go to the end of the view, so the rows above (and
    // the selection) keep their indexes.
    if (added.isNotEmpty) _invalidateView();
    return added;
  }

  /// Validate [raw] for one cell and queue the change, updating [report].
  void _queue(
    List<SheetCellChange> out,
    SheetApplyReport report,
    SheetRow row,
    SheetColumn col,
    String raw,
  ) {
    if (readOnly || !col.isEditableFor(row)) {
      report.skippedReadOnly++;
      return;
    }
    if (lockedBy(row.id, col.key) != null) {
      report.skippedReadOnly++;
      return;
    }
    final parsed = SheetValues.parse(col, raw, row);
    if (!parsed.isOk) {
      report.invalid++;
      _cellErrors['${row.id}|${col.key}'] = parsed.error!;
      return;
    }
    out.add(
      SheetCellChange(
        rowId: row.id,
        key: col.key,
        oldValue: row.values[col.key],
        newValue: parsed.value,
      ),
    );
    report.written++;
  }

  /// Paste a block of texts at the selection.
  ///
  /// * One value fills the whole selection.
  /// * A block whose size divides the selection is tiled across it.
  /// * Otherwise the block is pasted from the selection's top-left; rows
  ///   past the end are added as draft rows.
  Future<SheetApplyReport> pasteMatrix(List<List<String>> matrix) async {
    final report = SheetApplyReport();
    final sel = selection;
    if (sel == null || matrix.isEmpty) return report;
    final h = matrix.length;
    final w = matrix.map((r) => r.length).fold<int>(0, math.max);
    if (w == 0) return report;

    var rowsToFill = h;
    var colsToFill = w;
    final tile =
        sel.cellCount > 1 &&
        sel.rowCount % h == 0 &&
        sel.colCount % w == 0;
    if (tile) {
      rowsToFill = sel.rowCount;
      colsToFill = sel.colCount;
    }

    final added = _growTo(sel.top + rowsToFill - 1);
    report.added = added.length;
    final changes = <SheetCellChange>[];
    for (var r = 0; r < rowsToFill; r++) {
      final row = rowAt(sel.top + r);
      if (row == null) break;
      final source = matrix[r % h];
      for (var c = 0; c < colsToFill; c++) {
        final col = columnAt(sel.left + c);
        if (col == null) break;
        final raw = c % w < source.length ? source[c % w] : '';
        _queue(changes, report, row, col, raw);
      }
    }
    _anchor = CellRef(sel.top, sel.left);
    _focus = _clamp(
      CellRef(sel.top + rowsToFill - 1, sel.left + colsToFill - 1),
    );
    await applyChanges(changes, source: SheetChangeSource.paste, addedRows: added);
    return report;
  }

  /// Texts of the selected cells, as shown (for Ctrl+C). Whole cells are
  /// copied — never a part of a cell's text — and the copied range gets the
  /// dashed "copy" outline until Esc or the next edit (Excel).
  List<List<String>> copySelection() {
    final sel = selection;
    if (sel == null) return const [];
    _copyRange = sel;
    notifyListeners();
    return [
      for (var r = sel.top; r <= sel.bottom; r++)
        [for (var c = sel.left; c <= sel.right; c++) displayAt(r, c)],
    ];
  }

  SheetRange? _copyRange;

  /// The range last copied (dashed outline), or null.
  SheetRange? get copyRange => _copyRange;

  void clearCopyRange() {
    if (_copyRange == null) return;
    _copyRange = null;
    notifyListeners();
  }

  /// Delete key: blank every editable selected cell.
  Future<SheetApplyReport> clearSelectionCells() async {
    final report = SheetApplyReport();
    final sel = selection;
    if (sel == null) return report;
    final changes = <SheetCellChange>[];
    for (var r = sel.top; r <= sel.bottom; r++) {
      final row = rowAt(r);
      if (row == null) continue;
      for (var c = sel.left; c <= sel.right; c++) {
        final col = columnAt(c)!;
        if (SheetValues.isBlank(row.values[col.key])) continue;
        _queue(changes, report, row, col, '');
      }
    }
    await applyChanges(changes, source: SheetChangeSource.clear);
    return report;
  }

  /// The range the fill handle would cover when dragged to [target].
  /// Returns null when [target] is inside the selection.
  SheetRange? fillRangeFor(CellRef target) {
    final sel = selection;
    if (sel == null) return null;
    final down = target.row - sel.bottom;
    final up = sel.top - target.row;
    final right = target.col - sel.right;
    final left = sel.left - target.col;
    final best = [down, up, right, left].reduce(math.max);
    if (best <= 0) return null;
    if (best == down) return SheetRange(sel.top, sel.left, target.row, sel.right);
    if (best == up) return SheetRange(target.row, sel.left, sel.bottom, sel.right);
    if (best == right) return SheetRange(sel.top, sel.left, sel.bottom, target.col);
    return SheetRange(sel.top, target.col, sel.bottom, sel.right);
  }

  /// Drag-to-fill: extend the selection's values into [target] (which must
  /// contain the selection, see [fillRangeFor]). [alternate] = Ctrl held.
  Future<SheetApplyReport> fill(SheetRange target, {bool alternate = false}) async {
    final report = SheetApplyReport();
    final sel = selection;
    if (sel == null) return report;
    final added = _growTo(target.bottom);
    report.added = added.length;
    final changes = <SheetCellChange>[];

    final vertical = target.rowCount > sel.rowCount;
    if (vertical) {
      final backward = target.top < sel.top;
      final count = target.rowCount - sel.rowCount;
      for (var c = sel.left; c <= sel.right; c++) {
        final col = columnAt(c)!;
        final seeds = [for (var r = sel.top; r <= sel.bottom; r++) valueAt(r, c)];
        final values = SheetValues.fillSeries(col, seeds, count, backward: backward, alternate: alternate);
        for (var i = 0; i < count; i++) {
          final r = backward ? sel.top - 1 - i : sel.bottom + 1 + i;
          final row = rowAt(r);
          if (row == null) continue;
          _queue(changes, report, row, col, SheetValues.editText(col, values[i]));
        }
      }
    } else {
      final backward = target.left < sel.left;
      final count = target.colCount - sel.colCount;
      for (var r = sel.top; r <= sel.bottom; r++) {
        final row = rowAt(r);
        if (row == null) continue;
        final seeds = [for (var c = sel.left; c <= sel.right; c++) valueAt(r, c)];
        for (var i = 0; i < count; i++) {
          final c = backward ? sel.left - 1 - i : sel.right + 1 + i;
          final col = columnAt(c);
          if (col == null) continue;
          // Across columns the types differ, so values are copied (a series
          // only makes sense when every target column has the seed's type).
          final seedCol = columnAt(backward ? sel.left : sel.right)!;
          final value = seedCol.type == col.type
              ? SheetValues.fillSeries(col, seeds, i + 1, backward: backward, alternate: alternate).last
              : seeds[i % seeds.length];
          _queue(changes, report, row, col, SheetValues.editText(col, value));
        }
      }
    }
    _anchor = CellRef(target.top, target.left);
    _focus = _clamp(CellRef(target.bottom, target.right));
    await applyChanges(changes, source: SheetChangeSource.fill, addedRows: added);
    return report;
  }

  /// Ctrl+D / Ctrl+R (Excel):
  /// * several rows (columns) selected: the first row (column) of the
  ///   selection is copied over the rest of it;
  /// * a single row (column) selected: the cells take the values of the row
  ///   just above (the column just left of) the selection.
  Future<SheetApplyReport> fillDownOrRight({required bool down}) async {
    final report = SheetApplyReport();
    final sel = selection;
    if (sel == null) return report;
    final changes = <SheetCellChange>[];
    if (down) {
      final fromAbove = sel.rowCount < 2;
      final source = fromAbove ? sel.top - 1 : sel.top;
      if (source < 0) {
        onMessage?.call('Nothing above to fill down from.');
        return report;
      }
      for (var c = sel.left; c <= sel.right; c++) {
        final col = columnAt(c)!;
        final text = SheetValues.editText(col, valueAt(source, c));
        for (var r = fromAbove ? sel.top : sel.top + 1; r <= sel.bottom; r++) {
          _queue(changes, report, rowAt(r)!, col, text);
        }
      }
    } else {
      final fromLeft = sel.colCount < 2;
      final sourceCol = fromLeft ? sel.left - 1 : sel.left;
      if (sourceCol < 0) {
        onMessage?.call('Nothing on the left to fill right from.');
        return report;
      }
      for (var r = sel.top; r <= sel.bottom; r++) {
        final source = columnAt(sourceCol)!;
        final value = valueAt(r, sourceCol);
        for (var c = fromLeft ? sel.left : sel.left + 1; c <= sel.right; c++) {
          final col = columnAt(c)!;
          final text = col.type == source.type
              ? SheetValues.editText(col, value)
              : SheetValues.display(source, value);
          _queue(changes, report, rowAt(r)!, col, text);
        }
      }
    }
    await applyChanges(changes, source: SheetChangeSource.fill);
    return report;
  }

  /// Set the same values on every checked row (Bulk Edit). [values] maps a
  /// column key to the raw text to apply.
  Future<SheetApplyReport> bulkUpdate(
    Iterable<String> rowIds,
    Map<String, String> values,
  ) async {
    final report = SheetApplyReport();
    final changes = <SheetCellChange>[];
    for (final id in rowIds) {
      final row = _byId[id];
      if (row == null) continue;
      values.forEach((key, raw) {
        final col = _colByKey[key];
        if (col != null) _queue(changes, report, row, col, raw);
      });
    }
    await applyChanges(changes, source: SheetChangeSource.bulk);
    return report;
  }

  // ─── Status bar statistics ─────────────────────────────────────────────
  SheetSelectionStats get selectionStats {
    final sel = selection;
    if (sel == null) return const SheetSelectionStats();
    var count = 0;
    var numeric = 0;
    var sum = 0.0;
    var cells = 0;
    for (var r = sel.top; r <= sel.bottom && cells < 200000; r++) {
      final row = rowAt(r);
      if (row == null) continue;
      for (var c = sel.left; c <= sel.right; c++) {
        cells++;
        final col = columnAt(c)!;
        final v = row.values[col.key];
        if (SheetValues.isBlank(v)) continue;
        count++;
        if (col.isNumeric) {
          final n = SheetValues.asNum(v);
          if (n != null) {
            numeric++;
            sum += n;
          }
        }
      }
    }
    return SheetSelectionStats(cells: cells, count: count, numericCount: numeric, sum: sum);
  }

  // ─── Find & replace ────────────────────────────────────────────────────
  String _findQuery = '';
  String? findScopeKey;
  bool findMatchCase = false;
  bool findWholeCell = false;
  List<CellRef>? _findMatches;
  int _findIndex = -1;

  String get findQuery => _findQuery;
  List<CellRef> get findMatches => _findMatches ??= _computeMatches();
  int get findIndex => _findIndex;
  CellRef? get currentMatch =>
      _findIndex >= 0 && _findIndex < findMatches.length ? findMatches[_findIndex] : null;

  bool _textMatches(String text) {
    if (_findQuery.isEmpty) return false;
    final a = findMatchCase ? text : text.toLowerCase();
    final q = findMatchCase ? _findQuery : _findQuery.toLowerCase();
    return findWholeCell ? a.trim() == q.trim() : a.contains(q);
  }

  List<CellRef> _computeMatches() {
    if (_findQuery.isEmpty) return const [];
    final out = <CellRef>[];
    final cols = visibleColumns;
    for (var r = 0; r < viewRows.length; r++) {
      final row = viewRows[r];
      for (var c = 0; c < cols.length; c++) {
        if (findScopeKey != null && cols[c].key != findScopeKey) continue;
        if (_textMatches(SheetValues.display(cols[c], row.values[cols[c].key]))) {
          out.add(CellRef(r, c));
        }
      }
    }
    return out;
  }

  bool isFindMatch(int row, int col) {
    if (_findQuery.isEmpty) return false;
    final c = columnAt(col);
    if (c == null || (findScopeKey != null && c.key != findScopeKey)) return false;
    return _textMatches(displayAt(row, col));
  }

  void setFind(String query, {String? scopeKey, bool? matchCase, bool? wholeCell}) {
    _findQuery = query;
    findScopeKey = scopeKey;
    if (matchCase != null) findMatchCase = matchCase;
    if (wholeCell != null) findWholeCell = wholeCell;
    _findMatches = null;
    _findIndex = -1;
    notifyListeners();
  }

  /// Move to the next (or previous) match and select it.
  CellRef? findNext({bool backward = false}) {
    final matches = findMatches;
    if (matches.isEmpty) {
      _findIndex = -1;
      notifyListeners();
      return null;
    }
    if (_findIndex < 0) {
      // Start from the focused cell.
      final f = _focus;
      if (f != null) {
        final after = matches.indexWhere((m) => m.row > f.row || (m.row == f.row && m.col > f.col));
        _findIndex = backward
            ? (after <= 0 ? matches.length - 1 : after - 1)
            : (after < 0 ? 0 : after);
      } else {
        _findIndex = backward ? matches.length - 1 : 0;
      }
    } else {
      _findIndex = (_findIndex + (backward ? -1 : 1)) % matches.length;
      if (_findIndex < 0) _findIndex += matches.length;
    }
    final m = matches[_findIndex];
    _anchor = m;
    _focus = m;
    notifyListeners();
    return m;
  }

  String _replaceIn(String text, String replacement) {
    if (findWholeCell) return replacement;
    final pattern = RegExp(RegExp.escape(_findQuery), caseSensitive: findMatchCase);
    return text.replaceAll(pattern, replacement);
  }

  Future<SheetApplyReport> replaceCurrent(String replacement) async {
    final report = SheetApplyReport();
    final m = currentMatch;
    if (m == null || !isFindMatch(m.row, m.col)) {
      findNext();
      return report;
    }
    final changes = <SheetCellChange>[];
    _queue(changes, report, rowAt(m.row)!, columnAt(m.col)!,
        _replaceIn(displayAt(m.row, m.col), replacement));
    await applyChanges(changes, source: SheetChangeSource.replace);
    _findMatches = null;
    findNext();
    return report;
  }

  Future<SheetApplyReport> replaceAll(String replacement) async {
    final report = SheetApplyReport();
    final changes = <SheetCellChange>[];
    for (final m in findMatches) {
      final row = rowAt(m.row);
      final col = columnAt(m.col);
      if (row == null || col == null) continue;
      _queue(changes, report, row, col, _replaceIn(displayAt(m.row, m.col), replacement));
    }
    await applyChanges(changes, source: SheetChangeSource.replace);
    _findMatches = null;
    _findIndex = -1;
    notifyListeners();
    return report;
  }

  // ─── Presence ──────────────────────────────────────────────────────────
  List<RemoteCursor> _remote = const [];
  List<RemoteCursor> get remoteCursors => _remote;

  void setRemoteCursors(List<RemoteCursor> cursors) {
    _remote = cursors;
    notifyListeners();
  }

  /// Name of another user currently editing the cell, or null.
  String? lockedBy(String rowId, String key) {
    for (final c in _remote) {
      if (c.editing && c.rowId == rowId && c.field == key) return c.name;
    }
    return null;
  }

  /// Remote users whose cursor is on the cell.
  List<RemoteCursor> cursorsAt(String rowId, String key) => [
    for (final c in _remote)
      if (c.rowId == rowId && c.field == key) c,
  ];
}
