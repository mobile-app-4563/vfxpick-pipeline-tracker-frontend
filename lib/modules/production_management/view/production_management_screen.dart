import 'dart:async';
import 'dart:convert';

import 'package:excel/excel.dart' hide Border;
import 'package:file_picker/file_picker.dart';
import 'package:file_saver/file_saver.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

import '../../../core/constants/api_constants.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/providers/access_provider.dart';
import '../../../core/services/api_controller.dart';
import '../../../core/services/grid_session_store.dart';
import '../../../core/services/presence_service.dart';
import '../../../core/services/production_service.dart';
import '../../../core/services/team_service.dart';
import '../../../core/utils/cost_range.dart';
import '../../../core/utils/excel_date_utils.dart';
import '../../../core/utils/excel_export_utils.dart';
import '../../../core/utils/grid_filter_utils.dart';
import '../../../core/utils/size_config.dart';
import '../../../shared/widgets/currency_dropdown.dart';
import '../../../shared/widgets/custom_dropdown.dart';
import '../../../shared/widgets/custom_text_field.dart';
import '../../../shared/widgets/glass_container.dart';
import '../../../shared/widgets/sheet_grid/grid_page_chrome.dart';
import '../../../shared/widgets/sheet_grid/sheet_grid.dart';
import '../../auth/controller/auth_controller.dart';
import '../utils/grid_department_mapper.dart';

/// Status values accepted by the backend `shots.status` ENUM (also used for
/// the grid's Client Status column, the create dialog and import normalization).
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

/// Fixed filter options for the grid's Client Status column (blank rows are matched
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
  'Client Status',
  'Delivered on',
  'Work station',
  'Shot man-days',
  'Approved Client MD',
  'FL ETA',
  'FL Man-days',
  'Client Approved Cost',
  'Currency',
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

/// Grid id shared with the backend (presence socket + change history).
const String _gridId = 'production';

/// The template columns, in on-screen order.
const List<String> _gridKeys = [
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
  'clientApprovedCost',
  'currency',
];

const Set<String> _dateColumnKeys = {
  'shotsReceivedDate',
  'wipEta',
  'eta',
  'deliveredOn',
  'flEta',
};

const Set<String> _decimalColumnKeys = {
  'shotMandays',
  'approvedClientMd',
  'flMandays',
};

const Set<String> _integerColumnKeys = {'sNo', 'frames'};

/// Production Management screen.
///
/// Shows the full grid matching the "excel Jan - dec format"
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

  // ─── Grid data ────────────────────────────────────────────────────────────
  // Hybrid pagination: the server sends one page of [_pageSize] rows (in
  // grid order: newest package first, S.No inside each package) and the
  // grid scrolls that page virtually, so a 10k-row sheet never has to load
  // at once. The pager in the status bar moves between pages; the Filters
  // dialog filters on the server across every page. S.No always comes from
  // the server (the row's position in its package), so it never changes
  // with the page or a filter.
  List<Map<String, dynamic>> _rows = [];
  int _page = 0;
  int _pageSize = 500;
  int _total = 0;
  static const List<int> _pageSizes = [250, 500, 1000];
  bool _isLoading = true;
  String? _loadError;
  bool _isSyncing = false;
  bool _isExporting = false;
  // Bumped on every load so a slow response for an older filter set can
  // never overwrite the rows of a newer one.
  int _loadGeneration = 0;
  // Filter edits can arrive in bursts (the mobile filter sheet reports every
  // column one by one); they're coalesced into a single backend request.
  Timer? _filterDebounce;

  // ─── Spreadsheet grid ─────────────────────────────────────────────────────
  late final SheetController _sheet =
      SheetController(
          columns: _sheetColumns(),
          onCommit: _onSheetCommit,
          createDraftRow: _newDraftRow,
        )
        // Rows are grouped by their package (never by the Show text or the
        // Shot ID); sorting runs inside each package, so S.No 1 of one
        // package never mixes with S.No 1 of another.
        ..groupOf = _packageKeyOf
        ..groupLabel = _packageLabel
        ..groupScopedSortKeys = const {'sNo'};
  // Live presence: other users' cursors, cell locks, rows they save.
  GridPresenceClient? _presence;
  StreamSubscription<PresenceRowUpdate>? _rowUpdateSub;
  StreamSubscription<String>? _rowsChangedSub;
  int _draftSeq = 0;
  String _userId = '';
  String? _userRole;
  // When on, every edit is sent to the server at once instead of waiting
  // for Sync. Coordinator assignments always save at once.
  bool _autoSave = false;
  // Drafts being created on the server right now, and drafts the server
  // refused (by a signature of their values, so they retry once edited).
  final Set<String> _draftsInFlight = {};
  final Map<String, String> _draftRefusedAt = {};
  // Another user changed rows while a cell editor was open: reload once the
  // editor closes, so the typed value is never lost.
  bool _reloadWhenIdle = false;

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

  /// Checked rows that exist on the server (draft rows are discarded on
  /// Refresh, never deleted).
  Set<String> get _selectedGridIds =>
      _sheet.checkedRowIds.where((id) => !_isDraftId(id)).toSet();

  // Show/hide the spreadsheet-style cell borders on the grid (toggled via the
  // "Cell Borders" button in the toolbar). On by default to match the Excel
  // template look.
  bool _showCellBorders = true;

  // ─── Pending (unsynced) edits ─────────────────────────────────────────────
  // shotId -> {fieldKey: value} — cells edited but not yet synced (amber
  // corner in the grid). Sync sends them; Auto-save sends them at once.
  final Map<String, Map<String, dynamic>> _pendingEdits = {};
  // shotId -> {fieldKey: server value} for every pending cell, so editing a
  // cell back to what the server holds clears its pending marker, and a
  // refused cell can be shown with the server's value again.
  final Map<String, Map<String, Object?>> _serverValues = {};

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
  Set<String> _currencyChips = {};

  // Client Approved Cost range (inclusive), always within one currency.
  String _costMin = '';
  String _costMax = '';
  String? _costCurrency;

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
    _sheet.isDirty = (rowId, key) =>
        _pendingEdits[rowId]?.containsKey(key) ?? false;
    final me = context.read<AuthController>().currentUser;
    _userId = me?.userId ?? '';
    _userRole = me?.role;
    // Any grid change (edits, new rows) is worth saving for a reload.
    _sheet.addListener(_scheduleSessionSave);
    // Inserted rows are saved once filled in and left; deferred reloads run
    // once the cell editor closes.
    _sheet.addListener(_onSheetChanged);
    // Restore the last session (filters, unsynced edits, new rows) before
    // the first load so the rows come back exactly as the user left them.
    _restoreSession().whenComplete(() {
      _sessionReady = true;
      if (mounted) {
        _loadGrid();
        _sheet.clearSelection();
      }
    });
    _loadCoordinatorNames();
    _loadCurrencies();
    // Delete options (row delete + bulk delete) follow the per-department
    // delete switch — every user whose department has it enabled gets them.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final user = context.read<AuthController>().currentUser;
      final access = context.read<AccessProvider>();
      final presence = GridPresenceClient(grid: _gridId)..connect();
      _rowUpdateSub = presence.rowUpdates.listen(_onRemoteRowUpdate);
      _rowsChangedSub = presence.rowsChanged.listen(_onRemoteRowsChanged);
      setState(() {
        _presence = presence;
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

  /// Refreshes the Currency column's dropdown from the database.
  Future<void> _loadCurrencies() async {
    final response = await _productionService.getCurrencies();
    if (!mounted) return;
    if (response['success'] != true) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Couldn’t load currencies: ${response['error']}')),
      );
      return;
    }
    _sheet.setColumns(_sheetColumns());
  }

  Future<void> _addCurrency() async {
    final added = await showAddCurrencyDialog(context);
    if (added == null || !mounted) return;
    _sheet.setColumns(_sheetColumns());
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('$added is available in the Currency column.')),
    );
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
      _sheet.setColumns(_sheetColumns());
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
    _rowUpdateSub?.cancel();
    _rowsChangedSub?.cancel();
    _presence?.dispose();
    _sheet.removeListener(_scheduleSessionSave);
    _sheet.removeListener(_onSheetChanged);
    if (_userId.isNotEmpty && _sessionReady) {
      GridSessionStore.save(_sessionKey, _sessionJson());
      GridSessionStore.flush(_sessionKey);
    }
    _sheet.dispose();
    _csvPasteController.dispose();
    _filterDebounce?.cancel();
    super.dispose();
  }

  /// (Re)loads the current page with the Filters-dialog filters applied on
  /// the server. Unsynced edits stay on top of the fresh server values (they
  /// are keyed by row id, so rows inserted or deleted by others never move
  /// them), and the grid keeps its scroll position, column filters, sorting
  /// and the selected cell's row.
  Future<void> _loadGrid({bool reset = false}) async {
    if (!mounted) return;
    _reloadWhenIdle = false;
    if (reset) _page = 0;
    final generation = ++_loadGeneration;
    setState(() {
      // Only the very first load replaces the grid with a loader.
      _isLoading = _rows.isEmpty;
      _loadError = null;
    });
    var response = await _productionService.getProductionGrid(
      filters: _filterPayload(),
      limit: _pageSize,
      offset: _page * _pageSize,
    );
    // The page ran past the end (rows were deleted): show the last page.
    final total = (response['total'] as num?)?.toInt() ?? 0;
    if (response['success'] == true &&
        _page > 0 &&
        _page * _pageSize >= total) {
      _page = total == 0 ? 0 : (total - 1) ~/ _pageSize;
      response = await _productionService.getProductionGrid(
        filters: _filterPayload(),
        limit: _pageSize,
        offset: _page * _pageSize,
      );
    }
    if (!mounted || generation != _loadGeneration) return;
    if (response['success'] != true) {
      setState(() {
        _isLoading = false;
        _loadError = (response['error'] ?? 'Failed to load production grid')
            .toString();
      });
      return;
    }
    final rows = List<Map<String, dynamic>>.from(response['rows'] ?? const []);
    for (final row in rows) {
      final id = row['shotId']?.toString() ?? '';
      final pending = _pendingEdits[id];
      if (pending == null) continue;
      final server = _serverValues.putIfAbsent(id, () => {});
      pending.forEach((key, value) {
        server[key] = _cellValue(key, row[key]);
        row[key] = value;
      });
    }
    setState(() {
      _isLoading = false;
      _rows = rows;
      _total = (response['total'] as num?)?.toInt() ?? rows.length;
    });
    _sheet.setColumns(_sheetColumns());
    _sheet.setRows(rows.map(_toSheetRow).toList());
    if (reset) _sheet.clearSelection();
  }

  void _goToPage(int page) {
    final last = _total == 0 ? 0 : (_total - 1) ~/ _pageSize;
    final next = page.clamp(0, last);
    if (next == _page) return;
    setState(() => _page = next);
    _scheduleSessionSave();
    _loadGrid();
    _sheet.clearSelection();
  }

  /// Another user saved a row: show their values in place (this user's own
  /// unsynced cells are kept).
  void _onRemoteRowUpdate(PresenceRowUpdate update) {
    if (!mounted) return;
    final keep = _pendingEdits[update.rowId]?.keys.toSet() ?? <String>{};
    final values = _toSheetRow({...update.row, 'shotId': update.rowId}).values
      ..remove('sNo');
    _sheet.replaceRowValues(update.rowId, values, keepKeys: keep);
    final index = _rows.indexWhere((r) => r['shotId'] == update.rowId);
    if (index != -1) {
      update.row.forEach((key, value) {
        if (key != 'sNo' && !keep.contains(key)) _rows[index][key] = value;
      });
    }
  }

  /// Another user inserted or deleted rows (S.No in that package changed):
  /// reload so everyone sees the new numbering. Safe with unsaved work:
  /// pending edits are keyed by row id and re-applied, drafts are kept, and
  /// the selection follows its row. While a cell editor is open the reload
  /// waits until it closes.
  void _onRemoteRowsChanged(String byName) {
    if (!mounted) return;
    if (_sheet.editing != null) {
      _reloadWhenIdle = true;
      return;
    }
    _loadGrid();
  }

  /// Grid listener: deferred reloads, and saving inserted rows.
  void _onSheetChanged() {
    if (!mounted) return;
    if (_reloadWhenIdle && _sheet.editing == null && !_isLoading) {
      _reloadWhenIdle = false;
      scheduleMicrotask(_loadGrid);
    }
    for (final draft in _sheet.drafts) {
      if (_draftIsPositioned(draft) && _draftReadyToSave(draft)) {
        scheduleMicrotask(() => _saveInsertedDraft(draft));
      }
    }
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
      'currency': _currencyChips.toList(),
    }..removeWhere((_, values) => values.isEmpty);
    return {
      if (_departmentFilter != _allDepartmentOption)
        'department': _departmentFilter,
      if (text.isNotEmpty) 'text': text,
      if (chips.isNotEmpty) 'chips': chips,
      'cost': ?costFilterPayload(_costMin, _costMax, _costCurrency),
    };
  }

  /// Re-fetches once filter changes settle.
  void _onFiltersChanged() {
    _filterDebounce?.cancel();
    _filterDebounce = Timer(const Duration(milliseconds: 250), () {
      if (!mounted) return;
      _scheduleSessionSave();
      _loadGrid(reset: true);
    });
  }

  /// Sets every Filters-dialog field from a [_filterPayload]-shaped map.
  void _applyFilterPayload(Map<String, dynamic> payload) {
    final text = payload['text'] is Map
        ? Map<String, dynamic>.from(payload['text'] as Map)
        : const <String, dynamic>{};
    final chips = payload['chips'] is Map
        ? Map<String, dynamic>.from(payload['chips'] as Map)
        : const <String, dynamic>{};
    String t(String key) => (text[key] ?? '').toString();
    Set<String> c(String key) => chips[key] is List
        ? (chips[key] as List).map((e) => e.toString()).toSet()
        : <String>{};
    _shotIdFilter = t('shotCode');
    _clientForRefFilter = t('clientForRef');
    _clientFilter = t('client');
    _showFilter = t('show');
    _reviewNotesFilter = t('reviewNotes');
    _framesFilter = t('frames');
    _shotsReceivedDateFilter = t('shotsReceivedDate');
    _wipEtaFilter = t('wipEta');
    _etaFilter = t('eta');
    _deliveredOnFilter = t('deliveredOn');
    _flEtaFilter = t('flEta');
    _shotMandaysFilter = t('shotMandays');
    _approvedClientMdFilter = t('approvedClientMd');
    _flMandaysFilter = t('flMandays');
    _reviewNotesChips = c('reviewNotes');
    _statusChips = c('status');
    _tasksChips = c('tasks');
    _coordinatorChips = c('coordinator');
    _workStationChips = c('workStation');
    _monthChips = c('month');
    _currencyChips = c('currency');
    final cost = payload['cost'] is Map ? payload['cost'] as Map : const {};
    _costMin = (cost['min'] ?? '').toString();
    _costMax = (cost['max'] ?? '').toString();
    _costCurrency = cost['currency']?.toString();
    _departmentFilter =
        (payload['department'] ?? _allDepartmentOption).toString();
  }

  /// The Filters-dialog filters as removable chips.
  List<ActiveFilter> _activeFilterChips() {
    final payload = _filterPayload();
    String label(String key) => _sheet.column(key)?.label ?? key;
    void remove(void Function(Map<String, dynamic> p) edit) {
      final next = _filterPayload();
      edit(next);
      setState(() => _applyFilterPayload(next));
      _onFiltersChanged();
    }

    return [
      if (payload['department'] != null)
        ActiveFilter(
          label: 'Department',
          value: payload['department'].toString(),
          onRemove: () => remove((p) => p.remove('department')),
        ),
      if (payload['cost'] != null)
        ActiveFilter(
          label: 'Client Approved Cost',
          value: costRangeLabel(payload['cost'] as Map),
          onRemove: () => remove((p) => p.remove('cost')),
        ),
      for (final e in ((payload['chips'] as Map?) ?? const {}).entries)
        ActiveFilter(
          label: label(e.key.toString()),
          value: (e.value as List).join(', '),
          onRemove: () => remove((p) => (p['chips'] as Map).remove(e.key)),
        ),
      for (final e in ((payload['text'] as Map?) ?? const {}).entries)
        ActiveFilter(
          label: label(e.key.toString()),
          value: '“${e.value}”',
          onRemove: () => remove((p) => (p['text'] as Map).remove(e.key)),
        ),
    ];
  }

  void _clearAllFilters() {
    setState(() => _applyFilterPayload(const {}));
    _onFiltersChanged();
  }

  // ─── Session persistence (survives a page reload) ─────────────────────────
  String get _sessionKey => 'production.$_userId';

  // False until the stored session was read, so an early grid change can't
  // overwrite it with an empty one.
  bool _sessionReady = false;

  Map<String, dynamic> _sessionJson() => {
    'filters': _filterPayload(),
    'pending': _pendingEdits,
    'server': _serverValues,
    'drafts': [
      for (final d in _sheet.drafts)
        {
          'id': d.id,
          'values': d.values,
          'anchorId': d.anchorId,
          'above': d.anchorAbove,
          if (d.data is Map) 'data': d.data,
        },
    ],
    'page': _page,
    'pageSize': _pageSize,
    'draftSeq': _draftSeq,
    'autoSave': _autoSave,
    'borders': _showCellBorders,
  };

  void _scheduleSessionSave() {
    if (_userId.isEmpty || !_sessionReady) return;
    GridSessionStore.save(_sessionKey, _sessionJson());
  }

  Future<void> _restoreSession() async {
    if (_userId.isEmpty) return;
    final session = await GridSessionStore.load(_sessionKey);
    if (session == null || !mounted) return;
    Map<String, Map<String, T>> nested<T>(Object? raw) => {
      if (raw is Map)
        for (final e in raw.entries)
          if (e.value is Map)
            e.key.toString(): Map<String, T>.from(e.value as Map),
    };
    setState(() {
      if (session['filters'] is Map) {
        _applyFilterPayload(Map<String, dynamic>.from(session['filters']));
      }
      _pendingEdits
        ..clear()
        ..addAll(nested<dynamic>(session['pending']));
      _serverValues
        ..clear()
        ..addAll(nested<Object?>(session['server']));
      _draftSeq = (session['draftSeq'] as num?)?.toInt() ?? _draftSeq;
      _autoSave = session['autoSave'] == true;
      _showCellBorders = session['borders'] != false;
      _page = (session['page'] as num?)?.toInt() ?? 0;
      final size = (session['pageSize'] as num?)?.toInt();
      if (size != null && _pageSizes.contains(size)) _pageSize = size;
    });
    final drafts = session['drafts'];
    if (drafts is List) {
      _sheet.addDraftRows([
        for (final d in drafts)
          if (d is Map && d['values'] is Map)
            SheetRow(
                id: d['id'].toString(),
                isDraft: true,
                values: Map<String, Object?>.from(d['values'] as Map),
                data: d['data'] is Map
                    ? Map<String, dynamic>.from(d['data'] as Map)
                    : null,
              )
              ..anchorId = d['anchorId']?.toString()
              ..anchorAbove = d['above'] == true,
      ]);
    }
    final restored = _pendingEditCount + _sheet.drafts.length;
    if (restored > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Restored $restored unsynced change(s) from your last session. '
            'Sync to save them.',
          ),
        ),
      );
    }
  }

  // ─── Helpers ──────────────────────────────────────────────────────────────
  static bool _isDraftId(String id) => id.startsWith('draft-');

  bool get _hasPendingEdits =>
      _pendingEdits.isNotEmpty || _sheet.drafts.isNotEmpty;

  int get _pendingEditCount =>
      _pendingEdits.values.fold<int>(0, (sum, updates) => sum + updates.length);

  /// A blank row the grid adds when a paste or fill runs past the last row.
  /// It is created on the server by Sync once it has a Shot ID and Tasks.
  /// Only users whose department may import/create rows get new rows.
  SheetRow? _newDraftRow() => _importEnabled
      ? SheetRow(id: 'draft-${++_draftSeq}', isDraft: true, values: {})
      : null;

  /// A grid row (API json) as the spreadsheet stores it: dates as ISO,
  /// numbers as numbers, blanks as null.
  SheetRow _toSheetRow(Map<String, dynamic> r) => SheetRow(
    id: (r['shotId'] ?? '').toString(),
    values: {for (final key in _gridKeys) key: _cellValue(key, r[key])},
    data: r,
  );

  static Object? _cellValue(String key, Object? raw) {
    if (SheetValues.isBlank(raw)) return null;
    if (_integerColumnKeys.contains(key)) {
      return SheetValues.asNum(raw)?.toInt() ?? raw.toString();
    }
    if (_decimalColumnKeys.contains(key)) {
      return SheetValues.asNum(raw)?.toDouble() ?? raw.toString();
    }
    if (_dateColumnKeys.contains(key)) {
      final d = SheetValues.asDate(raw);
      return d == null ? raw.toString() : SheetValues.isoDate(d);
    }
    return raw.toString().trim();
  }

  /// A stored cell value as `/grid/sync` expects it.
  static String _apiValue(Object? value) {
    if (value == null) return '';
    if (value is num) return SheetValues.formatNumber(value);
    return value.toString();
  }

  /// Every committed grid change lands here (edit, paste, fill, bulk edit,
  /// replace, undo/redo). Cells become pending edits for Sync; coordinator
  /// cells — and every cell while Auto-save is on — are saved at once.
  Future<SheetCommitResult> _onSheetCommit(SheetChangeBatch batch) async {
    final toSend = <String, Map<String, dynamic>>{};
    setState(() {
      for (final c in batch.changes) {
        if (_isDraftId(c.rowId)) continue; // new rows are created on Sync
        final server = _serverValues.putIfAbsent(c.rowId, () => {});
        if (!server.containsKey(c.key)) server[c.key] = c.oldValue;
        final pending = _pendingEdits.putIfAbsent(c.rowId, () => {});
        if (SheetValues.same(server[c.key], c.newValue)) {
          pending.remove(c.key);
          server.remove(c.key);
        } else {
          pending[c.key] = _apiValue(c.newValue);
          if (_autoSave || c.key == 'coordinator') {
            (toSend[c.rowId] ??= {})[c.key] = _apiValue(c.newValue);
          }
        }
        if (pending.isEmpty) _pendingEdits.remove(c.rowId);
        if (server.isEmpty) _serverValues.remove(c.rowId);
        final index = _rows.indexWhere((r) => r['shotId'] == c.rowId);
        if (index != -1) _rows[index][c.key] = c.newValue;
      }
    });
    if (toSend.isEmpty) return const SheetCommitResult.ok();
    final refused = await _pushEdits(
      toSend,
      source: batch.source.name,
      batchId: batch.id,
    );
    return SheetCommitResult([for (final r in refused) r.failure]);
  }

  /// Sends `{gridId: {field: value}}` to `/grid/sync`. Cells the server took
  /// stop being pending. Refused cells (invalid value, or another user is
  /// editing them) are returned with the server value to show again, and
  /// also stop being pending.
  Future<List<({SheetCommitFailure failure, Object? serverValue})>>
  _pushEdits(
    Map<String, Map<String, dynamic>> updates, {
    String? source,
    String? batchId,
  }) async {
    final ids = updates.keys.toList();
    final response = await _productionService.syncProductionGrid(
      [
        for (final id in ids) {'shotId': id, 'updates': updates[id]},
      ],
      source: source,
      batchId: batchId,
    );
    final refused = <({SheetCommitFailure failure, Object? serverValue})>[];
    void refuse(String id, String key, String message) => refused.add((
      failure: SheetCommitFailure(id, key, message),
      serverValue: _serverValues[id]?[key],
    ));

    if (response['success'] != true) {
      final message = (response['error'] ?? 'Save failed').toString();
      for (final id in ids) {
        for (final key in updates[id]!.keys) {
          refuse(id, key, message);
        }
      }
    } else {
      for (final e in (response['cellErrors'] as List?) ?? const []) {
        if (e is! Map) continue;
        refuse(
          (e['shotId'] ?? '').toString(),
          (e['field'] ?? '').toString(),
          (e['error'] ?? 'Refused by the server').toString(),
        );
      }
      for (final e in (response['errors'] as List?) ?? const []) {
        if (e is! Map) continue;
        final index = (e['row'] as num?)?.toInt();
        final id =
            e['shotId']?.toString() ??
            (index != null && index < ids.length ? ids[index] : null);
        if (id == null || !updates.containsKey(id)) continue;
        for (final key in updates[id]!.keys) {
          refuse(id, key, (e['error'] ?? 'Save failed').toString());
        }
      }
    }
    if (!mounted) return refused;
    setState(() {
      for (final id in ids) {
        final pending = _pendingEdits[id];
        for (final entry in updates[id]!.entries) {
          // A cell edited again while this request ran stays pending.
          if (pending != null && pending[entry.key] == entry.value) {
            pending.remove(entry.key);
            _serverValues[id]?.remove(entry.key);
          }
        }
        if (pending != null && pending.isEmpty) _pendingEdits.remove(id);
        if (_serverValues[id]?.isEmpty ?? false) _serverValues.remove(id);
      }
    });
    _scheduleSessionSave();
    return refused;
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
        _monthChips.length +
        _currencyChips.length;
    if (costFilterPayload(_costMin, _costMax, _costCurrency) != null) count++;
    return count;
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
        initialCurrencyChips: _currencyChips,
        initialCostMin: _costMin,
        initialCostMax: _costMax,
        initialCostCurrency: _costCurrency,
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
      _currencyChips = result.currencyChips;
      _costMin = result.costMin;
      _costMax = result.costMax;
      _costCurrency = result.costCurrency;
    });
  }

  // ─── Packages, S.No and inserting rows ───────────────────────────────────
  // A row's identity is its grid id (`shotId`); S.No is only its display
  // position inside its package. Saves, bulk edits, deletes, history and
  // presence all use the id, so inserting a row (which renumbers the rows
  // below it in that package) never redirects anybody's edit.

  /// Grid fields every row of a package shares; copied into inserted rows.
  static const List<String> _packageFieldKeys = [
    'coordinator',
    'month',
    'shotsReceivedDate',
    'clientForRef',
    'client',
    'show',
  ];

  static Map<String, dynamic>? _dataOf(SheetRow row) =>
      row.data is Map ? Map<String, dynamic>.from(row.data as Map) : null;

  /// Group key of a row: its package id (drafts carry their package too).
  static String? _packageKeyOf(SheetRow row) =>
      _dataOf(row)?['packageId']?.toString();

  static int? _packageIdOf(SheetRow row) {
    final id = _dataOf(row)?['packageId'];
    return id is num ? id.toInt() : int.tryParse(id?.toString() ?? '');
  }

  SheetGroupLabel _packageLabel(String key, List<SheetRow> rows) {
    final sample = rows.isEmpty ? null : rows.first;
    final data = sample == null ? null : _dataOf(sample);
    final name =
        (data?['packageName'] ?? sample?.values['show'] ?? '').toString();
    final client = (sample?.values['client'] ?? '').toString();
    final received = SheetValues.asDate(data?['packageReceivedDate']);
    final saved = rows.where((r) => !r.isDraft).length;
    final inPackage = (data?['packageRows'] as num?)?.toInt() ?? saved;
    final drafts = rows.length - saved;
    return SheetGroupLabel(
      title: name.isEmpty ? 'Package $key' : name,
      subtitle: [
        if (client.isNotEmpty) client,
        if (received != null) 'Received ${displayDate(received)}',
        saved == inPackage
            ? '$inPackage row${inPackage == 1 ? '' : 's'}'
            : '$saved of $inPackage rows here',
        if (drafts > 0) '$drafts new (unsaved)',
      ].join('  ·  '),
    );
  }

  /// The shared package fields of [row], for a row inserted next to it.
  Map<String, Object?> _packageValuesOf(SheetRow row) => {
    for (final key in _packageFieldKeys)
      if (!SheetValues.isBlank(row.values[key])) key: row.values[key],
  };

  Map<String, dynamic> _packageDataOf(SheetRow row) {
    final data = _dataOf(row) ?? const {};
    return {
      'packageId': data['packageId'],
      'packageName': data['packageName'],
      'packageReceivedDate': data['packageReceivedDate'],
      'packageRows': data['packageRows'],
    };
  }

  /// Inserted drafts (next to a row, or into a package) are saved on their
  /// own; paste/fill drafts past the last row still wait for Sync.
  static bool _draftIsPositioned(SheetRow draft) =>
      draft.anchorId != null || _packageIdOf(draft) != null;

  static String _draftSignature(SheetRow draft) => jsonEncode({
    for (final key in _gridKeys)
      if (!SheetValues.isBlank(draft.values[key])) key: '${draft.values[key]}',
  });

  /// A draft is saved once it has a Shot ID and Tasks and the user has left
  /// the row — so an accidental "Insert row" never shifts everybody's S.No,
  /// and nobody's screen re-shifts while the row is still being typed.
  bool _draftReadyToSave(SheetRow draft) {
    if (_draftsInFlight.contains(draft.id)) return false;
    if (SheetValues.isBlank(draft.values['shotCode']) ||
        SheetValues.isBlank(draft.values['tasks'])) {
      return false;
    }
    String? idAt(CellRef? ref) => ref == null ? null : _sheet.rowAt(ref.row)?.id;
    if (idAt(_sheet.focusCell) == draft.id || idAt(_sheet.editing) == draft.id) {
      return false;
    }
    return _draftRefusedAt[draft.id] != _draftSignature(draft);
  }

  /// Creates [draft] on the server at its position: next to its anchor row
  /// (above/below) or at the end of its package.
  Future<({String? id, int? sNo, int renumbered, String? error})>
  _createDraftOnServer(SheetRow draft) async {
    final values = draft.values;
    final body = <String, dynamic>{
      for (final key in _gridKeys)
        if (key != 'sNo' && !SheetValues.isBlank(values[key]))
          key: _apiValue(values[key]),
    };
    // A draft inserted next to another unsaved draft takes that draft's spot.
    var anchor = draft.anchorId;
    var above = draft.anchorAbove;
    final seen = <String>{};
    while (anchor != null && _isDraftId(anchor) && seen.add(anchor)) {
      final other = _sheet.rowById(anchor);
      anchor = other?.anchorId;
      above = other?.anchorAbove ?? above;
    }
    final packageId = _packageIdOf(draft);
    if (anchor != null) {
      body['anchorId'] = anchor;
      body['placement'] = above ? 'above' : 'below';
    } else if (packageId != null) {
      body['placement'] = 'end';
    }
    if (packageId != null) body['packageId'] = packageId;
    final response = await _productionService.createProductionGridRow(body);
    if (response['success'] != true) {
      return (
        id: null,
        sNo: null,
        renumbered: 0,
        error: (response['error'] ?? 'Save failed').toString(),
      );
    }
    return (
      id: response['shotId']?.toString(),
      sNo: (response['sNo'] as num?)?.toInt(),
      renumbered: (response['renumbered'] as List?)?.length ?? 0,
      error: null,
    );
  }

  Future<void> _saveInsertedDraft(SheetRow draft) async {
    if (!mounted || !_draftReadyToSave(draft)) return;
    if (_sheet.rowById(draft.id) == null) return;
    _draftsInFlight.add(draft.id);
    final result = await _createDraftOnServer(draft);
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    if (result.error != null) {
      _draftsInFlight.remove(draft.id);
      _draftRefusedAt[draft.id] = _draftSignature(draft);
      messenger.showSnackBar(
        SnackBar(content: Text('New row not saved: ${result.error}')),
      );
      return;
    }
    _draftRefusedAt.remove(draft.id);
    // Drafts inserted next to this one now sit next to the saved row.
    for (final d in _sheet.drafts) {
      if (d.anchorId == draft.id) d.anchorId = result.id;
    }
    // Stays "in flight" until it is gone, so the reload below can never
    // save it a second time.
    await _loadGrid();
    if (!mounted) return;
    _sheet.removeRows([draft.id]);
    _draftsInFlight.remove(draft.id);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          'Row saved as S.No ${result.sNo ?? '?'}'
          '${result.renumbered > 0 ? ' · ${result.renumbered} row(s) below renumbered' : ''}',
        ),
      ),
    );
  }

  /// "Insert row above / below": a draft at that spot in the same package,
  /// with the package's Client, Client for Ref, Show, Month, Shots Received
  /// Date and Co-ordinator filled in. Saved once Shot ID and Tasks are set.
  void _insertRowNextTo(SheetRow anchor, {required bool above}) {
    if (!_importEnabled) return;
    _sheet.insertDraft(
      SheetRow(
        id: 'draft-${++_draftSeq}',
        isDraft: true,
        values: _packageValuesOf(anchor),
        data: _packageDataOf(anchor),
      ),
      anchorId: anchor.id,
      above: above,
      focusKey: 'shotCode',
    );
    _sheet.onMessage?.call(
      'New row inserted ${above ? 'above' : 'below'} — type its Shot ID and '
      'Tasks; it is saved (and S.No renumbered) when you leave the row.',
    );
  }

  /// "Add row to this package": a draft at the end of [sample]'s package.
  void _addRowToPackage(SheetRow sample) {
    if (!_importEnabled) return;
    _sheet.insertDraft(
      SheetRow(
        id: 'draft-${++_draftSeq}',
        isDraft: true,
        values: _packageValuesOf(sample),
        data: _packageDataOf(sample),
      ),
      focusKey: 'shotCode',
    );
    _sheet.onMessage?.call(
      'New row added at the end of the package — type its Shot ID and Tasks.',
    );
  }

  /// "Add task row for shot": the same shot (package, Shot ID, Frames) with
  /// another task, saved straight away below the row or at the package end.
  Future<void> _addTaskRowFor(SheetRow source) async {
    if (!_importEnabled || source.isDraft) return;
    final shot = (source.values['shotCode'] ?? '').toString();
    final key = _packageKeyOf(source);
    final existing = {
      for (final r in key == null ? const <SheetRow>[] : _sheet.rowsOfGroup(key))
        if ((r.values['shotCode'] ?? '').toString() == shot)
          (r.values['tasks'] ?? '').toString().trim().toUpperCase(),
    };
    final choice = await showDialog<({String task, bool atEnd})>(
      context: context,
      builder: (_) => _AddTaskRowDialog(
        shotCode: shot,
        tasks: _valueOptions('tasks', _tasksFilterOptions()),
        existingTasks: existing,
      ),
    );
    if (choice == null || !mounted) return;
    final draft = SheetRow(
      id: 'draft-${++_draftSeq}',
      isDraft: true,
      values: {
        ..._packageValuesOf(source),
        'shotCode': source.values['shotCode'],
        'frames': source.values['frames'],
        'tasks': choice.task,
      },
      data: _packageDataOf(source),
    )..anchorId = choice.atEnd ? null : source.id;
    final result = await _createDraftOnServer(draft);
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    if (result.error != null) {
      messenger.showSnackBar(
        SnackBar(content: Text('Task row not added: ${result.error}')),
      );
      return;
    }
    await _loadGrid();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          'Added ${choice.task} for $shot as S.No ${result.sNo ?? '?'}'
          '${result.renumbered > 0 ? ' · ${result.renumbered} row(s) renumbered' : ''}',
        ),
      ),
    );
  }

  /// Right-click entries for a grid row.
  List<SheetRowAction> _rowActions(SheetRow row, SheetColumn column) {
    final canInsert = _importEnabled && !_isSyncing;
    return [
      SheetRowAction(
        label: 'Insert row above',
        icon: Icons.vertical_align_top,
        enabled: canInsert,
        onSelected: () => _insertRowNextTo(row, above: true),
      ),
      SheetRowAction(
        label: 'Insert row below',
        icon: Icons.vertical_align_bottom,
        enabled: canInsert,
        onSelected: () => _insertRowNextTo(row, above: false),
      ),
      SheetRowAction(
        label: 'Add task row for this shot…',
        icon: Icons.playlist_add,
        enabled: canInsert && !row.isDraft,
        onSelected: () => _addTaskRowFor(row),
      ),
      SheetRowAction(
        label: 'Add row at end of package',
        icon: Icons.add_box_outlined,
        enabled: canInsert && _packageKeyOf(row) != null,
        onSelected: () => _addRowToPackage(row),
      ),
      if (row.isDraft)
        SheetRowAction(
          label: 'Discard new row',
          icon: Icons.close,
          danger: true,
          onSelected: () => _sheet.removeRows([row.id]),
        )
      else if (_deleteEnabled)
        SheetRowAction(
          label: 'Delete row…',
          icon: Icons.delete_outline,
          danger: true,
          enabled: !_isDeleting && row.data is Map,
          onSelected: () =>
              _confirmDeleteRow(Map<String, dynamic>.from(row.data as Map)),
        ),
    ];
  }

  /// Right-click entries for a package header.
  List<SheetRowAction> _packageActions(String key) {
    final rows = _sheet.rowsOfGroup(key).where((r) => !r.isDraft);
    final sample = rows.isEmpty ? null : rows.first;
    return [
      SheetRowAction(
        label: 'Add row to this package',
        icon: Icons.add_box_outlined,
        enabled: _importEnabled && sample != null,
        onSelected: () => _addRowToPackage(sample!),
      ),
      SheetRowAction(
        label: 'New row (form)…',
        icon: Icons.edit_note,
        enabled: _importEnabled,
        onSelected: () => _openNewRowDialog(packageId: int.tryParse(key)),
      ),
    ];
  }

  /// Status-bar pager for the server pages.
  Widget _pager() {
    final pages = _total == 0 ? 1 : (_total + _pageSize - 1) ~/ _pageSize;
    final from = _total == 0 ? 0 : _page * _pageSize + 1;
    final to = ((_page + 1) * _pageSize).clamp(0, _total);
    const muted = TextStyle(color: GridPalette.muted, fontSize: 12);
    Widget nav(IconData icon, String tip, int target, bool enabled) => Tooltip(
      message: tip,
      child: InkWell(
        onTap: enabled && !_isLoading ? () => _goToPage(target) : null,
        borderRadius: BorderRadius.circular(4),
        child: Padding(
          padding: const EdgeInsets.all(3),
          child: Icon(
            icon,
            size: 17,
            color: enabled ? GridPalette.text : GridPalette.muted.withValues(alpha: 0.4),
          ),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(left: 12),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('$from–$to of $_total', style: muted),
          const SizedBox(width: 6),
          nav(Icons.first_page, 'First page', 0, _page > 0),
          nav(Icons.chevron_left, 'Previous page', _page - 1, _page > 0),
          Text('Page ${_page + 1} / $pages', style: muted),
          nav(Icons.chevron_right, 'Next page', _page + 1, _page < pages - 1),
          nav(Icons.last_page, 'Last page', pages - 1, _page < pages - 1),
          PopupMenuButton<int>(
            tooltip: 'Rows per page',
            initialValue: _pageSize,
            onSelected: (size) {
              setState(() {
                _page = (_page * _pageSize) ~/ size;
                _pageSize = size;
              });
              _scheduleSessionSave();
              _loadGrid();
            },
            itemBuilder: (_) => [
              for (final size in _pageSizes)
                PopupMenuItem(value: size, child: Text('$size rows per page')),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text('$_pageSize / page ▾', style: muted),
            ),
          ),
        ],
      ),
    );
  }

  // ─── Sync edited cells & new rows to the server ──────────────────────────
  Future<void> _syncEdits() async {
    if (!_hasPendingEdits || _isSyncing) return;
    setState(() => _isSyncing = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final cellCount = _pendingEditCount;
      var refused = <({SheetCommitFailure failure, Object? serverValue})>[];
      if (_pendingEdits.isNotEmpty) {
        refused = await _pushEdits({
          for (final e in _pendingEdits.entries) e.key: {...e.value},
        }, source: 'edit');
        for (final r in refused) {
          _sheet.revertCell(
            r.failure.rowId,
            r.failure.key,
            r.serverValue,
            r.failure.message,
          );
        }
      }
      final (created, draftProblems) = await _saveDraftRows();
      if (!mounted) return;
      // Refresh from server so values match exactly (dates, decimals, etc).
      await _loadGrid();
      final parts = <String>[
        if (cellCount > 0) 'Synced ${cellCount - refused.length} cell(s)',
        if (created > 0) 'created $created new row(s)',
        if (refused.isNotEmpty)
          '${refused.length} not saved (${refused.first.failure.message})',
        ...draftProblems.take(2),
      ];
      messenger.showSnackBar(
        SnackBar(
          content: Text(parts.isEmpty ? 'Nothing to sync.' : parts.join(' · ')),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Sync failed: $e')));
    } finally {
      if (mounted) setState(() => _isSyncing = false);
    }
  }

  /// Creates the draft rows that a paste or fill added past the last row.
  /// Returns how many were created and why others were not.
  Future<(int, List<String>)> _saveDraftRows() async {
    var created = 0;
    final problems = <String>[];
    final done = <String>[];
    final drafts = _sheet.drafts;
    for (var i = 0; i < drafts.length; i++) {
      final values = drafts[i].values;
      if (values.values.every(SheetValues.isBlank)) {
        done.add(drafts[i].id); // nothing typed: just drop it
        continue;
      }
      if (SheetValues.isBlank(values['shotCode']) ||
          SheetValues.isBlank(values['tasks'])) {
        problems.add('New row ${i + 1} needs a Shot ID and Tasks');
        continue;
      }
      if (_draftsInFlight.contains(drafts[i].id)) continue;
      _draftsInFlight.add(drafts[i].id);
      final result = await _createDraftOnServer(drafts[i]);
      // A created draft stays "in flight" until it is removed below.
      if (result.error != null) _draftsInFlight.remove(drafts[i].id);
      if (result.error == null) {
        created++;
        done.add(drafts[i].id);
        for (final d in drafts) {
          if (d.anchorId == drafts[i].id) d.anchorId = result.id;
        }
      } else {
        problems.add('New row ${i + 1}: ${result.error}');
      }
    }
    if (done.isNotEmpty) _sheet.removeRows(done);
    _draftsInFlight.removeAll(done);
    return (created, problems);
  }

  // ─── Excel export (mirrors the template format) ──────────────────────────
  Future<void> _exportAsExcel() async {
    const totalCols = 22;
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
        22,
        12,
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
        TextCellValue('Client Status'),
        TextCellValue('Delivered on'),
        TextCellValue('Work station'),
        TextCellValue('Shot man-days'),
        TextCellValue('Approved Client MD'),
        TextCellValue('FL ETA'),
        TextCellValue('FL Man-days'),
        TextCellValue('Client Approved Cost'),
        TextCellValue('Currency'),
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
          _numberCell(row['sNo']),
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
          TextCellValue(_cellText(row['clientApprovedCost'])),
          TextCellValue(_cellText(row['currency'])),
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
  /// "+ New row": a form scoped to a package — the package of the selected
  /// row by default — whose Client, Client for Ref, Show, Month, Shots
  /// Received Date and Co-ordinator are filled in. The row is appended to
  /// that package (next S.No). "New package" creates one from Client + Show.
  Future<void> _openNewRowDialog({int? packageId}) async {
    final focus = _sheet.focusCell;
    final focusRow = focus == null ? null : _sheet.rowAt(focus.row);
    final initial =
        packageId ?? (focusRow == null ? null : _packageIdOf(focusRow));
    final created = await showDialog<bool>(
      context: context,
      builder: (_) => _NewGridRowDialog(
        service: _productionService,
        initialPackageId: initial,
      ),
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
        _sheet.clearChecked();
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
  /// Delete checked rows: one row uses the single-row confirmation, several
  /// the bulk one.
  void _deleteChecked() {
    final ids = _selectedGridIds;
    if (ids.length == 1) {
      final row = _rows.where((r) => r['shotId'] == ids.first).firstOrNull;
      if (row != null) {
        _confirmDeleteRow(row);
        return;
      }
    }
    _confirmBulkDelete();
  }

  /// Live numbers for the page header.
  List<GridStat> _headerStats() {
    final total = _total;
    final visible = _sheet.rowCount - _sheet.drafts.length;
    final pageRows = _rows.length;
    var wip = 0;
    var hold = 0;
    var overdue = 0;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    for (final r in _rows) {
      final status = (r['status'] ?? '').toString().trim().toLowerCase();
      if (status == 'wip') wip++;
      if (status.contains('hold')) hold++;
      if (!SheetStatusStyles.isClosed(r['status'])) {
        final eta = SheetValues.asDate(r['eta']);
        if (eta != null &&
            DateTime(eta.year, eta.month, eta.day).isBefore(today)) {
          overdue++;
        }
      }
    }
    final unsynced = _pendingEditCount + _sheet.drafts.length;
    final others = _presence?.others.map((u) => u.userId).toSet().length ?? 0;
    return [
      GridStat(
        label: 'rows',
        value: '$total',
        icon: Icons.table_rows_outlined,
        tooltip: pageRows < total
            ? '$pageRows on this page · $visible shown after column filters. '
                  'WIP / hold / overdue count this page.'
            : null,
      ),
      GridStat(
        label: 'WIP',
        value: '$wip',
        color: SheetStatusStyles.blue,
        icon: Icons.play_circle_outline,
      ),
      GridStat(
        label: 'on hold',
        value: '$hold',
        color: SheetStatusStyles.red,
        icon: Icons.pause_circle_outline,
      ),
      GridStat(
        label: 'overdue ETA',
        value: '$overdue',
        color: overdue > 0 ? GridPalette.danger : GridPalette.muted,
        icon: Icons.schedule,
        highlight: overdue > 0,
        tooltip: 'ETA has passed and the shot is not delivered yet',
      ),
      if (unsynced > 0)
        GridStat(
          label: 'unsynced',
          value: '$unsynced',
          color: GridPalette.warning,
          icon: Icons.cloud_upload_outlined,
          highlight: true,
          tooltip: 'Edited cells and new rows not saved yet — press Sync',
        ),
      if (others > 0)
        GridStat(
          label: others == 1 ? 'other user here' : 'other users here',
          value: '$others',
          color: GridPalette.info,
          icon: Icons.people_alt_outlined,
          tooltip: 'Their cursors show as coloured outlines in the grid',
        ),
    ];
  }

  Widget _toolbar(BuildContext context) {
    final pendingTotal = _pendingEditCount + _sheet.drafts.length;
    final checked = _selectedGridIds.length;
    final busy = _isSyncing || _isImporting;
    return GridToolbar(
      groups: [
        GridToolbarGroup(
          children: [
            GridButton(
              icon: Icons.cloud_upload_outlined,
              label: 'Sync',
              kind: GridButtonKind.primary,
              badge: pendingTotal,
              busy: _isSyncing,
              tooltip: 'Save edited cells and new rows to the server',
              onPressed: _hasPendingEdits ? _syncEdits : null,
            ),
            GridButton(
              icon: _autoSave ? Icons.bolt : Icons.bolt_outlined,
              label: 'Auto-save',
              kind: GridButtonKind.toggle,
              selected: _autoSave,
              tooltip: _autoSave
                  ? 'Every edit is saved immediately'
                  : 'Save every edit immediately instead of waiting for Sync',
              onPressed: () {
                setState(() => _autoSave = !_autoSave);
                _scheduleSessionSave();
                if (_autoSave && _pendingEdits.isNotEmpty) _syncEdits();
              },
            ),
          ],
        ),
        GridToolbarGroup(
          children: [
            if (_importEnabled) ...[
              GridButton(
                icon: Icons.add,
                label: 'New row',
                tooltip: 'Add a shot to the grid',
                onPressed: busy ? null : _openNewRowDialog,
              ),
              GridMenuButton(
                icon: Icons.upload_file_outlined,
                label: 'Import',
                busy: _isImporting,
                entries: [
                  GridMenuEntry(
                    icon: Icons.content_paste_go_outlined,
                    label: 'Paste CSV',
                    description: 'Paste rows copied from a spreadsheet',
                    onSelected: _openPasteCsvDialog,
                  ),
                  GridMenuEntry(
                    icon: Icons.upload_file_outlined,
                    label: 'Import file',
                    description: 'Excel or CSV (.xlsx, .xls, .csv)',
                    onSelected: _pickAndParseExcel,
                  ),
                ],
              ),
            ],
            GridButton(
              icon: Icons.download_outlined,
              label: 'Export',
              busy: _isExporting,
              tooltip: 'Download the grid in the Excel template format',
              onPressed: _exportAsExcel,
            ),
            GridButton(
              icon: Icons.payments_outlined,
              label: 'Add currency',
              tooltip: 'Add a currency to the Currency column’s list',
              onPressed: _addCurrency,
            ),
          ],
        ),
        GridToolbarGroup(
          children: [
            GridButton(
              icon: Icons.filter_alt_outlined,
              label: 'Filters',
              kind: GridButtonKind.toggle,
              selected: _activeFilterCount > 0,
              badge: _activeFilterCount,
              tooltip: 'Filter the rows loaded from the server',
              onPressed: _isLoading || _isSyncing || _isExporting
                  ? null
                  : () => _showFilterDialog(context),
            ),
            GridButton(
              icon: Icons.border_all,
              label: 'Borders',
              kind: GridButtonKind.toggle,
              selected: _showCellBorders,
              onPressed: () {
                setState(() => _showCellBorders = !_showCellBorders);
                _scheduleSessionSave();
              },
            ),
            GridButton(
              icon: Icons.refresh,
              label: 'Refresh',
              busy: _isLoading && _rows.isNotEmpty,
              tooltip: 'Reload rows from the server (unsynced edits are kept)',
              onPressed: _isLoading
                  ? null
                  : () {
                      _loadCurrencies();
                      _loadGrid();
                    },
            ),
          ],
        ),
        if (_deleteEnabled && _rows.isNotEmpty)
          GridToolbarGroup(
            children: [
              GridButton(
                icon: _sheet.allViewRowsChecked ? Icons.deselect : Icons.select_all,
                label: _sheet.allViewRowsChecked ? 'Deselect all' : 'Select all',
                onPressed: _isDeleting
                    ? null
                    : () => _sheet.setAllChecked(!_sheet.allViewRowsChecked),
              ),
              if (checked > 0)
                GridButton(
                  icon: Icons.delete_outline,
                  label: checked == 1 ? 'Delete row' : 'Delete $checked rows',
                  kind: GridButtonKind.danger,
                  busy: _isDeleting,
                  onPressed: _deleteChecked,
                ),
            ],
          ),
      ],
    );
  }

  // ─── Grid columns (all template columns) ──────────────────────────────
  /// Dropdown options for the Client Status cell. The import keeps the sheet's own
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

  /// Distinct non-blank values of [key] in the loaded rows, plus [base].
  List<String> _valueOptions(String key, [List<String> base = const []]) {
    final seen = <String>{};
    final out = <String>[];
    for (final v in [...base, ..._rows.map((r) => (r[key] ?? '').toString())]) {
      final t = v.trim();
      if (t.isEmpty || t == 'Blank') continue;
      if (seen.add(t.toLowerCase())) out.add(t);
    }
    return out;
  }

  /// Production dates display as DD-MMM-YYYY ("13-Dec-2026").
  static String _templateDate(Object? value) {
    final d = SheetValues.asDate(value);
    if (d == null) return SheetValues.isBlank(value) ? '' : value.toString();
    return displayDate(d);
  }

  List<SheetColumn> _sheetColumns() {
    final overdue = SheetStatusStyles.overdue('status');
    const artist = {AppConstants.roleArtist};
    SheetColumn date(String key, String label, {bool late = false}) =>
        SheetColumn(
          key: key,
          label: label,
          type: SheetColumnType.date,
          width: 104,
          formatter: _templateDate,
          styler: late ? overdue : null,
          bulkEditable: true,
        );
    SheetColumn decimal(String key, String label) => SheetColumn(
      key: key,
      label: label,
      type: SheetColumnType.decimal,
      width: 118,
      hiddenForRoles: artist,
    );
    return [
      // S.No = the row's position inside its package (from the server),
      // never its index on the page or in a filtered list.
      const SheetColumn(
        key: 'sNo',
        label: 'S.No',
        type: SheetColumnType.integer,
        width: 84,
        minWidth: 80,
        editable: false,
        pinnedByDefault: true,
        align: TextAlign.center,
      ),
      SheetColumn(
        key: 'coordinator',
        label: 'Co ordinator',
        type: SheetColumnType.select,
        width: 140,
        options: _valueOptions('coordinator', _coordinatorNames),
        bulkEditable: true,
      ),
      SheetColumn(
        key: 'month',
        label: 'Month',
        type: SheetColumnType.select,
        width: 110,
        options: _valueOptions('month'),
      ),
      date('shotsReceivedDate', 'Shots Received Date'),
      const SheetColumn(
        key: 'clientForRef',
        label: 'Client for Ref',
        width: 130,
        bulkEditable: true,
      ),
      SheetColumn(
        key: 'client',
        label: 'Client',
        width: 120,
        options: _valueOptions('client'),
        bulkEditable: true,
      ),
      SheetColumn(
        key: 'show',
        label: 'Show',
        width: 140,
        options: _valueOptions('show'),
        pinnedByDefault: true,
        bulkEditable: true,
      ),
      date('wipEta', 'WIP ETA', late: true),
      date('eta', 'ETA', late: true),
      const SheetColumn(
        key: 'shotCode',
        label: 'Shot ID',
        width: 150,
        pinnedByDefault: true,
      ),
      const SheetColumn(
        key: 'frames',
        label: 'Frames',
        type: SheetColumnType.integer,
        width: 84,
      ),
      SheetColumn(
        key: 'tasks',
        label: 'Tasks',
        type: SheetColumnType.select,
        width: 110,
        options: _valueOptions('tasks', _tasksFilterOptions()),
        bulkEditable: true,
      ),
      SheetColumn(
        key: 'reviewNotes',
        label: 'Review Notes',
        type: SheetColumnType.select,
        width: 170,
        options: _valueOptions('reviewNotes', _reviewNotesFilterOptions),
        bulkEditable: true,
      ),
      SheetColumn(
        key: 'status',
        label: 'Client Status',
        type: SheetColumnType.select,
        width: 150,
        options: _statusEditOptions(_rows),
        styler: SheetStatusStyles.statusPill,
        bulkEditable: true,
      ),
      date('deliveredOn', 'Delivered on'),
      SheetColumn(
        key: 'workStation',
        label: 'Work station',
        type: SheetColumnType.select,
        width: 120,
        options: _valueOptions('workStation', _workStationFilterOptions),
        bulkEditable: true,
      ),
      decimal('shotMandays', 'Shot man-days'),
      decimal('approvedClientMd', 'Approved Client MD'),
      date('flEta', 'FL ETA', late: true),
      decimal('flMandays', 'FL Man-days'),
      // Free text ("1,200", "TBC"); the cost filter reads amounts out of it.
      const SheetColumn(
        key: 'clientApprovedCost',
        label: 'Client Approved Cost',
        width: 190,
      ),
      SheetColumn(
        key: 'currency',
        label: 'Currency',
        type: SheetColumnType.select,
        width: 100,
        options: AppConstants.currencies,
        // The backend only accepts listed currencies ("Add currency").
        strictOptions: true,
        bulkEditable: true,
      ),
    ];
  }

  // ─── Main grid ────────────────────────────────────────────────────────────
  Widget _grid(BuildContext context) {
    if (_isLoading) {
      return const GridLoadingState(message: 'Loading production grid…');
    }
    if (_loadError != null && _rows.isEmpty) {
      return GridEmptyState(
        icon: Icons.cloud_off_outlined,
        color: GridPalette.danger,
        title: 'Couldn’t load the production grid',
        message: _loadError!,
        action: FilledButton.icon(
          onPressed: () => _loadGrid(reset: true),
          icon: const Icon(Icons.refresh, size: 18),
          label: const Text('Try again'),
        ),
      );
    }
    return SheetGrid(
      controller: _sheet,
      gridId: _gridId,
      presence: _presence,
      layoutStorageKey: 'production.$_userId',
      userRole: _userRole,
      showCellBorders: _showCellBorders,
      showCheckboxes: true,
      rowLabel: (row) {
        final code = (row.values['shotCode'] ?? '').toString();
        return code.isEmpty ? row.id : code;
      },
      rowActions: _rowActions,
      groupActions: _packageActions,
      statusTrailing: [_pager()],
      emptyMessage: _activeFilterCount > 0
          ? 'No shots match the active filters.'
          : 'No shots in the production grid yet — import a file or add a row.',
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
    return GridPageTheme(
      child: Stack(
        fit: StackFit.expand,
        children: [
          Scaffold(
            backgroundColor: Colors.transparent,
            body: LayoutBuilder(
              builder: (context, constraints) {
                // Header numbers and toolbar counts follow every grid change
                // and the people online.
                final content = ListenableBuilder(
                  listenable: Listenable.merge([_sheet, ?_presence]),
                  builder: (context, _) => Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SizedBox(height: 4),
                      GridPageHeader(
                        title: 'Production Management',
                        icon: Icons.precision_manufacturing_outlined,
                        subtitle: _autoSave
                            ? 'Jan–Dec working grid · Auto-save is on'
                            : 'Jan–Dec working grid · edits are saved when you Sync',
                        stats: _headerStats(),
                      ),
                      const SizedBox(height: 14),
                      _toolbar(context),
                      ActiveFilterBar(
                        filters: _activeFilterChips(),
                        onClearAll: _clearAllFilters,
                        onEdit: () => _showFilterDialog(context),
                      ),
                      const SizedBox(height: 12),
                      Expanded(child: _grid(context)),
                    ],
                  ),
                );
                // The grid fills the page; on very short windows the page
                // scrolls instead and the grid keeps a usable height.
                if (constraints.maxHeight >= 560) {
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: content,
                  );
                }
                return SingleChildScrollView(
                  child: SizedBox(height: 700, child: content),
                );
              },
            ),
          ),
          if (_showParsingOverlay && _parsingStatus != null)
            _buildParsingOverlay(context, _parsingStatus!),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Production grid filter dialog.
//
// Mirrors the Projects screen flow: a main list of filter tiles that open
// searchable chip sub-pages (Client Status / Tasks / Personnel / Months), a
// Cost & Currency sub-page and a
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
  final Set<String> currencyChips;
  final String costMin;
  final String costMax;
  final String? costCurrency;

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
    required this.currencyChips,
    required this.costMin,
    required this.costMax,
    required this.costCurrency,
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
  final Set<String> initialCurrencyChips;
  final String initialCostMin;
  final String initialCostMax;
  final String? initialCostCurrency;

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
    required this.initialCurrencyChips,
    required this.initialCostMin,
    required this.initialCostMax,
    required this.initialCostCurrency,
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
  Set<String> _currencyChips = {};
  late final TextEditingController _costMin;
  late final TextEditingController _costMax;
  String? _costCurrency;
  String? _costError;

  // Option lists. The import stores every cell verbatim, so each list starts
  // from its built-in values and is widened with the values actually present
  // in the data — otherwise the sheet's own spellings ("FL Kavi",
  // "Hold as of now", "Episode 104") would be unreachable.
  List<String> _statuses = [..._statusFilterOptions];
  List<String> _coordinators = [];
  List<String> _workStations = [..._workStationFilterOptions];
  List<String> _reviewNotes = [..._reviewNotesFilterOptions];
  List<String> _months = [];
  List<String> _currencies = [...AppConstants.currencies];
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
    _currencyChips = {...widget.initialCurrencyChips};
    _costMin = TextEditingController(text: widget.initialCostMin);
    _costMax = TextEditingController(text: widget.initialCostMax);
    _costCurrency = widget.initialCostCurrency;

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
      _currencies = [
        ...AppConstants.currencies,
        ..._distinctNotIn('currency', AppConstants.currencies),
      ];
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
    _costMin.dispose();
    _costMax.dispose();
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
    _costMin.clear();
    _costMax.clear();
    setState(() {
      _selectedDepartment = _allDepartmentOption;
      _currencyChips = {};
      _costCurrency = null;
      _costError = null;
      _statusChips = {};
      _tasksChips = {};
      _coordinatorChips = {};
      _workStationChips = {};
      _monthChips = {};
      _reviewNotesChips = {};
    });
  }

  void _apply() {
    final costError = costRangeError(
      _costMin.text,
      _costMax.text,
      _costCurrency,
    );
    if (costError != null) {
      setState(() {
        _costError = costError;
        _subPageKey = 'cost';
      });
      return;
    }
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
        currencyChips: _currencyChips,
        costMin: _costMin.text.trim(),
        costMax: _costMax.text.trim(),
        costCurrency: _costCurrency,
      ),
    );
  }

  String get _subPageTitle {
    switch (_subPageKey) {
      case 'status':
        return 'Client Status';
      case 'cost':
        return 'Cost & Currency';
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
          'Client Status',
          subtitle: 'Filter by client status',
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
          'Cost & Currency',
          subtitle: 'Client approved cost range and currency',
          activeCount: _currencyChips.length + (_hasCostRange ? 1 : 0),
          onTap: () => setState(() => _subPageKey = 'cost'),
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
            label: 'Client Status',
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
      case 'cost':
        return _buildCostBody(context);
      case 'search':
        return _buildSearchBody(context);
      default:
        return const SizedBox.shrink();
    }
  }

  bool get _hasCostRange =>
      _costMin.text.trim().isNotEmpty || _costMax.text.trim().isNotEmpty;

  /// Cost range (min, max or both, within one currency) and currency chips.
  Widget _buildCostBody(BuildContext context) {
    Widget bound(TextEditingController controller, String label) => Expanded(
      child: TextField(
        controller: controller,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        onChanged: (_) => setState(() => _costError = null),
        decoration: InputDecoration(
          labelText: label,
          isDense: true,
          border: const OutlineInputBorder(),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(height: 6),
        Row(
          children: [
            bound(_costMin, 'Minimum cost'),
            const SizedBox(width: 12),
            bound(_costMax, 'Maximum cost'),
          ],
        ),
        const SizedBox(height: 12),
        CustomDropdown<String>(
          labelText: 'Cost in currency',
          hintText: 'Required with a cost range',
          value: _costCurrency,
          items: {
            ..._currencies,
            ?_costCurrency,
            blankCurrency,
          }.toList(),
          itemToString: (c) => c == blankCurrency ? 'No currency set' : c,
          onChanged: (c) => setState(() {
            _costCurrency = c;
            _costError = null;
          }),
        ),
        const SizedBox(height: 6),
        if (_costError != null)
          Text(_costError!, style: const TextStyle(color: Colors.red))
        else
          const Text(
            'Amounts are compared within this currency only. Empty costs and '
            'notes such as “TBC” are left out.',
            style: TextStyle(fontSize: 12, color: Colors.grey),
          ),
        const Divider(height: 28),
        _buildGroupHeader('Show rows in currency', _currencyChips.length),
        _buildChipGridInline(
          [..._currencies, blankCurrency],
          _currencyChips,
          (v) => setState(() => _currencyChips = v),
        ),
      ],
    );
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
// collects the production-grid template fields. The show is resolved on
// the backend from the client/show names (or a showId), so this dialog needs
// no client/show picker state.
// ─────────────────────────────────────────────────────────────────────────────

class _NewGridRowDialog extends StatefulWidget {
  final ProductionService service;

  /// Package to add the row to (pre-selected; the user can change it).
  final int? initialPackageId;

  const _NewGridRowDialog({required this.service, this.initialPackageId});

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
  final _clientApprovedCost = TextEditingController();

  final _shotsReceivedDate = TextEditingController();
  final _wipEta = TextEditingController();
  final _eta = TextEditingController();
  final _deliveredOn = TextEditingController();
  final _flEta = TextEditingController();

  final Set<String> _selectedTasks = {AppConstants.pipelineDepartments.first};
  String _month = AppConstants.months.first;
  String _status = 'Awaiting Approval';
  String _currency = '';

  bool _saving = false;
  String? _error;

  // Packages to add the row to; null = a new package from Client + Show.
  List<Map<String, dynamic>> _packages = const [];
  int? _packageId;
  bool _loadingPackages = true;

  @override
  void initState() {
    super.initState();
    _loadPackages();
  }

  Future<void> _loadPackages() async {
    final response = await widget.service.getProductionGridPackages();
    if (!mounted) return;
    final list = response['success'] == true
        ? [
            for (final p in (response['packages'] as List? ?? const []))
              if (p is Map) Map<String, dynamic>.from(p),
          ]
        : <Map<String, dynamic>>[];
    setState(() {
      _packages = list;
      _loadingPackages = false;
    });
    final initial = widget.initialPackageId;
    if (initial != null && list.any((p) => p['packageId'] == initial)) {
      _selectPackage(initial);
    }
  }

  /// Fills the package's shared fields (Client, Client for Ref, Show,
  /// Month, Shots Received Date, Co-ordinator).
  void _selectPackage(int? id) {
    setState(() {
      _packageId = id;
      final p = _packages.where((p) => p['packageId'] == id).firstOrNull;
      if (p == null) return;
      String text(String key) => (p[key] ?? '').toString();
      _client.text = text('client');
      _show.text = text('packageName');
      _clientForRef.text = text('clientForRef');
      _coordinator.text = text('coordinator');
      final received = SheetValues.asDate(p['receivedDate']);
      _shotsReceivedDate.text = received == null ? '' : displayDate(received);
      final month = AppConstants.months
          .where((m) => m.toLowerCase() == text('month').toLowerCase())
          .firstOrNull;
      if (month != null) _month = month;
    });
  }

  String _packageText(Map<String, dynamic> p) {
    final received = SheetValues.asDate(p['receivedDate']);
    return [
      (p['packageName'] ?? '').toString(),
      if ((p['client'] ?? '').toString().isNotEmpty) p['client'].toString(),
      if (received != null) displayDate(received),
      '${p['rowCount']} rows',
    ].join('  ·  ');
  }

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
    _clientApprovedCost.dispose();
    _shotsReceivedDate.dispose();
    _wipEta.dispose();
    _eta.dispose();
    _deliveredOn.dispose();
    _flEta.dispose();
    super.dispose();
  }

  String _fmtDateInput(DateTime? d) => d == null ? '' : displayDate(d);

  Future<void> _pickDate(
    BuildContext context,
    TextEditingController ctrl,
  ) async {
    final dateStr = ctrl.text.trim();
    final initialDate = SheetValues.parseDate(dateStr) ?? DateTime.now();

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
      'packageId': ?_packageId,
      if (_packageId != null) 'placement': 'end',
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
      'clientApprovedCost': _clientApprovedCost.text.trim(),
      'currency': _currency,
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
                // Package: the row is appended to it (next S.No) and its
                // shared fields are filled in below.
                DropdownButtonFormField<int?>(
                  // Re-created once the packages arrive, so the pre-selected
                  // package shows.
                  key: ValueKey('package-$_loadingPackages'),
                  initialValue: _packageId,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: 'Package',
                    border: const OutlineInputBorder(),
                    helperText: _loadingPackages
                        ? 'Loading packages…'
                        : (_packageId == null
                              ? 'A new package is created from Client + Show'
                              : 'Added at the end of this package'),
                  ),
                  items: [
                    const DropdownMenuItem<int?>(
                      value: null,
                      child: Text('New package (from Client + Show)'),
                    ),
                    for (final p in _packages)
                      DropdownMenuItem<int?>(
                        value: (p['packageId'] as num).toInt(),
                        child: Text(
                          _packageText(p),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: _loadingPackages ? null : _selectPackage,
                ),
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
                        labelText: 'Client Status',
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
                // Row 10: Client Approved Cost + Currency
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _clientApprovedCost,
                        labelText: 'Client Approved Cost',
                      ),
                    ),
                    SizedBox(
                      width: halfWidth,
                      child: CurrencyDropdown(
                        value: _currency,
                        onChanged: (v) => setState(() => _currency = v),
                      ),
                    ),
                  ],
                ),
                // Row 11: Review Notes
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
// the production-grid template columns (client, show, shot ID, frames,
// tasks/department, status, etc.). They are top-level and chunk their work
// with event-loop yields so the worker remains cooperative while processing
// large files. The public entry points below run these helpers in isolates.
// ─────────────────────────────────────────────────────────────────────────────

/// "Add task row for shot": pick another task for the same shot and where
/// the new row goes (below the shot's row, or at the end of the package).
class _AddTaskRowDialog extends StatefulWidget {
  const _AddTaskRowDialog({
    required this.shotCode,
    required this.tasks,
    required this.existingTasks,
  });

  final String shotCode;
  final List<String> tasks;

  /// Tasks this shot already has in the package (upper-case).
  final Set<String> existingTasks;

  @override
  State<_AddTaskRowDialog> createState() => _AddTaskRowDialogState();
}

class _AddTaskRowDialogState extends State<_AddTaskRowDialog> {
  String? _task;
  bool _atEnd = false;

  @override
  void initState() {
    super.initState();
    _task = widget.tasks
        .where((t) => !widget.existingTasks.contains(t.trim().toUpperCase()))
        .firstOrNull;
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Add task row · ${widget.shotCode}'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Copies the package, Shot ID and Frames into a new row for '
              'another task.',
            ),
            const SizedBox(height: 14),
            DropdownButtonFormField<String>(
              initialValue: _task,
              decoration: const InputDecoration(
                labelText: 'Task',
                border: OutlineInputBorder(),
              ),
              items: [
                for (final t in widget.tasks)
                  DropdownMenuItem(
                    value: t,
                    child: Text(
                      widget.existingTasks.contains(t.trim().toUpperCase())
                          ? '$t  (already has a row)'
                          : t,
                    ),
                  ),
              ],
              onChanged: (v) => setState(() => _task = v),
            ),
            const SizedBox(height: 12),
            RadioGroup<bool>(
              groupValue: _atEnd,
              onChanged: (v) => setState(() => _atEnd = v ?? false),
              child: const Column(
                children: [
                  RadioListTile<bool>(
                    value: false,
                    title: Text('Insert below this row'),
                    dense: true,
                  ),
                  RadioListTile<bool>(
                    value: true,
                    title: Text('Add at the end of the package'),
                    dense: true,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _task == null
              ? null
              : () => Navigator.pop(context, (task: _task!, atEnd: _atEnd)),
          child: const Text('Add row'),
        ),
      ],
    );
  }
}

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
  'client_status': 'status',
  'status': 'status', // files exported before the rename
  'delivered_on': 'deliveredOn',
  'work_station': 'workStation',
  'shot_man_days': 'shotMandays',
  'approved_client_md': 'approvedClientMd',
  'fl_eta': 'flEta',
  'fl_man_days': 'flMandays',
  'client_approved_cost': 'clientApprovedCost',
  'currency': 'currency',
};

/// Template column order fallback (col_N keys set by the parsers):
/// 0:S No 1:Co ordinator 2:Month 3:Shots Received Date 4:Client for Ref
/// 5:Client 6:Show 7:WIP ETA 8:ETA 9:Shot ID 10:Frames 11:Tasks
/// 12:Review Notes 13:Client Status 14:Delivered on 15:Work station
/// 16:Shot man-days 17:Approved Client MD 18:FL ETA 19:FL Man-days
/// 20:Client Approved Cost 21:Currency (pastes without a header row only)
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
  'clientApprovedCost': 20,
  'currency': 21,
};

/// Maps one raw import row onto the production-grid API shape. Every field
/// is read directly from the matching concern template header; when a header
/// is missing, the template column position (col_N) is used as a fallback.
///
/// Nothing is validated, mapped or defaulted: whatever the spreadsheet cell
/// says is what gets uploaded, so the grid is a faithful copy of the file.
Map<String, dynamic> _toGridApiRowT(Map<String, dynamic> row) {
  // Older files may carry unrelated extra columns past the template, so
  // positions 20+ only count when the paste has no header row at all.
  final headerless = row.keys.every((k) => k.startsWith('col_'));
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
    if (col != null && (headerless || col < 20)) {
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
    'clientApprovedCost': str('clientApprovedCost'),
    'currency': str('currency'),
  };
}

@visibleForTesting
Map<String, dynamic> gridImportRowForTest(Map<String, dynamic> row) =>
    _toGridApiRowT(row);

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
