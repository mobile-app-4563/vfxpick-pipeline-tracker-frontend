import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/services/presence_service.dart';
import 'sheet_clipboard.dart';
import 'sheet_clipboard_html.dart';
import 'sheet_controller.dart';
import 'sheet_dialogs.dart';
import 'sheet_models.dart';
import 'sheet_values.dart';

export 'sheet_controller.dart';
export 'sheet_models.dart';
export 'sheet_status_styles.dart';
export 'sheet_values.dart';

// Palette (dark, matches the app's glass grids).
const _kHeaderBg = Color(0xFF18233A);
const _kRowBg = Color(0xFF0E1525);
const _kRowAltBg = Color(0xFF111A2C);
const _kRowHover = Color(0xFF1A2741);
const _kDraftBg = Color(0xFF16261C);
const _kGridLine = Color(0x1CFFFFFF);
const _kHeaderLine = Color(0x38FFFFFF);
const _kHeaderText = Color(0xFFCBD5E1);
const _kText = Color(0xFFF1F5F9);
const _kMuted = Color(0xFF94A3B8);
const _kSelect = AppColors.brandGreen;
const _kDirty = Color(0xFFF59E0B);
const _kError = Color(0xFFEF4444);
const _kGroupBg = Color(0xFF15233B);
const _kGroupLine = Color(0x553EBA02);
const _kCheckboxWidth = 38.0;
const _kScrollbarGutter = 14.0;

enum _Move { none, down, up, right, left }

enum _DragMode { none, select, fill }

/// An Excel-like data grid: frozen columns, range selection with live
/// Sum/Count/Average, drag-to-fill, clipboard paste from Excel / Sheets /
/// HTML tables, keyboard navigation, inline editing with type-ahead
/// dropdowns, Excel-style column filters, multi-sort, resizable / movable /
/// hideable columns, undo/redo, find & replace, bulk edit, conditional
/// formatting, live presence with cell locking and per-cell change history.
///
/// All data operations live in [SheetController]; this widget renders it and
/// maps mouse/keyboard input onto it.
class SheetGrid extends StatefulWidget {
  const SheetGrid({
    super.key,
    required this.controller,
    this.gridId,
    this.presence,
    this.layoutStorageKey,
    this.userRole,
    this.rowHeight = 34,
    this.headerHeight = 40,
    this.showCheckboxes = true,
    this.showCellBorders = true,
    this.toolbarLeading = const [],
    this.toolbarTrailing = const [],
    this.rowLabel,
    this.emptyMessage = 'No rows to show.',
    this.rowActions,
    this.groupActions,
    this.statusTrailing = const [],
  });

  final SheetController controller;

  /// Backend grid id (`production` / `projects`) — enables Change history.
  final String? gridId;

  /// Live presence connection for this grid (cursors + cell locks).
  final GridPresenceClient? presence;

  /// Where the user's column layout and view state (filters, sort, scroll,
  /// selection, checked rows) are remembered across reloads. Include the
  /// user id.
  final String? layoutStorageKey;

  /// Applies [SheetColumn.hiddenForRoles] when there is no saved layout.
  final String? userRole;
  final double rowHeight;
  final double headerHeight;
  final bool showCheckboxes;
  final bool showCellBorders;
  final List<Widget> toolbarLeading;
  final List<Widget> toolbarTrailing;

  /// Title for a row in dialogs (e.g. its Shot ID).
  final String Function(SheetRow row)? rowLabel;
  final String emptyMessage;

  /// Extra right-click entries for a row (e.g. Insert row above / below).
  final List<SheetRowAction> Function(SheetRow row, SheetColumn column)?
  rowActions;

  /// Extra right-click entries for a group header (e.g. Add row to package).
  final List<SheetRowAction> Function(String groupKey)? groupActions;

  /// Widgets at the right end of the status bar (e.g. a pager).
  final List<Widget> statusTrailing;

  @override
  State<SheetGrid> createState() => _SheetGridState();
}

class _Geometry {
  _Geometry(this.cols, this.pinnedCount, this.widths, this.checkW) {
    starts = List.filled(cols.length, 0);
    var x = checkW;
    for (var i = 0; i < pinnedCount; i++) {
      starts[i] = x;
      x += widths[i];
    }
    pinnedPaneWidth = x;
    var s = 0.0;
    for (var i = pinnedCount; i < cols.length; i++) {
      starts[i] = s;
      s += widths[i];
    }
    scrollContentWidth = s;
  }

  final List<SheetColumn> cols;
  final int pinnedCount;
  final List<double> widths;
  final double checkW;
  late final List<double> starts;
  late final double pinnedPaneWidth;
  late final double scrollContentWidth;
}

class _Hit {
  const _Hit({this.cell, this.checkboxRow, this.header = false, this.group});
  final CellRef? cell;
  final int? checkboxRow;
  final bool header;

  /// A group header line was hit (its key).
  final String? group;
}

class _SheetGridState extends State<SheetGrid>
    implements SheetClipboardTarget {
  final ScrollController _vMain = ScrollController();
  final ScrollController _vPinned = ScrollController();
  final ScrollController _h = ScrollController();
  final FocusNode _gridFocus = FocusNode(debugLabel: 'SheetGrid');
  final GlobalKey _paneKey = GlobalKey();
  final GlobalKey<_CellEditorState> _editorKey = GlobalKey();

  bool _syncingScroll = false;
  late _Geometry _geom;
  double _bodyHeight = 400;
  double _scrollPaneWidth = 600;

  _DragMode _drag = _DragMode.none;
  SheetRange? _fillRange;
  Offset? _lastPointer;
  Timer? _autoScroll;
  DateTime? _lastDownAt;
  CellRef? _lastDownCell;

  bool _findOpen = false;
  bool _replaceMode = false;
  final TextEditingController _findText = TextEditingController();
  final TextEditingController _replaceText = TextEditingController();
  final FocusNode _findFocus = FocusNode(debugLabel: 'SheetFind');

  String? _status;
  bool _statusError = false;
  Timer? _statusTimer;
  Timer? _saveLayoutTimer;
  int _savedLayoutRevision = -1;
  ({String? rowId, String? key})? _lastPresenceFocus;
  SheetMessageHandler? _previousMessageHandler;

  // View state persistence (filters, sort, selection, scroll).
  Map<String, dynamic>? _pendingViewState;
  bool _viewStateLoaded = false;
  Timer? _saveStateTimer;
  int _savedStateRevision = -1;

  // False while the page is kept alive in the background (another page is
  // showing): no presence cursor, browser context menu left alone.
  bool _active = true;
  final ValueNotifier<int?> _hoverRow = ValueNotifier<int?>(null);

  SheetController get ctrl => widget.controller;

  @override
  void initState() {
    super.initState();
    _vMain.addListener(() => _syncScroll(_vMain, _vPinned));
    _vPinned.addListener(() => _syncScroll(_vPinned, _vMain));
    _vMain.addListener(_scheduleStateSave);
    _h.addListener(_scheduleStateSave);
    _attach(widget.controller, widget.presence);
    _gridFocus.addListener(_onGridFocusChange);
    _loadLayout();
    if (kIsWeb) BrowserContextMenu.disableContextMenu();
  }

  /// While the grid itself has keyboard focus (not a cell editor or a text
  /// box), the browser's copy / cut / paste events come to the grid.
  void _onGridFocusChange() {
    if (_gridFocus.hasFocus && _active) {
      setClipboardTarget(this);
    } else if (clipboardTarget == this) {
      setClipboardTarget(null);
    }
  }

  bool get _ownsClipboard =>
      mounted && _active && _gridFocus.hasPrimaryFocus && ctrl.editing == null;

  // Set when Ctrl+C/X/V was pressed and the browser's event is awaited; if
  // the event never comes, the platform clipboard is used instead.
  Timer? _clipboardFallback;

  @override
  ({String text, String html})? onClipboardCopy({required bool cut}) {
    if (!_ownsClipboard || ctrl.selection == null) return null;
    _clipboardFallback?.cancel();
    final matrix = ctrl.copySelection();
    if (matrix.isEmpty) return null;
    SheetClipboard.remember(matrix);
    _afterCopy(matrix, cut: cut);
    return (text: SheetClipboard.toTsv(matrix), html: SheetClipboard.toHtml(matrix));
  }

  @override
  bool onClipboardPaste(String? text, String? html) {
    if (!_ownsClipboard) return false;
    _clipboardFallback?.cancel();
    final matrix = SheetClipboard.fromClipboard(text, html);
    _pasteMatrix(matrix);
    return true;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = TickerMode.valuesOf(context).enabled;
    if (active == _active) return;
    _active = active;
    if (!active) {
      // Page hidden: leave the cell, stop showing a cursor to others.
      if (ctrl.editing != null) {
        _editorKey.currentState?.commitFromOutside();
        if (ctrl.editing != null) ctrl.cancelEdit();
        widget.presence?.unlock();
      }
      widget.presence?.focus(null, null);
      _lastPresenceFocus = null;
      if (clipboardTarget == this) setClipboardTarget(null);
      if (kIsWeb) BrowserContextMenu.enableContextMenu();
    } else {
      if (kIsWeb) BrowserContextMenu.disableContextMenu();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onController();
      });
    }
  }

  @override
  void didUpdateWidget(SheetGrid old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller ||
        old.presence != widget.presence) {
      _detach(old.controller, old.presence);
      _attach(widget.controller, widget.presence);
    }
  }

  void _attach(SheetController c, GridPresenceClient? p) {
    c.addListener(_onController);
    _previousMessageHandler = c.onMessage;
    c.onMessage = (m, {bool error = false}) {
      _showStatus(m, error: error);
      _previousMessageHandler?.call(m, error: error);
    };
    if (p == null) return;
    p.addListener(_onPresence);
    // The cursors go to the controller, whose other listeners (the host page)
    // can't rebuild while this widget is being built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.presence == p) _onPresence();
    });
  }

  void _detach(SheetController c, GridPresenceClient? p) {
    c.removeListener(_onController);
    c.onMessage = _previousMessageHandler;
    p?.removeListener(_onPresence);
  }

  @override
  void dispose() {
    _detach(widget.controller, widget.presence);
    if (clipboardTarget == this) setClipboardTarget(null);
    _gridFocus.removeListener(_onGridFocusChange);
    _clipboardFallback?.cancel();
    if (kIsWeb && _active) BrowserContextMenu.enableContextMenu();
    _autoScroll?.cancel();
    _statusTimer?.cancel();
    _saveLayoutTimer?.cancel();
    if (_saveStateTimer?.isActive ?? false) {
      _saveStateTimer!.cancel();
      _saveViewState();
    }
    _hoverRow.dispose();
    _vMain.dispose();
    _vPinned.dispose();
    _h.dispose();
    _gridFocus.dispose();
    _findFocus.dispose();
    _findText.dispose();
    _replaceText.dispose();
    super.dispose();
  }

  void _syncScroll(ScrollController from, ScrollController to) {
    if (_syncingScroll || !to.hasClients || !from.hasClients) return;
    if ((to.offset - from.offset).abs() < 0.5) return;
    _syncingScroll = true;
    to.jumpTo(from.offset.clamp(0.0, to.position.maxScrollExtent));
    _syncingScroll = false;
  }

  void _onController() {
    if (!mounted) return;
    setState(() {});
    _tryRestorePendingViewState();
    if (ctrl.stateRevision != _savedStateRevision) _scheduleStateSave();
    if (!_active) return;
    // Presence: tell others where this user's cursor is.
    final f = ctrl.focusCell;
    final row = f == null ? null : ctrl.rowAt(f.row);
    final col = f == null ? null : ctrl.columnAt(f.col);
    final next = (rowId: row?.isDraft == true ? null : row?.id, key: col?.key);
    if (next != _lastPresenceFocus) {
      _lastPresenceFocus = next;
      widget.presence?.focus(next.rowId, next.rowId == null ? null : next.key);
    }
    if (ctrl.layoutRevision != _savedLayoutRevision) _scheduleLayoutSave();
  }

  void _onPresence() {
    final p = widget.presence;
    if (p == null) return;
    ctrl.setRemoteCursors([
      for (final u in p.others)
        RemoteCursor(
          connId: u.connId,
          userId: u.userId,
          name: u.name,
          color: u.color,
          rowId: u.rowId,
          field: u.field,
          editing: u.editing,
        ),
    ]);
  }

  // ─── Layout persistence ────────────────────────────────────────────────
  String? get _prefsKey => widget.layoutStorageKey == null
      ? null
      : 'sheet_layout.${widget.layoutStorageKey}';

  Future<void> _loadLayout() async {
    final role = widget.userRole;
    ctrl.defaultHidden = {
      for (final c in ctrl.allColumns)
        if (role != null && c.hiddenForRoles.contains(role)) c.key,
    };
    SheetLayout? saved;
    final key = _prefsKey;
    if (key != null) {
      try {
        final prefs = await SharedPreferences.getInstance();
        final raw = prefs.getString(key);
        if (raw != null) saved = SheetLayout.fromJson(jsonDecode(raw));
      } catch (_) {}
    }
    if (!mounted) return;
    if (saved != null) {
      ctrl.applyLayout(saved);
    } else {
      ctrl.resetLayout();
    }
    _savedLayoutRevision = ctrl.layoutRevision;
    await _loadViewState();
  }

  // ─── View state persistence ────────────────────────────────────────────
  String? get _stateKey => widget.layoutStorageKey == null
      ? null
      : 'sheet_state.${widget.layoutStorageKey}';

  Future<void> _loadViewState() async {
    final key = _stateKey;
    Map<String, dynamic>? state;
    if (key != null) {
      try {
        final prefs = await SharedPreferences.getInstance();
        final raw = prefs.getString(key);
        if (raw != null) {
          final decoded = jsonDecode(raw);
          if (decoded is Map) state = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {}
    }
    if (!mounted) return;
    if (state != null) {
      // Filters and sorting apply at once; the selection and scroll need the
      // rows, which may still be loading.
      ctrl.applyViewState(state, selection: false);
      _pendingViewState = state;
    }
    _viewStateLoaded = true;
    _savedStateRevision = ctrl.stateRevision;
    _tryRestorePendingViewState();
  }

  void _tryRestorePendingViewState() {
    final state = _pendingViewState;
    if (state == null || ctrl.rows.isEmpty) return;
    _pendingViewState = null;
    ctrl.restoreSelection(state);
    final v = (state['v'] as num?)?.toDouble();
    final h = (state['h'] as num?)?.toDouble();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (v != null && _vMain.hasClients) {
        _vMain.jumpTo(v.clamp(0.0, _vMain.position.maxScrollExtent));
      }
      if (h != null && _h.hasClients) {
        _h.jumpTo(h.clamp(0.0, _h.position.maxScrollExtent));
      }
    });
  }

  void _scheduleStateSave() {
    // Never overwrite the stored state before it has been restored.
    if (_stateKey == null || !_viewStateLoaded || _pendingViewState != null) {
      return;
    }
    _saveStateTimer?.cancel();
    _saveStateTimer = Timer(const Duration(milliseconds: 700), _saveViewState);
  }

  Future<void> _saveViewState() async {
    final key = _stateKey;
    if (key == null) return;
    _savedStateRevision = ctrl.stateRevision;
    final state = {
      ...ctrl.viewStateToJson(),
      if (_vMain.hasClients) 'v': _vMain.offset,
      if (_h.hasClients) 'h': _h.offset,
    };
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, jsonEncode(state));
    } catch (_) {}
  }

  void _scheduleLayoutSave() {
    final key = _prefsKey;
    if (key == null) return;
    _saveLayoutTimer?.cancel();
    _saveLayoutTimer = Timer(const Duration(milliseconds: 600), () async {
      _savedLayoutRevision = ctrl.layoutRevision;
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(key, jsonEncode(ctrl.layout.toJson()));
      } catch (_) {}
    });
    _savedLayoutRevision = ctrl.layoutRevision;
  }

  // ─── Status line ───────────────────────────────────────────────────────
  void _showStatus(String message, {bool error = false}) {
    if (!mounted) return;
    _statusTimer?.cancel();
    setState(() {
      _status = message;
      _statusError = error;
    });
    _statusTimer = Timer(Duration(seconds: error ? 7 : 4), () {
      if (mounted) setState(() => _status = null);
    });
  }

  // ─── Geometry & hit testing ────────────────────────────────────────────
  _Geometry _buildGeometry() {
    final cols = ctrl.visibleColumns;
    return _Geometry(cols, ctrl.pinnedCount, [
      for (final c in cols) ctrl.widthOf(c),
    ], widget.showCheckboxes ? _kCheckboxWidth : 0);
  }

  double get _vOffset => _vMain.hasClients ? _vMain.offset : 0;
  double get _hOffset => _h.hasClients ? _h.offset : 0;

  /// Maps a position in the panes' coordinate space to a cell. With
  /// [clamp] (while dragging) positions outside the data snap to the edge.
  _Hit? _hitAt(Offset p, {bool clamp = false}) {
    final g = _geom;
    final lines = ctrl.displayItems;
    if (lines.isEmpty || g.cols.isEmpty) return null;
    final y = p.dy - widget.headerHeight;
    if (y < 0 && !clamp) return const _Hit(header: true);
    var line = ((math.max(0.0, y) + _vOffset) / widget.rowHeight).floor();
    if (line >= lines.length) {
      if (!clamp) return null;
      line = lines.length - 1;
    }
    var item = lines[line];
    if (item.isHeader) {
      if (!clamp) return _Hit(group: item.groupKey);
      // Dragging across a group header: snap to the nearest row.
      SheetDisplayItem? near;
      for (var i = line + 1; i < lines.length && near == null; i++) {
        if (!lines[i].isHeader) near = lines[i];
      }
      for (var i = line - 1; i >= 0 && near == null; i--) {
        if (!lines[i].isHeader) near = lines[i];
      }
      if (near == null) return null;
      item = near;
    }
    final row = item.row;
    int col;
    if (p.dx < g.pinnedPaneWidth) {
      if (p.dx < g.checkW) {
        if (!clamp) return _Hit(checkboxRow: row);
        col = 0;
      } else {
        col = g.pinnedCount - 1;
        for (var i = 0; i < g.pinnedCount; i++) {
          if (p.dx < g.starts[i] + g.widths[i]) {
            col = i;
            break;
          }
        }
        if (g.pinnedCount == 0) col = 0;
      }
    } else {
      final xs = p.dx - g.pinnedPaneWidth + _hOffset;
      if (g.pinnedCount >= g.cols.length) {
        col = g.cols.length - 1;
      } else {
        col = g.cols.length - 1;
        for (var i = g.pinnedCount; i < g.cols.length; i++) {
          if (xs < g.starts[i] + g.widths[i]) {
            col = i;
            break;
          }
        }
        if (xs < 0) col = g.pinnedCount;
        if (!clamp && xs > g.scrollContentWidth) return null;
      }
    }
    return _Hit(cell: CellRef(row, col.clamp(0, g.cols.length - 1)));
  }

  /// A cell's rectangle in pane coordinates.
  Rect _cellRect(CellRef ref) {
    final g = _geom;
    final top =
        widget.headerHeight +
        ctrl.displayIndexOfRow(ref.row) * widget.rowHeight -
        _vOffset;
    final left = ref.col < g.pinnedCount
        ? g.starts[ref.col]
        : g.pinnedPaneWidth + g.starts[ref.col] - _hOffset;
    return Rect.fromLTWH(left, top, g.widths[ref.col], widget.rowHeight);
  }

  bool _onFillHandle(Offset p) {
    final sel = ctrl.selection;
    if (sel == null || ctrl.readOnly || ctrl.editing != null) return false;
    final r = _cellRect(CellRef(sel.bottom, sel.right));
    return (p - r.bottomRight).distance <= 7;
  }

  void _ensureVisible(CellRef? ref) {
    if (ref == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_vMain.hasClients) {
        final top = ctrl.displayIndexOfRow(ref.row) * widget.rowHeight;
        final bottom = top + widget.rowHeight;
        final view = _bodyHeight - _kScrollbarGutter;
        if (top < _vMain.offset) {
          _vMain.jumpTo(top);
        } else if (bottom > _vMain.offset + view) {
          _vMain.jumpTo(
            (bottom - view).clamp(0.0, _vMain.position.maxScrollExtent),
          );
        }
      }
      final g = _geom;
      if (_h.hasClients &&
          ref.col >= g.pinnedCount &&
          ref.col < g.cols.length) {
        final left = g.starts[ref.col];
        final right = left + g.widths[ref.col];
        final view = _scrollPaneWidth - _kScrollbarGutter;
        if (left < _h.offset) {
          _h.jumpTo(left);
        } else if (right > _h.offset + view) {
          _h.jumpTo((right - view).clamp(0.0, _h.position.maxScrollExtent));
        }
      }
    });
  }

  // ─── Pointer input ─────────────────────────────────────────────────────
  Offset _toPane(Offset global) {
    final box = _paneKey.currentContext?.findRenderObject() as RenderBox?;
    return box == null ? global : box.globalToLocal(global);
  }

  bool _inScrollbarGutter(Offset p) {
    final box = _paneKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return false;
    return p.dx > box.size.width - _kScrollbarGutter ||
        p.dy > box.size.height - _kScrollbarGutter;
  }

  void _onPointerDown(PointerDownEvent e) {
    final p = _toPane(e.position);
    if (_inScrollbarGutter(p)) return;
    final hit = _hitAt(p);
    if (hit == null || hit.header) return;

    // A press inside the open editor belongs to it: its calendar button,
    // dropdown arrow and text cursor.
    if (ctrl.editing != null && hit.cell == ctrl.editing) return;

    // An open editor commits first; an invalid value keeps it open.
    if (ctrl.editing != null) {
      final ok = _editorKey.currentState?.commitFromOutside() ?? true;
      if (!ok) return;
    }

    // Group header: click collapses / expands, right-click opens its menu.
    final group = hit.group;
    if (group != null) {
      if (e.buttons == kSecondaryMouseButton) {
        _showGroupMenu(e.position, group);
      } else if (e.buttons == kPrimaryMouseButton) {
        _gridFocus.requestFocus();
        ctrl.toggleGroup(group);
      }
      return;
    }

    if (e.buttons == kSecondaryMouseButton) {
      final cell = hit.cell;
      if (cell != null &&
          !(ctrl.selection?.contains(cell.row, cell.col) ?? false)) {
        ctrl.selectCell(cell);
      }
      if (cell != null) _showContextMenu(e.position, cell);
      return;
    }
    if (e.buttons != kPrimaryMouseButton) return;
    _gridFocus.requestFocus();

    if (hit.checkboxRow != null) {
      ctrl.toggleChecked(
        hit.checkboxRow!,
        range: HardwareKeyboard.instance.isShiftPressed,
      );
      return;
    }
    if (_onFillHandle(p)) {
      _drag = _DragMode.fill;
      _lastPointer = p;
      return;
    }
    final cell = hit.cell!;
    final now = DateTime.now();
    final isDouble =
        _lastDownCell == cell &&
        _lastDownAt != null &&
        now.difference(_lastDownAt!) < const Duration(milliseconds: 380);
    _lastDownAt = now;
    _lastDownCell = cell;
    ctrl.selectCell(cell, extend: HardwareKeyboard.instance.isShiftPressed);
    if (isDouble) {
      _startEdit();
      return;
    }
    _drag = _DragMode.select;
    _lastPointer = p;
  }

  void _onHover(PointerHoverEvent e) {
    final hit = _hitAt(_toPane(e.position));
    _hoverRow.value = hit?.cell?.row ?? hit?.checkboxRow;
  }

  void _onPointerMove(PointerMoveEvent e) {
    if (_drag == _DragMode.none) return;
    final p = _toPane(e.position);
    _lastPointer = p;
    _dragTo(p);
    _updateAutoScroll(p);
  }

  void _dragTo(Offset p) {
    final hit = _hitAt(p, clamp: true);
    final cell = hit?.cell;
    if (cell == null) return;
    if (_drag == _DragMode.select) {
      if (ctrl.focusCell != cell) ctrl.selectCell(cell, extend: true);
    } else if (_drag == _DragMode.fill) {
      final range = ctrl.fillRangeFor(cell);
      if (range != _fillRange) setState(() => _fillRange = range);
    }
  }

  Future<void> _onPointerUp(PointerEvent e) async {
    _autoScroll?.cancel();
    _autoScroll = null;
    final mode = _drag;
    _drag = _DragMode.none;
    if (mode == _DragMode.fill) {
      final range = _fillRange;
      setState(() => _fillRange = null);
      if (range != null) {
        final report = await ctrl.fill(
          range,
          alternate: HardwareKeyboard.instance.isControlPressed,
        );
        _showStatus(report.describe('Filled'), error: report.invalid > 0);
      }
    }
  }

  void _updateAutoScroll(Offset p) {
    const edge = 24.0;
    final box = _paneKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final size = box.size;
    var dy = 0.0;
    var dx = 0.0;
    if (p.dy < widget.headerHeight + edge) dy = -14;
    if (p.dy > size.height - edge) dy = 14;
    if (p.dx > size.width - edge) dx = 18;
    if (p.dx < _geom.pinnedPaneWidth + edge && _hOffset > 0) dx = -18;
    if (dx == 0 && dy == 0) {
      _autoScroll?.cancel();
      _autoScroll = null;
      return;
    }
    _autoScroll ??= Timer.periodic(const Duration(milliseconds: 40), (_) {
      if (_drag == _DragMode.none || _lastPointer == null) return;
      final lp = _lastPointer!;
      var sy = 0.0;
      var sx = 0.0;
      if (lp.dy < widget.headerHeight + edge) sy = -widget.rowHeight;
      if (lp.dy > size.height - edge) sy = widget.rowHeight;
      if (lp.dx > size.width - edge) sx = 24;
      if (lp.dx < _geom.pinnedPaneWidth + edge) sx = -24;
      if (sy != 0 && _vMain.hasClients) {
        _vMain.jumpTo(
          (_vMain.offset + sy).clamp(0.0, _vMain.position.maxScrollExtent),
        );
      }
      if (sx != 0 && _h.hasClients) {
        _h.jumpTo((_h.offset + sx).clamp(0.0, _h.position.maxScrollExtent));
      }
      _dragTo(lp);
    });
  }

  // ─── Editing ───────────────────────────────────────────────────────────
  void _startEdit({String? seed}) {
    if (!ctrl.beginEdit(seed: seed)) return;
    final ref = ctrl.editing!;
    _ensureVisible(ref);
    final row = ctrl.rowAt(ref.row);
    final col = ctrl.columnAt(ref.col);
    final presence = widget.presence;
    if (presence == null || row == null || col == null || row.isDraft) return;
    presence.lock(row.id, col.key).then((result) {
      if (!mounted || result.granted) return;
      if (ctrl.editing == ref) {
        ctrl.cancelEdit();
        _gridFocus.requestFocus();
        _showStatus(
          '${result.holderName ?? 'Someone'} is editing this cell right now.',
          error: true,
        );
      }
    });
  }

  bool _commitEditor(String text, _Move move) {
    if (!ctrl.commitEdit(text)) return false;
    widget.presence?.unlock();
    switch (move) {
      case _Move.down:
        ctrl.advance(horizontal: false, backward: false);
      case _Move.up:
        ctrl.advance(horizontal: false, backward: true);
      case _Move.right:
        ctrl.advance(horizontal: true, backward: false);
      case _Move.left:
        ctrl.advance(horizontal: true, backward: true);
      case _Move.none:
        break;
    }
    _ensureVisible(ctrl.focusCell);
    _gridFocus.requestFocus();
    return true;
  }

  void _cancelEditor() {
    ctrl.cancelEdit();
    widget.presence?.unlock();
    _gridFocus.requestFocus();
  }

  // ─── Keyboard ──────────────────────────────────────────────────────────
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (ctrl.editing != null) return KeyEventResult.ignored;
    final kb = HardwareKeyboard.instance;
    final mod = kb.isControlPressed || kb.isMetaPressed;
    final shift = kb.isShiftPressed;
    final key = event.logicalKey;
    final isDown = event is KeyDownEvent;

    if (mod) {
      if (key == LogicalKeyboardKey.keyZ) {
        if (isDown) shift ? ctrl.redo() : ctrl.undo();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyY) {
        if (isDown) ctrl.redo();
        return KeyEventResult.handled;
      }
      // Copy / cut / paste whole cells. On web the browser's own copy and
      // paste events carry the data (they work without a permission prompt
      // and on plain-http hosts), so the key is left to the browser and the
      // platform clipboard is only a fallback if no event arrives.
      if (key == LogicalKeyboardKey.keyC || key == LogicalKeyboardKey.keyX) {
        final cut = key == LogicalKeyboardKey.keyX;
        if (!hasClipboardEvents) {
          if (isDown) _copy(cut: cut);
          return KeyEventResult.handled;
        }
        if (isDown) {
          _clipboardFallback?.cancel();
          _clipboardFallback = Timer(
            const Duration(milliseconds: 150),
            () => _copy(cut: cut),
          );
        }
        return KeyEventResult.skipRemainingHandlers;
      }
      if (key == LogicalKeyboardKey.keyV) {
        if (!hasClipboardEvents) {
          if (isDown) _paste();
          return KeyEventResult.handled;
        }
        if (isDown) {
          _clipboardFallback?.cancel();
          _clipboardFallback = Timer(
            const Duration(milliseconds: 150),
            _paste,
          );
        }
        return KeyEventResult.skipRemainingHandlers;
      }
      if (key == LogicalKeyboardKey.keyA) {
        ctrl.selectAll();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyF || key == LogicalKeyboardKey.keyH) {
        _openFind(replace: key == LogicalKeyboardKey.keyH);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyD || key == LogicalKeyboardKey.keyR) {
        if (isDown) _fillDownRight(down: key == LogicalKeyboardKey.keyD);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.home || key == LogicalKeyboardKey.end) {
        final end = key == LogicalKeyboardKey.end;
        ctrl.selectCell(
          end
              ? CellRef(ctrl.rowCount - 1, ctrl.colCount - 1)
              : const CellRef(0, 0),
          extend: shift,
        );
        _ensureVisible(ctrl.focusCell);
        return KeyEventResult.handled;
      }
    }

    int? dr;
    int? dc;
    if (key == LogicalKeyboardKey.arrowUp) dr = -1;
    if (key == LogicalKeyboardKey.arrowDown) dr = 1;
    if (key == LogicalKeyboardKey.arrowLeft) dc = -1;
    if (key == LogicalKeyboardKey.arrowRight) dc = 1;
    if (dr != null || dc != null) {
      ctrl.moveFocus(dr ?? 0, dc ?? 0, extend: shift, jump: mod);
      _ensureVisible(ctrl.focusCell);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.pageDown ||
        key == LogicalKeyboardKey.pageUp) {
      final page = math.max(1, (_bodyHeight / widget.rowHeight).floor() - 1);
      ctrl.moveFocus(
        key == LogicalKeyboardKey.pageDown ? page : -page,
        0,
        extend: shift,
      );
      _ensureVisible(ctrl.focusCell);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.home || key == LogicalKeyboardKey.end) {
      final f = ctrl.focusCell ?? const CellRef(0, 0);
      ctrl.selectCell(
        CellRef(f.row, key == LogicalKeyboardKey.home ? 0 : ctrl.colCount - 1),
        extend: shift,
      );
      _ensureVisible(ctrl.focusCell);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.tab) {
      ctrl.advance(horizontal: true, backward: shift);
      _ensureVisible(ctrl.focusCell);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      if (shift) {
        ctrl.advance(horizontal: false, backward: true);
        _ensureVisible(ctrl.focusCell);
      } else {
        _startEdit();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.f2) {
      _startEdit();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.delete ||
        key == LogicalKeyboardKey.backspace) {
      if (isDown) {
        ctrl.clearSelectionCells().then((r) {
          if (r.written > 0 || r.skippedReadOnly > 0) {
            _showStatus(r.describe('Cleared'));
          }
        });
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      if (ctrl.copyRange != null) {
        ctrl.clearCopyRange();
        return KeyEventResult.handled;
      }
      if (_findOpen) {
        _closeFind();
        return KeyEventResult.handled;
      }
      if (ctrl.checkedRowIds.isNotEmpty) {
        ctrl.clearChecked();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.space && shift) {
      ctrl.checkSelectedRows();
      return KeyEventResult.handled;
    }
    // Typing on a cell starts editing with that character (Excel).
    final ch = event.character;
    if (!mod &&
        !kb.isAltPressed &&
        ch != null &&
        ch.isNotEmpty &&
        ch.runes.every((r) => r >= 0x20 && r != 0x7F) &&
        ctrl.focusCell != null) {
      _startEdit(seed: ch);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Copies the selected cells (whole cells, as shown) to the clipboard.
  Future<void> _copy({bool cut = false}) async {
    final matrix = ctrl.copySelection();
    if (matrix.isEmpty) return;
    try {
      await SheetClipboard.write(matrix);
    } catch (_) {
      // The cells are still remembered for pasting inside the app.
    }
    await _afterCopy(matrix, cut: cut);
  }

  Future<void> _afterCopy(List<List<String>> matrix, {required bool cut}) async {
    final n = matrix.length * matrix.first.length;
    if (cut) {
      final r = await ctrl.clearSelectionCells();
      ctrl.clearCopyRange();
      _showStatus('Cut $n cell(s) (${r.written} cleared)');
    } else {
      _showStatus(
        'Copied $n cell(s) — paste into Excel, Sheets or other cells (Esc clears)',
      );
    }
  }

  Future<void> _paste() async {
    if (ctrl.selection == null) {
      _showStatus('Select a cell to paste into.');
      return;
    }
    if (ctrl.readOnly) {
      _showStatus('This grid is read-only for your role.', error: true);
      return;
    }
    await _pasteMatrix(await SheetClipboard.read());
  }

  /// Pastes cells at the selection (top-left = the selected cell).
  Future<void> _pasteMatrix(List<List<String>>? matrix) async {
    if (ctrl.selection == null) {
      _showStatus('Select a cell to paste into.');
      return;
    }
    if (ctrl.readOnly) {
      _showStatus('This grid is read-only for your role.', error: true);
      return;
    }
    if (matrix == null || matrix.isEmpty) {
      _showStatus('The clipboard is empty.');
      return;
    }
    final report = await ctrl.pasteMatrix(matrix);
    _showStatus(report.describe('Pasted'), error: report.invalid > 0);
    _ensureVisible(ctrl.focusCell);
  }

  Future<void> _fillDownRight({required bool down}) async {
    final r = await ctrl.fillDownOrRight(down: down);
    if (r.written > 0) {
      _showStatus(r.describe(down ? 'Filled down' : 'Filled right'));
    }
  }

  // ─── Find & replace ────────────────────────────────────────────────────
  void _openFind({required bool replace}) {
    setState(() {
      _findOpen = true;
      _replaceMode = replace;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _findFocus.requestFocus();
      _findText.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _findText.text.length,
      );
    });
  }

  void _closeFind() {
    setState(() => _findOpen = false);
    ctrl.setFind('');
    _gridFocus.requestFocus();
  }

  void _findNext({bool backward = false}) {
    final m = ctrl.findNext(backward: backward);
    if (m == null) {
      _showStatus('No matches for "${ctrl.findQuery}".');
    } else {
      _ensureVisible(m);
    }
  }

  // ─── Context menu ──────────────────────────────────────────────────────
  Future<void> _showContextMenu(Offset global, CellRef cell) async {
    final row = ctrl.rowAt(cell.row);
    final col = ctrl.columnAt(cell.col);
    if (row == null || col == null) return;
    final canEdit = !ctrl.readOnly;
    final hasHistory = widget.gridId != null && !row.isDraft;
    final actions = widget.rowActions?.call(row, col) ?? const [];
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        global & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: [
        for (var i = 0; i < actions.length; i++)
          PopupMenuItem(
            value: 'action:$i',
            enabled: actions[i].enabled,
            child: _MenuRow(
              actions[i].icon,
              actions[i].label,
              actions[i].shortcut,
              danger: actions[i].danger,
            ),
          ),
        if (actions.isNotEmpty) const PopupMenuDivider(),
        if (canEdit)
          const PopupMenuItem(
            value: 'cut',
            child: _MenuRow(Icons.content_cut, 'Cut', 'Ctrl+X'),
          ),
        const PopupMenuItem(
          value: 'copy',
          child: _MenuRow(Icons.copy, 'Copy', 'Ctrl+C'),
        ),
        if (canEdit)
          const PopupMenuItem(
            value: 'paste',
            child: _MenuRow(Icons.content_paste, 'Paste', 'Ctrl+V'),
          ),
        if (canEdit)
          const PopupMenuItem(
            value: 'clear',
            child: _MenuRow(Icons.backspace_outlined, 'Clear contents', 'Del'),
          ),
        if (canEdit)
          const PopupMenuItem(
            value: 'filldown',
            child: _MenuRow(Icons.south, 'Fill down', 'Ctrl+D'),
          ),
        const PopupMenuDivider(),
        const PopupMenuItem(
          value: 'filterValue',
          child: _MenuRow(
            Icons.filter_alt_outlined,
            'Filter by this value',
            '',
          ),
        ),
        const PopupMenuItem(
          value: 'sortAsc',
          child: _MenuRow(Icons.arrow_upward, 'Sort A → Z', ''),
        ),
        const PopupMenuItem(
          value: 'sortDesc',
          child: _MenuRow(Icons.arrow_downward, 'Sort Z → A', ''),
        ),
        const PopupMenuItem(
          value: 'checkRows',
          child: _MenuRow(
            Icons.check_box_outlined,
            'Select these rows',
            'Shift+Space',
          ),
        ),
        if (hasHistory) ...[
          const PopupMenuDivider(),
          const PopupMenuItem(
            value: 'cellHistory',
            child: _MenuRow(Icons.history, 'Cell change history', ''),
          ),
          const PopupMenuItem(
            value: 'rowHistory',
            child: _MenuRow(Icons.manage_history, 'Row change history', ''),
          ),
        ],
      ],
    );
    if (!mounted || choice == null) return;
    if (choice.startsWith('action:')) {
      actions[int.parse(choice.substring(7))].onSelected();
      _gridFocus.requestFocus();
      return;
    }
    switch (choice) {
      case 'cut':
        await _copy(cut: true);
      case 'copy':
        await _copy();
      case 'paste':
        await _paste();
      case 'clear':
        final r = await ctrl.clearSelectionCells();
        _showStatus(r.describe('Cleared'));
      case 'filldown':
        await _fillDownRight(down: true);
      case 'filterValue':
        final display = SheetValues.display(col, row.values[col.key]);
        ctrl.setFilter(
          col.key,
          SheetValues.isBlank(row.values[col.key])
              ? SheetFilter(blankMode: SheetBlankMode.blanksOnly)
              : SheetFilter(values: {display}),
        );
      case 'sortAsc':
        ctrl.sortBy(col.key, ascending: true);
      case 'sortDesc':
        ctrl.sortBy(col.key, ascending: false);
      case 'checkRows':
        ctrl.checkSelectedRows();
      case 'cellHistory':
      case 'rowHistory':
        await showSheetHistoryDialog(
          context: context,
          grid: widget.gridId!,
          rowId: row.id,
          rowLabel: widget.rowLabel?.call(row) ?? row.id,
          fieldLabels: {
            for (final c in ctrl.allColumns) c.historyField: c.label,
          },
          field: choice == 'cellHistory' ? col.historyField : null,
        );
    }
    _gridFocus.requestFocus();
  }

  Future<void> _showGroupMenu(Offset global, String group) async {
    final actions = widget.groupActions?.call(group) ?? const [];
    final collapsed = ctrl.isCollapsed(group);
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        global & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: [
        for (var i = 0; i < actions.length; i++)
          PopupMenuItem(
            value: 'action:$i',
            enabled: actions[i].enabled,
            child: _MenuRow(
              actions[i].icon,
              actions[i].label,
              actions[i].shortcut,
              danger: actions[i].danger,
            ),
          ),
        if (actions.isNotEmpty) const PopupMenuDivider(),
        PopupMenuItem(
          value: 'toggle',
          child: _MenuRow(
            collapsed ? Icons.unfold_more : Icons.unfold_less,
            collapsed ? 'Expand' : 'Collapse',
            'Click',
          ),
        ),
        const PopupMenuItem(
          value: 'collapseAll',
          child: _MenuRow(Icons.unfold_less_double, 'Collapse all', ''),
        ),
        const PopupMenuItem(
          value: 'expandAll',
          child: _MenuRow(Icons.unfold_more_double, 'Expand all', ''),
        ),
      ],
    );
    if (!mounted || choice == null) return;
    if (choice.startsWith('action:')) {
      actions[int.parse(choice.substring(7))].onSelected();
    } else if (choice == 'toggle') {
      ctrl.toggleGroup(group);
    } else {
      ctrl.setAllGroupsCollapsed(choice == 'collapseAll');
    }
    _gridFocus.requestFocus();
  }

  Future<void> _openBulkEdit() async {
    final ids = ctrl.checkedRowIds.toList();
    if (ids.isEmpty) return;
    final cols = ctrl.allColumns
        .where((c) => c.bulkEditable && c.editable)
        .toList();
    if (cols.isEmpty) return;
    final values = await showSheetBulkEditDialog(
      context: context,
      columns: cols,
      rowCount: ids.length,
      sampleRow: ctrl.rowById(ids.first)!,
    );
    if (values == null || values.isEmpty) return;
    final report = await ctrl.bulkUpdate(ids, values);
    _showStatus(
      'Bulk edit: ${report.describe('updated')} across ${ids.length} row(s)',
      error: report.invalid > 0,
    );
  }

  void _autosize(SheetColumn col) {
    final style = TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600);
    double measure(String s, TextStyle st) {
      final tp = TextPainter(
        text: TextSpan(text: s, style: st),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();
      return tp.width;
    }

    var w = measure(col.label, style) + 48;
    final rows = ctrl.viewRows.take(400);
    for (final r in rows) {
      w = math.max(
        w,
        measure(
              SheetValues.display(col, r.values[col.key]),
              const TextStyle(fontSize: 12.5),
            ) +
            22,
      );
    }
    ctrl.setWidth(col.key, math.min(w, 480));
  }

  // ─── Build ─────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    _geom = _buildGeometry();
    return Focus(
      focusNode: _gridFocus,
      onKeyEvent: _onKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _toolbar(context),
          if (_findOpen) _findBar(context),
          Expanded(
            child: DecoratedBox(
              decoration: const BoxDecoration(
                color: _kRowBg,
                border: Border.fromBorderSide(BorderSide(color: _kGridLine)),
                borderRadius: BorderRadius.vertical(top: Radius.circular(10)),
              ),
              child: ClipRRect(
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(10),
                ),
                child: MouseRegion(
                  onExit: (_) => _hoverRow.value = null,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      _bodyHeight = constraints.maxHeight - widget.headerHeight;
                      _scrollPaneWidth =
                          constraints.maxWidth - _geom.pinnedPaneWidth;
                      return Listener(
                        key: _paneKey,
                        behavior: HitTestBehavior.translucent,
                        onPointerDown: _onPointerDown,
                        onPointerMove: _onPointerMove,
                        onPointerUp: _onPointerUp,
                        onPointerCancel: _onPointerUp,
                        onPointerHover: _onHover,
                        child: ScrollConfiguration(
                          behavior: ScrollConfiguration.of(context).copyWith(
                            scrollbars: false,
                            dragDevices: {PointerDeviceKind.touch},
                          ),
                          child: Stack(
                            children: [
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  if (_geom.pinnedPaneWidth > 0) _pinnedPane(),
                                  Expanded(child: _scrollPane(constraints)),
                                ],
                              ),
                              if (ctrl.displayItems.isEmpty)
                                Positioned.fill(
                                  top: widget.headerHeight,
                                  child: Center(
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          ctrl.activeFilterCount > 0
                                              ? Icons.filter_alt_off_outlined
                                              : Icons.table_rows_outlined,
                                          size: 34,
                                          color: _kMuted,
                                        ),
                                        const SizedBox(height: 10),
                                        Text(
                                          ctrl.activeFilterCount > 0
                                              ? 'No rows match the column filters.'
                                              : widget.emptyMessage,
                                          style: const TextStyle(
                                            color: _kMuted,
                                          ),
                                        ),
                                        if (ctrl.activeFilterCount > 0) ...[
                                          const SizedBox(height: 8),
                                          TextButton.icon(
                                            onPressed: ctrl.clearFilters,
                                            icon: const Icon(
                                              Icons.filter_alt_off,
                                              size: 16,
                                            ),
                                            label: const Text(
                                              'Clear column filters',
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
          _statusBar(context),
        ],
      ),
    );
  }

  Widget _pinnedPane() {
    final g = _geom;
    return SizedBox(
      width: g.pinnedPaneWidth,
      child: DecoratedBox(
        decoration: const BoxDecoration(
          border: Border(right: BorderSide(color: Color(0x55FFFFFF), width: 2)),
        ),
        child: Column(
          children: [
            SizedBox(
              height: widget.headerHeight,
              child: Row(
                children: [
                  if (widget.showCheckboxes) _checkboxHeader(),
                  for (var i = 0; i < g.pinnedCount; i++) _headerCell(i),
                ],
              ),
            ),
            Expanded(
              child: ListView.builder(
                controller: _vPinned,
                itemExtent: widget.rowHeight,
                itemCount: ctrl.displayItems.length,
                itemBuilder: (_, i) => _lineWidget(i, pinned: true),
              ),
            ),
            // Same height as the horizontal scrollbar's gutter, so both
            // panes scroll the same distance and stay aligned.
            const SizedBox(height: _kScrollbarGutter),
          ],
        ),
      ),
    );
  }

  /// The scrolling pane. Its scrollbars live in their own gutters (right and
  /// bottom) instead of being painted over the cells, and the vertical one
  /// starts below the header, so they never cover a value, the header or
  /// each other.
  Widget _scrollPane(BoxConstraints outer) {
    final g = _geom;
    final viewWidth = math.max(
      0.0,
      outer.maxWidth - g.pinnedPaneWidth - _kScrollbarGutter,
    );
    final contentWidth = math.max(g.scrollContentWidth, viewWidth);
    final media = MediaQuery.of(context);
    final body = Padding(
      padding: const EdgeInsets.only(
        right: _kScrollbarGutter,
        bottom: _kScrollbarGutter,
      ),
      child: MediaQuery(
        data: media,
        child: SingleChildScrollView(
          controller: _h,
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: contentWidth,
            child: Column(
              children: [
                SizedBox(
                  height: widget.headerHeight,
                  child: Row(
                    children: [
                      for (var i = g.pinnedCount; i < g.cols.length; i++)
                        _headerCell(i),
                      const Expanded(child: ColoredBox(color: _kHeaderBg)),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView.builder(
                    controller: _vMain,
                    itemExtent: widget.rowHeight,
                    itemCount: ctrl.displayItems.length,
                    itemBuilder: (_, i) => _lineWidget(i, pinned: false),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    // Scrollbars take their track insets from MediaQuery padding.
    return MediaQuery(
      data: media.copyWith(
        padding: EdgeInsets.only(
          top: widget.headerHeight,
          bottom: _kScrollbarGutter,
        ),
      ),
      child: Scrollbar(
        controller: _vMain,
        thumbVisibility: true,
        notificationPredicate: (n) => n.depth == 1,
        child: MediaQuery(
          data: media.copyWith(
            padding: const EdgeInsets.only(right: _kScrollbarGutter),
          ),
          child: Scrollbar(
            controller: _h,
            thumbVisibility: true,
            trackVisibility: true,
            child: body,
          ),
        ),
      ),
    );
  }

  // ─── Header ────────────────────────────────────────────────────────────
  Widget _checkboxHeader() {
    final all = ctrl.allViewRowsChecked;
    final some = ctrl.checkedRowIds.isNotEmpty;
    return Container(
      width: _kCheckboxWidth,
      height: widget.headerHeight,
      decoration: const BoxDecoration(
        color: _kHeaderBg,
        border: Border(
          right: BorderSide(color: _kGridLine),
          bottom: BorderSide(color: _kHeaderLine),
        ),
      ),
      child: Tooltip(
        message: all ? 'Uncheck all rows' : 'Check all visible rows',
        child: InkWell(
          onTap: () => ctrl.setAllChecked(!all),
          child: Icon(
            all
                ? Icons.check_box
                : (some
                      ? Icons.indeterminate_check_box
                      : Icons.check_box_outline_blank),
            size: 18,
            color: some ? _kSelect : _kMuted,
          ),
        ),
      ),
    );
  }

  Widget _headerCell(int index) {
    final col = _geom.cols[index];
    final width = _geom.widths[index];
    final sortIndex = ctrl.sorts.indexWhere((s) => s.key == col.key);
    final sort = sortIndex >= 0 ? ctrl.sorts[sortIndex] : null;
    final filtered = ctrl.filterFor(col.key)?.isActive ?? false;
    final selected =
        ctrl.selection != null &&
        index >= ctrl.selection!.left &&
        index <= ctrl.selection!.right;

    Widget label = Builder(
      builder: (cellContext) {
        void openMenu() {
          final box = cellContext.findRenderObject() as RenderBox?;
          if (box == null) return;
          final rect = box.localToGlobal(Offset.zero) & box.size;
          showSheetColumnMenu(
            context: context,
            controller: ctrl,
            column: col,
            anchor: rect,
          );
        }

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => ctrl.sortBy(
            col.key,
            add: HardwareKeyboard.instance.isShiftPressed,
          ),
          onSecondaryTap: openMenu,
          child: Container(
            width: width,
            height: widget.headerHeight,
            padding: const EdgeInsets.only(left: 8, right: 4),
            decoration: BoxDecoration(
              color: selected ? const Color(0xFF22365A) : _kHeaderBg,
              border: Border(
                right: const BorderSide(color: _kGridLine),
                bottom: BorderSide(
                  color: selected ? _kSelect : _kHeaderLine,
                  width: selected ? 2 : 1,
                ),
              ),
            ),
            child: Row(
              children: [
                if (ctrl.isPinned(col.key) && width >= 110)
                  const Padding(
                    padding: EdgeInsets.only(right: 3),
                    child: Icon(Icons.push_pin, size: 11, color: _kMuted),
                  ),
                Expanded(
                  child: Tooltip(
                    message:
                        '${col.label}\nClick: sort · Shift+click: add sort level · '
                        'Drag: move · Right-click: menu',
                    waitDuration: const Duration(milliseconds: 900),
                    child: Text(
                      col.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: sort != null || filtered ? _kText : _kHeaderText,
                        fontWeight: FontWeight.w600,
                        fontSize: 12.5,
                        letterSpacing: 0.2,
                      ),
                    ),
                  ),
                ),
                if (sort != null)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        sort.ascending
                            ? Icons.arrow_upward
                            : Icons.arrow_downward,
                        size: 13,
                        color: _kSelect,
                      ),
                      if (ctrl.sorts.length > 1)
                        Text(
                          '${sortIndex + 1}',
                          style: const TextStyle(fontSize: 9, color: _kSelect),
                        ),
                    ],
                  ),
                InkWell(
                  onTap: openMenu,
                  borderRadius: BorderRadius.circular(4),
                  child: Padding(
                    padding: const EdgeInsets.all(3),
                    child: Icon(
                      filtered ? Icons.filter_alt : Icons.arrow_drop_down,
                      size: filtered ? 15 : 18,
                      color: filtered ? _kSelect : _kMuted,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );

    // Drag the header to reorder; drop onto another header to place before it.
    label = Draggable<String>(
      data: col.key,
      axis: Axis.horizontal,
      feedback: Material(
        color: Colors.transparent,
        child: Container(
          width: width,
          height: widget.headerHeight,
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: _kSelect.withValues(alpha: 0.85),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(
            col.label,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w600,
              fontSize: 12.5,
            ),
          ),
        ),
      ),
      childWhenDragging: Opacity(opacity: 0.35, child: label),
      child: label,
    );

    return DragTarget<String>(
      onWillAcceptWithDetails: (d) => d.data != col.key,
      onAcceptWithDetails: (d) => ctrl.moveColumn(d.data, col.key),
      builder: (context, candidates, _) => Stack(
        children: [
          label,
          if (candidates.isNotEmpty)
            const Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              child: SizedBox(width: 3, child: ColoredBox(color: _kSelect)),
            ),
          // Resize handle (drag) / autosize (double-click).
          Positioned(
            right: 0,
            top: 0,
            bottom: 0,
            width: 7,
            child: MouseRegion(
              cursor: SystemMouseCursors.resizeColumn,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onHorizontalDragUpdate: (d) =>
                    ctrl.setWidth(col.key, ctrl.widthOf(col) + d.delta.dx),
                onDoubleTap: () => _autosize(col),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ─── Rows & cells ──────────────────────────────────────────────────────
  /// One body line: a group header or a data row.
  Widget _lineWidget(int line, {required bool pinned}) {
    final lines = ctrl.displayItems;
    if (line >= lines.length) return const SizedBox.shrink();
    final item = lines[line];
    if (item.isHeader) return _groupHeader(item.groupKey!, pinned: pinned);
    return _rowWidget(item.row, pinned: pinned);
  }

  Widget _groupHeader(String key, {required bool pinned}) {
    final collapsed = ctrl.isCollapsed(key);
    final label = ctrl.labelOfGroup(key);
    // The label goes in the frozen pane when it is wide enough; otherwise
    // in the scrolling pane.
    final labelHere = pinned == (_geom.pinnedPaneWidth >= 180);
    return Container(
      height: widget.rowHeight,
      decoration: const BoxDecoration(
        color: _kGroupBg,
        border: Border(
          top: BorderSide(color: _kGroupLine, width: 1.5),
          bottom: BorderSide(color: _kHeaderLine),
        ),
      ),
      child: !labelHere
          ? null
          : Row(
              children: [
                const SizedBox(
                  width: 3,
                  height: double.infinity,
                  child: ColoredBox(color: _kSelect),
                ),
                const SizedBox(width: 6),
                Icon(
                  collapsed ? Icons.chevron_right : Icons.expand_more,
                  size: 18,
                  color: _kHeaderText,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Tooltip(
                    message:
                        '${label.title}${label.subtitle == null ? '' : '\n${label.subtitle}'}'
                        '\nClick: ${collapsed ? 'expand' : 'collapse'} · Right-click: menu',
                    waitDuration: const Duration(milliseconds: 700),
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: label.title,
                            style: const TextStyle(
                              color: _kText,
                              fontWeight: FontWeight.w700,
                              fontSize: 12.5,
                            ),
                          ),
                          if (label.subtitle != null)
                            TextSpan(
                              text: '   ${label.subtitle}',
                              style: const TextStyle(
                                color: _kMuted,
                                fontSize: 11.5,
                              ),
                            ),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _rowWidget(int r, {required bool pinned}) {
    final row = ctrl.rowAt(r);
    if (row == null) return const SizedBox.shrink();
    final g = _geom;
    final bg = row.isDraft
        ? _kDraftBg
        : (ctrl.isRemoteFlash(row.id)
              ? const Color(0xFF1E2F4A)
              : (r.isOdd ? _kRowAltBg : _kRowBg));
    final from = pinned ? 0 : g.pinnedCount;
    final to = pinned ? g.pinnedCount : g.cols.length;
    final cells = Row(
      children: [
        if (pinned && widget.showCheckboxes) _checkboxCell(r, row),
        for (var c = from; c < to; c++) _cell(r, c, row),
      ],
    );
    // Only the tint rebuilds when the hovered row changes, not the cells.
    return ValueListenableBuilder<int?>(
      valueListenable: _hoverRow,
      child: cells,
      builder: (_, hover, child) => ColoredBox(
        color: hover == r && !row.isDraft ? _kRowHover : bg,
        child: child,
      ),
    );
  }

  Widget _checkboxCell(int r, SheetRow row) {
    final checked = ctrl.isChecked(row.id);
    return Container(
      width: _kCheckboxWidth,
      height: widget.rowHeight,
      decoration: BoxDecoration(
        color: checked ? _kSelect.withValues(alpha: 0.16) : null,
        border: const Border(
          right: BorderSide(color: _kGridLine),
          bottom: BorderSide(color: _kGridLine),
        ),
      ),
      child: row.isDraft
          ? const Tooltip(
              message: 'New row (not saved yet)',
              child: Icon(Icons.fiber_new, size: 16, color: _kDirty),
            )
          : Icon(
              checked ? Icons.check_box : Icons.check_box_outline_blank,
              size: 17,
              color: checked ? _kSelect : _kMuted,
            ),
    );
  }

  Widget _cell(int r, int c, SheetRow row) {
    final col = _geom.cols[c];
    final width = _geom.widths[c];
    final editing = ctrl.editing;
    if (editing != null && editing.row == r && editing.col == c) {
      return SizedBox(
        width: width,
        height: widget.rowHeight,
        child: _CellEditor(
          key: _editorKey,
          column: col,
          row: row,
          initialText:
              ctrl.editSeed ?? SheetValues.editText(col, row.values[col.key]),
          byTyping: ctrl.editByTyping,
          error: ctrl.editError,
          onCommit: _commitEditor,
          onCancel: _cancelEditor,
        ),
      );
    }
    final value = row.values[col.key];
    final sel = ctrl.selection;
    final inSel = sel?.contains(r, c) ?? false;
    final focus = ctrl.focusCell;
    final active = focus != null && focus.row == r && focus.col == c;
    final style = col.styler?.call(row, value);
    final cursors = ctrl.cursorsAt(row.id, col.key);
    final copy = ctrl.copyRange;
    final inCopy = copy?.contains(r, c) ?? false;
    return _SheetCell(
      copyEdges: !inCopy
          ? null
          : (
              top: r == copy!.top,
              bottom: r == copy.bottom,
              left: c == copy.left,
              right: c == copy.right,
            ),
      width: width,
      height: widget.rowHeight,
      text: SheetValues.display(col, value),
      align: col.textAlign,
      style: style,
      selected: inSel,
      active: active,
      edgeTop: inSel && r == sel!.top,
      edgeBottom: inSel && r == sel!.bottom,
      edgeLeft: inSel && c == sel!.left,
      edgeRight: inSel && c == sel!.right,
      fillPreview: (_fillRange?.contains(r, c) ?? false) && !inSel,
      showHandle:
          sel != null && r == sel.bottom && c == sel.right && !ctrl.readOnly,
      dirty: ctrl.isDirty?.call(row.id, col.key) ?? false,
      error: ctrl.cellError(row.id, col.key),
      findMatch: _findOpen && ctrl.isFindMatch(r, c),
      findCurrent: _findOpen && ctrl.currentMatch == CellRef(r, c),
      remote: cursors.isEmpty ? null : cursors.first,
      borders: widget.showCellBorders,
    );
  }

  // ─── Toolbar, find bar, status bar ─────────────────────────────────────
  Widget _toolbar(BuildContext context) {
    final checked = ctrl.checkedRowIds.length;
    final canBulk =
        !ctrl.readOnly &&
        ctrl.allColumns.any((c) => c.bulkEditable && c.editable);
    Widget icon(IconData i, String tip, VoidCallback? onTap, {Color? color}) =>
        IconButton(
          tooltip: tip,
          onPressed: onTap,
          icon: Icon(i, size: 19, color: onTap == null ? null : color),
          visualDensity: VisualDensity.compact,
        );
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: const Color(0xFF131C2F),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _kGridLine),
      ),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 2,
        runSpacing: 2,
        children: [
          ...widget.toolbarLeading,
          icon(Icons.undo, 'Undo (Ctrl+Z)', ctrl.canUndo ? ctrl.undo : null),
          icon(Icons.redo, 'Redo (Ctrl+Y)', ctrl.canRedo ? ctrl.redo : null),
          icon(Icons.search, 'Find (Ctrl+F)', () => _openFind(replace: false)),
          icon(
            Icons.find_replace,
            'Find & replace (Ctrl+H)',
            ctrl.readOnly ? null : () => _openFind(replace: true),
          ),
          icon(
            Icons.view_column_outlined,
            'Columns: show, hide, reorder, pin',
            () => showSheetColumnsDialog(context, ctrl),
          ),
          PopupMenuButton<int>(
            tooltip: 'Freeze columns',
            icon: Icon(
              Icons.vertical_split_outlined,
              size: 19,
              color: ctrl.pinnedCount > 0 ? _kSelect : null,
            ),
            onSelected: (n) {
              if (n == -1) {
                final f = ctrl.focusCell;
                if (f != null) ctrl.freezeFirst(f.col + 1);
              } else {
                ctrl.freezeFirst(n);
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(
                value: 0,
                child: Text('No frozen columns'),
              ),
              for (var n = 1; n <= math.min(4, ctrl.colCount); n++)
                PopupMenuItem(
                  value: n,
                  child: Text(
                    'Freeze first $n: ${ctrl.visibleColumns.take(n).map((c) => c.label).join(', ')}',
                  ),
                ),
              if (ctrl.focusCell != null)
                const PopupMenuItem(
                  value: -1,
                  child: Text('Freeze up to the selected column'),
                ),
            ],
          ),
          if (ctrl.pinnedCount > 0)
            Tooltip(
              message: 'Unpin every pinned column',
              child: TextButton.icon(
                onPressed: ctrl.unpinAll,
                icon: const Icon(Icons.push_pin_outlined, size: 17),
                label: Text('Unpin all (${ctrl.pinnedCount})'),
              ),
            ),
          if (ctrl.groupOf != null) ...[
            icon(
              ctrl.grouping ? Icons.workspaces : Icons.workspaces_outline,
              ctrl.grouping
                  ? 'Grouped by package — click for a flat list'
                  : 'Group rows by package',
              () => ctrl.grouping = !ctrl.grouping,
              color: ctrl.grouping ? _kSelect : null,
            ),
            if (ctrl.grouping) ...[
              icon(
                Icons.unfold_less,
                'Collapse all packages',
                () => ctrl.setAllGroupsCollapsed(true),
              ),
              icon(
                Icons.unfold_more,
                'Expand all packages',
                ctrl.collapsedGroups.isEmpty
                    ? null
                    : () => ctrl.setAllGroupsCollapsed(false),
              ),
            ],
          ],
          if (canBulk)
            TextButton.icon(
              onPressed: checked == 0 ? null : _openBulkEdit,
              icon: const Icon(Icons.edit_note, size: 18),
              label: Text(checked == 0 ? 'Bulk edit' : 'Bulk edit ($checked)'),
            ),
          if (checked > 0)
            TextButton(
              onPressed: ctrl.clearChecked,
              child: Text('Uncheck $checked'),
            ),
          if (ctrl.activeFilterCount > 0)
            TextButton.icon(
              onPressed: ctrl.clearFilters,
              icon: const Icon(
                Icons.filter_alt_off_outlined,
                size: 18,
                color: _kSelect,
              ),
              label: Text('Clear column filters (${ctrl.activeFilterCount})'),
            ),
          if (ctrl.sorts.isNotEmpty)
            TextButton.icon(
              onPressed: ctrl.clearSort,
              icon: const Icon(Icons.sort, size: 18),
              label: Text('Clear sort (${ctrl.sorts.length})'),
            ),
          if (ctrl.activeFilterCount > 0 || ctrl.sorts.isNotEmpty)
            icon(
              Icons.refresh,
              'Re-apply filters & sort to edited values',
              ctrl.reapplyView,
            ),
          ...widget.toolbarTrailing,
        ],
      ),
    );
  }

  Widget _findBar(BuildContext context) {
    final matches = ctrl.findMatches.length;
    final idx = ctrl.findIndex;
    final cols = ctrl.visibleColumns;
    InputDecoration deco(String hint) => InputDecoration(
      isDense: true,
      hintText: hint,
      border: const OutlineInputBorder(),
      contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
    );
    KeyEventResult escape(FocusNode _, KeyEvent e) {
      if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.escape) {
        _closeFind();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    void refresh() => ctrl.setFind(_findText.text, scopeKey: ctrl.findScopeKey);

    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: _kHeaderBg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Focus(
        onKeyEvent: escape,
        child: Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 220,
              child: TextField(
                controller: _findText,
                focusNode: _findFocus,
                decoration: deco('Find'),
                onChanged: (_) => refresh(),
                onSubmitted: (_) {
                  _findNext(backward: HardwareKeyboard.instance.isShiftPressed);
                  _findFocus.requestFocus();
                },
              ),
            ),
            DropdownButton<String?>(
              value: ctrl.findScopeKey,
              isDense: true,
              hint: const Text('All columns'),
              items: [
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text('All columns'),
                ),
                for (final c in cols)
                  DropdownMenuItem<String?>(value: c.key, child: Text(c.label)),
              ],
              onChanged: (k) => ctrl.setFind(_findText.text, scopeKey: k),
            ),
            FilterChip(
              label: const Text('Match case'),
              selected: ctrl.findMatchCase,
              onSelected: (v) => ctrl.setFind(
                _findText.text,
                scopeKey: ctrl.findScopeKey,
                matchCase: v,
              ),
            ),
            FilterChip(
              label: const Text('Whole cell'),
              selected: ctrl.findWholeCell,
              onSelected: (v) => ctrl.setFind(
                _findText.text,
                scopeKey: ctrl.findScopeKey,
                wholeCell: v,
              ),
            ),
            Text(
              _findText.text.isEmpty
                  ? ''
                  : (matches == 0
                        ? 'No matches'
                        : '${idx < 0 ? '–' : idx + 1} of $matches'),
              style: const TextStyle(color: _kMuted, fontSize: 12),
            ),
            IconButton(
              tooltip: 'Previous (Shift+Enter)',
              icon: const Icon(Icons.keyboard_arrow_up),
              onPressed: matches == 0 ? null : () => _findNext(backward: true),
            ),
            IconButton(
              tooltip: 'Next (Enter)',
              icon: const Icon(Icons.keyboard_arrow_down),
              onPressed: matches == 0 ? null : _findNext,
            ),
            if (_replaceMode) ...[
              SizedBox(
                width: 200,
                child: TextField(
                  controller: _replaceText,
                  decoration: deco('Replace with'),
                ),
              ),
              OutlinedButton(
                onPressed: matches == 0
                    ? null
                    : () async {
                        final r = await ctrl.replaceCurrent(_replaceText.text);
                        _showStatus(
                          r.describe('Replaced'),
                          error: r.invalid > 0,
                        );
                        _ensureVisible(ctrl.focusCell);
                      },
                child: const Text('Replace'),
              ),
              ElevatedButton(
                onPressed: matches == 0
                    ? null
                    : () async {
                        final r = await ctrl.replaceAll(_replaceText.text);
                        _showStatus(
                          r.describe('Replaced'),
                          error: r.invalid > 0,
                        );
                      },
                child: Text('Replace all ($matches)'),
              ),
            ] else
              TextButton(
                onPressed: () => setState(() => _replaceMode = true),
                child: const Text('Replace…'),
              ),
            IconButton(
              tooltip: 'Close (Esc)',
              icon: const Icon(Icons.close),
              onPressed: _closeFind,
            ),
          ],
        ),
      ),
    );
  }

  Widget _statusBar(BuildContext context) {
    final stats = ctrl.selectionStats;
    final total = ctrl.rows.where((r) => !r.isDraft).length;
    final drafts = ctrl.rows.length - total;
    final shown = ctrl.rowCount - drafts;
    final f = ctrl.focusCell;
    final focusRow = f == null ? null : ctrl.rowAt(f.row);
    final focusCol = f == null ? null : ctrl.columnAt(f.col);
    String? active;
    if (focusRow != null && focusCol != null) {
      final text = SheetValues.display(focusCol, focusRow.values[focusCol.key]);
      final note = focusCol.styler
          ?.call(focusRow, focusRow.values[focusCol.key])
          ?.tooltip;
      final error = ctrl.cellError(focusRow.id, focusCol.key);
      final lock = ctrl.lockedBy(focusRow.id, focusCol.key);
      active =
          '${focusCol.label}: ${text.isEmpty ? '(blank)' : text}'
          '${note != null ? ' · $note' : ''}'
          '${lock != null ? ' · $lock is editing' : ''}'
          '${error != null ? ' · not saved: $error' : ''}';
    }
    const muted = TextStyle(color: _kMuted, fontSize: 12);
    const strong = TextStyle(
      color: _kText,
      fontSize: 12,
      fontWeight: FontWeight.w600,
    );
    final presence = widget.presence;
    final others = <String, RemoteCursor>{
      for (final c in ctrl.remoteCursors) c.userId: c,
    };

    return Container(
      height: 32,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: const BoxDecoration(
        color: _kHeaderBg,
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(10)),
        // Rounded borders must be uniform in Flutter.
        border: Border.fromBorderSide(BorderSide(color: _kGridLine)),
      ),
      child: Row(
        children: [
          Text(
            shown == total ? '$total rows' : '$shown of $total rows',
            style: muted,
          ),
          if (drafts > 0)
            Text(
              '  ·  $drafts new (unsaved)',
              style: muted.copyWith(color: _kDirty),
            ),
          if (ctrl.checkedRowIds.isNotEmpty)
            Text('  ·  ${ctrl.checkedRowIds.length} checked', style: muted),
          const SizedBox(width: 14),
          Expanded(
            child: Text(
              _status ?? active ?? '',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: _status != null
                  ? TextStyle(
                      color: _statusError ? _kError : _kSelect,
                      fontSize: 12,
                    )
                  : muted,
            ),
          ),
          if (stats.cells > 1) ...[
            const Text('Count ', style: muted),
            Text('${stats.count}', style: strong),
            if (stats.numericCount > 0) ...[
              const Text('   Sum ', style: muted),
              Text(SheetValues.formatNumber(stats.sum), style: strong),
              const Text('   Average ', style: muted),
              Text(SheetValues.formatNumber(stats.average), style: strong),
            ],
            const SizedBox(width: 14),
          ],
          for (final u in others.values.take(6))
            Padding(
              padding: const EdgeInsets.only(left: 3),
              child: Tooltip(
                message: u.editing ? '${u.name} — editing' : u.name,
                child: CircleAvatar(
                  radius: 10,
                  backgroundColor: u.color,
                  child: Text(
                    u.initials,
                    style: const TextStyle(
                      fontSize: 8.5,
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
          if (others.length > 6) Text(' +${others.length - 6}', style: muted),
          ...widget.statusTrailing,
          if (presence != null)
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Tooltip(
                message: presence.connected
                    ? 'Live: others see your cursor; cells being edited are locked'
                    : 'Live presence offline — reconnecting',
                child: Icon(
                  Icons.circle,
                  size: 9,
                  color: presence.connected ? _kSelect : _kMuted,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Cell rendering
// ─────────────────────────────────────────────────────────────────────────

class _SheetCell extends StatelessWidget {
  const _SheetCell({
    required this.width,
    required this.height,
    required this.text,
    required this.align,
    required this.style,
    required this.selected,
    required this.active,
    required this.edgeTop,
    required this.edgeBottom,
    required this.edgeLeft,
    required this.edgeRight,
    required this.fillPreview,
    required this.showHandle,
    required this.dirty,
    required this.error,
    required this.findMatch,
    required this.findCurrent,
    required this.remote,
    required this.borders,
    this.copyEdges,
  });

  /// Which sides of this cell are on the copied range's dashed outline.
  final ({bool top, bool bottom, bool left, bool right})? copyEdges;

  final double width;
  final double height;
  final String text;
  final TextAlign align;
  final SheetCellStyle? style;
  final bool selected;
  final bool active;
  final bool edgeTop;
  final bool edgeBottom;
  final bool edgeLeft;
  final bool edgeRight;
  final bool fillPreview;
  final bool showHandle;
  final bool dirty;
  final String? error;
  final bool findMatch;
  final bool findCurrent;
  final RemoteCursor? remote;
  final bool borders;

  @override
  Widget build(BuildContext context) {
    final s = style;
    Color? bg = (s != null && !s.pill) ? s.background : null;
    if (findCurrent) {
      bg = const Color(0x99F59E0B);
    } else if (findMatch) {
      bg = const Color(0x40F59E0B);
    }
    final fg = (s != null && !s.pill ? s.foreground : null) ?? _kText;
    final alignment = switch (align) {
      TextAlign.right || TextAlign.end => Alignment.centerRight,
      TextAlign.center => Alignment.center,
      _ => Alignment.centerLeft,
    };

    Widget content;
    if (s != null && s.pill && text.isNotEmpty) {
      final pill = s.background ?? _kSelect;
      content = Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: pill.withValues(alpha: 0.22),
          border: Border.all(color: pill.withValues(alpha: 0.7)),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: s.foreground ?? Colors.white,
          ),
        ),
      );
    } else {
      content = Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: align,
        style: TextStyle(
          fontSize: 12.5,
          color: fg,
          fontWeight: (s?.bold ?? false) ? FontWeight.w700 : FontWeight.normal,
        ),
      );
    }

    const selSide = BorderSide(color: _kSelect, width: 1.5);
    final children = <Widget>[
      Positioned.fill(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 7),
          child: Align(alignment: alignment, child: content),
        ),
      ),
      if (selected && !active)
        const Positioned.fill(child: ColoredBox(color: Color(0x243EBA02))),
      if (edgeTop || edgeBottom || edgeLeft || edgeRight)
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border(
                top: edgeTop ? selSide : BorderSide.none,
                bottom: edgeBottom ? selSide : BorderSide.none,
                left: edgeLeft ? selSide : BorderSide.none,
                right: edgeRight ? selSide : BorderSide.none,
              ),
            ),
          ),
        ),
      if (active)
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border.all(color: _kSelect, width: 2),
            ),
          ),
        ),
      if (copyEdges != null &&
          (copyEdges!.top ||
              copyEdges!.bottom ||
              copyEdges!.left ||
              copyEdges!.right))
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(painter: _CopyOutlinePainter(copyEdges!)),
          ),
        ),
      if (fillPreview)
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: const Color(0x14FFFFFF),
              border: Border.all(color: Colors.white38),
            ),
          ),
        ),
      if (remote != null) ...[
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border.all(color: remote!.color, width: 2),
            ),
          ),
        ),
        Positioned(
          top: 0,
          right: 0,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 3),
            color: remote!.color,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (remote!.editing)
                  const Icon(Icons.lock, size: 8, color: Colors.white),
                Text(
                  remote!.name.split(' ').first,
                  style: const TextStyle(
                    fontSize: 8.5,
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                    height: 1.3,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
      if (dirty)
        const Positioned(
          top: 0,
          left: 0,
          child: _Corner(color: _kDirty, left: true),
        ),
      if (error != null)
        Positioned(
          top: 0,
          right: 0,
          child: Tooltip(
            message: error!,
            child: const _Corner(color: _kError, left: false),
          ),
        ),
      if (showHandle)
        Positioned(
          right: 0,
          bottom: 0,
          child: MouseRegion(
            cursor: SystemMouseCursors.precise,
            child: Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: _kSelect,
                border: Border.all(color: Colors.white, width: 1),
              ),
            ),
          ),
        ),
    ];

    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: bg,
        border: borders
            ? const Border(
                right: BorderSide(color: _kGridLine),
                bottom: BorderSide(color: _kGridLine),
              )
            : null,
      ),
      child: Stack(children: children),
    );
  }
}

/// Excel's dashed "copied" outline, drawn on the outer sides of the range.
class _CopyOutlinePainter extends CustomPainter {
  _CopyOutlinePainter(this.edges);
  final ({bool top, bool bottom, bool left, bool right}) edges;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = _kSelect
      ..strokeWidth = 2;
    void dashed(Offset a, Offset b) {
      const dash = 5.0, gap = 3.0;
      final length = (b - a).distance;
      final dir = (b - a) / length;
      for (var d = 0.0; d < length; d += dash + gap) {
        canvas.drawLine(a + dir * d, a + dir * math.min(d + dash, length), paint);
      }
    }

    final w = size.width, h = size.height;
    if (edges.top) dashed(const Offset(0, 1), Offset(w, 1));
    if (edges.bottom) dashed(Offset(0, h - 1), Offset(w, h - 1));
    if (edges.left) dashed(const Offset(1, 0), Offset(1, h));
    if (edges.right) dashed(Offset(w - 1, 0), Offset(w - 1, h));
  }

  @override
  bool shouldRepaint(_CopyOutlinePainter old) => old.edges != edges;
}

class _Corner extends StatelessWidget {
  const _Corner({required this.color, required this.left});
  final Color color;
  final bool left;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: const Size(7, 7), painter: _CornerPainter(color, left));
}

class _CornerPainter extends CustomPainter {
  _CornerPainter(this.color, this.left);
  final Color color;
  final bool left;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path();
    if (left) {
      path
        ..moveTo(0, 0)
        ..lineTo(size.width, 0)
        ..lineTo(0, size.height);
    } else {
      path
        ..moveTo(0, 0)
        ..lineTo(size.width, 0)
        ..lineTo(size.width, size.height);
    }
    canvas.drawPath(path..close(), Paint()..color = color);
  }

  @override
  bool shouldRepaint(_CornerPainter old) =>
      old.color != color || old.left != left;
}

class _MenuRow extends StatelessWidget {
  const _MenuRow(this.icon, this.label, this.shortcut, {this.danger = false});
  final IconData icon;
  final String label;
  final String shortcut;
  final bool danger;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(icon, size: 17, color: danger ? _kError : null),
      const SizedBox(width: 10),
      Expanded(
        child: Text(label, style: danger ? const TextStyle(color: _kError) : null),
      ),
      if (shortcut.isNotEmpty)
        Text(shortcut, style: const TextStyle(fontSize: 11, color: _kMuted)),
    ],
  );
}

// ─────────────────────────────────────────────────────────────────────────
// Inline editor (text / number / date / type-ahead dropdown)
// ─────────────────────────────────────────────────────────────────────────

class _CellEditor extends StatefulWidget {
  const _CellEditor({
    super.key,
    required this.column,
    required this.row,
    required this.initialText,
    required this.byTyping,
    required this.error,
    required this.onCommit,
    required this.onCancel,
  });

  final SheetColumn column;
  final SheetRow row;
  final String initialText;
  final bool byTyping;
  final String? error;
  final bool Function(String text, _Move move) onCommit;
  final VoidCallback onCancel;

  @override
  State<_CellEditor> createState() => _CellEditorState();
}

class _CellEditorState extends State<_CellEditor> {
  late final TextEditingController _text;
  final FocusNode _focus = FocusNode(debugLabel: 'SheetCellEditor');
  final OverlayPortalController _portal = OverlayPortalController();
  final LayerLink _link = LayerLink();
  final Object _tapGroup = Object();
  late final List<String> _options;
  int _highlight = -1;
  bool _typed = false;
  bool _done = false;
  bool _pickerOpen = false;

  bool get _hasOptions => _options.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _text = TextEditingController(text: widget.initialText);
    _text.selection = TextSelection.collapsed(
      offset: widget.initialText.length,
    );
    _typed = widget.byTyping;
    _options = widget.column.optionsFor(widget.row);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _focus.requestFocus();
      if (_hasOptions) {
        _portal.show();
        _syncHighlight();
      }
    });
  }

  @override
  void didUpdateWidget(_CellEditor old) {
    super.didUpdateWidget(old);
    // A rejected value: show why, and give the editor its focus back.
    if (widget.error != null && widget.error != old.error) {
      _done = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (!_portal.isShowing) _portal.show();
        _focus.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  List<String> get _filtered {
    final q = _text.text.trim().toLowerCase();
    if (!_typed || q.isEmpty) return _options;
    final starts = _options.where((o) => o.toLowerCase().startsWith(q));
    final contains = _options.where(
      (o) => !o.toLowerCase().startsWith(q) && o.toLowerCase().contains(q),
    );
    return [...starts, ...contains];
  }

  void _syncHighlight() {
    final list = _filtered;
    final exact = list.indexWhere(
      (o) => o.toLowerCase() == _text.text.trim().toLowerCase(),
    );
    setState(
      () => _highlight = exact >= 0
          ? exact
          : (_typed && list.isNotEmpty ? 0 : -1),
    );
  }

  bool _commit(String text, _Move move) {
    if (_done) return true;
    final ok = widget.onCommit(text, move);
    if (ok) _done = true;
    return ok;
  }

  String _chosenText() {
    final list = _filtered;
    if (_portal.isShowing && _highlight >= 0 && _highlight < list.length) {
      return list[_highlight];
    }
    return _text.text;
  }

  /// Called by the grid when the user clicks another cell.
  bool commitFromOutside() => _pickerOpen || _commit(_chosenText(), _Move.none);

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = e.logicalKey;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    final list = _filtered;
    // Ctrl+C with nothing highlighted copies the whole cell, not nothing.
    final mod =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    if (mod && key == LogicalKeyboardKey.keyC && _text.selection.isCollapsed) {
      SheetClipboard.write([
        [_text.text],
      ]).catchError((_) {});
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      _commit(_chosenText(), shift ? _Move.up : _Move.down);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.tab) {
      _commit(_chosenText(), shift ? _Move.left : _Move.right);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      _done = true;
      widget.onCancel();
      return KeyEventResult.handled;
    }
    final down = key == LogicalKeyboardKey.arrowDown;
    final up = key == LogicalKeyboardKey.arrowUp;
    if ((down || up) && HardwareKeyboard.instance.isAltPressed && _hasOptions) {
      _portal.show();
      setState(() {});
      return KeyEventResult.handled;
    }
    if ((down || up) && _portal.isShowing && list.isNotEmpty) {
      setState(() {
        _highlight =
            ((_highlight < 0 ? (down ? -1 : 0) : _highlight) +
                (down ? 1 : -1)) %
            list.length;
        if (_highlight < 0) _highlight += list.length;
      });
      return KeyEventResult.handled;
    }
    if (widget.byTyping) {
      // Typed straight into the cell: arrows commit and move (Excel).
      final move = switch (key) {
        LogicalKeyboardKey.arrowDown => _Move.down,
        LogicalKeyboardKey.arrowUp => _Move.up,
        LogicalKeyboardKey.arrowLeft => _Move.left,
        LogicalKeyboardKey.arrowRight => _Move.right,
        _ => null,
      };
      if (move != null) {
        _commit(_text.text, move);
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  Future<void> _pickDate() async {
    _pickerOpen = true;
    final picked = await showDatePicker(
      context: context,
      initialDate: SheetValues.pickerInitialDate(_text.text),
      firstDate: SheetValues.pickerFirstDate,
      lastDate: SheetValues.pickerLastDate,
    );
    _pickerOpen = false;
    if (!mounted) return;
    if (picked != null) {
      _commit(SheetValues.isoDate(picked), _Move.none);
    } else {
      _focus.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDate = widget.column.type == SheetColumnType.date;
    final error = widget.error;
    final field = TextField(
      controller: _text,
      focusNode: _focus,
      // Web and desktop select all text on focus, so the second keystroke
      // would replace the first (typing 450 saved 50). Null = platform default.
      selectAllOnFocus: widget.byTyping ? false : null,
      groupId: _tapGroup,
      onTapOutside: (_) {},
      onChanged: (_) {
        _typed = true;
        if (_hasOptions && !_portal.isShowing) _portal.show();
        _syncHighlight();
      },
      textAlign: widget.column.textAlign,
      style: const TextStyle(fontSize: 12.5, color: Colors.white),
      cursorColor: _kSelect,
      decoration: InputDecoration(
        isDense: true,
        filled: true,
        fillColor: const Color(0xFF0B1220),
        contentPadding: const EdgeInsets.symmetric(horizontal: 7, vertical: 8),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.zero,
          borderSide: BorderSide(
            color: error != null ? _kError : _kSelect,
            width: 2,
          ),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.zero,
          borderSide: BorderSide(
            color: error != null ? _kError : _kSelect,
            width: 2,
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.zero,
          borderSide: BorderSide(
            color: error != null ? _kError : _kSelect,
            width: 2,
          ),
        ),
        suffixIconConstraints: const BoxConstraints(
          maxHeight: 28,
          maxWidth: 28,
        ),
        suffixIcon: isDate
            ? InkWell(
                onTap: _pickDate,
                child: const Padding(
                  padding: EdgeInsets.only(right: 8),
                  child: Icon(
                    Icons.calendar_today_outlined,
                    size: 14,
                    color: _kMuted,
                  ),
                ),
              )
            : (_hasOptions
                  ? InkWell(
                      onTap: () => setState(
                        () =>
                            _portal.isShowing ? _portal.hide() : _portal.show(),
                      ),
                      child: const Icon(
                        Icons.arrow_drop_down,
                        size: 18,
                        color: _kMuted,
                      ),
                    )
                  : null),
      ),
    );

    return TapRegion(
      groupId: _tapGroup,
      onTapOutside: (_) {
        if (!_pickerOpen) _commit(_chosenText(), _Move.none);
      },
      child: CompositedTransformTarget(
        link: _link,
        child: OverlayPortal(
          controller: _portal,
          overlayChildBuilder: (context) => _popup(context, error),
          child: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: _onKey,
            child: field,
          ),
        ),
      ),
    );
  }

  Widget _popup(BuildContext context, String? error) {
    final list = _filtered;
    return Positioned(
      left: 0,
      top: 0,
      child: CompositedTransformFollower(
        link: _link,
        targetAnchor: Alignment.bottomLeft,
        child: TapRegion(
          groupId: _tapGroup,
          child: Material(
            elevation: 10,
            color: const Color(0xFF111827),
            borderRadius: BorderRadius.circular(4),
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minWidth: 180,
                maxWidth: 320,
                maxHeight: 260,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (error != null)
                    Container(
                      color: _kError,
                      padding: const EdgeInsets.all(6),
                      child: Text(
                        error,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  if (_hasOptions)
                    Flexible(
                      child: list.isEmpty
                          ? const Padding(
                              padding: EdgeInsets.all(8),
                              child: Text(
                                'No match — Enter keeps what you typed',
                                style: TextStyle(color: _kMuted, fontSize: 12),
                              ),
                            )
                          : ListView.builder(
                              shrinkWrap: true,
                              padding: EdgeInsets.zero,
                              itemCount: list.length,
                              itemExtent: 30,
                              itemBuilder: (_, i) => InkWell(
                                onTap: () => _commit(list[i], _Move.none),
                                child: Container(
                                  color: i == _highlight
                                      ? _kSelect.withValues(alpha: 0.3)
                                      : null,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                  ),
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    list[i],
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 12.5,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
