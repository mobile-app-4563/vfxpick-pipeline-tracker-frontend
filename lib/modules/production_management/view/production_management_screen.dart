import 'dart:async';
import 'dart:convert';

import 'package:excel/excel.dart' hide Border;
import 'package:file_picker/file_picker.dart';
import 'package:file_saver/file_saver.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

import '../../../core/constants/api_constants.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/providers/access_provider.dart';
import '../../../core/services/api_controller.dart';
import '../../../core/services/production_service.dart';
import '../../../core/services/team_service.dart';
import '../../../core/utils/excel_date_utils.dart';
import '../../../core/utils/excel_export_utils.dart';
import '../../../core/utils/grid_filter_utils.dart';
import '../../../core/utils/size_config.dart';
import '../../../shared/widgets/custom_dropdown.dart';
import '../../../shared/widgets/custom_text_field.dart';
import '../../../shared/widgets/dynamic_data_table.dart';
import '../../../shared/widgets/empty_state_widget.dart';
import '../../../shared/widgets/glass_container.dart';
import '../../../shared/widgets/grid_editable_cell.dart';
import '../../../shared/widgets/loading_widget.dart';
import '../../auth/controller/auth_controller.dart';
import '../utils/grid_column_sizing.dart';
import '../utils/grid_department_mapper.dart';

/// Status values accepted by the backend `shots.status` ENUM (also used for
/// the grid's Status column, the create dialog and import normalization).
const List<String> _gridStatusOptions = [
  'Hold',
  'Approved',
  'Awaiting Approval',
  'Approved Internal',
  'Bidding',
  'Bids Received',
  'WIP',
  'Delivered',
  'Awaiting Reference',
  'Awaiting Plates',
  'Completed',
  'RTU',
  'Rough Cost Shared',
];

/// Fixed filter options for the grid's Status column (blank rows are matched
/// by the 'Blank' chip). 'Approved'/'Approved Internal' are kept alongside the
/// production statuses so legacy rows stay filterable.
const List<String> _statusFilterOptions = [
  'Blank',
  'Awaiting Approval',
  'Bidding',
  'Bids Received',
  'WIP',
  'Delivered',
  'Hold',
  'Awaiting Reference',
  'Awaiting Plates',
  'Completed',
  'RTU',
  'Rough Cost Shared',
  'Approved',
  'Approved Internal',
];

/// Column labels shown in the Paste CSV dialog (positional order). Index N of
/// a pasted row maps to the N-th column — keep in sync with
/// `_gridFieldColumnIndex` (the template column fallback order).
const List<String> _gridPositionalLabels = [
  'S No',
  'Co ordinator',
  'Month',
  'Shots Received Date',
  'Client for Ref',
  'Client',
  'Show',
  'WIP ETA',
  'ETA',
  'Shot ID',
  'Frames',
  'Tasks',
  'Review Notes',
  'Status',
  'Delivered on',
  'Work station',
  'Shot man-days',
  'Approved Client MD',
  'FL ETA',
  'FL Man-days',
];

/// Filter options for the grid's Tasks column — built dynamically from
/// the pipeline departments (incl. any departments added at runtime).
List<String> _tasksFilterOptions() => [...AppConstants.pipelineDepartments];

/// Fixed filter options for the grid's Work station column.
const List<String> _workStationFilterOptions = [
  'Inhouse',
  'FL',
  'Inhouse / FL',
  'Blank',
  'YTP',
];

/// Fixed filter options for the grid's Review Notes column.
const List<String> _reviewNotesFilterOptions = [
  'Client Feedback',
  'Additional',
  'Extended Frames',
  'No Reference',
  'No Scope',
  'Query Raised',
  'Graded Plate',
  'Updated Plates',
  'WIP Version Shared',
  'Test Shot',
  'Priority',
  '1st Priority',
  '2nd Priority',
  '3rd Priority',
  '4th Priority',
  '5th Priority',
  'Blank',
  'QT Plates',
  'EXR Plates',
  'Awaiting Approval',
];

/// The "All" placeholder used by the single-select Department filter in the
/// filter dialog (mirrors the Projects module's Data Source section).
const String _allDepartmentOption = 'All';

/// Grid columns in on-screen order that take part in Excel-style keyboard
/// selection (arrow keys / Shift+arrow / Ctrl+C / Ctrl+V). The checkbox and
/// Actions columns are deliberately left out.
const List<String> _selectableColumnKeys = [
  'sNo',
  'coordinator',
  'month',
  'shotsReceivedDate',
  'clientForRef',
  'client',
  'show',
  'wipEta',
  'eta',
  'shotCode',
  'frames',
  'tasks',
  'reviewNotes',
  'status',
  'deliveredOn',
  'workStation',
  'shotMandays',
  'approvedClientMd',
  'flEta',
  'flMandays',
];

/// Columns a paste may write to — the same set the backend's `/grid/sync`
/// accepts (`GRID_FIELDS`). S No, Client, Show and Shot ID are read-only.
const Set<String> _pasteableColumnKeys = {
  'coordinator',
  'month',
  'shotsReceivedDate',
  'clientForRef',
  'wipEta',
  'eta',
  'frames',
  'tasks',
  'reviewNotes',
  'status',
  'deliveredOn',
  'workStation',
  'shotMandays',
  'approvedClientMd',
  'flEta',
  'flMandays',
};

const Set<String> _dateColumnKeys = {
  'shotsReceivedDate',
  'wipEta',
  'eta',
  'deliveredOn',
  'flEta',
};

const Set<String> _numericColumnKeys = {
  'frames',
  'shotMandays',
  'approvedClientMd',
  'flMandays',
};

/// A grid cell address: [row] is the on-screen row index (after any header
/// sort), [col] an index into [_selectableColumnKeys].
typedef _CellPos = ({int row, int col});

/// Production Management screen.
///
/// Shows the full 20-column grid matching the "excel Jan - dec format"
/// template. Coordinator cells open on a single click and save immediately;
/// other edits are staged for Sync. Export Excel downloads the template format
/// (title + meta + header + data rows).
class ProductionManagementScreen extends StatefulWidget {
  const ProductionManagementScreen({super.key});

  @override
  State<ProductionManagementScreen> createState() =>
      _ProductionManagementScreenState();
}

class _ProductionManagementScreenState
    extends State<ProductionManagementScreen> {
  final ProductionService _productionService = ProductionService();

  // ─── Grid data & infinite scroll ──────────────────────────────────────────
  // [_rows] holds only the rows fetched so far, already filtered by the
  // backend. The first [_pageSize] rows load up front; scrolling near the
  // bottom fetches the next [_pageSize] (see [_loadMore]).
  List<Map<String, dynamic>> _rows = [];
  bool _isLoading = true;
  String? _loadError;
  bool _isSyncing = false;
  bool _isExporting = false;

  static const int _pageSize = AppConstants.gridScrollPageSize;

  // Rows matching the active filters on the server (not just those loaded).
  int _totalRows = 0;
  bool _hasMore = false;
  bool _isLoadingMore = false;
  String? _loadMoreError;
  // Bumped on every fresh load so a slow response for an older filter set
  // can never overwrite (or append to) the rows of a newer one.
  int _loadGeneration = 0;
  // Filter edits can arrive in bursts (the mobile filter sheet reports every
  // column one by one); they're coalesced into a single backend request.
  Timer? _filterDebounce;
  // How close (px) to the bottom the page must scroll before fetching more.
  static const double _loadMoreThreshold = 300;
  final ScrollController _scrollController = ScrollController();

  // ─── Excel-style cell selection ───────────────────────────────────────────
  // [_selectionAnchor] is where the selection started (click / first arrow);
  // [_selectionFocus] is the active cell that arrows move. Shift+arrow moves
  // only the focus, so the selection is the rectangle between the two.
  final FocusNode _gridFocusNode = FocusNode(debugLabel: 'productionGrid');
  _CellPos? _selectionAnchor;
  _CellPos? _selectionFocus;
  // On-screen row index -> row, recorded as cells build. The table can sort
  // by header locally, so on-screen order is not necessarily [_rows] order.
  final Map<int, Map<String, dynamic>> _rowsByDisplayIndex = {};

  // ─── Row / bulk delete state ──────────────────────────────────────────────
  bool _isDeleting = false;
  final TeamService _teamService = TeamService();
  List<String> _coordinatorNames = const [];
  // Delete controls (row delete + bulk select) follow the per-department
  // delete switch from the Access Provider page: every user whose department
  // has delete enabled gets the controls.
  bool _deleteEnabled = true;
  // Keeps [_deleteEnabled] in sync when an Admin toggles the switch on
  // the Access Provider page while this screen is mounted.
  VoidCallback? _deleteEnabledListener;
  // Per-department import switch from the Access Provider page: when the
  // user's department is disabled, Import File / Paste CSV / Save Imported
  // Data and New Grid Row (create) are hidden for them.
  bool _importEnabled = true;
  // Keeps [_importEnabled] (and the create FAB that follows it) in sync when
  // an Admin toggles the import switch on the Access Provider page while this
  // screen is mounted.
  VoidCallback? _importEnabledListener;
  // grid_id (shotId) values checked for bulk delete.
  final Set<String> _selectedGridIds = {};

  // Show/hide the spreadsheet-style cell borders on the grid (toggled via the
  // "Cell Borders" checkbox in the toolbar). On by default to match the Excel
  // template look.
  bool _showCellBorders = true;

  // ─── Inline editing state ─────────────────────────────────────────────────
  // Key: "shotId|fieldKey". Tracks which cell is currently showing a TextField.
  String? _editingCellKey;
  // shotId -> {fieldKey: newValue} — cells edited but not yet synced.
  final Map<String, Map<String, dynamic>> _pendingEdits = {};
  final Set<String> _savingCellEdits = {};

  // ─── Filter state (mirrors the Projects screen flow) ─────────────────────
  // Freeform text filters (substring, case-insensitive).
  String _shotIdFilter = '';
  String _clientForRefFilter = '';
  String _clientFilter = '';
  String _showFilter = '';
  Set<String> _reviewNotesChips = {};
  String _reviewNotesFilter = '';
  String _framesFilter = '';
  String _shotsReceivedDateFilter = '';
  String _wipEtaFilter = '';
  String _etaFilter = '';
  String _deliveredOnFilter = '';
  String _flEtaFilter = '';
  String _shotMandaysFilter = '';
  String _approvedClientMdFilter = '';
  String _flMandaysFilter = '';

  // Chip-based filters (multi-select from unique values).
  Set<String> _statusChips = {};
  Set<String> _tasksChips = {};
  Set<String> _coordinatorChips = {};
  Set<String> _workStationChips = {};
  Set<String> _monthChips = {};

  // Single-select department filter (mirrors the Projects filter dialog's
  // "Data Source" section). The grid stores the department in its `tasks`
  // column; "All" shows every row, a specific department narrows to it.
  String _departmentFilter = _allDepartmentOption;

  // ─── Import state (mirrors the Projects screen flow) ──────────────────────
  final TextEditingController _csvPasteController = TextEditingController();
  final List<String> _importFeedback = [];
  bool _isImporting = false;
  // In-tree parsing loader state (NO dialog/navigator — see
  // [_withParsingLoader]).
  bool _showParsingOverlay = false;
  ValueNotifier<String>? _parsingStatus;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _loadGrid(reset: true);
    _loadCoordinatorNames();
    // Delete options (row delete + bulk delete) follow the per-department
    // delete switch — every user whose department has it enabled gets them.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final user = context.read<AuthController>().currentUser;
      final access = context.read<AccessProvider>();
      setState(() {
        _deleteEnabled = access.deleteEnabledForDepartment(user?.department);
        _importEnabled = access.importEnabledForDepartment(user?.department);
      });
      // Keep the delete switch fresh if toggled on the Access page.
      _deleteEnabledListener = () {
        if (!mounted) return;
        final currentUser = context.read<AuthController>().currentUser;
        final enabled = context
            .read<AccessProvider>()
            .deleteEnabledForDepartment(currentUser?.department);
        if (enabled != _deleteEnabled) {
          setState(() => _deleteEnabled = enabled);
        }
      };
      access.addListener(_deleteEnabledListener!);
      // Import switch drives Paste CSV / Import File AND
      // the New Grid Row (create) FAB — mirror the delete listener so toggling
      // it live hides/shows the affordances.
      _importEnabledListener = () {
        if (!mounted) return;
        final currentUser = context.read<AuthController>().currentUser;
        final enabled = context
            .read<AccessProvider>()
            .importEnabledForDepartment(currentUser?.department);
        if (enabled != _importEnabled) {
          setState(() => _importEnabled = enabled);
        }
      };
      access.addListener(_importEnabledListener!);
    });
  }

  Future<void> _loadCoordinatorNames() async {
    try {
      final members = await _teamService.getAllMembers();
      final names =
          members
              .where(
                (member) => member.role.trim().toLowerCase() == 'coordinator',
              )
              .map((member) => member.name.trim())
              .where((name) => name.isNotEmpty)
              .toSet()
              .toList()
            ..sort();
      if (!mounted) return;
      setState(() => _coordinatorNames = names);
    } catch (e) {
      debugPrint('ProductionManagementScreen._loadCoordinatorNames error: $e');
    }
  }

  @override
  void dispose() {
    final listener = _deleteEnabledListener;
    if (listener != null) {
      context.read<AccessProvider>().removeListener(listener);
    }
    final importListener = _importEnabledListener;
    if (importListener != null) {
      context.read<AccessProvider>().removeListener(importListener);
    }
    _csvPasteController.dispose();
    _filterDebounce?.cancel();
    _scrollController
      ..removeListener(_onScroll)
      ..dispose();
    _gridFocusNode.dispose();
    super.dispose();
  }

  /// (Re)loads the grid from the backend with the active filters.
  ///
  /// [reset] (initial load / filter change) starts over with the first
  /// [_pageSize] rows. Otherwise — after Sync, import, delete or Refresh — the
  /// same number of rows the user had already scrolled through is fetched
  /// again, so the grid refreshes in place instead of jumping back to 15.
  Future<void> _loadGrid({bool reset = false}) async {
    if (!mounted) return;
    final generation = ++_loadGeneration;
    final limit = reset
        ? _pageSize
        : (_rows.length < _pageSize ? _pageSize : _rows.length);
    setState(() {
      // Keep the current rows on screen during an in-place refresh; only a
      // reset (or the very first load) shows the full-grid loader.
      _isLoading = reset || _rows.isEmpty;
      _loadError = null;
      _loadMoreError = null;
      _isLoadingMore = false;
    });
    final response = await _productionService.getProductionGrid(
      limit: limit,
      offset: 0,
      filters: _filterPayload(),
    );
    if (!mounted || generation != _loadGeneration) return;
    setState(() {
      _isLoading = false;
      if (response['success'] == true) {
        // Keep each persisted grid_id visible. Two physical rows can share
        // the same display fields, and collapsing them makes a delete appear
        // to do nothing when the surviving row is fetched again.
        _rows = List<Map<String, dynamic>>.from(response['rows'] ?? []);
        _totalRows = (response['total'] as num?)?.toInt() ?? _rows.length;
        _hasMore = response['hasMore'] == true;
        _rowsByDisplayIndex.clear();
        if (reset) _clearCellSelection();
      } else {
        _loadError = response['error'] ?? 'Failed to load production grid';
      }
    });
    if (reset && _scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
    _fillViewportIfNeeded();
  }

  /// Fetches the next [_pageSize] filtered rows and appends them.
  Future<void> _loadMore() async {
    if (_isLoading || _isLoadingMore || !_hasMore || _loadMoreError != null) {
      return;
    }
    final generation = _loadGeneration;
    setState(() => _isLoadingMore = true);
    final response = await _productionService.getProductionGrid(
      limit: _pageSize,
      offset: _rows.length,
      filters: _filterPayload(),
    );
    // A filter change or refresh started meanwhile — its rows win.
    if (!mounted || generation != _loadGeneration) return;
    setState(() {
      _isLoadingMore = false;
      if (response['success'] == true) {
        final page = List<Map<String, dynamic>>.from(response['rows'] ?? []);
        // Rows can shift between requests (another user imports or deletes),
        // so skip any grid_id that is already on screen.
        final loadedIds = _rows.map((r) => r['shotId']).toSet();
        _rows = [
          ..._rows,
          ...page.where((r) => !loadedIds.contains(r['shotId'])),
        ];
        _totalRows = (response['total'] as num?)?.toInt() ?? _totalRows;
        _hasMore = response['hasMore'] == true && page.isNotEmpty;
      } else {
        _loadMoreError = response['error'] ?? 'Failed to load more rows';
      }
    });
    _fillViewportIfNeeded();
  }

  /// Retries a failed [_loadMore] (footer "Retry" button).
  void _retryLoadMore() {
    setState(() => _loadMoreError = null);
    _loadMore();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (position.pixels >= position.maxScrollExtent - _loadMoreThreshold) {
      _loadMore();
    }
  }

  /// When the loaded rows don't fill the screen there is nothing to scroll,
  /// so [_onScroll] would never fire — keep fetching until the page can
  /// scroll or the backend runs out of rows.
  void _fillViewportIfNeeded() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_hasMore || !_scrollController.hasClients) return;
      if (_scrollController.position.maxScrollExtent <= _loadMoreThreshold) {
        _loadMore();
      }
    });
  }

  /// Filters as the backend expects them (see `production/grid_filters.py`).
  Map<String, dynamic> _filterPayload() {
    final text = <String, String>{
      'shotCode': _shotIdFilter,
      'clientForRef': _clientForRefFilter,
      'client': _clientFilter,
      'show': _showFilter,
      'reviewNotes': _reviewNotesFilter,
      'frames': _framesFilter,
      'shotsReceivedDate': _shotsReceivedDateFilter,
      'wipEta': _wipEtaFilter,
      'eta': _etaFilter,
      'deliveredOn': _deliveredOnFilter,
      'flEta': _flEtaFilter,
      'shotMandays': _shotMandaysFilter,
      'approvedClientMd': _approvedClientMdFilter,
      'flMandays': _flMandaysFilter,
    }..removeWhere((_, value) => value.trim().isEmpty);
    final chips = <String, List<String>>{
      'reviewNotes': _reviewNotesChips.toList(),
      'status': _statusChips.toList(),
      'tasks': _tasksChips.toList(),
      'coordinator': _coordinatorChips.toList(),
      'workStation': _workStationChips.toList(),
      'month': _monthChips.toList(),
    }..removeWhere((_, values) => values.isEmpty);
    return {
      if (_departmentFilter != _allDepartmentOption)
        'department': _departmentFilter,
      if (text.isNotEmpty) 'text': text,
      if (chips.isNotEmpty) 'chips': chips,
    };
  }

  /// Re-fetches from the first page once filter changes settle.
  void _onFiltersChanged() {
    _filterDebounce?.cancel();
    _filterDebounce = Timer(const Duration(milliseconds: 250), () {
      if (mounted) _loadGrid(reset: true);
    });
  }

  // ─── Helpers ──────────────────────────────────────────────────────────────
  bool get _hasPendingEdits => _pendingEdits.isNotEmpty;

  int get _pendingEditCount =>
      _pendingEdits.values.fold<int>(0, (sum, updates) => sum + updates.length);

  String _cellKey(String shotId, String fieldKey) => '$shotId|$fieldKey';

  dynamic _displayValue(Map<String, dynamic> row, String fieldKey) {
    final shotId = row['shotId'];
    final pending = _pendingEdits[shotId]?[fieldKey];
    if (pending != null) return pending;
    final value = row[fieldKey];
    if (value == null || value.toString().trim().isEmpty) return null;
    return value;
  }

  // ─── Content-driven column widths ─────────────────────────────────────────
  // Columns size themselves to their content instead of a hard-coded pixel
  // width, so a column grows when its data does — once Tasks started holding
  // "ROTO, PAINT" the old 100px no longer fitted it. Laying text out is far too
  // expensive to repeat for every column on every build, so measurements are
  // memoised per loaded data set.
  List<Map<String, dynamic>>? _widthsForRows;
  double? _widthsForTextScale;
  final Map<String, double> _columnWidthCache = <String, double>{};

  /// Width that fits [label] and this column's widest value, plus padding.
  ///
  /// [rows] is deliberately the unfiltered data set so columns keep a stable
  /// width while the user filters, rather than resizing on every keystroke.
  double _columnWidth(
    BuildContext context,
    String key,
    String label,
    List<Map<String, dynamic>> rows, {
    double minWidth = gridColumnMinWidth,
  }) {
    final textScale = MediaQuery.textScalerOf(context).scale(12);
    if (!identical(_widthsForRows, rows) || _widthsForTextScale != textScale) {
      _columnWidthCache.clear();
      _widthsForRows = rows;
      _widthsForTextScale = textScale;
    }
    return _columnWidthCache.putIfAbsent(
      key,
      () => gridColumnWidth(
        context,
        label: label,
        values: rows.map((row) => row[key]),
        style: TextStyle(fontSize: SizeConfig.fontSize(context, 12)),
        minWidth: minWidth,
      ),
    );
  }

  /// Floor for numeric columns, which hold short values and stay readable
  /// narrower than a text column.
  double _numericMinWidth(BuildContext context) =>
      SizeConfig.scaleWidth(context, 60);

  void _startEditing(String shotId, String fieldKey) {
    final key = _cellKey(shotId, fieldKey);
    if (_savingCellEdits.contains(key)) return;
    setState(() => _editingCellKey = key);
  }

  void _commitEdit(
    String shotId,
    String fieldKey,
    String newValue, {
    bool saveImmediately = false,
  }) {
    final key = _cellKey(shotId, fieldKey);
    if (_editingCellKey != key) return;
    final normalized = newValue.trim();
    final index = _rows.indexWhere((row) => row['shotId'] == shotId);
    final current = index == -1
        ? ''
        : (_displayValue(_rows[index], fieldKey) ?? '').toString().trim();
    setState(() {
      _editingCellKey = null;
      if (current != normalized) {
        _stageCellValue(shotId, fieldKey, normalized);
        if (saveImmediately) _savingCellEdits.add(key);
      }
    });
    // Hand keyboard control back to the grid so arrows / Ctrl+C keep working
    // straight after an edit.
    _gridFocusNode.requestFocus();
    if (saveImmediately && current != normalized) {
      unawaited(_saveCellEdit(shotId, fieldKey, normalized, key));
    }
  }

  Future<void> _saveCellEdit(
    String shotId,
    String fieldKey,
    String value,
    String cellKey,
  ) async {
    try {
      final response = await _productionService.syncProductionGrid([
        {
          'shotId': shotId,
          'updates': {fieldKey: value},
        },
      ]);
      if (!mounted) return;
      if (response['success'] == true) {
        setState(() {
          final pending = _pendingEdits[shotId];
          if (pending?[fieldKey] == value) {
            pending!.remove(fieldKey);
            if (pending.isEmpty) _pendingEdits.remove(shotId);
          }
        });
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Saved $fieldKey.')));
      } else {
        final errors = response['errors'];
        final message = errors is List && errors.isNotEmpty
            ? '${errors.length} row(s) had errors.'
            : (response['error'] ?? 'Save failed').toString();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to save $fieldKey: $message')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Failed to save $fieldKey: $e')));
      }
    } finally {
      if (mounted) {
        setState(() => _savingCellEdits.remove(cellKey));
      }
    }
  }

  /// Records [newValue] as a pending (unsynced) edit when it differs from the
  /// cell's current value, and mirrors it into the loaded row. Call inside
  /// `setState`. Shared by inline editing and Ctrl+V paste.
  void _stageCellValue(String shotId, String fieldKey, String newValue) {
    final index = _rows.indexWhere((r) => r['shotId'] == shotId);
    final current = index == -1 ? null : _displayValue(_rows[index], fieldKey);
    final normalized = newValue.trim();
    if ((current ?? '').toString() == normalized) return;
    _pendingEdits.putIfAbsent(shotId, () => {})[fieldKey] = normalized;
    // Reflect the new value in the local row so the grid shows it.
    if (index != -1) {
      _rows[index][fieldKey] = normalized;
    }
  }

  void _cancelEditing() {
    if (_editingCellKey != null) {
      setState(() => _editingCellKey = null);
    }
  }

  // ─── Filtering ────────────────────────────────────────────────────────────
  // Filters are applied by the backend (see [_filterPayload] and
  // `production/grid_filters.py`); any change re-fetches from the first page.

  int get _activeFilterCount {
    var count = 0;
    void inc(String s) {
      if (s.trim().isNotEmpty) count++;
    }

    inc(_shotIdFilter);
    inc(_clientForRefFilter);
    inc(_clientFilter);
    inc(_showFilter);
    count += _reviewNotesChips.length;
    inc(_reviewNotesFilter);
    inc(_framesFilter);
    inc(_shotsReceivedDateFilter);
    inc(_wipEtaFilter);
    inc(_etaFilter);
    inc(_deliveredOnFilter);
    inc(_flEtaFilter);
    inc(_shotMandaysFilter);
    inc(_approvedClientMdFilter);
    inc(_flMandaysFilter);
    if (_departmentFilter != _allDepartmentOption) count++;
    count +=
        _statusChips.length +
        _tasksChips.length +
        _coordinatorChips.length +
        _workStationChips.length +
        _monthChips.length;
    return count;
  }

  /// Column-header / mobile filter sheet entry point (single-select per
  /// column, same wiring as the Projects grid).
  void _applyColumnFilter(String fieldKey, dynamic value) {
    _onFiltersChanged();
    setState(() {
      final v = value is String ? value : value.toString();
      switch (fieldKey) {
        case 'shotCode':
          _shotIdFilter = v;
          break;
        case 'clientForRef':
          _clientForRefFilter = v;
          break;
        case 'client':
          _clientFilter = v;
          break;
        case 'show':
          _showFilter = v;
          break;
        case 'reviewNotes':
          _reviewNotesChips = v.isEmpty ? {} : {v};
          break;
        case 'frames':
          _framesFilter = v;
          break;
        case 'shotsReceivedDate':
          _shotsReceivedDateFilter = v;
          break;
        case 'wipEta':
          _wipEtaFilter = v;
          break;
        case 'eta':
          _etaFilter = v;
          break;
        case 'deliveredOn':
          _deliveredOnFilter = v;
          break;
        case 'flEta':
          _flEtaFilter = v;
          break;
        case 'shotMandays':
          _shotMandaysFilter = v;
          break;
        case 'approvedClientMd':
          _approvedClientMdFilter = v;
          break;
        case 'flMandays':
          _flMandaysFilter = v;
          break;
        case 'status':
          _statusChips = v.isEmpty ? {} : {v};
          break;
        case 'tasks':
          _tasksChips = v.isEmpty ? {} : {v};
          break;
        case 'coordinator':
          _coordinatorChips = v.isEmpty ? {} : {v};
          break;
        case 'workStation':
          _workStationChips = v.isEmpty ? {} : {v};
          break;
        case 'month':
          _monthChips = v.isEmpty ? {} : {v};
          break;
        default:
          break;
      }
    });
  }

  /// Opens the full filter dialog (chip sub-pages + freeform search).
  Future<void> _showFilterDialog(BuildContext context) async {
    final result = await showDialog<_ProductionFilterResult>(
      context: context,
      builder: (_) => _ProductionFilterDialog(
        // Only a slice of the grid is loaded, so the chip lists come from
        // the backend's distinct values instead of the loaded rows.
        optionsFuture: _productionService.getProductionGridFilterOptions(),
        initialDepartment: _departmentFilter,
        initialShotId: _shotIdFilter,
        initialClientForRef: _clientForRefFilter,
        initialClient: _clientFilter,
        initialShow: _showFilter,
        initialReviewNotesChips: _reviewNotesChips,
        initialReviewNotes: _reviewNotesFilter,
        initialFrames: _framesFilter,
        initialShotsReceivedDate: _shotsReceivedDateFilter,
        initialWipEta: _wipEtaFilter,
        initialEta: _etaFilter,
        initialDeliveredOn: _deliveredOnFilter,
        initialFlEta: _flEtaFilter,
        initialShotMandays: _shotMandaysFilter,
        initialApprovedClientMd: _approvedClientMdFilter,
        initialFlMandays: _flMandaysFilter,
        initialStatusChips: _statusChips,
        initialTasksChips: _tasksChips,
        initialCoordinatorChips: _coordinatorChips,
        initialWorkStationChips: _workStationChips,
        initialMonthChips: _monthChips,
      ),
    );
    if (result == null || !mounted) return;
    _onFiltersChanged();
    setState(() {
      _shotIdFilter = result.shotId;
      _clientForRefFilter = result.clientForRef;
      _clientFilter = result.client;
      _showFilter = result.show;
      _reviewNotesChips = result.reviewNotesChips;
      _reviewNotesFilter = result.reviewNotes;
      _framesFilter = result.frames;
      _shotsReceivedDateFilter = result.shotsReceivedDate;
      _wipEtaFilter = result.wipEta;
      _etaFilter = result.eta;
      _deliveredOnFilter = result.deliveredOn;
      _flEtaFilter = result.flEta;
      _shotMandaysFilter = result.shotMandays;
      _approvedClientMdFilter = result.approvedClientMd;
      _flMandaysFilter = result.flMandays;
      _departmentFilter = result.department;
      _statusChips = result.statusChips;
      _tasksChips = result.tasksChips;
      _coordinatorChips = result.coordinatorChips;
      _workStationChips = result.workStationChips;
      _monthChips = result.monthChips;
    });
  }

  // ─── Sync edited cells to the server ──────────────────────────────────────
  Future<void> _syncEdits() async {
    if (!_hasPendingEdits || _isSyncing || _savingCellEdits.isNotEmpty) return;

    setState(() => _isSyncing = true);
    try {
      final rows = _pendingEdits.entries
          .map((entry) => {'shotId': entry.key, 'updates': entry.value})
          .toList();

      final response = await _productionService.syncProductionGrid(rows);
      if (!mounted) return;

      if (response['success'] == true) {
        setState(() {
          _pendingEdits.clear();
          _editingCellKey = null;
        });
        // Refresh from server so values match exactly (dates, decimals, etc).
        await _loadGrid();
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Synced ${response['updated'] ?? rows.length} row(s) successfully.',
            ),
          ),
        );
      } else {
        final errors = response['errors'] as List? ?? [];
        final msg = errors.isNotEmpty
            ? 'Sync failed: ${errors.length} row(s) had errors.'
            : (response['error'] ?? 'Sync failed');
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(msg)));
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Sync failed: $e')));
    } finally {
      if (mounted) {
        setState(() => _isSyncing = false);
      }
    }
  }

  // ─── Excel export (mirrors the template format) ──────────────────────────
  Future<void> _exportAsExcel() async {
    const totalCols = 20;
    const lastCol = totalCols - 1;

    setState(() => _isExporting = true);
    try {
      // The grid only holds the rows scrolled so far; export the whole grid
      // (unfiltered, as before), fetched in one request.
      final response = await _productionService.getProductionGrid();
      if (!mounted) return;
      if (response['success'] != true) {
        throw Exception(response['error'] ?? 'Failed to load grid for export');
      }
      final exportRows = List<Map<String, dynamic>>.from(
        response['rows'] ?? const [],
      );
      // Unsynced edits are part of what the user sees — export them too.
      for (final row in exportRows) {
        final pending = _pendingEdits[row['shotId']];
        if (pending != null) row.addAll(pending);
      }
      if (exportRows.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No rows available to export.')),
        );
        return;
      }

      final excel = Excel.createExcel();
      final sheetName = excel.getDefaultSheet() ?? 'Production';
      final sheet = excel[sheetName];
      final titleStyle = ExcelExportUtils.titleCellStyle();
      final labelStyle = ExcelExportUtils.metaLabelStyle();
      final valueStyle = ExcelExportUtils.metaValueStyle();
      final headerStyle = ExcelExportUtils.tableHeaderStyle();
      final dataStyle = ExcelExportUtils.dataCellStyle();

      ExcelExportUtils.setColumnWidths(sheet, [
        8,
        16,
        10,
        18,
        16,
        14,
        18,
        14,
        14,
        22,
        10,
        14,
        24,
        14,
        16,
        14,
        14,
        14,
        14,
        14,
      ]);

      // ---- Title row ----
      final titleRow = sheet.maxRows;
      final titleCells = List<CellValue>.filled(totalCols, TextCellValue(''));
      titleCells[0] = TextCellValue('Production Management Grid');
      sheet.appendRow(titleCells);
      ExcelExportUtils.mergeRowAcross(
        sheet,
        rowIndex: titleRow,
        fromCol: 0,
        toCol: lastCol,
      );
      ExcelExportUtils.styleRow(
        sheet,
        rowIndex: titleRow,
        fromCol: 0,
        toCol: lastCol,
        style: titleStyle,
      );
      ExcelExportUtils.setRowHeight(sheet, titleRow, 34);

      // spacer
      sheet.appendRow(List<CellValue>.filled(totalCols, TextCellValue('')));

      // ---- Metadata label row ----
      final metaLabelRow = sheet.maxRows;
      final metaLabels = List<CellValue>.filled(totalCols, TextCellValue(''));
      metaLabels[0] = TextCellValue('TOTAL ROWS');
      metaLabels[1] = TextCellValue('LAST SYNCED');
      metaLabels[2] = TextCellValue('PENDING EDITS');
      sheet.appendRow(metaLabels);
      ExcelExportUtils.styleRow(
        sheet,
        rowIndex: metaLabelRow,
        fromCol: 0,
        toCol: lastCol,
        style: labelStyle,
      );
      ExcelExportUtils.setRowHeight(sheet, metaLabelRow, 26);

      // ---- Metadata value row ----
      final metaValueRow = sheet.maxRows;
      final metaValues = List<CellValue>.filled(totalCols, TextCellValue(''));
      metaValues[0] = IntCellValue(exportRows.length);
      metaValues[1] = TextCellValue(
        ExcelExportUtils.formatDate(DateTime.now()),
      );
      metaValues[2] = IntCellValue(_pendingEditCount);
      sheet.appendRow(metaValues);
      ExcelExportUtils.styleRow(
        sheet,
        rowIndex: metaValueRow,
        fromCol: 0,
        toCol: lastCol,
        style: valueStyle,
      );
      ExcelExportUtils.setRowHeight(sheet, metaValueRow, 26);

      // spacer
      sheet.appendRow(List<CellValue>.filled(totalCols, TextCellValue('')));

      // ---- Table header row (exact template headers) ----
      final headerRow = sheet.maxRows;
      sheet.appendRow([
        TextCellValue('S No'),
        TextCellValue('Co ordinator'),
        TextCellValue('Month'),
        TextCellValue('Shots Received Date'),
        TextCellValue('Client for Ref'),
        TextCellValue('Client'),
        TextCellValue('Show'),
        TextCellValue('WIP ETA'),
        TextCellValue('ETA'),
        TextCellValue('Shot ID'),
        TextCellValue('Frames'),
        TextCellValue('Tasks'),
        TextCellValue('Review Notes'),
        TextCellValue('Status'),
        TextCellValue('Delivered on'),
        TextCellValue('Work station'),
        TextCellValue('Shot man-days'),
        TextCellValue('Approved Client MD'),
        TextCellValue('FL ETA'),
        TextCellValue('FL Man-days'),
      ]);
      ExcelExportUtils.styleRow(
        sheet,
        rowIndex: headerRow,
        fromCol: 0,
        toCol: lastCol,
        style: headerStyle,
      );
      ExcelExportUtils.setRowHeight(sheet, headerRow, 26);

      // ---- Data rows ----
      for (var i = 0; i < exportRows.length; i++) {
        final row = exportRows[i];
        final dataRowIndex = sheet.maxRows;
        sheet.appendRow([
          IntCellValue(i + 1),
          TextCellValue(_cellText(row['coordinator'])),
          TextCellValue(_cellText(row['month'])),
          TextCellValue(
            formatDateLikeExcel(_cellText(row['shotsReceivedDate'])),
          ),
          TextCellValue(_cellText(row['clientForRef'])),
          TextCellValue(_cellText(row['client'])),
          TextCellValue(_cellText(row['show'])),
          TextCellValue(formatDateLikeExcel(_cellText(row['wipEta']))),
          TextCellValue(formatDateLikeExcel(_cellText(row['eta']))),
          TextCellValue(_cellText(row['shotCode'])),
          _numberCell(row['frames']),
          TextCellValue(_cellText(row['tasks'])),
          TextCellValue(_cellText(row['reviewNotes'])),
          TextCellValue(_cellText(row['status'])),
          TextCellValue(formatDateLikeExcel(_cellText(row['deliveredOn']))),
          TextCellValue(_cellText(row['workStation'])),
          _decimalCell(row['shotMandays']),
          _decimalCell(row['approvedClientMd']),
          TextCellValue(formatDateLikeExcel(_cellText(row['flEta']))),
          _decimalCell(row['flMandays']),
        ]);
        ExcelExportUtils.styleRow(
          sheet,
          rowIndex: dataRowIndex,
          fromCol: 0,
          toCol: lastCol,
          style: dataStyle,
        );
        ExcelExportUtils.setRowHeight(sheet, dataRowIndex, 26);
      }

      final bytes = excel.encode();
      if (bytes == null || bytes.isEmpty) {
        throw Exception('Unable to generate Excel file');
      }

      final fileName = ExcelExportUtils.buildExportFileName(
        prefix: 'production_management',
        department: 'grid',
        month: DateTime.now().month,
        year: DateTime.now().year,
      );
      await FileSaver.instance.saveFile(
        name: fileName.replaceAll('.xlsx', ''),
        bytes: Uint8List.fromList(bytes),
        fileExtension: 'xlsx',
        mimeType: MimeType.microsoftExcel,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Downloaded: $fileName')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Export failed: $e')));
    } finally {
      if (mounted) {
        setState(() => _isExporting = false);
      }
    }
  }

  String _cellText(dynamic value) {
    if (value == null) return '-';
    final text = value.toString().trim();
    return text.isEmpty ? '-' : text;
  }

  CellValue _numberCell(dynamic value) {
    final n = value is num ? value : num.tryParse(value?.toString() ?? '');
    return n != null ? IntCellValue(n.toInt()) : TextCellValue('-');
  }

  CellValue _decimalCell(dynamic value) {
    final n = value is num ? value : num.tryParse(value?.toString() ?? '');
    return n != null ? DoubleCellValue(n.toDouble()) : TextCellValue('-');
  }

  // ─── Import: pick & parse an Excel/CSV file (auto-saves) ─────────────────
  Future<void> _pickAndParseExcel() async {
    if (_isImporting) return;
    try {
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['xlsx', 'xls', 'xlsm', 'xlsb', 'ods', 'csv'],
        withData: true,
      );
      if (result == null || result.files.isEmpty || !mounted) return;

      final file = result.files.first;
      final bytes = file.bytes;
      if (bytes == null || bytes.isEmpty) return;

      setState(() => _isImporting = true);
      final status = ValueNotifier<String>('Parsing file…');
      final parsed = await _withParsingLoader(
        context: context,
        message: 'Parsing & importing…',
        status: status,
        task: () async {
          final parseResult = _gridParseResultFromMap(
            await compute(_parseGridFileInIsolate, <String, dynamic>{
              'bytes': bytes,
              'extension': (file.extension ?? 'xlsx').toLowerCase(),
            }),
          );
          final rows = parseResult.rows;
          if (rows.isNotEmpty) {
            status.value = 'Uploading ${rows.length} rows…';
          }
          status.value = 'Uploading ${rows.length} rows in background…';
          final summary = await compute(_saveParsedRowsInIsolate, {
            'rows': rows,
            'baseUrl': ApiConstants.baseUrl,
            'endpoint': ApiConstants.productionGridBulkUpsert,
            'token': ApiController.instance.getToken(),
          });
          // Carry the parse accounting through to the summary below so skipped
          // lines are always reported instead of silently disappearing.
          summary['parse'] = parseResult;
          return summary;
        },
      );
      status.dispose();
      if (!mounted) return;

      final total = parsed['total'] as int? ?? 0;
      final created = parsed['created'] as int? ?? 0;
      final updated = parsed['updated'] as int? ?? 0;
      final errors = (parsed['errors'] as List?) ?? const [];
      final notes = (parsed['notes'] as List?) ?? const [];
      final parseResult = parsed['parse'] as _GridParseResult?;

      setState(() {
        _isImporting = false;
        _importFeedback
          ..clear()
          ..addAll(notes.map((n) => n.toString()).where((n) => n.isNotEmpty));
        if (parseResult != null) {
          // Make the parse accounting visible in the feedback panel too, so a
          // skipped line can never pass unnoticed again.
          _importFeedback.add(
            'File lines read: ${parseResult.physicalLines} · '
            'rows imported: ${parseResult.rows.length} · '
            'rows skipped: ${parseResult.skippedLines}'
            '${_skippedLineSuffix(parseResult)}',
          );
        }
        for (final e in errors) {
          final err = e is Map
              ? e['error']?.toString() ?? e.toString()
              : e.toString();
          if (err.isNotEmpty) _importFeedback.add(err);
        }
      });

      final skippedSuffix = parseResult == null
          ? ''
          : _skippedLineSuffix(parseResult);
      final message = errors.isEmpty
          ? 'Saved $total rows to the server '
                '(created: $created, updated: $updated)$skippedSuffix'
          : 'Saved ${total - errors.length} of $total rows '
                '(created: $created, updated: $updated, '
                'errors: ${errors.length})$skippedSuffix';
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));

      // Refresh the grid so imported rows appear.
      await _loadGrid();
      if (!mounted) return;
      _showImportFeedback();
    } catch (e) {
      if (!mounted) return;
      setState(() => _isImporting = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Import failed: $e')));
    }
  }

  /// Renders the column template as labeled chips so the user can identify
  /// what each comma-separated position in a pasted row means.
  Widget _csvTemplateChips(BuildContext context, List<String> labels) {
    return SizedBox(
      height: SizeConfig.scaleHeight(context, 96),
      child: Scrollbar(
        thumbVisibility: true,
        child: SingleChildScrollView(
          child: Wrap(
            spacing: SizeConfig.scaleWidth(context, 6),
            runSpacing: SizeConfig.scaleHeight(context, 6),
            children: [
              for (var i = 0; i < labels.length; i++)
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: SizeConfig.scaleWidth(context, 8),
                    vertical: SizeConfig.scaleHeight(context, 4),
                  ),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.primary
                        .withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(
                      SizeConfig.scaleWidth(context, 6),
                    ),
                  ),
                  child: Text(
                    '${i + 1}. ${labels[i]}',
                    style: TextStyle(
                      fontSize: SizeConfig.fontSize(context, 11),
                      fontWeight: FontWeight.w600,
                      color: Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  // ─── Import: paste CSV text for review ───────────────────────────────────
  Future<void> _openPasteCsvDialog() async {
    if (_isImporting) return;
    _csvPasteController.clear();
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Paste CSV'),
        content: SizedBox(
          width: SizeConfig.screenWidth(dialogContext) * 0.9,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Paste data rows only — no header row needed. '
                'Columns must follow the order below:',
                style: Theme.of(dialogContext).textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              _csvTemplateChips(dialogContext, _gridPositionalLabels),
              const SizedBox(height: 10),
              TextField(
                controller: _csvPasteController,
                maxLines: 8,
                decoration: const InputDecoration(
                  hintText:
                      'e.g. Ravi Kumar,August 2026,2026-08-01,,Disney,Show X,,'
                      '2026-08-20,SH_0101,80,ROTO,...',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Import'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    setState(() => _isImporting = true);
    try {
      final messenger = ScaffoldMessenger.of(context);
      final status = ValueNotifier<String>('Parsing data…');
      final parseResult = _gridParseResultFromMap(
        await _withParsingLoader(
          context: context,
          message: 'Parsing data…',
          status: status,
          task: () => compute(_parseGridCsvTextInIsolate, {
            'csvText': _csvPasteController.text,
          }),
        ),
      );
      if (!mounted) return;
      final rows = parseResult.rows;
      Map<String, dynamic>? summary;
      if (rows.isNotEmpty) {
        status.value = 'Uploading ${rows.length} rows…';
        summary = await compute(_saveParsedRowsInIsolate, {
          'rows': rows,
          'baseUrl': ApiConstants.baseUrl,
          'endpoint': ApiConstants.productionGridBulkUpsert,
          'token': ApiController.instance.getToken(),
        });
      }
      status.dispose();
      final errors = ((summary?['errors'] as List?) ?? const [])
          .map((error) => error.toString())
          .toList(growable: false);
      setState(() {
        _isImporting = false;
        _importFeedback
          ..clear()
          ..add(
            'Lines pasted: ${parseResult.physicalLines} · '
            'rows parsed: ${rows.length} · '
            'rows skipped: ${parseResult.skippedLines}'
            '${_skippedLineSuffix(parseResult)}',
          );
        _importFeedback.addAll(errors);
      });
      if (rows.isNotEmpty) {
        await _loadGrid();
        if (!mounted) return;
      }
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            rows.isEmpty
                ? 'No rows could be parsed. Each line needs a Shot ID '
                      '(column 10) and a Tasks/Department value (column 12).'
                : 'Saved ${summary?['total'] ?? rows.length} row(s)'
                      '${_skippedLineSuffix(parseResult)}.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _isImporting = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('CSV parse failed: $e')));
    }
  }

  // ─── Import: feedback dialog (errors / notes from the last save) ─────────
  void _showImportFeedback() {
    if (_importFeedback.isEmpty || !mounted) return;
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Import feedback'),
        content: SizedBox(
          width: SizeConfig.screenWidth(dialogContext) * 0.9,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: SizeConfig.screenHeight(dialogContext) * 0.5,
            ),
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: _importFeedback.length,
              itemBuilder: (_, i) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Text('• ${_importFeedback[i]}'),
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  // ─── Manual creation ─────────────────────────────────────────────────────
  void _openCreateMenu() {
    // Create actions (New Grid Row) follow the department import switch —
    // same gate the backend applies to create_production_grid_row.
    if (!_importEnabled) return;
    if (_isSyncing || _isImporting) return;
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Create'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.add_box_outlined),
              title: const Text('New Grid Row'),
              subtitle: const Text('Manually add a shot to the grid'),
              onTap: () {
                Navigator.pop(dialogContext);
                _openNewRowDialog();
              },
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
  }

  Future<void> _openNewRowDialog() async {
    final created = await showDialog<bool>(
      context: context,
      builder: (_) => _NewGridRowDialog(service: _productionService),
    );
    if (created == true && mounted) {
      await _loadGrid();
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Grid row created.')));
    }
  }

  // ─── Row / bulk delete ────────────────────────────────────────────────────
  /// Label used in delete confirmations: the Shot ID when present, else the
  /// grid_id so the user always sees something meaningful.
  String _rowLabel(Map<String, dynamic> row) {
    final code = row['shotCode']?.toString().trim() ?? '';
    return code.isNotEmpty ? code : (row['shotId']?.toString() ?? 'this row');
  }

  Future<void> _confirmDeleteRow(Map<String, dynamic> row) async {
    final gridId = row['shotId']?.toString() ?? '';
    if (gridId.isEmpty || _isDeleting || !_deleteEnabled) return;
    final label = _rowLabel(row);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Row'),
        content: Text(
          'Are you sure you want to delete "$label"? '
          'This action cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isDeleting = true);
    try {
      final status = ValueNotifier<String>('Deleting row in background…');
      final response = await _withParsingLoader(
        context: context,
        message: 'Deleting row…',
        status: status,
        task: () => compute(_deleteGridRowInIsolate, {
          'baseUrl': ApiConstants.baseUrl,
          'endpoint': ApiConstants.productionGridRow(gridId),
          'token': ApiController.instance.getToken(),
        }),
      );
      status.dispose();
      if (!mounted) return;
      if (response['success'] == true) {
        // Drop pending edits for the removed row so a later Sync never
        // targets a deleted grid_id.
        _pendingEdits.remove(gridId);
        await _loadGrid();
        if (!mounted) return;
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Row "$label" deleted.')));
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Delete failed: ${response['error']}')),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Delete failed: $e')));
    } finally {
      if (mounted) setState(() => _isDeleting = false);
    }
  }

  Future<void> _confirmBulkDelete() async {
    final count = _selectedGridIds.length;
    if (count == 0 || _isDeleting || !_deleteEnabled) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Bulk Delete Rows'),
        content: Text(
          'Are you sure you want to delete $count selected row(s)? '
          'This action cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete All'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isDeleting = true);
    try {
      final gridIds = _selectedGridIds.toList();
      final status = ValueNotifier<String>(
        'Deleting $count rows in background…',
      );
      final response = await _withParsingLoader(
        context: context,
        message: 'Deleting rows…',
        status: status,
        task: () => compute(_bulkDeleteGridRowsInIsolate, {
          'baseUrl': ApiConstants.baseUrl,
          'endpoint': ApiConstants.productionGridBulkDelete,
          'token': ApiController.instance.getToken(),
          'gridIds': gridIds,
        }),
      );
      status.dispose();
      if (!mounted) return;
      if (response['success'] == true) {
        // Drop pending edits for every removed row (see [_confirmDeleteRow]).
        for (final id in gridIds) {
          _pendingEdits.remove(id);
        }
        await _loadGrid();
        if (!mounted) return;
        final deleted = response['deleted'] as int? ?? count;
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$deleted row(s) deleted.')));
        setState(() => _selectedGridIds.clear());
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Bulk delete failed: ${response['error']}')),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Bulk delete failed: $e')));
    } finally {
      if (mounted) setState(() => _isDeleting = false);
    }
  }

  // ─── Toolbar ──────────────────────────────────────────────────────────────
  /// True when every loaded row is selected — drives the Select All /
  /// Deselect All toggle label. Rows not yet scrolled into the grid are not
  /// included.
  bool get _allGridRowsSelected {
    final ids = _rows
        .map((r) => r['shotId']?.toString() ?? '')
        .where((id) => id.isNotEmpty)
        .toList();
    if (ids.isEmpty) return false;
    return ids.every(_selectedGridIds.contains);
  }

  /// Selects every loaded row; when they're all selected already it deselects
  /// them instead.
  void _toggleSelectAllGridRows() {
    setState(() {
      final allIds = _rows
          .map((r) => r['shotId']?.toString() ?? '')
          .where((id) => id.isNotEmpty)
          .toList();
      if (allIds.isEmpty) return;
      if (allIds.every(_selectedGridIds.contains)) {
        _selectedGridIds.removeAll(allIds);
      } else {
        _selectedGridIds.addAll(allIds);
      }
    });
  }

  Widget _toolbar(BuildContext context) {
    return Wrap(
      alignment: WrapAlignment.start,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: SizeConfig.scaleWidth(context, 12),
      runSpacing: SizeConfig.scaleHeight(context, 12),
      children: [
        OutlinedButton.icon(
          onPressed: _selectionRect == null && _selectedGridIds.isEmpty
              ? null
              : _copySelection,
          icon: const Icon(Icons.copy_outlined),
          label: const Text('Copy'),
        ),
        OutlinedButton.icon(
          onPressed: _selectionFocus == null ? null : _pasteFromClipboard,
          icon: const Icon(Icons.content_paste_outlined),
          label: const Text('Paste'),
        ),
        ElevatedButton.icon(
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.brandGreen,
            foregroundColor: Colors.white,
            fixedSize: SizeConfig.buttonFixedSize(context, 170, 40),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(
                SizeConfig.scaleWidth(context, 2),
              ),
            ),
          ),
          onPressed:
              (_isSyncing || _savingCellEdits.isNotEmpty || !_hasPendingEdits)
              ? null
              : _syncEdits,
          icon: _isSyncing
              ? SizeConfig.loadingIndicator(size: 14, stroke: 2)
              : const Icon(Icons.sync_outlined),
          label: Text(
            _pendingEditCount > 0 ? 'Sync ($_pendingEditCount)' : 'Sync',
          ),
        ),
        ElevatedButton.icon(
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.brandGreen,
            foregroundColor: Colors.white,
            fixedSize: SizeConfig.buttonFixedSize(context, 160, 40),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(
                SizeConfig.scaleWidth(context, 2),
              ),
            ),
          ),
          onPressed: _isExporting ? null : _exportAsExcel,
          icon: _isExporting
              ? SizeConfig.loadingIndicator(size: 14, stroke: 2)
              : const Icon(Icons.download_outlined),
          label: const Text('Export Excel'),
        ),
        // Import File / Paste CSV only exist while the department import
        // switch is ON — toggling it off in the Access Provider removes the
        // importing headers for this department entirely.
        if (_importEnabled) ...[
          // import-or-create enabled
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              fixedSize: SizeConfig.buttonFixedSize(context, 150, 40),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(
                  SizeConfig.scaleWidth(context, 2),
                ),
              ),
            ),
            onPressed: _isImporting ? null : _openPasteCsvDialog,
            icon: _isImporting
                ? SizeConfig.loadingIndicator(size: 14, stroke: 2)
                : const Icon(Icons.content_paste_outlined),
            label: const Text('Paste CSV'),
          ),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              fixedSize: SizeConfig.buttonFixedSize(context, 150, 40),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(
                  SizeConfig.scaleWidth(context, 2),
                ),
              ),
            ),
            onPressed: _isImporting ? null : _pickAndParseExcel,
            icon: _isImporting
                ? SizeConfig.loadingIndicator(size: 14, stroke: 2)
                : const Icon(Icons.upload_file_outlined),
            label: const Text('Import File'),
          ),
        ],
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            fixedSize: SizeConfig.buttonFixedSize(context, 150, 40),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(
                SizeConfig.scaleWidth(context, 2),
              ),
            ),
          ),
          onPressed: _isLoading ? null : _loadGrid,
          icon: const Icon(Icons.refresh_outlined),
          label: const Text('Refresh'),
        ),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            fixedSize: SizeConfig.buttonFixedSize(context, 100, 40),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(
                SizeConfig.scaleWidth(context, 2),
              ),
            ),
          ),
          onPressed: _isLoading || _isSyncing || _isExporting
              ? null
              : () => _showFilterDialog(context),
          icon: Icon(
            Icons.filter_alt_outlined,
            color: _activeFilterCount > 0 ? AppColors.brandGreen : null,
          ),
          label: Text(
            _activeFilterCount > 0
                ? 'Filters ($_activeFilterCount)'
                : 'Filters',
          ),
        ),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            fixedSize: Size(
              SizeConfig.scaleWidth(context, 150),
              MediaQuery.of(context).size.height * 40 / 768,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(
                SizeConfig.scaleWidth(context, 0),
              ),
            ),
            foregroundColor: _showCellBorders ? AppColors.brandGreen : null,
            side: BorderSide(
              color: _showCellBorders
                  ? AppColors.brandGreen
                  : Theme.of(context).colorScheme.outlineVariant,
            ),
          ),
          onPressed: () => setState(() => _showCellBorders = !_showCellBorders),
          icon: Icon(
            Icons.border_all,
            size: SizeConfig.iconSize(context, 18),
            color: _showCellBorders ? AppColors.brandGreen : null,
          ),
          label: Text(
            'Cell Borders',
            style: TextStyle(
              color: !_showCellBorders ? AppColors.brandGreen : Colors.white,
            ),
          ),
        ),
        if (_deleteEnabled && _rows.isNotEmpty) ...[
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              fixedSize: SizeConfig.buttonFixedSize(context, 150, 40),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(
                  SizeConfig.scaleWidth(context, 2),
                ),
              ),
            ),
            onPressed: _isDeleting ? null : _toggleSelectAllGridRows,
            icon: const Icon(Icons.select_all),
            label: Text(_allGridRowsSelected ? 'Deselect All' : 'Select All'),
          ),
          if (_selectedGridIds.isNotEmpty) ...[
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                backgroundColor: Colors.red.shade50,
                foregroundColor: Colors.red,
                fixedSize: SizeConfig.buttonFixedSize(context, 180, 40),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(
                    SizeConfig.scaleWidth(context, 2),
                  ),
                ),
              ),
              onPressed: (_isDeleting || _selectedGridIds.isEmpty)
                  ? null
                  : _confirmBulkDelete,
              icon: _isDeleting
                  ? SizeConfig.loadingIndicator(size: 14, stroke: 2)
                  : const Icon(Icons.delete_forever_outlined),
              label: Text('Bulk Delete (${_selectedGridIds.length})'),
            ),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                fixedSize: SizeConfig.buttonFixedSize(context, 120, 40),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(
                    SizeConfig.scaleWidth(context, 2),
                  ),
                ),
              ),
              onPressed: _isDeleting
                  ? null
                  : () {
                      setState(() => _selectedGridIds.clear());
                    },
              icon: const Icon(Icons.close),
              label: const Text('Clear'),
            ),
          ],
        ],
      ],
    );
  }

  // ─── Grid fields (all 20 template columns) ───────────────────────────────
  List<DynamicTableField> _buildFields(
    BuildContext context,
    List<Map<String, dynamic>> rows,
  ) {
    return [
      if (_deleteEnabled)
        DynamicTableField(
          key: 'select',
          label: '',
          width: SizeConfig.scaleWidth(context, 48),
          filterRequired: false,
          sortable: false,
          builder: (context, value, row, rowIndex) {
            final gridId = row['shotId']?.toString() ?? '';
            final isSelected = _selectedGridIds.contains(gridId);
            return Checkbox(
              value: isSelected,
              onChanged: (checked) {
                setState(() {
                  if (checked == true) {
                    _selectedGridIds.add(gridId);
                  } else {
                    _selectedGridIds.remove(gridId);
                  }
                });
              },
            );
          },
        ),
      DynamicTableField(
        key: 'sNo',
        label: 'S No',
        width: _columnWidth(
          context,
          'sNo',
          'S No',
          rows,
          minWidth: _numericMinWidth(context),
        ),
        numeric: true,
        filterRequired: false,
        builder: _readOnlyCellBuilder('sNo'),
      ),
      _editableField(
        context,
        'coordinator',
        'Co ordinator',
        rows,
        suggestions: _coordinatorNames,
        editOnTap: true,
        saveImmediately: true,
      ),
      _editableField(context, 'month', 'Month', rows),
      _editableField(
        context,
        'shotsReceivedDate',
        'Shots Received Date',
        rows,
        isDate: true,
      ),
      _editableField(context, 'clientForRef', 'Client for Ref', rows),
      _editableField(context, 'client', 'Client', rows),
      _editableField(context, 'show', 'Show', rows),
      _editableField(context, 'wipEta', 'WIP ETA', rows, isDate: true),
      _editableField(context, 'eta', 'ETA', rows, isDate: true),
      _editableField(context, 'shotCode', 'Shot ID', rows),
      _editableField(context, 'frames', 'Frames', rows, numeric: true),
      _editableField(context, 'tasks', 'Tasks', rows),
      _editableField(context, 'reviewNotes', 'Review Notes', rows),
      _editableField(
        context,
        'status',
        'Status',
        rows,
        options: _statusEditOptions(rows),
      ),
      _editableField(
        context,
        'deliveredOn',
        'Delivered on',
        rows,
        isDate: true,
      ),
      _editableField(context, 'workStation', 'Work station', rows),
      _editableField(
        context,
        'shotMandays',
        'Shot man-days',
        rows,
        numeric: true,
      ),
      _editableField(
        context,
        'approvedClientMd',
        'Approved Client MD',
        rows,
        numeric: true,
      ),
      _editableField(context, 'flEta', 'FL ETA', rows, isDate: true),
      _editableField(context, 'flMandays', 'FL Man-days', rows, numeric: true),
      if (_deleteEnabled)
        DynamicTableField(
          key: 'actions',
          label: 'Actions',
          width: SizeConfig.scaleWidth(context, 90),
          filterRequired: false,
          builder: (context, value, row, rowIndex) {
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: 'Delete row',
                  onPressed: _isDeleting ? null : () => _confirmDeleteRow(row),
                  icon: Icon(
                    Icons.delete_outline,
                    size: SizeConfig.iconSize(context, 18),
                    color: Colors.red,
                  ),
                ),
              ],
            );
          },
        ),
    ];
  }

  /// Dropdown options for the Status cell. The import keeps the sheet's own
  /// spelling, so the values present in the grid are offered alongside the
  /// built-in list — otherwise a row reading "Plates received" would show no
  /// selection when the editor opens.
  List<String> _statusEditOptions(List<Map<String, dynamic>> rows) {
    final options = [..._gridStatusOptions];
    final seen = options.map(gridNormalizeChipValue).toSet();
    for (final row in rows) {
      final value = (row['status'] ?? '').toString().trim();
      if (value.isEmpty) continue;
      if (seen.add(gridNormalizeChipValue(value))) options.add(value);
    }
    return options;
  }

  DynamicTableField _editableField(
    BuildContext context,
    String key,
    String label,
    List<Map<String, dynamic>> rows, {
    bool numeric = false,
    bool isDate = false,
    List<String>? options,
    List<String>? suggestions,
    bool editOnTap = false,
    bool saveImmediately = false,
  }) {
    return DynamicTableField(
      key: key,
      label: label,
      width: _columnWidth(
        context,
        key,
        label,
        rows,
        minWidth: numeric ? _numericMinWidth(context) : gridColumnMinWidth,
      ),
      numeric: numeric,
      builder: (context, value, row, rowIndex) {
        final shotId = row['shotId']?.toString() ?? '';
        final display = _displayValue(row, key);
        return _selectableCell(
          row: row,
          rowIndex: rowIndex,
          fieldKey: key,
          child: GridEditableCell(
            fieldKey: key,
            shotId: shotId,
            displayValue: display,
            isEditing: _editingCellKey == _cellKey(shotId, key),
            isDirty: _pendingEdits[shotId]?[key] != null,
            numeric: numeric,
            isDate: isDate,
            maxLines: 2,
            options: options,
            suggestions: suggestions,
            editOnTap: editOnTap,
            onStartEdit: () => _startEditing(shotId, key),
            onCommit: (newValue) => _commitEdit(
              shotId,
              key,
              newValue,
              saveImmediately: saveImmediately,
            ),
            onCancel: _cancelEditing,
          ),
        );
      },
      onCellDoubleTap: (row, _) {
        final shotId = row['shotId']?.toString() ?? '';
        if (shotId.isNotEmpty) _startEditing(shotId, key);
      },
    );
  }

  /// Builder for the read-only columns (S No, Client, Show, Shot ID): plain
  /// text, as the table renders by default, plus cell selection.
  DynamicFieldBuilder _readOnlyCellBuilder(String key) {
    return (context, value, row, rowIndex) {
      final isEmpty = value == null || value.toString().trim().isEmpty;
      final text = isEmpty ? '-' : value.toString();
      return _selectableCell(
        row: row,
        rowIndex: rowIndex,
        fieldKey: key,
        child: Tooltip(
          message: text,
          waitDuration: const Duration(milliseconds: 600),
          child: Text(
            text,
            textAlign: TextAlign.center,
            softWrap: true,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white),
          ),
        ),
      );
    };
  }

  // ─── Excel-style selection, copy & paste ──────────────────────────────────
  //
  //  Click            select a cell
  //  Shift+click      extend the selection to the clicked cell
  //  Arrow keys       move the active cell
  //  Shift+Arrow      extend / shrink the selection
  //  Ctrl/Cmd+C       copy the selection (tab-separated, pastes into Excel)
  //  Ctrl/Cmd+V       paste from the clipboard at the selection
  //  Esc              clear the selection
  //
  // Pasted values become pending edits (amber), exactly like a double-click
  // edit, and are saved with the Sync button.

  /// Wraps a cell so it can be clicked into the selection and is highlighted
  /// while selected. A [Listener] is used (not a tap recognizer) so a click
  /// selects instantly and never competes with the cell's double-click edit.
  Widget _selectableCell({
    required Map<String, dynamic> row,
    required int rowIndex,
    required String fieldKey,
    required Widget child,
  }) {
    _rowsByDisplayIndex[rowIndex] = row;
    final col = _selectableColumnKeys.indexOf(fieldKey);
    final isActive =
        _selectionFocus?.row == rowIndex && _selectionFocus?.col == col;
    final isSelected = _isCellSelected(rowIndex, col);
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (event) {
        if (event.buttons != kPrimaryButton) return; // left click / touch
        _onCellPointerDown((row: rowIndex, col: col));
      },
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: isSelected
              ? AppColors.brandGreen.withValues(alpha: 0.18)
              : null,
          border: isActive
              ? Border.all(color: AppColors.brandGreen, width: 2)
              : null,
        ),
        child: SizedBox(
          width: double.infinity,
          child: Center(child: child),
        ),
      ),
    );
  }

  bool _isCellSelected(int row, int col) {
    final a = _selectionAnchor;
    final f = _selectionFocus;
    if (a == null || f == null || col < 0) return false;
    final top = a.row < f.row ? a.row : f.row;
    final bottom = a.row < f.row ? f.row : a.row;
    final left = a.col < f.col ? a.col : f.col;
    final right = a.col < f.col ? f.col : a.col;
    return row >= top && row <= bottom && col >= left && col <= right;
  }

  void _onCellPointerDown(_CellPos pos) {
    if (pos.col < 0) return;
    final extend =
        HardwareKeyboard.instance.isShiftPressed && _selectionAnchor != null;
    setState(() {
      if (!extend) _selectionAnchor = pos;
      _selectionFocus = pos;
    });
    // Don't steal focus from a cell that is being edited.
    if (_editingCellKey == null) _gridFocusNode.requestFocus();
  }

  void _clearCellSelection() {
    _selectionAnchor = null;
    _selectionFocus = null;
  }

  KeyEventResult _onGridKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    // While a cell's text field is open, keys belong to the editor.
    if (_editingCellKey != null) return KeyEventResult.ignored;

    final keyboard = HardwareKeyboard.instance;
    final shortcut = keyboard.isControlPressed || keyboard.isMetaPressed;
    final key = event.logicalKey;

    if (shortcut && key == LogicalKeyboardKey.keyC) {
      if (event is KeyDownEvent) _copySelection();
      return KeyEventResult.handled;
    }
    if (shortcut && key == LogicalKeyboardKey.keyV) {
      if (event is KeyDownEvent) _pasteFromClipboard();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape && _selectionFocus != null) {
      setState(_clearCellSelection);
      return KeyEventResult.handled;
    }

    final delta = switch (key) {
      LogicalKeyboardKey.arrowUp => (row: -1, col: 0),
      LogicalKeyboardKey.arrowDown => (row: 1, col: 0),
      LogicalKeyboardKey.arrowLeft => (row: 0, col: -1),
      LogicalKeyboardKey.arrowRight => (row: 0, col: 1),
      _ => null,
    };
    if (delta == null) return KeyEventResult.ignored;
    _moveSelection(delta.row, delta.col, extend: keyboard.isShiftPressed);
    return KeyEventResult.handled;
  }

  /// Moves the active cell; with [extend] (Shift) the anchor stays put so the
  /// selection grows or shrinks like Excel's Shift+Arrow.
  void _moveSelection(int dRow, int dCol, {required bool extend}) {
    if (_rows.isEmpty) return;
    final current = _selectionFocus ?? (row: 0, col: 0);
    final lastRow = _rows.length - 1;
    final lastCol = _selectableColumnKeys.length - 1;
    final next = (
      row: (current.row + dRow).clamp(0, lastRow),
      col: (current.col + dCol).clamp(0, lastCol),
    );
    setState(() {
      if (!extend || _selectionAnchor == null) _selectionAnchor = next;
      _selectionFocus = next;
    });
    // Arrowing onto the last loaded rows pulls in the next page, the same as
    // scrolling there would.
    if (next.row >= lastRow - 2) _loadMore();
  }

  /// The selected rectangle as (top, left, bottom, right), or null.
  ({int top, int left, int bottom, int right})? get _selectionRect {
    final a = _selectionAnchor;
    final f = _selectionFocus;
    if (a == null || f == null) return null;
    return (
      top: a.row < f.row ? a.row : f.row,
      left: a.col < f.col ? a.col : f.col,
      bottom: a.row < f.row ? f.row : a.row,
      right: a.col < f.col ? f.col : a.col,
    );
  }

  /// Text a cell copies as — what the grid shows (dates as "Aug-20").
  String _copyText(Map<String, dynamic> row, String key) {
    final value = key == 'sNo' ? row['sNo'] : _displayValue(row, key);
    if (value == null) return '';
    final text = value.toString().trim();
    if (_dateColumnKeys.contains(key)) {
      final d = DateTime.tryParse(text);
      if (d != null) return monthDayLabel(d);
    }
    return text;
  }

  Future<void> _copySelection() async {
    if (_selectedGridIds.isNotEmpty) {
      final orderedEntries =
          _rowsByDisplayIndex.entries
              .where(
                (entry) => _selectedGridIds.contains(
                  entry.value['shotId']?.toString() ?? '',
                ),
              )
              .toList()
            ..sort((a, b) => a.key.compareTo(b.key));
      final selectedRowsById = <String, Map<String, dynamic>>{
        for (final entry in orderedEntries)
          entry.value['shotId']?.toString() ?? '': entry.value,
      };
      for (final row in _rows) {
        final shotId = row['shotId']?.toString() ?? '';
        if (_selectedGridIds.contains(shotId)) {
          selectedRowsById.putIfAbsent(shotId, () => row);
        }
      }
      final selectedRows = selectedRowsById.values.toList(growable: false);
      if (selectedRows.isEmpty) return;
      final lines = selectedRows
          .map(
            (row) => _selectableColumnKeys
                .map(
                  (key) =>
                      _copyText(row, key).replaceAll(RegExp(r'[\t\r\n]+'), ' '),
                )
                .join('\t'),
          )
          .join('\n');
      await Clipboard.setData(ClipboardData(text: lines));
      if (!mounted) return;
      final count = selectedRows.length * _selectableColumnKeys.length;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Copied $count cell(s) from ${selectedRows.length} row(s).',
          ),
          duration: const Duration(seconds: 1),
        ),
      );
      return;
    }

    final rect = _selectionRect;
    if (rect == null) return;
    final lines = <String>[];
    for (var r = rect.top; r <= rect.bottom; r++) {
      final row = _rowsByDisplayIndex[r];
      if (row == null) continue;
      final cells = <String>[];
      for (var c = rect.left; c <= rect.right; c++) {
        // Tabs/newlines inside a value would split it into extra cells.
        cells.add(
          _copyText(
            row,
            _selectableColumnKeys[c],
          ).replaceAll(RegExp(r'[\t\r\n]+'), ' '),
        );
      }
      lines.add(cells.join('\t'));
    }
    if (lines.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: lines.join('\n')));
    if (!mounted) return;
    final count = (rect.bottom - rect.top + 1) * (rect.right - rect.left + 1);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Copied $count cell(s).'),
        duration: const Duration(seconds: 1),
      ),
    );
  }

  /// Converts pasted text to what the cell stores, or null to skip the cell
  /// (a value that isn't a valid date/number would otherwise be saved as
  /// NULL by the backend and silently wipe the cell).
  String? _pasteValue(String key, String raw) {
    final text = raw.trim();
    if (text.isEmpty) return '';
    if (_dateColumnKeys.contains(key)) {
      if (RegExp(r'^\d{4}-\d{2}-\d{2}').hasMatch(text)) {
        return DateTime.tryParse(text) == null ? null : text.substring(0, 10);
      }
      // "Aug-20", "20/08/2025"… — same rule the Excel import uses.
      return excelEtaToIso(text);
    }
    if (_numericColumnKeys.contains(key)) {
      final cleaned = text.replaceAll(',', '');
      return num.tryParse(cleaned) == null ? null : cleaned;
    }
    return text;
  }

  Future<void> _pasteFromClipboard() async {
    final rect = _selectionRect;
    if (rect == null) return;
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (!mounted || text == null || text.isEmpty) return;

    // Excel puts a trailing newline after the last row.
    final lines = text.replaceAll('\r\n', '\n').split('\n');
    if (lines.length > 1 && lines.last.isEmpty) lines.removeLast();
    final matrix = lines.map((l) => l.split('\t')).toList();

    // One copied value fills the whole selection (Excel behaviour); a block
    // pastes once, starting at the selection's top-left cell.
    final single = matrix.length == 1 && matrix.first.length == 1;
    final height = single ? rect.bottom - rect.top + 1 : matrix.length;

    var written = 0;
    var skipped = 0;
    setState(() {
      for (var r = 0; r < height; r++) {
        final row = _rowsByDisplayIndex[rect.top + r];
        if (row == null) break; // past the loaded rows
        final shotId = row['shotId']?.toString() ?? '';
        if (shotId.isEmpty) continue;
        final values = single ? null : matrix[r];
        final width = single ? rect.right - rect.left + 1 : values!.length;
        for (var c = 0; c < width; c++) {
          final col = rect.left + c;
          if (col >= _selectableColumnKeys.length) break;
          final key = _selectableColumnKeys[col];
          if (!_pasteableColumnKeys.contains(key)) {
            skipped++;
            continue;
          }
          final value = _pasteValue(key, single ? matrix[0][0] : values![c]);
          if (value == null) {
            skipped++;
            continue;
          }
          _stageCellValue(shotId, key, value);
          written++;
        }
      }
    });

    if (!mounted) return;
    final note = skipped > 0
        ? ' ($skipped skipped: read-only column or invalid value)'
        : '';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Pasted $written cell(s)$note. Click Sync to save.'),
      ),
    );
  }

  // ─── Main grid ────────────────────────────────────────────────────────────
  Widget _grid(BuildContext context) {
    if (_isLoading) {
      return SizedBox(
        width: SizeConfig.screenWidth(context),
        height: SizeConfig.scaleHeight(context, 400),
        child: const LoadingWidget(message: 'Loading production grid...'),
      );
    }

    if (_loadError != null) {
      return EmptyStateWidget(
        icon: Icons.error_outline,
        title: 'Failed to load grid',
        description: _loadError!,
      );
    }

    if (_rows.isEmpty) {
      return _activeFilterCount > 0
          ? const EmptyStateWidget(
              icon: Icons.filter_alt_off_outlined,
              title: 'No matching rows',
              description: 'No shots match the active filters.',
            )
          : const EmptyStateWidget(
              icon: Icons.grid_on_outlined,
              title: 'No production data',
              description: 'No shots available for the production grid.',
            );
    }

    return GlassContainer(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Keyboard target for Excel-style navigation / copy / paste
          // (see [_onGridKeyEvent]). Focus is requested when a cell is
          // clicked.
          Focus(
            focusNode: _gridFocusNode,
            onKeyEvent: _onGridKeyEvent,
            child: DynamicDataTable(
              minColumnWidth: SizeConfig.scaleWidth(context, 40),
              columnSpacing: SizeConfig.scaleWidth(context, 12),
              dataRowMinHeight: MediaQuery.of(context).size.height * 28 / 768,
              dataRowMaxHeight: MediaQuery.of(context).size.height * 32 / 768,
              fields: _buildFields(context, _rows),
              rows: _rows,
              headerTextStyle: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w600,
              ),
              cellTextStyle: const TextStyle(color: Colors.white),
              onFilterChanged: _applyColumnFilter,
              // Paging happens on the backend as the user scrolls, so the
              // table renders every loaded row (0 = no local slicing).
              rowsPerPage: 0,
              showCellBorders: _showCellBorders,
              useDataTable2: true,
              // Sit flush against the container's green border (no gap).
              padding: EdgeInsets.zero,
            ),
          ),
          _loadMoreFooter(context),
        ],
      ),
    );
  }

  /// Footer under the grid: a spinner while the next 15 rows load, a retry
  /// on failure, and the loaded / total count.
  Widget _loadMoreFooter(BuildContext context) {
    final textStyle = Theme.of(context).textTheme.bodySmall
        ?.copyWith(color: Colors.white70);
    final Widget content;
    if (_isLoadingMore) {
      content = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizeConfig.loadingIndicator(size: 14, stroke: 2),
          SizedBox(width: SizeConfig.scaleWidth(context, 8)),
          Text('Loading more rows…', style: textStyle),
        ],
      );
    } else if (_loadMoreError != null) {
      content = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              _loadMoreError!,
              style: textStyle?.copyWith(color: Colors.redAccent),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          TextButton(onPressed: _retryLoadMore, child: const Text('Retry')),
        ],
      );
    } else {
      content = Text(
        _hasMore
            ? 'Showing ${_rows.length} of $_totalRows rows — scroll for more'
            : 'Showing all $_totalRows rows',
        style: textStyle,
      );
    }
    return Padding(
      padding: EdgeInsets.symmetric(
        vertical: SizeConfig.scaleHeight(context, 10),
      ),
      child: Center(child: content),
    );
  }

  Future<T> _withParsingLoader<T>({
    required BuildContext context,
    required String message,
    required Future<T> Function() task,
    ValueNotifier<String>? status,
    Duration minVisible = const Duration(milliseconds: 1000),
  }) async {
    final statusNotifier = status ?? ValueNotifier<String>(message);
    if (mounted) {
      setState(() {
        _showParsingOverlay = true;
        _parsingStatus = statusNotifier;
      });
    }
    // Let the overlay paint and start animating before heavy work begins.
    await Future<void>.delayed(const Duration(milliseconds: 150));
    final stopwatch = Stopwatch()..start();
    try {
      return await task();
    } finally {
      // Guarantee the loader is visible for at least [minVisible], even when
      // the work completes almost instantly (small pastes, fast machines).
      final elapsed = stopwatch.elapsed;
      if (elapsed < minVisible) {
        await Future<void>.delayed(minVisible - elapsed);
      }
      if (status == null) statusNotifier.dispose();
      // Detach the overlay before returning. The caller disposes [status]
      // immediately after this future completes; ValueListenableBuilder
      // unsubscribing from an already-disposed ValueNotifier is a no-op, and
      // `mounted` guards the case where this screen was disposed mid-task
      // (then the whole tree is gone and there is nothing left to hide).
      if (mounted) {
        setState(() {
          _showParsingOverlay = false;
          _parsingStatus = null;
        });
      }
    }
  }

  /// The in-tree modal scrim + spinner used by [_withParsingLoader]. Drawn
  /// inside this screen's own [Stack], so it needs no navigator and can
  /// never pop a route (see [_withParsingLoader]).
  Widget _buildParsingOverlay(
    BuildContext context,
    ValueNotifier<String> status,
  ) {
    return Positioned.fill(
      child: ColoredBox(
        color: Colors.black.withValues(alpha: 0.35),
        child: Center(
          child: GlassContainer(
            child: Padding(
              padding: EdgeInsets.all(SizeConfig.scaleWidth(context, 28)),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(
                    width: 34,
                    height: 34,
                    child: CircularProgressIndicator(strokeWidth: 3),
                  ),
                  SizedBox(height: SizeConfig.scaleHeight(context, 18)),
                  ValueListenableBuilder<String>(
                    valueListenable: status,
                    builder: (statusContext, text, _) => Text(
                      text,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: SizeConfig.fontSize(statusContext, 14),
                        fontWeight: FontWeight.w600,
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

  @override
  Widget build(BuildContext context) {
    // The parsing loader is drawn as an in-tree overlay (a Stack child) so
    // it never touches the navigator — see [_withParsingLoader].
    return Stack(
      fit: StackFit.expand,
      children: [
        Scaffold(
          backgroundColor: Colors.transparent,
          floatingActionButton: _importEnabled
              ? FloatingActionButton.extended(
                  backgroundColor: AppColors.brandGreen,
                  // foregroundColor: Colors.white,
                  onPressed: (_isSyncing || _isImporting)
                      ? null
                      : _openCreateMenu,
                  icon: const Icon(Icons.add),
                  label: const Text('Create'),
                )
              : null,
          body: LayoutBuilder(
            builder: (context, constraints) {
              return SingleChildScrollView(
                // Drives infinite scroll — see [_onScroll].
                controller: _scrollController,
                padding: EdgeInsets.only(
                  bottom: SizeConfig.scaleHeight(context, 40),
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: constraints.maxHeight),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _toolbar(context),
                      SizedBox(height: SizeConfig.scaleHeight(context, 20)),
                      _grid(context),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        if (_showParsingOverlay && _parsingStatus != null)
          _buildParsingOverlay(context, _parsingStatus!),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Production grid filter dialog.
//
// Mirrors the Projects screen flow: a main list of filter tiles that open
// searchable chip sub-pages (Status / Tasks / Personnel / Months) plus a
// freeform Search sub-page for the remaining columns. Apply pops a
// [_ProductionFilterResult] back to the screen.
// ─────────────────────────────────────────────────────────────────────────────

/// Immutable snapshot of every filter value, returned by the dialog.
class _ProductionFilterResult {
  final String shotId;
  final String clientForRef;
  final String client;
  final String show;
  final Set<String> reviewNotesChips;
  final String reviewNotes;
  final String frames;
  final String shotsReceivedDate;
  final String wipEta;
  final String eta;
  final String deliveredOn;
  final String flEta;
  final String shotMandays;
  final String approvedClientMd;
  final String flMandays;
  final String department;
  final Set<String> statusChips;
  final Set<String> tasksChips;
  final Set<String> coordinatorChips;
  final Set<String> workStationChips;
  final Set<String> monthChips;

  const _ProductionFilterResult({
    required this.department,
    required this.shotId,
    required this.clientForRef,
    required this.client,
    required this.show,
    required this.reviewNotesChips,
    required this.reviewNotes,
    required this.frames,
    required this.shotsReceivedDate,
    required this.wipEta,
    required this.eta,
    required this.deliveredOn,
    required this.flEta,
    required this.shotMandays,
    required this.approvedClientMd,
    required this.flMandays,
    required this.statusChips,
    required this.tasksChips,
    required this.coordinatorChips,
    required this.workStationChips,
    required this.monthChips,
  });
}

/// A chip multi-select group shown inside a filter sub-page.
class _ChipFieldGroup {
  final String label;
  final List<String> allItems;
  final Set<String> selected;
  final ValueChanged<Set<String>> onChanged;

  const _ChipFieldGroup({
    required this.label,
    required this.allItems,
    required this.selected,
    required this.onChanged,
  });
}

class _ProductionFilterDialog extends StatefulWidget {
  /// Backend distinct values (`/production/grid/filter-options`) used to
  /// build the chip lists — the grid itself only holds a scrolled slice.
  final Future<Map<String, dynamic>> optionsFuture;
  final String initialDepartment;
  final String initialShotId;
  final String initialClientForRef;
  final String initialClient;
  final String initialShow;
  final Set<String> initialReviewNotesChips;
  final String initialReviewNotes;
  final String initialFrames;
  final String initialShotsReceivedDate;
  final String initialWipEta;
  final String initialEta;
  final String initialDeliveredOn;
  final String initialFlEta;
  final String initialShotMandays;
  final String initialApprovedClientMd;
  final String initialFlMandays;
  final Set<String> initialStatusChips;
  final Set<String> initialTasksChips;
  final Set<String> initialCoordinatorChips;
  final Set<String> initialWorkStationChips;
  final Set<String> initialMonthChips;

  const _ProductionFilterDialog({
    required this.optionsFuture,
    required this.initialDepartment,
    required this.initialShotId,
    required this.initialClientForRef,
    required this.initialClient,
    required this.initialShow,
    required this.initialReviewNotesChips,
    required this.initialReviewNotes,
    required this.initialFrames,
    required this.initialShotsReceivedDate,
    required this.initialWipEta,
    required this.initialEta,
    required this.initialDeliveredOn,
    required this.initialFlEta,
    required this.initialShotMandays,
    required this.initialApprovedClientMd,
    required this.initialFlMandays,
    required this.initialStatusChips,
    required this.initialTasksChips,
    required this.initialCoordinatorChips,
    required this.initialWorkStationChips,
    required this.initialMonthChips,
  });

  @override
  State<_ProductionFilterDialog> createState() =>
      _ProductionFilterDialogState();
}

class _ProductionFilterDialogState extends State<_ProductionFilterDialog> {
  late String _selectedDepartment;
  late final Map<String, TextEditingController> _controllers;

  Set<String> _statusChips = {};
  Set<String> _tasksChips = {};
  Set<String> _coordinatorChips = {};
  Set<String> _workStationChips = {};
  Set<String> _monthChips = {};
  Set<String> _reviewNotesChips = {};

  // Option lists. The import stores every cell verbatim, so each list starts
  // from its built-in values and is widened with the values actually present
  // in the data — otherwise the sheet's own spellings ("FL Kavi",
  // "Hold as of now", "Episode 104") would be unreachable.
  List<String> _statuses = [..._statusFilterOptions];
  List<String> _coordinators = [];
  List<String> _workStations = [..._workStationFilterOptions];
  List<String> _reviewNotes = [..._reviewNotesFilterOptions];
  List<String> _months = [];
  bool _isLoadingValues = true;

  // Department values present in the loaded rows that are not pipeline
  // departments (for example "NO TASK"). Unknown departments are accepted, not
  // rejected, so they are appended to both the Department and Tasks filter
  // lists — otherwise their rows would only be reachable through "All".
  List<String> _extraDepartments = [];

  /// Tasks filter options: the pipeline departments plus every extra
  /// department value actually present in the data.
  List<String> get _tasks => [..._tasksFilterOptions(), ..._extraDepartments];

  /// Department (Data Source) filter options, with "All" first.
  List<String> get _departmentOptions => [
    _allDepartmentOption,
    ...AppConstants.pipelineDepartments,
    ..._extraDepartments,
  ];

  // Sub-page navigation: null = main list.
  String? _subPageKey;

  final TextEditingController _subSearchCtrl = TextEditingController();
  String _subQuery = '';

  @override
  void initState() {
    super.initState();
    _selectedDepartment = widget.initialDepartment;
    _controllers = {
      'shotId': TextEditingController(text: widget.initialShotId),
      'clientForRef': TextEditingController(text: widget.initialClientForRef),
      'client': TextEditingController(text: widget.initialClient),
      'show': TextEditingController(text: widget.initialShow),
      'frames': TextEditingController(text: widget.initialFrames),
      'shotsReceivedDate': TextEditingController(
        text: widget.initialShotsReceivedDate,
      ),
      'wipEta': TextEditingController(text: widget.initialWipEta),
      'eta': TextEditingController(text: widget.initialEta),
      'deliveredOn': TextEditingController(text: widget.initialDeliveredOn),
      'flEta': TextEditingController(text: widget.initialFlEta),
      'shotMandays': TextEditingController(text: widget.initialShotMandays),
      'approvedClientMd': TextEditingController(
        text: widget.initialApprovedClientMd,
      ),
      'flMandays': TextEditingController(text: widget.initialFlMandays),
      'reviewNotes': TextEditingController(text: widget.initialReviewNotes),
    };
    _statusChips = {...widget.initialStatusChips};
    _tasksChips = {...widget.initialTasksChips};
    _coordinatorChips = {...widget.initialCoordinatorChips};
    _workStationChips = {...widget.initialWorkStationChips};
    _monthChips = {...widget.initialMonthChips};
    _reviewNotesChips = {...widget.initialReviewNotesChips};

    _subSearchCtrl.addListener(() {
      setState(() => _subQuery = _subSearchCtrl.text);
    });

    // Keep the Review Notes tile's active count in step with the free-text box.
    _controllers['reviewNotes']!.addListener(_onReviewNotesTextChanged);

    _loadOptionValues();
  }

  /// Distinct values per column from the backend (see [optionsFuture]).
  Map<String, List<String>> _columnValues = const {};

  /// Review-note spelling -> number of rows using it (for ranking).
  Map<String, int> _reviewNoteCounts = const {};

  Future<void> _loadOptionValues() async {
    final response = await widget.optionsFuture;
    if (!mounted) return;
    final values = <String, List<String>>{};
    final reviewCounts = <String, int>{};
    if (response['success'] == true) {
      final raw = response['values'];
      if (raw is Map) {
        raw.forEach((key, list) {
          values[key.toString()] = [
            for (final v in (list as List? ?? const []))
              if (v != null) v.toString(),
          ];
        });
      }
      for (final entry in (response['reviewNotes'] as List? ?? const [])) {
        if (entry is! Map || entry['value'] == null) continue;
        final value = entry['value'].toString();
        reviewCounts[value] =
            (reviewCounts[value] ?? 0) +
            ((entry['count'] as num?)?.toInt() ?? 1);
      }
    }
    // On failure the built-in option lists still work; only the sheet's own
    // extra spellings are missing.
    setState(() {
      _columnValues = values;
      _reviewNoteCounts = reviewCounts;
      _coordinators = _unique('coordinator');
      _months = _unique('month');
      _extraDepartments = gridExtraDepartments(
        _columnValues['tasks'] ?? const [],
        known: AppConstants.pipelineDepartments,
      );
      _statuses = [..._statusFilterOptions, ..._extraStatuses];
      _workStations = [
        ..._workStationFilterOptions,
        ..._distinctNotIn('workStation', _workStationFilterOptions),
      ];
      _reviewNotes = [..._reviewNotesFilterOptions, ..._reviewNotesExtras()];
      _isLoadingValues = false;
    });
  }

  /// Status values present in the grid that are not part of the fixed option
  /// list. The import stores the Status cell verbatim, so the sheet's own
  /// spellings ("Hold as of now", "Plates received", …) must be selectable
  /// instead of being unreachable behind the "Blank" chip.
  List<String> get _extraStatuses =>
      _distinctNotIn('status', _statusFilterOptions);

  /// Review-note spellings present in the grid that the built-in categories do
  /// not already cover, capped because the sheet carries hundreds of one-off
  /// notes. The free-text box on the Notes page reaches the rest.
  static const int _maxReviewNoteChips = 40;

  List<String> _reviewNotesExtras() {
    final counts = <String, int>{};
    final spellings = <String, String>{};
    _reviewNoteCounts.forEach((rawValue, rowCount) {
      final value = rawValue.trim();
      if (value.isEmpty) return;
      final key = gridNormalizeChipValue(value);
      counts[key] = (counts[key] ?? 0) + rowCount;
      spellings.putIfAbsent(key, () => value);
    });
    final knownValues = _reviewNotesFilterOptions
        .map(gridNormalizeChipValue)
        .toSet();
    final ranked = counts.keys.where((k) => !knownValues.contains(k)).toList()
      ..sort((a, b) => counts[b]!.compareTo(counts[a]!));
    return ranked
        .take(_maxReviewNoteChips)
        .map((k) => spellings[k]!)
        .toList(growable: false);
  }

  /// Distinct non-empty values of [key] that [known] does not already cover.
  ///
  /// Deduplication ignores case and whitespace, so the sheet's "Mathi Kumar "
  /// and "Mathi kumar" produce one chip rather than two that filter the same
  /// rows. The first spelling seen is kept for display.
  List<String> _distinctNotIn(String key, Iterable<String> known) {
    final knownValues = known.map(gridNormalizeChipValue).toSet();
    final seen = <String>{};
    final extras = <String>[];
    for (final raw in _columnValues[key] ?? const <String>[]) {
      final value = raw.trim();
      if (value.isEmpty) continue;
      final normalized = gridNormalizeChipValue(value);
      if (knownValues.contains(normalized)) continue;
      if (seen.add(normalized)) extras.add(value);
    }
    extras.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return extras;
  }

  @override
  void dispose() {
    _subSearchCtrl.dispose();
    _controllers['reviewNotes']?.removeListener(_onReviewNotesTextChanged);
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _onReviewNotesTextChanged() {
    if (mounted) setState(() {});
  }

  /// Distinct non-empty values of [key], in display order.
  ///
  /// Case and whitespace are ignored for de-duplication, so the sheet's
  /// "Mathi Kumar " and "Mathi kumar" collapse to one option instead of two
  /// chips that select the same rows.
  List<String> _unique(String key) {
    final seen = <String>{};
    final values = <String>[];
    for (final raw in _columnValues[key] ?? const <String>[]) {
      final v = raw.trim();
      if (v.isEmpty) continue;
      if (seen.add(gridNormalizeChipValue(v))) values.add(v);
    }
    values.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return values;
  }

  int get _textFilterCount {
    var count = 0;
    for (final entry in _controllers.entries) {
      // Review Notes has its own tile/page.
      if (entry.key == 'reviewNotes') continue;
      if (entry.value.text.trim().isNotEmpty) count++;
    }
    return count;
  }

  /// Active Review Notes filters: the chips plus the free-text box.
  int get _reviewNotesFilterCount =>
      _reviewNotesChips.length +
      (_controllers['reviewNotes']!.text.trim().isEmpty ? 0 : 1);

  void _clearAll() {
    for (final c in _controllers.values) {
      c.clear();
    }
    setState(() {
      _selectedDepartment = _allDepartmentOption;
      _statusChips = {};
      _tasksChips = {};
      _coordinatorChips = {};
      _workStationChips = {};
      _monthChips = {};
      _reviewNotesChips = {};
    });
  }

  void _apply() {
    Navigator.of(context).pop(
      _ProductionFilterResult(
        department: _selectedDepartment,
        shotId: _controllers['shotId']!.text,
        clientForRef: _controllers['clientForRef']!.text,
        client: _controllers['client']!.text,
        show: _controllers['show']!.text,
        reviewNotesChips: _reviewNotesChips,
        reviewNotes: _controllers['reviewNotes']!.text,
        frames: _controllers['frames']!.text,
        shotsReceivedDate: _controllers['shotsReceivedDate']!.text,
        wipEta: _controllers['wipEta']!.text,
        eta: _controllers['eta']!.text,
        deliveredOn: _controllers['deliveredOn']!.text,
        flEta: _controllers['flEta']!.text,
        shotMandays: _controllers['shotMandays']!.text,
        approvedClientMd: _controllers['approvedClientMd']!.text,
        flMandays: _controllers['flMandays']!.text,
        statusChips: _statusChips,
        tasksChips: _tasksChips,
        coordinatorChips: _coordinatorChips,
        workStationChips: _workStationChips,
        monthChips: _monthChips,
      ),
    );
  }

  String get _subPageTitle {
    switch (_subPageKey) {
      case 'status':
        return 'Status';
      case 'tasks':
        return 'Tasks';
      case 'personnel':
        return 'Personnel';
      case 'months':
        return 'Months';
      case 'reviewNotes':
        return 'Review Notes';
      case 'search':
        return 'Search';
      default:
        return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Row(
        children: [
          if (_subPageKey != null) ...[
            IconButton(
              icon: const Icon(Icons.arrow_back),
              onPressed: () => setState(() => _subPageKey = null),
              visualDensity: VisualDensity.compact,
            ),
            const SizedBox(width: 4),
          ],
          Expanded(child: Text(_subPageTitle)),
          if (_subPageKey == null)
            TextButton(onPressed: _clearAll, child: const Text('Clear All')),
        ],
      ),
      content: SizedBox(
        width: 560,
        child: _isLoadingValues
            ? const Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: CircularProgressIndicator()),
              )
            : SingleChildScrollView(
                child: _subPageKey == null
                    ? _buildMainList(context)
                    : _buildSubPageBody(context),
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.brandGreen,
            foregroundColor: Colors.white,
          ),
          onPressed: _apply,
          child: const Text('Apply'),
        ),
      ],
    );
  }

  Widget _buildMainList(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // ── Data Source (inline single-select chips, same as Projects) ──
        _labeledChipRow(
          'Department',
          _departmentOptions,
          _selectedDepartment,
          (v) => setState(() => _selectedDepartment = v),
        ),
        const Divider(height: 24),
        _filterListTile(
          'Status',
          subtitle: 'Filter by shot status',
          activeCount: _statusChips.length,
          onTap: () => setState(() => _subPageKey = 'status'),
        ),
        _filterListTile(
          'Tasks',
          subtitle: 'Filter by task / department',
          activeCount: _tasksChips.length,
          onTap: () => setState(() => _subPageKey = 'tasks'),
        ),
        _filterListTile(
          'Personnel',
          subtitle: 'Coordinator & work station',
          activeCount: _coordinatorChips.length + _workStationChips.length,
          onTap: () => setState(() => _subPageKey = 'personnel'),
        ),
        _filterListTile(
          'Months',
          subtitle: 'Filter by month',
          activeCount: _monthChips.length,
          onTap: () => setState(() => _subPageKey = 'months'),
        ),
        _filterListTile(
          'Review Notes',
          subtitle: 'Filter by review note type',
          activeCount: _reviewNotesFilterCount,
          onTap: () => setState(() => _subPageKey = 'reviewNotes'),
        ),
        _filterListTile(
          'Search',
          subtitle: 'Shot ID, client, show, notes, dates & numbers',
          activeCount: _textFilterCount,
          hasText: _textFilterCount > 0,
          onTap: () => setState(() => _subPageKey = 'search'),
        ),
      ],
    );
  }

  Widget _buildSubPageBody(BuildContext context) {
    switch (_subPageKey) {
      case 'status':
        return _buildChipSubPageBody([
          _ChipFieldGroup(
            label: 'Status',
            allItems: _statuses,
            selected: _statusChips,
            onChanged: (v) => setState(() => _statusChips = v),
          ),
        ]);
      case 'tasks':
        return _buildChipSubPageBody([
          _ChipFieldGroup(
            label: 'Tasks',
            allItems: _tasks,
            selected: _tasksChips,
            onChanged: (v) => setState(() => _tasksChips = v),
          ),
        ]);
      case 'personnel':
        return _buildChipSubPageBody([
          _ChipFieldGroup(
            label: 'Coordinator',
            allItems: _coordinators,
            selected: _coordinatorChips,
            onChanged: (v) => setState(() => _coordinatorChips = v),
          ),
          _ChipFieldGroup(
            label: 'Work station',
            allItems: _workStations,
            selected: _workStationChips,
            onChanged: (v) => setState(() => _workStationChips = v),
          ),
        ]);
      case 'months':
        return _buildChipSubPageBody([
          _ChipFieldGroup(
            label: 'Month',
            allItems: _months,
            selected: _monthChips,
            onChanged: (v) => setState(() => _monthChips = v),
          ),
        ]);
      case 'reviewNotes':
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            // The sheet carries hundreds of free-text notes ("Episode 104",
            // "Final locked QT received"), so a chip for each is unusable.
            // Text matching reaches every one of them; the chips below cover
            // the recurring categories.
            TextField(
              controller: _controllers['reviewNotes'],
              decoration: const InputDecoration(
                labelText: 'Review notes contains',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
            SizedBox(height: SizeConfig.scaleHeight(context, 12)),
            _buildChipSubPageBody([
              _ChipFieldGroup(
                label: 'Common notes',
                allItems: _reviewNotes,
                selected: _reviewNotesChips,
                onChanged: (v) => setState(() => _reviewNotesChips = v),
              ),
            ]),
          ],
        );
      case 'search':
        return _buildSearchBody(context);
      default:
        return const SizedBox.shrink();
    }
  }

  Widget _buildChipSubPageBody(List<_ChipFieldGroup> groups) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: _subSearchCtrl,
          decoration: InputDecoration(
            hintText: 'Search values…',
            prefixIcon: const Icon(Icons.search),
            isDense: true,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(
                SizeConfig.scaleWidth(context, 8),
              ),
            ),
          ),
        ),
        SizedBox(height: SizeConfig.scaleHeight(context, 12)),
        for (final group in groups) ...[
          if (groups.length > 1)
            _buildGroupHeader(group.label, group.selected.length),
          _buildChipGridInline(
            _filteredItems(group.allItems),
            group.selected,
            group.onChanged,
          ),
          if (group != groups.last)
            SizedBox(height: SizeConfig.scaleHeight(context, 16)),
        ],
      ],
    );
  }

  Widget _buildGroupHeader(String label, int selectedCount) {
    return Padding(
      padding: EdgeInsets.only(bottom: SizeConfig.scaleHeight(context, 6)),
      child: Text(
        selectedCount > 0 ? '$label ($selectedCount selected)' : label,
        style: TextStyle(
          fontSize: SizeConfig.fontSize(context, 13),
          fontWeight: FontWeight.w600,
          color: selectedCount > 0 ? AppColors.brandGreen : null,
        ),
      ),
    );
  }

  List<String> _filteredItems(List<String> items) {
    final q = _subQuery.trim().toLowerCase();
    if (q.isEmpty) return items;
    return items.where((i) => i.toLowerCase().contains(q)).toList();
  }

  Widget _buildChipGridInline(
    List<String> items,
    Set<String> selected,
    ValueChanged<Set<String>> onChanged,
  ) {
    if (items.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: Text('No matching values'),
      );
    }
    return Wrap(
      spacing: SizeConfig.scaleWidth(context, 8),
      runSpacing: SizeConfig.scaleHeight(context, 8),
      children: [
        for (final item in items)
          FilterChip(
            label: Text(item),
            selected: selected.contains(item),
            onSelected: (on) {
              final next = Set<String>.from(selected);
              if (on) {
                next.add(item);
              } else {
                next.remove(item);
              }
              onChanged(next);
            },
            selectedColor: AppColors.brandGreen,
            checkmarkColor: Colors.white,
            labelStyle: TextStyle(
              color: selected.contains(item) ? Colors.white : null,
            ),
            side: selected.contains(item)
                ? const BorderSide(color: AppColors.brandGreen)
                : null,
            visualDensity: VisualDensity.compact,
          ),
      ],
    );
  }

  Widget _buildSearchBody(BuildContext context) {
    const fields = <(String, String)>[
      ('shotId', 'Shot ID'),
      ('clientForRef', 'Client for Ref'),
      ('client', 'Client'),
      ('show', 'Show'),
      ('frames', 'Frames'),
      ('shotMandays', 'Shot man-days'),
      ('approvedClientMd', 'Approved Client MD'),
      ('flMandays', 'FL Man-days'),
      ('shotsReceivedDate', 'Shots Received Date'),
      ('wipEta', 'WIP ETA'),
      ('eta', 'ETA'),
      ('deliveredOn', 'Delivered on'),
      ('flEta', 'FL ETA'),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text(
          'Type part of any value — rows match as a case-insensitive substring.',
          style: TextStyle(fontSize: 12, color: Colors.grey),
        ),
        SizedBox(height: SizeConfig.scaleHeight(context, 12)),
        for (final (key, label) in fields) ...[
          TextField(
            controller: _controllers[key],
            decoration: InputDecoration(
              labelText: label,
              isDense: true,
              border: const OutlineInputBorder(),
            ),
          ),
          SizedBox(height: SizeConfig.scaleHeight(context, 10)),
        ],
      ],
    );
  }

  Widget _filterListTile(
    String title, {
    String? subtitle,
    required int activeCount,
    bool hasText = false,
    required VoidCallback onTap,
  }) {
    final isActive = activeCount > 0 || hasText;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(
        title,
        style: TextStyle(
          color: isActive ? AppColors.brandGreen : null,
          fontWeight: isActive ? FontWeight.w600 : null,
        ),
      ),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle,
              style: TextStyle(color: isActive ? AppColors.brandGreen : null),
            ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (activeCount > 0)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: AppColors.brandGreen,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                '$activeCount',
                style: const TextStyle(color: Colors.white, fontSize: 12),
              ),
            ),
          const Icon(Icons.chevron_right),
        ],
      ),
      onTap: onTap,
    );
  }

  Widget _labeledChipRow(
    String label,
    List<String> items,
    String? selected,
    ValueChanged<String> onSelect,
  ) {
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: SizeConfig.scaleWidth(context, 4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: SizeConfig.fontSize(context, 12),
              fontWeight: FontWeight.w500,
            ),
          ),
          SizedBox(height: SizeConfig.scaleHeight(context, 4)),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: items.map((item) {
              final isSelected = item == selected;
              return Padding(
                padding: const EdgeInsets.all(3),
                child: FilterChip(
                  label: Text(
                    item,
                    style: TextStyle(
                      fontSize: SizeConfig.fontSize(context, 11),
                      color: isSelected ? Colors.white : null,
                    ),
                  ),
                  avatar: null,
                  showCheckmark: false,
                  selected: isSelected,
                  onSelected: (_) => onSelect(item),
                  selectedColor: AppColors.brandGreen,
                  checkmarkColor: Colors.white,
                  side: BorderSide(
                    color: isSelected
                        ? AppColors.brandGreen
                        : Colors.white.withValues(alpha: 0.2),
                  ),
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Manual creation dialog — mirrors the Projects `_ShotDialog` pattern, but
// collects the 20 production-grid template fields. The show is resolved on
// the backend from the client/show names (or a showId), so this dialog needs
// no client/show picker state.
// ─────────────────────────────────────────────────────────────────────────────

class _NewGridRowDialog extends StatefulWidget {
  final ProductionService service;

  const _NewGridRowDialog({required this.service});

  @override
  State<_NewGridRowDialog> createState() => _NewGridRowDialogState();
}

class _NewGridRowDialogState extends State<_NewGridRowDialog> {
  final _formKey = GlobalKey<FormState>();

  final _client = TextEditingController();
  final _show = TextEditingController();
  final _shotCode = TextEditingController();
  final _coordinator = TextEditingController();
  final _clientForRef = TextEditingController();
  final _frames = TextEditingController();
  final _reviewNotes = TextEditingController();
  final _workStation = TextEditingController();
  final _shotMandays = TextEditingController();
  final _approvedClientMd = TextEditingController();
  final _flMandays = TextEditingController();

  final _shotsReceivedDate = TextEditingController();
  final _wipEta = TextEditingController();
  final _eta = TextEditingController();
  final _deliveredOn = TextEditingController();
  final _flEta = TextEditingController();

  final Set<String> _selectedTasks = {AppConstants.pipelineDepartments.first};
  String _month = AppConstants.months.first;
  String _status = 'Awaiting Approval';

  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _client.dispose();
    _show.dispose();
    _shotCode.dispose();
    _coordinator.dispose();
    _clientForRef.dispose();
    _frames.dispose();
    _reviewNotes.dispose();
    _workStation.dispose();
    _shotMandays.dispose();
    _approvedClientMd.dispose();
    _flMandays.dispose();
    _shotsReceivedDate.dispose();
    _wipEta.dispose();
    _eta.dispose();
    _deliveredOn.dispose();
    _flEta.dispose();
    super.dispose();
  }

  String _fmtDateInput(DateTime? d) {
    if (d == null) return '';
    return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  Future<void> _pickDate(
    BuildContext context,
    TextEditingController ctrl,
  ) async {
    final dateStr = ctrl.text.trim();
    DateTime initialDate = DateTime.now();
    try {
      if (dateStr.isNotEmpty) initialDate = DateTime.parse(dateStr);
    } catch (_) {}

    if (!mounted) return;
    final picked = await showDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
    );
    if (picked != null) {
      ctrl.text = _fmtDateInput(picked);
    }
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    if (_selectedTasks.isEmpty) {
      setState(() => _error = 'Select at least one task / department.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });

    final body = <String, dynamic>{
      'client': _client.text.trim(),
      'show': _show.text.trim(),
      'shotCode': _shotCode.text.trim(),
      // A grid row may span multiple departments (comma-separated).
      'tasks': _selectedTasks.join(','),
      'coordinator': _coordinator.text.trim(),
      'month': _month,
      'shotsReceivedDate': _shotsReceivedDate.text.trim(),
      'clientForRef': _clientForRef.text.trim(),
      'wipEta': _wipEta.text.trim(),
      'eta': _eta.text.trim(),
      'frames': _frames.text.trim(),
      'reviewNotes': _reviewNotes.text.trim(),
      'status': _status,
      'deliveredOn': _deliveredOn.text.trim(),
      'workStation': _workStation.text.trim(),
      'shotMandays': _shotMandays.text.trim(),
      'approvedClientMd': _approvedClientMd.text.trim(),
      'flEta': _flEta.text.trim(),
      'flMandays': _flMandays.text.trim(),
    };

    final response = await widget.service.createProductionGridRow(body);
    if (!mounted) return;
    if (response['success'] == true) {
      Navigator.pop(context, true);
    } else {
      setState(() {
        _saving = false;
        _error = response['error']?.toString() ?? 'Failed to create row';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final availableWidth = MediaQuery.of(context).size.width;
    final dialogWidth = availableWidth < 760 ? availableWidth * 0.95 : 680.0;
    final halfWidth = (dialogWidth - 16) / 2;

    return AlertDialog(
      title: const Text('New Grid Row'),
      content: SizedBox(
        width: dialogWidth,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              spacing: 10,
              children: [
                if (_error != null)
                  Text(_error!, style: const TextStyle(color: Colors.red)),
                // Row 1: Client + Show (resolved server-side)
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _client,
                        labelText: 'Client',
                        prefixIcon: Icons.business_outlined,
                      ),
                    ),
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _show,
                        labelText: 'Show',
                        prefixIcon: Icons.movie_outlined,
                      ),
                    ),
                  ],
                ),
                // Row 2: Shot code + Tasks (department)
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _shotCode,
                        labelText: 'Shot ID *',
                        prefixIcon: Icons.confirmation_number_outlined,
                        validator: (v) =>
                            (v == null || v.trim().isEmpty) ? 'Required' : null,
                      ),
                    ),
                    SizedBox(
                      width: halfWidth,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Tasks / Departments *',
                          style: TextStyle(
                            fontSize: SizeConfig.fontSize(context, 12),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                // Tasks multi-select chips (a row may span multiple
                // departments; stored comma-separated in the backend).
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final d in AppConstants.pipelineDepartments)
                      FilterChip(
                        label: Text(d),
                        selected: _selectedTasks.contains(d),
                        onSelected: (sel) => setState(() {
                          if (sel) {
                            _selectedTasks.add(d);
                          } else {
                            _selectedTasks.remove(d);
                          }
                        }),
                      ),
                  ],
                ),
                // Row 3: Coordinator + Status
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _coordinator,
                        labelText: 'Co ordinator',
                        prefixIcon: Icons.person_outline,
                      ),
                    ),
                    SizedBox(
                      width: halfWidth,
                      child: CustomDropdown<String>(
                        labelText: 'Status',
                        value: _status,
                        items: _gridStatusOptions,
                        itemToString: (s) => s,
                        onChanged: (v) {
                          if (v != null) setState(() => _status = v);
                        },
                      ),
                    ),
                  ],
                ),
                // Row 4: Month + Frames
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    SizedBox(
                      width: halfWidth,
                      child: CustomDropdown<String>(
                        labelText: 'Month',
                        value: _month,
                        items: AppConstants.months,
                        itemToString: (m) => m,
                        onChanged: (v) {
                          if (v != null) setState(() => _month = v);
                        },
                      ),
                    ),
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _frames,
                        labelText: 'Frames',
                        keyboardType: TextInputType.number,
                      ),
                    ),
                  ],
                ),
                // Row 5: Shots Received Date + Client for Ref
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _shotsReceivedDate,
                        labelText: 'Shots Received Date',
                        isDateField: true,
                        onDateTap: (ctx) => _pickDate(ctx, _shotsReceivedDate),
                      ),
                    ),
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _clientForRef,
                        labelText: 'Client for Ref',
                        prefixIcon: Icons.tag_outlined,
                      ),
                    ),
                  ],
                ),
                // Row 6: WIP ETA + ETA
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _wipEta,
                        labelText: 'WIP ETA',
                        isDateField: true,
                        onDateTap: (ctx) => _pickDate(ctx, _wipEta),
                      ),
                    ),
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _eta,
                        labelText: 'ETA',
                        isDateField: true,
                        onDateTap: (ctx) => _pickDate(ctx, _eta),
                      ),
                    ),
                  ],
                ),
                // Row 7: Delivered on + Work station
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _deliveredOn,
                        labelText: 'Delivered on',
                        isDateField: true,
                        onDateTap: (ctx) => _pickDate(ctx, _deliveredOn),
                      ),
                    ),
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _workStation,
                        labelText: 'Work station',
                        prefixIcon: Icons.desktop_windows_outlined,
                      ),
                    ),
                  ],
                ),
                // Row 8: Shot man-days + Approved Client MD
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _shotMandays,
                        labelText: 'Shot man-days',
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _approvedClientMd,
                        labelText: 'Approved Client MD',
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                      ),
                    ),
                  ],
                ),
                // Row 9: FL ETA + FL Man-days
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _flEta,
                        labelText: 'FL ETA',
                        isDateField: true,
                        onDateTap: (ctx) => _pickDate(ctx, _flEta),
                      ),
                    ),
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _flMandays,
                        labelText: 'FL Man-days',
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                      ),
                    ),
                  ],
                ),
                // Row 10: Review Notes
                SizedBox(
                  width: dialogWidth,
                  child: CustomTextField(
                    controller: _reviewNotes,
                    labelText: 'Review Notes',
                    prefixIcon: Icons.notes_outlined,
                    maxLines: 2,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.brandGreen,
            foregroundColor: Colors.white,
          ),
          onPressed: _saving ? null : _save,
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Create'),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Import parsing helpers (isolate-safe and UI-independent).
//
// These mirror the Projects screen's top-level helpers but map raw rows onto
// the 20 production-grid template columns (client, show, shot ID, frames,
// tasks/department, status, etc.). They are top-level and chunk their work
// with event-loop yields so the worker remains cooperative while processing
// large files. The public entry points below run these helpers in isolates.
// ─────────────────────────────────────────────────────────────────────────────

String _normalizeHeaderT(String input) {
  return input
      .trim()
      .toLowerCase()
      .replaceAll(' ', '_')
      .replaceAll('-', '_')
      .replaceAll('.', '');
}

/// Words that identify an import header cell (used to locate the header row).
const Set<String> _importHeaderSignalWords = {
  's_no',
  'sno',
  'coordinator',
  'coord',
  'client',
  'show',
  'shot',
  'frame',
  'total',
  'artist',
  'level',
  'allocation',
  'eta',
  'wip',
  'manday',
  'consumed',
  'saved',
  'approved',
  'comment',
  'complexity',
  'department',
  'roto',
  'paint',
  'comp',
  'mm',
  'status',
  'note',
  'bid',
  'due',
  'date',
  'starting',
  'complete',
  'from',
  'description',
  'remarks',
  'start',
  'end',
};

int _importHeaderSignalScore(String normalized) {
  if (normalized.isEmpty) return 0;
  var score = 0;
  for (final word in _importHeaderSignalWords) {
    if (normalized == word) {
      score += 3;
    } else if (RegExp('(^|_)${RegExp.escape(word)}(_|\$)')
        .hasMatch(normalized)) {
      score += 2;
    } else if (normalized.contains(word)) {
      score += 1;
    }
  }
  return score;
}

/// Locates the real header row in an Excel sheet. Falls back to row 0.
int _findHeaderRowIndexT(List<List<Data?>> rows) {
  var bestIdx = 0;
  var bestScore = 0;
  for (var i = 0; i < rows.length; i++) {
    var score = 0;
    for (final cell in rows[i]) {
      score += _importHeaderSignalScore(
        _normalizeHeaderT(cell?.value?.toString() ?? ''),
      );
    }
    if (score > bestScore) {
      bestScore = score;
      bestIdx = i;
    }
  }
  return bestScore >= 12 ? bestIdx : 0;
}

/// Returns the real header line index in a CSV text, or -1 when the text is
/// data-only (no recognizable header row). Used by the paste parsers so
/// header-less pastes import every line as a data row.
int _findHeaderLineOrNoneT(List<String> lines) {
  var bestIdx = 0;
  var bestScore = 0;
  for (var i = 0; i < lines.length; i++) {
    var score = 0;
    for (final value in _splitCsvLineT(lines[i])) {
      score += _importHeaderSignalScore(_normalizeHeaderT(value));
    }
    if (score > bestScore) {
      bestScore = score;
      bestIdx = i;
    }
  }
  return bestScore >= 12 ? bestIdx : -1;
}

/// Locates the real header row in a CSV text (list of lines). Falls back to
/// line 0 when the text has no recognizable header (legacy file behavior).
int _findHeaderRowIndexLinesT(List<String> lines) {
  final idx = _findHeaderLineOrNoneT(lines);
  return idx < 0 ? 0 : idx;
}

/// Grid date cells are always MONTH + DAY ("Sep-01" = 1 Sep, "7/18" = 18 Jul)
/// with the year skipped in favour of the current one.
///
/// Real Excel date cells (`mmm-yy` serials) arrive as the 1st of a month whose
/// 2-digit year is really the day, and text cells ("7/18", "3/26", "Aug-28")
/// are month/day pairs. Both must be read by the day/month rule — a plain
/// parse turned "7/18" into July 2018 and every grid date rendered as a year.
String? _toGridIsoDateT(dynamic value) => excelEtaToIso(value);

/// Every date column (Shots Received Date, Delivered on, WIP ETA, ETA, FL ETA)
/// shares the same rule, so this is kept as an explicitly named alias.
String? _toGridEtaIsoDateT(dynamic value) => excelEtaToIso(value);

int _toIntValueT(dynamic value) {
  if (value == null) return 0;
  if (value is num) return value.toInt();
  return int.tryParse(value.toString().trim()) ?? 0;
}

double _toDoubleValueT(dynamic value) {
  if (value == null) return 0;
  if (value is num) return value.toDouble();
  return double.tryParse(value.toString().trim()) ?? 0;
}

List<String> _splitCsvLineT(String line) {
  final result = <String>[];
  final buffer = StringBuffer();
  var inQuotes = false;
  for (var i = 0; i < line.length; i++) {
    final ch = line[i];
    if (ch == '"') {
      if (inQuotes && i + 1 < line.length && line[i + 1] == '"') {
        buffer.write('"');
        i++;
      } else {
        inQuotes = !inQuotes;
      }
      continue;
    }
    if (ch == ',' && !inQuotes) {
      result.add(buffer.toString());
      buffer.clear();
      continue;
    }
    buffer.write(ch);
  }
  result.add(buffer.toString());
  return result;
}

/// Direct header → field mapping for the concern template. Keys are the
/// normalized template headers (lowercase, spaces/dashes → underscores);
/// values are the grid API field names.
const Map<String, String> _gridTemplateFieldMap = {
  'co_ordinator': 'coordinator',
  'month': 'month',
  'shots_received_date': 'shotsReceivedDate',
  'client_for_ref': 'clientForRef',
  'client': 'client',
  'show': 'show',
  'wip_eta': 'wipEta',
  'eta': 'eta',
  'shot_id': 'shotCode',
  'frames': 'frames',
  'tasks': 'tasks',
  'review_notes': 'reviewNotes',
  'status': 'status',
  'delivered_on': 'deliveredOn',
  'work_station': 'workStation',
  'shot_man_days': 'shotMandays',
  'approved_client_md': 'approvedClientMd',
  'fl_eta': 'flEta',
  'fl_man_days': 'flMandays',
};

/// Template column order fallback (col_N keys set by the parsers):
/// 0:S No 1:Co ordinator 2:Month 3:Shots Received Date 4:Client for Ref
/// 5:Client 6:Show 7:WIP ETA 8:ETA 9:Shot ID 10:Frames 11:Tasks
/// 12:Review Notes 13:Status 14:Delivered on 15:Work station
/// 16:Shot man-days 17:Approved Client MD 18:FL ETA 19:FL Man-days
const Map<String, int> _gridFieldColumnIndex = {
  'coordinator': 1,
  'month': 2,
  'shotsReceivedDate': 3,
  'clientForRef': 4,
  'client': 5,
  'show': 6,
  'wipEta': 7,
  'eta': 8,
  'shotCode': 9,
  'frames': 10,
  'tasks': 11,
  'reviewNotes': 12,
  'status': 13,
  'deliveredOn': 14,
  'workStation': 15,
  'shotMandays': 16,
  'approvedClientMd': 17,
  'flEta': 18,
  'flMandays': 19,
};

/// Maps one raw import row onto the production-grid API shape. Every field
/// is read directly from the matching concern template header; when a header
/// is missing, the template column position (col_N) is used as a fallback.
///
/// Nothing is validated, mapped or defaulted: whatever the spreadsheet cell
/// says is what gets uploaded, so the grid is a faithful copy of the file.
Map<String, dynamic> _toGridApiRowT(Map<String, dynamic> row) {
  dynamic valueFor(String field) {
    // 1) Direct header lookup (normalized template header name).
    for (final entry in _gridTemplateFieldMap.entries) {
      if (entry.value != field) continue;
      final headerValue = row[entry.key];
      if (headerValue != null && headerValue.toString().trim().isNotEmpty) {
        return headerValue;
      }
    }
    // 2) Positional fallback (col_N keys set by the parsers).
    final col = _gridFieldColumnIndex[field];
    if (col != null) {
      final colValue = row['col_$col'];
      if (colValue != null && colValue.toString().trim().isNotEmpty) {
        return colValue;
      }
    }
    return null;
  }

  String str(String field) => (valueFor(field) ?? '').toString().trim();

  return {
    'client': str('client'),
    'show': str('show'),
    'shotCode': str('shotCode'),
    'tasks': str('tasks'),
    'coordinator': str('coordinator'),
    'month': str('month'),
    'shotsReceivedDate': _toGridIsoDateT(valueFor('shotsReceivedDate')),
    'clientForRef': str('clientForRef'),
    'wipEta': _toGridEtaIsoDateT(valueFor('wipEta')),
    'eta': _toGridEtaIsoDateT(valueFor('eta')),
    'frames': _toIntValueT(valueFor('frames')),
    'reviewNotes': str('reviewNotes'),
    'status': str('status'),
    'deliveredOn': _toGridIsoDateT(valueFor('deliveredOn')),
    'workStation': str('workStation'),
    'shotMandays': _toDoubleValueT(valueFor('shotMandays')),
    'approvedClientMd': _toDoubleValueT(valueFor('approvedClientMd')),
    'flEta': _toGridEtaIsoDateT(valueFor('flEta')),
    'flMandays': _toDoubleValueT(valueFor('flMandays')),
  };
}

/// Number of rows processed between event-loop yields while parsing.
/// Keeps the UI thread (and the loader spinner) responsive on web, where
/// parsing runs on the main isolate.
const int _importYieldEvery = 40;

Future<void> _importYield() => Future<void>.delayed(Duration.zero);

class _GridParseResult {
  const _GridParseResult({
    required this.rows,
    this.physicalLines = 0,
    this.blankLines = 0,
    this.repeatedHeaderLines = 0,
    this.missingShotIdLines = 0,
  });

  /// Rows ready to send to the server in source-file order.
  final List<Map<String, dynamic>> rows;

  /// Data lines examined (header row excluded).
  final int physicalLines;

  /// Lines skipped because every cell was empty.
  final int blankLines;

  /// Retained for import-summary compatibility; repeated header-like rows are
  /// now imported as ordinary source rows.
  final int repeatedHeaderLines;

  /// Retained for import-summary compatibility; rows without a Shot ID are
  /// now imported.
  final int missingShotIdLines;

  int get skippedLines => blankLines + repeatedHeaderLines + missingShotIdLines;
}

/// Suffix describing lines that could not contain any data.
String _skippedLineSuffix(_GridParseResult result) {
  final reasons = <String>[
    if (result.blankLines > 0) '${result.blankLines} blank row(s)',
  ];
  if (reasons.isEmpty) return '';
  return ' · ${result.physicalLines} lines read, skipped ${reasons.join(', ')}';
}

/// Parses pasted CSV text into grid API rows, locating the header row and
/// mapping every column. Every physical line is kept — lines are never merged
/// by shot code. Yields to the event loop every [_importYieldEvery] rows.
Future<_GridParseResult> _parseGridCsvTextRowsAsync(
  String csvText, {
  void Function(int parsedRows)? onProgress,
}) async {
  final lines = const LineSplitter().convert(csvText.trim());
  if (lines.isEmpty) return const _GridParseResult(rows: []);

  final headerIndex = _findHeaderLineOrNoneT(lines);
  final hasHeader = headerIndex >= 0;
  final headers = hasHeader
      ? _splitCsvLineT(lines[headerIndex])
            .map(_normalizeHeaderT)
            .toList(growable: false)
      : const <String>[];
  final out = <Map<String, dynamic>>[];
  var processed = 0;
  var physical = 0;
  var blank = 0;

  // Data-only pastes (no header row) start at line 0; columns are mapped
  // positionally through `_gridFieldColumnIndex` inside `_toGridApiRowT`.
  for (var i = hasHeader ? headerIndex + 1 : 0; i < lines.length; i++) {
    if (++processed % _importYieldEvery == 0) {
      await _importYield();
      onProgress?.call(out.length);
    }
    physical++;
    final line = lines[i].trim();
    if (line.isEmpty) {
      blank++;
      continue;
    }
    final values = _splitCsvLineT(lines[i]);
    final raw = <String, dynamic>{};
    for (var c = 0; c < values.length; c++) {
      final value = values[c].trim();
      raw['col_$c'] = value;
      if (hasHeader && c < headers.length) {
        final key = headers[c];
        if (key.isNotEmpty) raw[key] = value;
      }
    }
    final apiRow = _toGridApiRowT(raw);
    // Retain the physical source row for traceability. Every source row is
    // uploaded and persisted independently, including repeated identities.
    apiRow['sourceRowRef'] = 'paste:${i + 1}';
    out.add(apiRow);
  }
  return _GridParseResult(
    rows: out,
    physicalLines: physical,
    blankLines: blank,
    repeatedHeaderLines: 0,
    missingShotIdLines: 0,
  );
}

/// Parses Excel bytes into grid API rows, yielding to the event loop around
/// the workbook decode and every [_importYieldEvery] data rows.
///
/// Keeps every physical line of the first sheet. Each row carries a
/// `sourceRowRef` of the form `Sheet1!12` (the line's row number inside the
/// workbook) so repeated shot/task/notes lines stay distinct server-side.
Future<_GridParseResult> _parseGridExcelRowsAsync(
  Uint8List bytes, {
  void Function(int parsedRows)? onProgress,
}) async {
  await _importYield();
  final excel = Excel.decodeBytes(bytes);
  await _importYield();
  if (excel.tables.isEmpty) return const _GridParseResult(rows: []);
  final sheetName = excel.tables.keys.first;
  final firstSheet = excel.tables.values.first;
  final rows = firstSheet.rows;
  if (rows.length < 2) return const _GridParseResult(rows: []);
  final headerIndex = _findHeaderRowIndexT(rows);
  final headers = rows[headerIndex]
      .map((c) => _normalizeHeaderT(c?.value?.toString() ?? ''))
      .toList();
  final out = <Map<String, dynamic>>[];
  var processed = 0;
  var physical = 0;
  var blank = 0;
  for (var i = headerIndex + 1; i < rows.length; i++) {
    if (++processed % _importYieldEvery == 0) {
      await _importYield();
      onProgress?.call(out.length);
    }
    physical++;
    final r = rows[i];
    if (r.every((c) => (c?.value?.toString().trim() ?? '').isEmpty)) {
      blank++;
      continue;
    }
    final raw = <String, dynamic>{};
    for (var c = 0; c < headers.length; c++) {
      final key = headers[c];
      final cell = c < r.length ? r[c] : null;
      raw['col_$c'] = cell?.value;
      if (key.isEmpty) continue;
      raw[key] = cell?.value;
    }
    final apiRow = _toGridApiRowT(raw);
    // Retain the physical source row for traceability. Every source row is
    // uploaded and persisted independently, including repeated identities.
    apiRow['sourceRowRef'] = '$sheetName!${i + 1}';
    out.add(apiRow);
  }
  return _GridParseResult(
    rows: out,
    physicalLines: physical,
    blankLines: blank,
    repeatedHeaderLines: 0,
    missingShotIdLines: 0,
  );
}

/// Parses CSV bytes into grid API rows, yielding to the event loop every
/// [_importYieldEvery] rows. Keeps every physical line.
Future<_GridParseResult> _parseGridCsvRowsAsync(
  Uint8List bytes, {
  void Function(int parsedRows)? onProgress,
}) async {
  final csv = utf8.decode(bytes, allowMalformed: true);
  final lines = const LineSplitter().convert(csv);
  if (lines.length < 2) return const _GridParseResult(rows: []);
  final headerIndex = _findHeaderRowIndexLinesT(lines);
  final headers = _splitCsvLineT(lines[headerIndex])
      .map(_normalizeHeaderT)
      .toList(growable: false);
  final out = <Map<String, dynamic>>[];
  var processed = 0;
  var physical = 0;
  var blank = 0;
  for (var i = headerIndex + 1; i < lines.length; i++) {
    if (++processed % _importYieldEvery == 0) {
      await _importYield();
      onProgress?.call(out.length);
    }
    physical++;
    final line = lines[i].trim();
    if (line.isEmpty) {
      blank++;
      continue;
    }
    final values = _splitCsvLineT(lines[i]);
    final raw = <String, dynamic>{};
    for (var c = 0; c < headers.length; c++) {
      final key = headers[c];
      final value = c < values.length ? values[c].trim() : null;
      raw['col_$c'] = value;
      if (key.isEmpty) continue;
      raw[key] = value;
    }
    final apiRow = _toGridApiRowT(raw);
    // Every physical line is kept. The same shot + department + review notes
    // may legitimately repeat (one line per element/submission, each with its
    // own Frames / ETA / man-days / Status), so lines are never merged here.
    // The source reference is provenance only; repeated source values remain
    // independent rows.
    apiRow['sourceRowRef'] = 'csv:${i + 1}';
    out.add(apiRow);
  }
  return _GridParseResult(
    rows: out,
    physicalLines: physical,
    blankLines: blank,
    repeatedHeaderLines: 0,
    missingShotIdLines: 0,
  );
}

/// Parses an imported file's bytes (Excel or CSV) into grid API rows,
/// yielding to the event loop while doing so.
Future<_GridParseResult> _parseGridFileRowsAsync(
  Uint8List bytes,
  String extension, {
  void Function(int parsedRows)? onProgress,
}) async {
  if (extension == 'xlsx' ||
      extension == 'xls' ||
      extension == 'xlsm' ||
      extension == 'xlsb' ||
      extension == 'ods') {
    return _parseGridExcelRowsAsync(bytes, onProgress: onProgress);
  }
  if (extension == 'csv') {
    return _parseGridCsvRowsAsync(bytes, onProgress: onProgress);
  }
  throw Exception('Unsupported format: .$extension');
}

/// HTTP POST to the grid import endpoint using `package:http`
/// directly (independent of the `ApiController` singleton).
Future<Map<String, dynamic>> _postBulkUpsertT(
  String baseUrl,
  String endpoint,
  String? token,
  List<Map<String, dynamic>> rows,
) async {
  final uri = Uri.parse('$baseUrl$endpoint');
  final response = await http
      .post(
        uri,
        headers: <String, String>{
          'Content-Type': 'application/json',
          'Accept': 'application/json',
          if (token != null && token.isNotEmpty)
            'Authorization': 'Bearer $token',
        },
        body: jsonEncode(<String, dynamic>{'rows': rows}),
      )
      .timeout(const Duration(seconds: 180));
  if (response.statusCode >= 200 && response.statusCode < 300) {
    final decoded = jsonDecode(response.body);
    if (decoded is Map<String, dynamic>) return decoded;
    return <String, dynamic>{};
  }
  throw Exception(
    'Bulk upsert failed (${response.statusCode}): ${response.body}',
  );
}

/// Uploads parsed grid rows to the import endpoint in 100-row chunks
/// (async HTTP — naturally yields between chunks). Returns a summary map:
/// total / created / updated / errors / notes.
Future<Map<String, dynamic>> _saveParsedRowsAsync(
  List<Map<String, dynamic>> rows,
  String baseUrl,
  String endpoint,
  String? token, {
  void Function(int chunkDone, int chunkTotal)? onChunk,
}) async {
  var created = 0;
  var updated = 0;
  final errors = <String>[];
  final notes = <String>[];
  const chunkSize = 100;
  final chunkTotal = (rows.length / chunkSize).ceil();
  var chunkDone = 0;
  for (var i = 0; i < rows.length; i += chunkSize) {
    final end = (i + chunkSize).clamp(0, rows.length);
    final resp = await _postBulkUpsertT(
      baseUrl,
      endpoint,
      token,
      rows.sublist(i, end),
    );
    created += (resp['created'] as int?) ?? 0;
    updated += (resp['updated'] as int?) ?? 0;
    chunkDone++;
    onChunk?.call(chunkDone, chunkTotal);
    for (final e in (resp['errors'] as List<dynamic>?) ?? const <dynamic>[]) {
      if (errors.length < 100) errors.add(e.toString());
    }
    for (final n in (resp['notes'] as List<dynamic>?) ?? const <dynamic>[]) {
      if (notes.length < 100) notes.add(n.toString());
    }
  }

  return <String, dynamic>{
    'total': rows.length,
    'created': created,
    'updated': updated,
    'errors': errors,
    'notes': notes,
  };
}

/// Isolate entry point for file parsing. Only sendable values cross the
/// isolate boundary; the result is converted back to [_GridParseResult] on
/// the UI isolate after the worker completes.
Future<Map<String, dynamic>> _parseGridFileInIsolate(
  Map<String, dynamic> args,
) async {
  final result = await _parseGridFileRowsAsync(
    args['bytes'] as Uint8List,
    args['extension'] as String,
  );
  return _gridParseResultToMap(result);
}

/// Isolate entry point for pasted CSV parsing.
Future<Map<String, dynamic>> _parseGridCsvTextInIsolate(
  Map<String, dynamic> args,
) async {
  final result = await _parseGridCsvTextRowsAsync(args['csvText'] as String);
  return _gridParseResultToMap(result);
}

Map<String, dynamic> _gridParseResultToMap(_GridParseResult result) => {
  'rows': result.rows,
  'physicalLines': result.physicalLines,
  'blankLines': result.blankLines,
  'repeatedHeaderLines': result.repeatedHeaderLines,
  'missingShotIdLines': result.missingShotIdLines,
};

_GridParseResult _gridParseResultFromMap(Map<String, dynamic> value) {
  return _GridParseResult(
    rows: List<Map<String, dynamic>>.from(value['rows'] as List? ?? const []),
    physicalLines: value['physicalLines'] as int? ?? 0,
    blankLines: value['blankLines'] as int? ?? 0,
    repeatedHeaderLines: value['repeatedHeaderLines'] as int? ?? 0,
    missingShotIdLines: value['missingShotIdLines'] as int? ?? 0,
  );
}

/// Isolate entry point for chunked upload.
Future<Map<String, dynamic>> _saveParsedRowsInIsolate(
  Map<String, dynamic> args,
) {
  return _saveParsedRowsAsync(
    List<Map<String, dynamic>>.from(args['rows'] as List),
    args['baseUrl'] as String,
    args['endpoint'] as String,
    args['token'] as String?,
  );
}

Future<Map<String, dynamic>> _deleteGridRowInIsolate(
  Map<String, dynamic> args,
) {
  return _gridHttpRequestInIsolate(
    baseUrl: args['baseUrl'] as String,
    endpoint: args['endpoint'] as String,
    token: args['token'] as String?,
    method: 'DELETE',
  );
}

Future<Map<String, dynamic>> _bulkDeleteGridRowsInIsolate(
  Map<String, dynamic> args,
) {
  return _gridHttpRequestInIsolate(
    baseUrl: args['baseUrl'] as String,
    endpoint: args['endpoint'] as String,
    token: args['token'] as String?,
    method: 'POST',
    body: <String, dynamic>{'gridIds': args['gridIds']},
  );
}

Future<Map<String, dynamic>> _gridHttpRequestInIsolate({
  required String baseUrl,
  required String endpoint,
  required String? token,
  required String method,
  Map<String, dynamic>? body,
}) async {
  final request = http.Request(method, Uri.parse('$baseUrl$endpoint'))
    ..headers.addAll(<String, String>{
      'Accept': 'application/json',
      if (body != null) 'Content-Type': 'application/json',
      if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
    });
  if (body != null) request.body = jsonEncode(body);

  final client = http.Client();
  late final http.Response response;
  try {
    response = await client.send(request).then(http.Response.fromStream);
  } finally {
    client.close();
  }
  final decoded = response.body.isEmpty
      ? <String, dynamic>{}
      : jsonDecode(response.body);
  if (response.statusCode >= 200 && response.statusCode < 300) {
    return decoded is Map<String, dynamic>
        ? decoded
        : <String, dynamic>{'success': true};
  }
  return <String, dynamic>{
    'success': false,
    'error': 'Request failed (${response.statusCode}): ${response.body}',
  };
}
