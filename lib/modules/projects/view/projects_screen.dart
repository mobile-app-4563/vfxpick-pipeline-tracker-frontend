import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:excel/excel.dart' hide Border;
import 'package:file_picker/file_picker.dart';
import 'package:file_saver/file_saver.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

import '../../../core/constants/api_constants.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/providers/access_provider.dart';
import '../../../core/services/api_controller.dart';
import '../../../core/services/grid_session_store.dart';
import '../../../core/services/presence_service.dart';
import '../../../core/services/team_service.dart';
import '../../../core/utils/excel_date_utils.dart';
import '../../../core/utils/excel_export_utils.dart';
import '../../../core/utils/show_resolver.dart';
import '../../../core/utils/size_config.dart';
import '../../../shared/widgets/custom_dropdown.dart';
import '../../../shared/widgets/custom_text_field.dart';
import '../../../shared/widgets/sheet_grid/grid_page_chrome.dart';
import '../../../shared/widgets/sheet_grid/sheet_grid.dart';
import '../../auth/controller/auth_controller.dart';
import '../../production_management/utils/grid_department_mapper.dart';
import '../controller/projects_controller.dart';

class ProjectsScreen extends StatefulWidget {
  final String moduleLabel;
  final String exportFilePrefix;

  const ProjectsScreen({
    super.key,
    this.moduleLabel = 'Projects',
    this.exportFilePrefix = 'projects',
  });

  @override
  State<ProjectsScreen> createState() => _ProjectsScreenState();
}

/// Column labels shown in the Paste CSV dialog (positional order). Index N of
/// a pasted row maps to the N-th column — keep in sync with
/// [_projectPositionalTemplate].
const List<String> _projectPositionalLabels = [
  'Shot ID',
  'Frame In',
  'Frame Out',
  'Total Frames',
  'Coordinator',
  'Level',
  'Alloc Date',
  'Alloc ETA',
  'Start Date',
  'Complete Date',
  'WIP %',
  'Mandays',
  'Consumed Mandays',
  'Saved Mandays',
  'Sup Bid',
  'Cli Bid',
  'ETA',
  'Approved Version',
  'Approved By',
  'Comments',
  'Complexity',
  'Notes',
  'Client Status',
  'From Roto',
  'From Paint',
  'From MM',
  'From Comp',
  'Internal Status',
  'Uploaded on',
];

/// Field aliases for header-less pastes: index N of a pasted row maps to this
/// header key before `_toApiImportRowT` resolves the API fields.
const List<String> _projectPositionalTemplate = [
  'shot_id',
  'frame_in',
  'frame_out',
  'total_frames',
  'coordinator',
  'level',
  'allocation_date',
  'allocation_eta',
  'starting_date',
  'complete_date',
  'daily_wip',
  'mandays',
  'consumed_mandays',
  'saved_mandays',
  'supervisor_bid',
  'client_bid',
  'client_eta',
  'approved_version',
  'approved_by',
  'comments',
  'complexity',
  'notes',
  'status',
  'from_roto',
  'from_paint',
  'from_mm',
  'from_comp',
  'internal_status',
  'uploaded_on',
];

class _ProjectsScreenState extends State<ProjectsScreen> {
  static const String _gridId = 'projects';
  static const String _all = ProjectController.allOption;

  static const List<String> _levelOptions = [
    'Easy',
    'Medium',
    'Hard',
    'Key level shot',
  ];
  static const List<String> _complexityOptions = [
    'Low',
    'Medium',
    'High',
    'Critical',
  ];
  static const List<String> _supportOptions = ['Roto', 'Paint', 'MM', 'Comp'];
  static const List<String> _statusOptions = [
    'Assigned',
    'WIP',
    'HOLD',
    'RTU',
    'Uploaded',
  ];

  final TextEditingController _csvPasteController = TextEditingController();
  bool _isImporting = false;
  bool _isSavingImport = false;
  final List<String> _importFeedback = [];
  bool _isExporting = false;
  bool _isChangingRows = false;
  bool _isBroadAccess = false;
  bool _isArtist = false;
  // Per-department switches from the Access Provider page. They follow the
  // page live through [_onAccessChanged].
  bool _deleteEnabled = true;
  bool _importEnabled = true;
  AccessProvider? _access;

  /// The user's own department when they may only work in that one.
  String? _roleDepartment;

  // ── Filters above the grid (by name, as Production spells them) ──
  String _department = _all;
  String _client = _all;
  String _show = _all;

  // Artist names for the grid's dropdown; free text when it can't be loaded.
  final TeamService _teamService = TeamService();
  List<String> _artistNames = const [];
  bool _showCellBorders = true;

  // ── Spreadsheet grid ──
  // Every edit (typing, paste, fill, bulk edit, replace, undo) saves straight
  // to the backend through [_onSheetCommit].
  late final SheetController _sheet =
      SheetController(columns: _sheetColumns(), onCommit: _onSheetCommit)
        // Grouped by the Production package, like the Production grid.
        ..groupOf = _packageKeyOf
        ..groupLabel = _packageLabel
        ..groupScopedSortKeys = const {'sNo'};
  GridPresenceClient? _presence;
  StreamSubscription<PresenceRowUpdate>? _rowUpdateSub;
  StreamSubscription<String>? _rowsChangedSub;
  Timer? _reloadTimer;
  String _userId = '';
  String? _userRole;
  // What was last pushed into [_sheet].
  String _sheetSignature = '';
  int _artistNamesShown = 0;
  bool _sheetSyncScheduled = false;

  /// A row just added by [_addArtist] that the grid doesn't have yet.
  String? _newRowId;

  @override
  void initState() {
    super.initState();
    _userId = context.read<AuthController>().currentUser?.userId ?? '';
    _loadTeamMemberNames();
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  Future<void> _loadTeamMemberNames() async {
    try {
      final members = await _teamService.getAllMembers();
      final names =
          members
              .map((member) => member.name.trim())
              .where((name) => name.isNotEmpty)
              .toSet()
              .toList()
            ..sort();
      if (mounted) setState(() => _artistNames = names);
    } catch (_) {
      // Keep the list empty: the Artist Name cell then edits as free text.
    }
  }

  @override
  void dispose() {
    _access?.removeListener(_onAccessChanged);
    _reloadTimer?.cancel();
    _rowUpdateSub?.cancel();
    _rowsChangedSub?.cancel();
    _presence?.dispose();
    if (_sessionReady && _userId.isNotEmpty)
      GridSessionStore.flush(_sessionKey);
    _sheet.dispose();
    _csvPasteController.dispose();
    super.dispose();
  }

  void _onAccessChanged() {
    if (!mounted) return;
    final department = context.read<AuthController>().currentUser?.department;
    final delete = _access!.deleteEnabledForDepartment(department);
    final import = _access!.importEnabledForDepartment(department);
    if (delete == _deleteEnabled && import == _importEnabled) return;
    setState(() {
      _deleteEnabled = delete;
      _importEnabled = import;
    });
  }

  Future<void> _start() async {
    if (!mounted) return;
    final user = context.read<AuthController>().currentUser;
    final controller = context.read<ProjectController>();
    _isArtist = user?.role == AppConstants.roleArtist;
    // Artists view the grid but cannot edit cells.
    _sheet.readOnly = _isArtist;
    _userId = user?.userId ?? '';
    _userRole = user?.role;
    _isBroadAccess = AppConstants.broadAccessRoles.contains(user?.role);
    _roleDepartment =
        !_isBroadAccess &&
            AppConstants.pipelineDepartments.contains(user?.department)
        ? user?.department
        : null;
    _access = context.read<AccessProvider>()..addListener(_onAccessChanged);
    _onAccessChanged();
    // Live presence: cursors/locks of other users, and rows they save.
    final presence = _presence = GridPresenceClient(grid: _gridId)..connect();
    _rowUpdateSub = presence.rowUpdates.listen(_onRemoteRowUpdate);
    _rowsChangedSub = presence.rowsChanged.listen((_) => _reloadSoon());

    final uri = GoRouterState.of(context).uri;
    _lastRouteQuery = uri.query;
    final session = _userId.isEmpty
        ? null
        : await GridSessionStore.load(_sessionKey);
    if (!mounted) return;
    setState(() {
      if (session != null) _applySession(session);
    });
    // setScope loads the rows itself when the scope differs.
    final scope = ProjectScope.fromApi(session?['scope']);
    if (scope == controller.scope) {
      await controller.loadRows();
    } else {
      await controller.setScope(scope);
    }
    await _applyLink(uri.queryParameters);
    _sessionReady = true;
    unawaited(controller.ensureLookups());
  }

  // ─── Session & links ──────────────────────────────────────────────────────
  bool _sessionReady = false;
  String? _lastRouteQuery;

  String get _sessionKey => 'projects.v3.$_userId';

  void _applySession(Map<String, dynamic> session) {
    String name(String key) => (session[key] ?? _all).toString();
    _department = name('department');
    _client = name('client');
    _show = name('show');
    _showCellBorders = session['borders'] != false;
  }

  void _scheduleSessionSave() {
    if (!_sessionReady || _userId.isEmpty || !mounted) return;
    GridSessionStore.save(_sessionKey, {
      'scope': context.read<ProjectController>().scope.apiValue,
      'department': _department,
      'client': _client,
      'show': _show,
      'borders': _showCellBorders,
    });
  }

  /// A link from another page (e.g. the Dashboard) names the client and show
  /// by id; the grid filters by name.
  Future<void> _applyLink(Map<String, String> query) async {
    final clientId = query['clientId'];
    final showId = query['showId'];
    final department = query['department'];
    bool given(String? v) => v != null && v.isNotEmpty;
    if (!given(clientId) && !given(showId) && !given(department)) return;
    final controller = context.read<ProjectController>();
    if (given(clientId) || given(showId)) await controller.ensureLookups();
    if (!mounted) return;
    setState(() {
      _department = given(department) ? titleCaseTasks(department!) : _all;
      _client =
          controller.clients
              .where((c) => c.clientId == clientId)
              .firstOrNull
              ?.clientName ??
          _all;
      _show =
          controller.shows
              .where((s) => s.showId == showId)
              .firstOrNull
              ?.showName ??
          _all;
    });
    _scheduleSessionSave();
  }

  /// While the page is kept alive in the background, a link to it with new
  /// query parameters switches the filters.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final uri = GoRouterState.of(context).uri;
    if (uri.path != '/projects' || _lastRouteQuery == null) return;
    if (uri.query == _lastRouteQuery) return;
    _lastRouteQuery = uri.query;
    _applyLink(uri.queryParameters);
  }

  // ─── Live updates ─────────────────────────────────────────────────────────
  void _onRemoteRowUpdate(PresenceRowUpdate update) {
    if (!mounted) return;
    final controller = context.read<ProjectController>()
      ..applyRemoteRow(update.row);
    final row = controller.rowById(update.rowId);
    // Marks the cells that changed; [_syncSheet] then swaps the row itself.
    if (row != null) _sheet.replaceRowValues(update.rowId, _values(row));
  }

  /// Production or another user added, removed or moved rows. Changes come in
  /// bursts, and an open cell editor is never disturbed.
  void _reloadSoon() {
    _reloadTimer?.cancel();
    _reloadTimer = Timer(const Duration(milliseconds: 1500), () {
      if (!mounted) return;
      if (_sheet.editing != null) return _reloadSoon();
      context.read<ProjectController>().loadRows(silent: true);
    });
  }

  // ─── Filters ──────────────────────────────────────────────────────────────
  bool get _hasFilters =>
      _client != _all ||
      _show != _all ||
      (_roleDepartment == null && _department != _all);

  static bool _sameName(Object? a, String b) =>
      (a ?? '').toString().trim().toLowerCase() == b.trim().toLowerCase();

  bool _inDepartment(Map<String, dynamic> row) {
    // Someone limited to one department also keeps the shots Production gave
    // to it when a row was assigned elsewhere.
    final own = _roleDepartment;
    if (own != null) {
      return gridDepartmentMatches('${row['department'] ?? ''}', own) ||
          gridDepartmentMatches('${row['tasks'] ?? ''}', own);
    }
    return _department == _all ||
        gridDepartmentMatches('${row['department'] ?? ''}', _department);
  }

  List<Map<String, dynamic>> _filteredRows(ProjectController controller) => [
    for (final row in controller.rows)
      if (_inDepartment(row) &&
          (_client == _all || _sameName(row['client'], _client)) &&
          (_show == _all || _sameName(row['show'], _show)))
        row,
  ];

  void _setFilters({String? department, String? client, String? show}) {
    setState(() {
      _department = department ?? _department;
      if (client != null && client != _client) {
        _client = client;
        _show = _all; // shows belong to a client
      }
      _show = show ?? _show;
    });
    _scheduleSessionSave();
  }

  void _clearFilters() =>
      _setFilters(department: _all, client: _all, show: _all);

  /// Distinct names in [rows], with "All" first. [selected] stays listed even
  /// when no row has it any more.
  static List<String> _names(
    Iterable<Map<String, dynamic>> rows,
    String key,
    String selected,
  ) {
    final seen = <String, String>{};
    for (final value in [
      for (final row in rows) (row[key] ?? '').toString().trim(),
      if (selected != _all) selected,
    ]) {
      if (value.isNotEmpty) seen.putIfAbsent(value.toLowerCase(), () => value);
    }
    final names = seen.values.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return [_all, ...names];
  }

  // ─── Grid rows & columns ──────────────────────────────────────────────────
  static const Set<String> _integerKeys = {'sNo', 'frames'};
  static const Set<String> _dateKeys = {
    'startingDate',
    'completeDate',
    'uploadedOn',
  };

  /// The columns, in the order of the "Projects Table" layout. Everything up
  /// to Frames is live from Production and read-only here.
  static const List<(String key, String label)> _columnLabels = [
    ('sNo', 'S.No'),
    ('coordinator', 'Coordinator'),
    ('client', 'Client'),
    ('show', 'Show'),
    ('shotCode', 'Shot ID'),
    ('frames', 'Frames'),
    ('artistName', 'Artist Name'),
    ('levelOfShot', 'Level of Shot'),
    ('startingDate', 'Starting Date'),
    ('completeDate', 'Complete Date'),
    ('mandays', 'Mandays'),
    ('comments', 'Comments'),
    ('complexity', 'Complexity'),
    ('department', 'Department'),
    ('support', 'Support'),
    ('status', 'Status'),
    ('uploadedOn', 'Uploaded on'),
  ];

  static Object? _cell(String key, Object? raw) {
    if (SheetValues.isBlank(raw)) return null;
    if (_integerKeys.contains(key)) {
      return SheetValues.asNum(raw)?.toInt() ?? raw.toString();
    }
    if (key == 'mandays') return SheetValues.asNum(raw)?.toDouble();
    if (_dateKeys.contains(key)) {
      final date = SheetValues.asDate(raw);
      return date == null ? raw.toString() : SheetValues.isoDate(date);
    }
    return raw.toString().trim();
  }

  static Map<String, Object?> _values(Map<String, dynamic> row) => {
    for (final (key, _) in _columnLabels) key: _cell(key, row[key]),
  };

  static Map<String, dynamic>? _dataOf(SheetRow row) =>
      row.data is Map<String, dynamic>
      ? row.data as Map<String, dynamic>
      : null;

  static String? _packageKeyOf(SheetRow row) =>
      _dataOf(row)?['packageId']?.toString();

  static String _plural(int n, String noun) => '$n $noun${n == 1 ? '' : 's'}';

  /// Distinct shots and total man-days of [rows].
  static ({int shots, double mandays}) _totals(Iterable<SheetRow> rows) {
    final shots = <Object?>{};
    var mandays = 0.0;
    for (final row in rows) {
      shots.add(_dataOf(row)?['pmRowId']);
      mandays += SheetValues.asNum(row.values['mandays']) ?? 0;
    }
    return (shots: shots.length, mandays: mandays);
  }

  SheetGroupLabel _packageLabel(String key, List<SheetRow> rows) {
    final first = rows.isEmpty ? null : _dataOf(rows.first);
    final name = (first?['packageName'] ?? first?['show'] ?? '').toString();
    final client = (first?['client'] ?? '').toString();
    final received = SheetValues.asDate(first?['packageReceivedDate']);
    final totals = _totals(rows);
    return SheetGroupLabel(
      title: name.isEmpty ? 'Package $key' : name,
      subtitle: [
        if (client.isNotEmpty) client,
        if (received != null) 'Received ${displayDate(received)}',
        _plural(totals.shots, 'shot'),
        if (rows.length > totals.shots) _plural(rows.length, 'artist row'),
        if (totals.mandays > 0 && !_isArtist)
          '${SheetValues.formatNumber(totals.mandays)} man-days',
      ].join('  ·  '),
    );
  }

  /// Production's cells are dimmed; on a shot's further artist rows, which
  /// repeat them, even more.
  static SheetCellStyle? _productionCell(SheetRow row, Object? value) =>
      SheetCellStyle(
        foreground: _dataOf(row)?['isFirst'] == false
            ? GridPalette.faint
            : const Color(0xFFCBD5E1),
        tooltip: 'Live from Production Management (edit it there)',
      );

  static SheetCellStyle? _mandaysCell(SheetRow row, Object? value) {
    final data = _dataOf(row);
    final artists = (data?['assignmentCount'] as num?)?.toInt() ?? 1;
    if (artists < 2) return null;
    final total = SheetValues.asNum(data?['shotMandays']) ?? 0;
    return SheetCellStyle(
      tooltip:
          'Shot total: ${SheetValues.formatNumber(total)} man-days, '
          '$artists artist rows',
    );
  }

  List<SheetColumn> _sheetColumns() {
    // S.No … Shot ID stay in view while scrolling sideways; small screens pin
    // S.No only.
    final view = WidgetsBinding.instance.platformDispatcher.views.first;
    final pinLeading = view.physicalSize.width / view.devicePixelRatio >= 1100;
    final labels = {for (final (key, label) in _columnLabels) key: label};
    SheetColumn live(
      String key,
      double width, {
      SheetColumnType type = SheetColumnType.text,
      bool pinned = false,
    }) => SheetColumn(
      key: key,
      label: labels[key]!,
      type: type,
      width: width,
      editable: false,
      pinnedByDefault: pinned,
      styler: _productionCell,
    );
    SheetColumn date(String key) => SheetColumn(
      key: key,
      label: labels[key]!,
      type: SheetColumnType.date,
      width: 126,
      bulkEditable: true,
    );
    SheetColumn select(
      String key,
      double width,
      List<String> options, {
      bool strict = false,
      SheetFormatter? formatter,
      SheetCellStyler? styler,
    }) => SheetColumn(
      key: key,
      label: labels[key]!,
      type: SheetColumnType.select,
      width: width,
      options: options,
      strictOptions: strict,
      formatter: formatter,
      styler: styler,
      bulkEditable: true,
    );
    String tasks(Object? v) => titleCaseTasks((v ?? '').toString());
    return [
      live('sNo', 62, type: SheetColumnType.integer, pinned: true),
      live('coordinator', 130, pinned: pinLeading),
      live('client', 110, pinned: pinLeading),
      live('show', 130, pinned: pinLeading),
      live('shotCode', 150, pinned: pinLeading),
      live('frames', 84, type: SheetColumnType.integer),
      select('artistName', 140, _artistNames),
      select('levelOfShot', 124, _levelOptions),
      date('startingDate'),
      date('completeDate'),
      // Bidding man-days: hidden for Artists by default.
      const SheetColumn(
        key: 'mandays',
        label: 'Mandays',
        type: SheetColumnType.decimal,
        width: 100,
        hiddenForRoles: {AppConstants.roleArtist},
        styler: _mandaysCell,
        bulkEditable: true,
      ),
      const SheetColumn(key: 'comments', label: 'Comments', width: 200),
      select('complexity', 110, _complexityOptions, strict: true),
      select('department', 120, _departmentNames, formatter: tasks),
      select('support', 110, _supportOptions, formatter: tasks),
      select(
        'status',
        120,
        _statusOptions,
        styler: SheetStatusStyles.statusPill,
      ),
      date('uploadedOn'),
    ];
  }

  static List<String> get _departmentNames => [
    for (final d in AppConstants.pipelineDepartments) titleCaseTasks(d),
  ];

  /// Pushes the filtered rows into the grid after this frame (the grid can't
  /// be told to rebuild while the screen is building).
  void _syncSheet(ProjectController controller) {
    final signature = [
      controller.rowsRevision,
      _roleDepartment ?? _department,
      _client,
      _show,
      _artistNames.length,
    ].join('|');
    if (signature == _sheetSignature || _sheetSyncScheduled) return;
    _sheetSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _sheetSyncScheduled = false;
      if (!mounted) return;
      _sheetSignature = signature;
      if (_artistNamesShown != _artistNames.length) {
        _artistNamesShown = _artistNames.length;
        _sheet.setColumns(_sheetColumns());
      }
      final shots = <Object?>{};
      _sheet.setRows([
        for (final row in _filteredRows(controller))
          SheetRow(
            id: row['rowId'].toString(),
            values: _values(row),
            data: {...row, 'isFirst': shots.add(row['pmRowId'])},
          ),
      ]);
      final added = _newRowId;
      if (added != null) _selectArtistCell(added);
      // Filters may have changed again since this frame was built.
      if (mounted) setState(() {});
    });
  }

  // ─── Saving ───────────────────────────────────────────────────────────────
  /// One request per action, however many cells it changed. Cells the backend
  /// refuses come back as failures and the grid reverts them.
  Future<SheetCommitResult> _onSheetCommit(SheetChangeBatch batch) async {
    final refused = await context.read<ProjectController>().saveCells(
      [
        for (final c in batch.changes)
          (rowId: c.rowId, field: c.key, value: c.newValue),
      ],
      source: batch.source.name,
      batchId: batch.id,
    );
    return SheetCommitResult([
      for (final c in batch.changes)
        if (refused[ProjectController.cellKey(c.rowId, c.key)] case final why?)
          SheetCommitFailure(c.rowId, c.key, why),
    ]);
  }

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  String _shotName(SheetRow row) =>
      (row.values['shotCode'] ?? 'this shot').toString();

  bool _isOnlyRow(SheetRow row) =>
      ((_dataOf(row)?['assignmentCount'] as num?)?.toInt() ?? 1) < 2;

  /// The row the toolbar's "Add artist" works on.
  SheetRow? get _focusedRow {
    final cell = _sheet.focusCell;
    return cell == null ? null : _sheet.rowAt(cell.row);
  }

  /// A new row for the same shot directly below [row]. Its Production fields
  /// follow the shot; level, complexity, department and support are copied.
  Future<void> _addArtist(SheetRow row) async {
    if (_isChangingRows) return;
    setState(() => _isChangingRows = true);
    final result = await context.read<ProjectController>().duplicateRow(row.id);
    if (!mounted) return;
    setState(() => _isChangingRows = false);
    final id = result.rowId;
    if (id == null) return _message('Artist not added: ${result.error}');
    _message('Added a row for another artist on ${_shotName(row)}.');
    _selectArtistCell(id);
  }

  /// Goes to a new row's Artist Name; the rows reach the grid after a frame.
  void _selectArtistCell(String rowId) {
    final r = _sheet.viewIndexOf(rowId);
    final c = _sheet.columnIndexOf('artistName');
    if (r >= 0 && c >= 0) {
      _newRowId = null;
      _sheet.selectCell(CellRef(r, c));
    } else {
      _newRowId = rowId;
    }
  }

  Future<bool> _confirm(String title, String message, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: SizedBox(width: 420, child: Text(message)),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: GridPalette.danger,
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _deleteRows(List<String> ids) async {
    if (ids.isEmpty || !_deleteEnabled || _isChangingRows) return;
    final ok = await _confirm(
      'Delete ${_plural(ids.length, 'artist row')}?',
      'The shot stays in Production Management. Every shot keeps at least one '
          'row here, so a shot’s only row is skipped. This cannot be undone.',
      'Delete',
    );
    if (!ok || !mounted) return;
    await _changeRows(
      context.read<ProjectController>().deleteRows(ids),
      'Deleted',
    );
  }

  Future<void> _clearRows(List<String> ids) async {
    if (ids.isEmpty || _isChangingRows) return;
    final ok = await _confirm(
      'Clear ${_plural(ids.length, 'assignment')}?',
      'Blanks Artist Name through Uploaded on and keeps the row. The '
          'Production columns are not touched.',
      'Clear',
    );
    if (!ok || !mounted) return;
    await _changeRows(
      context.read<ProjectController>().clearRows(ids),
      'Cleared',
    );
  }

  Future<void> _changeRows(
    Future<({int done, List<String> errors})> request,
    String verb,
  ) async {
    setState(() => _isChangingRows = true);
    final result = await request;
    if (!mounted) return;
    setState(() => _isChangingRows = false);
    _sheet.clearChecked();
    final skipped = result.errors.length;
    _message(
      [
        if (result.done > 0) '$verb ${_plural(result.done, 'row')}',
        if (skipped > 0)
          '${result.done > 0 ? '$skipped skipped' : 'Nothing changed'}: '
              '${result.errors.first}',
        if (result.done == 0 && skipped == 0) 'Nothing changed',
      ].join(' · '),
    );
  }

  List<SheetRowAction> _rowActions(SheetRow row, SheetColumn column) {
    if (_isArtist) return const [];
    return [
      SheetRowAction(
        label: 'Add artist (duplicate row)',
        icon: Icons.person_add_alt_outlined,
        enabled: !_isChangingRows,
        onSelected: () => _addArtist(row),
      ),
      SheetRowAction(
        label: 'Clear assignment…',
        icon: Icons.cleaning_services_outlined,
        enabled: !_isChangingRows,
        onSelected: () => _clearRows([row.id]),
      ),
      if (_deleteEnabled)
        SheetRowAction(
          label: _isOnlyRow(row)
              ? 'Delete row (the shot’s only row)'
              : 'Delete row…',
          icon: Icons.delete_outline,
          danger: !_isOnlyRow(row),
          enabled: !_isChangingRows && !_isOnlyRow(row),
          onSelected: () => _deleteRows([row.id]),
        ),
    ];
  }

  // ─── Page ─────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final controller = context.watch<ProjectController>();
    _syncSheet(controller);
    return GridPageTheme(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: Stack(
          children: [
            // Header numbers and toolbar counts follow every grid change and
            // the people online.
            ListenableBuilder(
              listenable: Listenable.merge([_sheet, ?_presence]),
              builder: (context, _) => GridPageBody(
                chrome: [
                  const SizedBox(height: 4),
                  GridPageHeader(
                    title: widget.moduleLabel,
                    icon: Icons.movie_filter_outlined,
                    subtitle: controller.scope == ProjectScope.active
                        ? 'Live from Production Management · Client Status '
                              'WIP and Awaiting Approval'
                        : 'Live from Production Management · all shots',
                    stats: controller.rows.isEmpty
                        ? const []
                        : _headerStats(controller),
                  ),
                  const SizedBox(height: 14),
                  _toolbar(controller),
                  const SizedBox(height: 10),
                  _summaryStrip(controller),
                  const SizedBox(height: 12),
                ],
                grid: _grid(controller),
              ),
            ),
            if (_isImporting)
              Positioned.fill(
                child: ColoredBox(
                  color: Colors.black54,
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 28,
                        vertical: 22,
                      ),
                      decoration: BoxDecoration(
                        color: GridPalette.surfaceRaised,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: GridPalette.border),
                      ),
                      child: const Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          CircularProgressIndicator(
                            color: AppColors.brandGreen,
                          ),
                          SizedBox(height: 14),
                          Text(
                            'Importing data…',
                            style: TextStyle(
                              color: GridPalette.text,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Live numbers for the page header, one count per shot.
  List<GridStat> _headerStats(ProjectController controller) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final seen = <Object?>{};
    var wip = 0;
    var awaiting = 0;
    var overdue = 0;
    var unassigned = 0;
    for (final row in _filteredRows(controller)) {
      if (SheetValues.isBlank(row['artistName'])) unassigned++;
      if (!seen.add(row['pmRowId'])) continue;
      final status = (row['clientStatus'] ?? '').toString().toLowerCase();
      final notes = (row['reviewNotes'] ?? '').toString().toLowerCase();
      if (status.contains('approval') || notes.contains('waiting')) {
        awaiting++;
      } else if (status.trim() == 'wip') {
        wip++;
      }
      final eta = SheetValues.asDate(row['eta']);
      if (eta != null &&
          !SheetStatusStyles.isClosed(status) &&
          DateTime(eta.year, eta.month, eta.day).isBefore(today)) {
        overdue++;
      }
    }
    final others = _presence?.others.map((u) => u.userId).toSet().length ?? 0;
    return [
      GridStat(
        label: 'WIP',
        value: '$wip',
        color: SheetStatusStyles.blue,
        icon: Icons.play_circle_outline,
      ),
      GridStat(
        label: 'awaiting approval',
        value: '$awaiting',
        color: GridPalette.warning,
        icon: Icons.hourglass_empty,
      ),
      GridStat(
        label: 'overdue',
        value: '$overdue',
        color: overdue > 0 ? GridPalette.danger : GridPalette.muted,
        icon: Icons.schedule,
        highlight: overdue > 0,
        tooltip: 'The Production ETA has passed and the shot is open',
      ),
      GridStat(
        label: 'unassigned',
        value: '$unassigned',
        color: unassigned > 0 ? GridPalette.warning : GridPalette.muted,
        icon: Icons.person_off_outlined,
        tooltip: 'Rows with no artist',
      ),
      if (others > 0)
        GridStat(
          label: others == 1 ? 'other user here' : 'other users here',
          value: '$others',
          color: GridPalette.info,
          icon: Icons.people_alt_outlined,
        ),
    ];
  }

  /// Department, Client, Show, Total Shots and Total Mandays. The first three
  /// are the grid's filters; the totals count the rows that pass them and the
  /// column filters.
  Widget _summaryStrip(ProjectController controller) {
    final own = _roleDepartment;
    final totals = _totals(_sheet.filteredRows);
    Widget filter(
      String label,
      String value,
      List<String> options,
      ValueChanged<String> onChanged,
    ) => _SummaryCell(
      label: label,
      width: 176,
      child: CustomDropdown<String>(
        labelText: label,
        compact: true,
        value: options.firstWhere(
          (o) => _sameName(o, value),
          orElse: () => value,
        ),
        items: [
          ...options,
          if (!options.any((o) => _sameName(o, value))) value,
        ],
        itemToString: (v) => v,
        onChanged: options.length < 2 ? null : (v) => onChanged(v ?? _all),
      ),
    );
    final departments = {
      for (final name in [
        ..._departmentNames,
        for (final row in controller.rows)
          ...('${row['department'] ?? ''}').split(RegExp('[,/&+]')),
      ])
        if (name.trim().isNotEmpty)
          name.trim().toLowerCase(): titleCaseTasks(name),
    }.values.toList();
    final clientRows = controller.rows.where(
      (r) => _client == _all || _sameName(r['client'], _client),
    );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: GridPalette.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: GridPalette.border),
      ),
      child: Wrap(
        spacing: 18,
        runSpacing: 10,
        children: [
          filter(
            'DEPARTMENT',
            own == null ? _department : titleCaseTasks(own),
            own == null ? [_all, ...departments] : [titleCaseTasks(own)],
            (v) => _setFilters(department: v),
          ),
          filter(
            'CLIENT',
            _client,
            _names(controller.rows, 'client', _client),
            (v) => _setFilters(client: v),
          ),
          filter(
            'SHOW',
            _show,
            _names(clientRows, 'show', _show),
            (v) => _setFilters(show: v),
          ),
          _SummaryCell(
            label: 'TOTAL SHOTS',
            child: _SummaryNumber('${totals.shots}'),
          ),
          if (!_isArtist)
            _SummaryCell(
              label: 'TOTAL MANDAYS',
              child: _SummaryNumber(SheetValues.formatNumber(totals.mandays)),
            ),
          if (_hasFilters)
            GridButton(
              icon: Icons.filter_alt_off_outlined,
              label: 'Clear filters',
              onPressed: _clearFilters,
            ),
        ],
      ),
    );
  }

  Widget _toolbar(ProjectController controller) {
    final checked = _sheet.checkedRowIds.toList();
    final focused = _focusedRow;
    return GridToolbar(
      groups: [
        GridToolbarGroup(
          children: [
            for (final scope in ProjectScope.values)
              GridButton(
                icon: scope == ProjectScope.active
                    ? Icons.pending_actions_outlined
                    : Icons.view_list_outlined,
                label: scope.label,
                kind: GridButtonKind.toggle,
                selected: controller.scope == scope,
                tooltip: scope == ProjectScope.active
                    ? 'Shots whose Client Status is WIP or awaiting approval'
                    : 'Every shot in Production Management',
                onPressed: () => controller
                    .setScope(scope)
                    .then((_) => _scheduleSessionSave()),
              ),
          ],
        ),
        if (!_isArtist)
          GridToolbarGroup(
            children: [
              GridButton(
                icon: Icons.person_add_alt_outlined,
                label: 'Add artist',
                busy: _isChangingRows,
                tooltip: focused == null
                    ? 'Select a shot first: adds a row for another artist'
                    : 'Add a row for another artist on ${_shotName(focused)}',
                onPressed: focused == null || _isChangingRows
                    ? null
                    : () => _addArtist(focused),
              ),
              if (checked.isNotEmpty)
                GridButton(
                  icon: Icons.cleaning_services_outlined,
                  label: 'Clear ${checked.length}',
                  tooltip: 'Blank the assignment fields of the checked rows',
                  onPressed: _isChangingRows ? null : () => _clearRows(checked),
                ),
              if (checked.isNotEmpty && _deleteEnabled)
                GridButton(
                  icon: Icons.delete_outline,
                  label: 'Delete ${checked.length}',
                  kind: GridButtonKind.danger,
                  tooltip: 'Delete the checked artist rows',
                  onPressed: _isChangingRows
                      ? null
                      : () => _deleteRows(checked),
                ),
            ],
          ),
        GridToolbarGroup(
          children: [
            GridButton(
              icon: Icons.download_outlined,
              label: 'Export',
              busy: _isExporting,
              tooltip: 'Download the listed rows as Excel',
              onPressed: _isExporting ? null : _exportAsExcel,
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
              busy: controller.isLoading,
              tooltip: 'Reload from Production Management',
              onPressed: controller.isLoading ? null : controller.loadRows,
            ),
          ],
        ),
        // These feed the Tasks module; the grid's own shots come from
        // Production Management.
        if (_importEnabled || _isBroadAccess)
          GridToolbarGroup(
            children: [
              GridMenuButton(
                icon: Icons.task_alt_outlined,
                label: 'Tasks data',
                busy: _isImporting || _isSavingImport,
                entries: [
                  if (_importEnabled) ...[
                    GridMenuEntry(
                      icon: Icons.upload_file_outlined,
                      label: 'Import file',
                      description:
                          'Shots for the Tasks page (.xlsx, .xls, .csv)',
                      onSelected: () => _pickAndParseExcel(controller),
                    ),
                    GridMenuEntry(
                      icon: Icons.content_paste_go_outlined,
                      label: 'Paste CSV',
                      description:
                          'Shots for the Tasks page, from a spreadsheet',
                      onSelected: () => _openPasteCsvDialog(controller),
                    ),
                    GridMenuEntry(
                      icon: Icons.add_photo_alternate_outlined,
                      label: 'New shot',
                      description: 'Add one shot to the Tasks page',
                      onSelected: () => _openShotDialog(controller),
                    ),
                  ],
                  if (_isBroadAccess) ...[
                    GridMenuEntry(
                      icon: Icons.business_outlined,
                      label: 'New client',
                      onSelected: () => _openCreateDialog(
                        _ClientDialog(controller: controller),
                        'Client created',
                      ),
                    ),
                    GridMenuEntry(
                      icon: Icons.movie_outlined,
                      label: 'New show',
                      onSelected: () async {
                        await controller.ensureLookups();
                        if (!mounted) return;
                        await _openCreateDialog(
                          _ShowFormDialog(
                            controller: controller,
                            clientName: _client,
                          ),
                          'Show created',
                        );
                      },
                    ),
                  ],
                ],
              ),
            ],
          ),
      ],
    );
  }

  Widget _grid(ProjectController controller) {
    if (controller.isLoading && controller.rows.isEmpty) {
      return const GridLoadingState(message: 'Loading shots…');
    }
    if (controller.error != null) {
      return GridEmptyState(
        icon: Icons.cloud_off_outlined,
        color: GridPalette.danger,
        title: 'Couldn’t load the shots',
        message: controller.error!,
        action: FilledButton.icon(
          onPressed: controller.loadRows,
          icon: const Icon(Icons.refresh, size: 18),
          label: const Text('Try again'),
        ),
      );
    }
    if (controller.rows.isEmpty) {
      final active = controller.scope == ProjectScope.active;
      return GridEmptyState(
        icon: Icons.movie_outlined,
        title: active ? 'No shots in progress' : 'No shots yet',
        message: active
            ? 'Shots appear here when their Client Status in Production '
                  'Management is WIP or Awaiting Approval.'
            : 'Add shots in Production Management; they appear here at once.',
        action: active
            ? OutlinedButton(
                onPressed: () => controller.setScope(ProjectScope.all),
                child: const Text('Show all shots'),
              )
            : null,
      );
    }
    return SheetGrid(
      controller: _sheet,
      gridId: _gridId,
      presence: _presence,
      // v3: layouts saved for the old columns would undo the new order.
      layoutStorageKey: 'projects.v3.$_userId',
      userRole: _userRole,
      showCellBorders: _showCellBorders,
      rowLabel: _shotName,
      rowActions: _rowActions,
      emptyMessage: 'No shots match the department, client and show.',
    );
  }

  // ─── Export ───────────────────────────────────────────────────────────────
  Future<void> _exportAsExcel() async {
    final rows = _sheet.filteredRows;
    if (rows.isEmpty) return _message('No rows available to export.');
    setState(() => _isExporting = true);
    try {
      final excel = Excel.createExcel();
      final sheet = excel[excel.getDefaultSheet() ?? 'Projects'];
      final lastCol = _columnLabels.length - 1;
      final totals = _totals(rows);
      void add(List<CellValue> cells, CellStyle? style, {double? height}) {
        final index = sheet.maxRows;
        sheet.appendRow([
          ...cells,
          for (var i = cells.length; i <= lastCol; i++) TextCellValue(''),
        ]);
        if (style != null) {
          ExcelExportUtils.styleRow(
            sheet,
            rowIndex: index,
            fromCol: 0,
            toCol: lastCol,
            style: style,
          );
        }
        if (height != null) {
          ExcelExportUtils.setRowHeight(sheet, index, height);
        }
      }

      CellValue cell(String key, Object? value) {
        if (value == null) return TextCellValue('');
        if (value is int) return IntCellValue(value);
        if (value is num) return DoubleCellValue(value.toDouble());
        return TextCellValue(SheetValues.display(_sheet.column(key)!, value));
      }

      ExcelExportUtils.setColumnWidths(sheet, const [
        8, 16, 14, 16, 18, 10, 18, 16, 15, 15, 12, 30, 13, 14, 12, 13, 15, //
      ]);
      final titleRow = sheet.maxRows;
      add(
        [TextCellValue(widget.moduleLabel)],
        ExcelExportUtils.titleCellStyle(),
        height: 34,
      );
      ExcelExportUtils.mergeRowAcross(
        sheet,
        rowIndex: titleRow,
        fromCol: 0,
        toCol: lastCol,
      );
      add(const [], null);
      add(
        [
          for (final label in const [
            'DEPARTMENT', 'CLIENT', 'SHOW', 'TOTAL SHOTS', 'TOTAL MANDAYS', //
          ])
            TextCellValue(label),
        ],
        ExcelExportUtils.metaLabelStyle(),
        height: 26,
      );
      add(
        [
          TextCellValue(_roleDepartment ?? _department),
          TextCellValue(_client),
          TextCellValue(_show),
          IntCellValue(totals.shots),
          DoubleCellValue(totals.mandays),
        ],
        ExcelExportUtils.metaValueStyle(),
        height: 26,
      );
      add(const [], null);
      add(
        [for (final (_, label) in _columnLabels) TextCellValue(label)],
        ExcelExportUtils.tableHeaderStyle(),
        height: 26,
      );
      final dataStyle = ExcelExportUtils.dataCellStyle();
      for (final row in rows) {
        add(
          [for (final (key, _) in _columnLabels) cell(key, row.values[key])],
          dataStyle,
          height: 26,
        );
      }

      final bytes = excel.encode();
      if (bytes == null || bytes.isEmpty) {
        throw Exception('Unable to generate Excel file');
      }
      final now = DateTime.now();
      final fileName = ExcelExportUtils.buildExportFileName(
        prefix: '${widget.exportFilePrefix}_export',
        department: _roleDepartment ?? _department,
        month: now.month,
        year: now.year,
      );
      await FileSaver.instance.saveFile(
        name: fileName.replaceAll('.xlsx', ''),
        bytes: Uint8List.fromList(bytes),
        fileExtension: 'xlsx',
        mimeType: MimeType.microsoftExcel,
      );
      _message('Downloaded: $fileName');
    } catch (e) {
      _message('Export failed: $e');
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  // ─── Shots for the Tasks module: create & import ──────────────────────────
  Future<void> _openCreateDialog(Widget dialog, String done) async {
    final created = await showDialog<bool>(
      context: context,
      builder: (_) => dialog,
    );
    if (created == true) _message(done);
  }

  Future<void> _openShotDialog(ProjectController controller) async {
    final target = await _resolveImportTarget(
      controller,
      title: 'New shot for Tasks',
    );
    if (target == null || !mounted) return;
    await _openCreateDialog(
      _ShotDialog(
        controller: controller,
        showId: target.showId,
        department: target.department,
      ),
      'Shot saved. It is listed on the Tasks page.',
    );
  }

  /// Asks which show (and optionally department) new shots belong to.
  Future<_ImportTargetResult?> _resolveImportTarget(
    ProjectController controller, {
    String title = 'Import shots for Tasks',
  }) async {
    await controller.ensureLookups();
    if (!mounted) return null;
    return showDialog<_ImportTargetResult>(
      context: context,
      builder: (_) => _ImportTargetDialog(
        controller: controller,
        title: title,
        showName: _show,
        department: _roleDepartment,
      ),
    );
  }

  Future<void> _pickAndParseExcel(ProjectController controller) async {
    // Never ask the user for client/show: every row names its own in the file.
    setState(() => _isImporting = true);
    await controller.ensureLookups();
    try {
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['xlsx', 'xls', 'xlsm', 'xlsb', 'ods', 'csv'],
        withData: true,
      );
      final file = result?.files.single;
      final bytes = file?.bytes;
      if (bytes == null || bytes.isEmpty) {
        return;
      }
      final extension =
          ((file?.extension ?? '').trim().isNotEmpty
                  ? file!.extension!
                  : file?.name.split('.').last ?? '')
              .toLowerCase();

      // Heavy decode, parse, and API upload all happen in a background isolate.
      final outcome = await compute(
        _parseAndSaveImportInIsolate,
        <String, dynamic>{
          'bytes': bytes,
          'extension': extension,
          'showId': '',
          'department': '',
          'shotStatuses': AppConstants.shotStatuses,
          'baseUrl': ApiConstants.baseUrl,
          'endpoint': ApiConstants.projectShotsBulkUpsert,
          'token': ApiController.instance.getToken(),
          // Pass the user's shows (id + name) so each imported row can
          // resolve its own show from the file's "Show" column instead of
          // blindly stamping the toolbar's selected show on every row.
          'shows': controller.shows
              .map(
                (s) => <String, String>{
                  'showId': s.showId,
                  'showName': s.showName,
                  'clientId': s.clientId,
                },
              )
              .toList(),
          // Pass the user's clients (id + name) so each imported row can
          // resolve its own client from the file's "Client" column.
          'clients': controller.clients
              .map(
                (c) => <String, String>{
                  'clientId': c.clientId,
                  'clientName': c.clientName,
                },
              )
              .toList(),
          'targetShowId': '',
        },
      );

      if (!mounted) return;

      final total = (outcome['total'] as int?) ?? 0;
      final created = (outcome['created'] as int?) ?? 0;
      final updated = (outcome['updated'] as int?) ?? 0;
      final errors = ((outcome['errors'] as List<dynamic>?) ?? const [])
          .map((e) => e.toString())
          .toList(growable: false);
      final notes = ((outcome['notes'] as List<dynamic>?) ?? const [])
          .map((e) => e.toString())
          .toList(growable: false);
      setState(() {
        _importFeedback
          ..clear()
          ..addAll(errors)
          ..addAll(notes);
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Saved $total shots for the Tasks page '
            '(created: $created, updated: $updated, errors: ${errors.length})',
          ),
        ),
      );
      _showImportFeedback();
    } on UnsupportedError catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(e.message ?? 'Unsupported file')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Import failed: $e')));
    } finally {
      if (mounted) setState(() => _isImporting = false);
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

  Future<void> _openPasteCsvDialog(ProjectController controller) async {
    final target = await _resolveImportTarget(controller);
    if (target == null || !mounted) return;
    _csvPasteController.clear();
    final shouldImport = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Paste CSV Data'),
        content: SizedBox(
          width: SizeConfig.screenWidth(dialogContext) < 700
              ? SizeConfig.width(dialogContext, 0.92)
              : SizeConfig.scaleWidth(dialogContext, 620),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Paste data rows only — no header row needed. '
                'Columns must follow the order below:',
                style: TextStyle(fontSize: SizeConfig.fontSize(context, 12)),
              ),
              SizedBox(height: SizeConfig.scaleHeight(context, 8)),
              _csvTemplateChips(dialogContext, _projectPositionalLabels),
              SizedBox(height: SizeConfig.scaleHeight(context, 10)),
              TextField(
                controller: _csvPasteController,
                minLines: SizeConfig.deviceValue(
                  context,
                  mobile: 6,
                  desktop: 8,
                ),
                maxLines: SizeConfig.deviceValue(
                  context,
                  mobile: 10,
                  desktop: 14,
                ),
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  hintText: 'e.g. SH010,1001,1080,80,...',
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

    if (shouldImport != true) {
      return;
    }

    setState(() => _isImporting = true);
    try {
      // Parse the pasted CSV in a background isolate so the UI never janks.
      final rows = await compute(_parseCsvTextInIsolate, <String, dynamic>{
        'text': _csvPasteController.text,
        'showId': target.showId,
        'department': target.department,
        'shotStatuses': AppConstants.shotStatuses,
        // Same shows list as the file import — lets pasted rows with a
        // header that includes a Show column resolve per-row too.
        'shows': controller.shows
            .map(
              (s) => <String, String>{
                'showId': s.showId,
                'showName': s.showName,
                'clientId': s.clientId,
              },
            )
            .toList(),
        // Same clients list as the file import — lets pasted rows with a
        // header that includes a Client column resolve per-row too.
        'clients': controller.clients
            .map(
              (c) => <String, String>{
                'clientId': c.clientId,
                'clientName': c.clientName,
              },
            )
            .toList(),
        'targetShowId': target.showId,
      });
      if (!mounted) return;
      if (rows.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No rows could be imported.')),
        );
      } else {
        setState(() => _importFeedback.clear());
        await _uploadImportedRows(controller, rows);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('CSV paste failed: $e')));
    } finally {
      if (mounted) setState(() => _isImporting = false);
    }
  }

  Future<void> _uploadImportedRows(
    ProjectController controller,
    List<Map<String, dynamic>> rows,
  ) async {
    setState(() {
      _isSavingImport = true;
    });
    _importFeedback.clear();
    const chunkSize = 100; // send in batches to avoid huge JSON payloads
    var totalCreated = 0;
    var totalUpdated = 0;
    var totalErrors = 0;
    var failed = false;

    try {
      for (var i = 0; i < rows.length; i += chunkSize) {
        final end = (i + chunkSize).clamp(0, rows.length);
        final chunk = rows.sublist(i, end);
        final batchLabel = '${i + 1}-${math.min(end, rows.length)}';
        final response = await controller.bulkUpsertShots(chunk);

        if (!mounted) return;

        if (response == null) {
          final message =
              controller.importError ?? 'Unable to save batch $batchLabel';
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(message)));
          failed = true;
          break;
        }

        totalCreated += (response['created'] as int?) ?? 0;
        totalUpdated += (response['updated'] as int?) ?? 0;
        final errs = (response['errors'] as List<dynamic>?) ?? const [];
        final notes = (response['notes'] as List<dynamic>?) ?? const [];
        totalErrors += errs.length;
        _importFeedback.addAll(errs.map((e) => e.toString()));
        _importFeedback.addAll(notes.map((e) => e.toString()));

        // Update progress on every batch
        setState(() {});

        if (mounted && i + chunkSize < rows.length) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Saved batch $batchLabel… ($totalCreated created, $totalUpdated updated so far)',
              ),
              duration: const Duration(seconds: 1),
            ),
          );
        }
      }

      if (!failed && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Import complete, see the Tasks page. Created: $totalCreated, Updated: $totalUpdated, Errors: $totalErrors',
            ),
          ),
        );
      }
      if (mounted) _showImportFeedback();
    } finally {
      if (mounted) setState(() => _isSavingImport = false);
    }
  }

  /// Shows the per-row feedback (warnings / auto-created users) from the last
  /// import so the user can see exactly why some cells may be empty.
  void _showImportFeedback() {
    if (_importFeedback.isEmpty || !mounted) return;
    final items = _importFeedback.length > 12
        ? <String>[
            ..._importFeedback.take(12),
            '… and ${_importFeedback.length - 12} more',
          ]
        : List<String>.from(_importFeedback);
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Import feedback'),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: items.length,
            itemBuilder: (_, i) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text(items[i], style: const TextStyle(fontSize: 13)),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }
}

/// A labelled cell of the summary strip above the Projects grid.
class _SummaryCell extends StatelessWidget {
  const _SummaryCell({required this.label, required this.child, this.width});

  final String label;
  final Widget child;
  final double? width;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(
            color: GridPalette.muted,
            fontSize: 11,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.5,
          ),
        ),
        const SizedBox(height: 5),
        child,
      ],
    ),
  );
}

class _SummaryNumber extends StatelessWidget {
  const _SummaryNumber(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 38,
    child: Align(
      alignment: Alignment.centerLeft,
      widthFactor: 1,
      child: Text(
        text,
        style: const TextStyle(
          color: GridPalette.text,
          fontSize: 20,
          fontWeight: FontWeight.w700,
        ),
      ),
    ),
  );
}

// ═══════════════════════════════════════════════════════════════════════════════
// Top-level import-parsing helpers (usable from isolates via compute())
// ═══════════════════════════════════════════════════════════════════════════════

String _normalizeHeaderT(String input) {
  return input
      .trim()
      .toLowerCase()
      .replaceAll(' ', '_')
      .replaceAll('-', '_')
      .replaceAll('.', '');
}

String _sanitizeHeaderKeyT(String input) {
  return input.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
}

/// Words that identify an import header cell.  Used to locate the real header
/// row in department templates that put a title / spacer above the column
/// headers (e.g. the Roto header-requirement template).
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

/// Locates the real header row in an Excel sheet.  Falls back to row 0 when
/// no row scores strongly enough (files that already start with the header).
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

/// Every project date column is MONTH + DAY with the year skipped (the years
/// are always replaced by the current one), so "7/18" is 18 July and an Excel
/// `mmm-yy` cell holding 1 Aug 2025 is the 25th of August — never a year.
String? _toIsoDateT(dynamic value) => excelEtaToIso(value);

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

bool _isHeaderLikeRowT(List<String> cellValues, Set<String> headerLabels) {
  final normalizedValues = cellValues
      .map((cell) => _normalizeHeaderT(cell))
      .where((value) => value.isNotEmpty)
      .toList(growable: false);
  if (normalizedValues.isEmpty) return false;
  var matches = 0;
  const headerSignalWords = <String>{
    'shot',
    'frame',
    'start',
    'end',
    'total',
    'coordinator',
    'client',
    'show',
    'artist',
    'level',
    'allocation',
    'eta',
    'date',
    'wip',
    'manday',
    'consumed',
    'saved',
    'approved',
    'comment',
    'complexity',
    'status',
    'from',
    'paint',
    'roto',
    'comp',
    'mm',
    'note',
    'bid',
  };
  for (final value in normalizedValues) {
    final isHeaderMatch = headerLabels.contains(value);
    final containsSignalWord = headerSignalWords.any(
      (word) => value.contains(word),
    );
    if (isHeaderMatch || containsSignalWord) matches++;
  }
  final nonEmptyCount = normalizedValues.length;
  if (nonEmptyCount == 0) return false;
  // A very short row is only skipped when every cell looks like a header —
  // otherwise sparse data rows (e.g. just a shot code) would be dropped.
  if (nonEmptyCount <= 2) return matches > 0 && matches == nonEmptyCount;
  final matchRatio = matches / nonEmptyCount;
  return nonEmptyCount >= 4 && matchRatio >= 0.6;
}

dynamic _pickFieldValueT(
  Map<String, dynamic> row,
  List<String> aliases, {
  int? fallbackColumnIndex,
}) {
  for (final alias in aliases) {
    if (!row.containsKey(alias)) continue;
    final value = row[alias];
    if (value != null && value.toString().trim().isNotEmpty) return value;
  }
  final aliasKeys = aliases
      .map(_sanitizeHeaderKeyT)
      .where((k) => k.isNotEmpty)
      .toList(growable: false);
  String? bestKey;
  var bestScore = 0;
  for (final entry in row.entries) {
    final key = entry.key.toString();
    if (key.startsWith('col_')) continue;
    final value = entry.value;
    if (value == null || value.toString().trim().isEmpty) continue;
    final normalizedKey = _sanitizeHeaderKeyT(key);
    if (normalizedKey.isEmpty) continue;
    var score = 0;
    for (final alias in aliasKeys) {
      if (normalizedKey == alias) {
        score = math.max(score, 4);
        continue;
      }
      if (normalizedKey.contains(alias) || alias.contains(normalizedKey)) {
        score = math.max(score, 3);
        continue;
      }
      if (alias.length >= 4 && normalizedKey.contains(alias.substring(0, 4))) {
        score = math.max(score, 2);
      }
    }
    if (score > bestScore) {
      bestScore = score;
      bestKey = key;
    }
  }
  if (bestKey != null && bestScore > 0) return row[bestKey];
  if (fallbackColumnIndex != null) {
    final fallbackValue = row['col_$fallbackColumnIndex'];
    if (fallbackValue != null && fallbackValue.toString().trim().isNotEmpty) {
      return fallbackValue;
    }
  }
  return null;
}

/// Header aliases recognised for the file's "Client" column.
const List<String> _clientHeaderAliases = [
  'client',
  'client_name',
  'clientname',
  'client_name_2',
  'customer',
  'customer_name',
];

/// Header aliases recognised for the file's "Show" column.
const List<String> _showHeaderAliases = [
  'show',
  'show_name',
  'showname',
  'show_name_2',
  'program',
  'project_name',
];

/// Whether the file actually HAS a column matching any of [aliases] (an empty
/// value in that column is still "present", so callers can enforce the
/// skip-if-empty rule).  Mirrors `_pickFieldValueT`'s fuzzy key scoring so
/// header spelling variants like "Client Name" / "client_name" both count.
bool _hasHeaderKeyT(Map<String, dynamic> row, List<String> aliases) {
  final aliasKeys = aliases
      .map(_sanitizeHeaderKeyT)
      .where((k) => k.isNotEmpty)
      .toList(growable: false);
  if (aliasKeys.isEmpty) return false;
  for (final entry in row.entries) {
    final key = entry.key.toString();
    if (key.startsWith('col_')) continue;
    final normalizedKey = _sanitizeHeaderKeyT(key);
    if (normalizedKey.isEmpty) continue;
    for (final alias in aliasKeys) {
      if (normalizedKey == alias ||
          normalizedKey.contains(alias) ||
          alias.contains(normalizedKey)) {
        return true;
      }
    }
  }
  return false;
}

Map<String, dynamic> _toApiImportRowT(
  Map<String, dynamic> row,
  String showId,
  String department,
  List<String> shotStatuses, {
  List<Map<String, String>>? showsList,
  List<Map<String, String>>? clientsList,
  String targetShowId = '',
}) {
  // These headers are matched exactly and taken out first: the lookups below
  // match parts of a header, so "Client Status" would pass for "Client" and
  // "Internal Status" for "Status".
  row = Map<String, dynamic>.of(row);
  final clientStatus = row.remove('client_status');
  if ((clientStatus ?? '').toString().trim().isNotEmpty) {
    row['status'] = clientStatus;
  }
  final hasInternalStatus = row.containsKey('internal_status');
  final internalStatus = (row.remove('internal_status') ?? '')
      .toString()
      .trim();
  final hasUploadedOn = row.containsKey('uploaded_on');
  final uploadedOn = excelDateToIso(row.remove('uploaded_on'));
  // Client + Show come from the file — the user is never asked.  Rules:
  //  * If the file HAS a Client column but the row's value is empty → skip
  //    the row (empty showId signals the caller).
  //  * Same for an empty Show value when the file has a Show column.
  //  * When the file names BOTH a client and a show, the show must resolve
  //    under that client — the toolbar's show is never stamped over the
  //    file's values (no match → skip).
  //  * Otherwise the toolbar-selected show (if any) is only a fallback.
  var resolvedShowId = showId;
  var resolvedClientId = '';
  final hasClientColumn = _hasHeaderKeyT(row, _clientHeaderAliases);
  final hasShowColumn = _hasHeaderKeyT(row, _showHeaderAliases);
  final fileClientRaw = (_pickFieldValueT(row, _clientHeaderAliases) ?? '')
      .toString()
      .trim();
  final fileShowRaw = (_pickFieldValueT(row, _showHeaderAliases) ?? '')
      .toString()
      .trim();
  if (hasClientColumn && fileClientRaw.isEmpty) {
    // The file demands a client but this row has none → skip.
    resolvedShowId = '';
  } else if (hasShowColumn && fileShowRaw.isEmpty) {
    // The file demands a show but this row has none → skip.
    resolvedShowId = '';
  } else if (fileShowRaw.isNotEmpty && showsList != null) {
    resolvedClientId = fileClientRaw.isNotEmpty && clientsList != null
        ? resolveClientId(fileClientRaw, clientsList)
        : '';
    // Strict when the file names BOTH a client and a show: the show must
    // match under that client.  Non-strict keeps the toolbar fallback for
    // files that have a Show column but no (resolvable) Client column.
    final strict = resolvedClientId.isNotEmpty;
    final matched = resolveShowId(
      fileShowRaw,
      showsList,
      clientScopeId: strict ? resolvedClientId : null,
      targetShowId: targetShowId,
      fallbackShowId: strict ? '' : showId,
    );
    if (matched.isNotEmpty) resolvedShowId = matched;
    // strict && no match → resolvedShowId stays '' → row skipped.
  }
  final shotCode =
      (_pickFieldValueT(row, [
                'shot_id',
                'shot',
                'shotcode',
                'shot_id_code',
                'shot_code',
                'shot_name',
                'shotname',
              ], fallbackColumnIndex: 0) ??
              '')
          .toString()
          .trim();
  final statusRaw =
      (_pickFieldValueT(row, [
                'status',
                'shot_status',
                'pipeline_status',
              ], fallbackColumnIndex: 27) ??
              'Awaiting Approval')
          .toString()
          .trim();
  final status = shotStatuses.contains(statusRaw)
      ? statusRaw
      : 'Awaiting Approval';
  // A shot may belong to multiple departments (comma-separated).  Prefer a
  // department column in the file; fall back to the selected department.
  final fileDept = _pickFieldValueT(row, [
    'department',
    'dept',
    'departments',
    'task',
    'tasks',
    'pipeline_department',
  ]);
  final rawDept = (fileDept ?? department ?? '').toString().trim();
  final dept = rawDept
      .split(',')
      .map((d) => d.trim())
      .where((d) => d.isNotEmpty)
      .toList()
      .join(',');
  return {
    'showId': resolvedShowId,
    'clientId': resolvedClientId,
    'department': dept,
    'shotCode': shotCode,
    'frameIn': _toIntValueT(
      _pickFieldValueT(row, [
        'frame_in',
        'framein',
        'start_frame',
      ], fallbackColumnIndex: 5),
    ),
    'frameOut': _toIntValueT(
      _pickFieldValueT(row, [
        'frame_out',
        'frameout',
        'end_frame',
      ], fallbackColumnIndex: 6),
    ),
    'totalFrames': _toIntValueT(
      _pickFieldValueT(row, [
        'total_frames',
        'totalframes',
        'total frames',
      ], fallbackColumnIndex: 7),
    ),
    'supervisorBid': _toDoubleValueT(
      _pickFieldValueT(row, [
        'supervisor_bid',
        'supervisorbid',
        'sup_bid',
        'supervisor_estimate',
      ]),
    ),
    'clientBid': _toDoubleValueT(
      _pickFieldValueT(row, [
        'client_bid',
        'clientbid',
        'cli_bid',
        'client_estimate',
      ]),
    ),
    'clientEta': _toIsoDateT(
      _pickFieldValueT(row, [
        'client_eta',
        'eta',
        'client_due',
        'delivery_date',
      ], fallbackColumnIndex: 16),
    ),
    // The Excel "ETA" column is the delivery due date — populate BOTH
    // client_eta and due_date so imported shots appear on the Today's
    // Pickouts page (which matches on due_date/allocated_date/client_eta).
    'dueDate': _toIsoDateT(
      _pickFieldValueT(row, [
        'due_date',
        'due',
        'eta',
        'client_eta',
        'delivery_date',
      ], fallbackColumnIndex: 16),
    ),
    'coordinator':
        (_pickFieldValueT(row, [
                  'coordinator',
                  'coord',
                ], fallbackColumnIndex: 1) ??
                '')
            .toString(),
    'levelOfShot':
        (_pickFieldValueT(row, [
                  'level_of_shot',
                  'levelofshot',
                  'shot_level',
                  'level',
                ], fallbackColumnIndex: 9) ??
                '')
            .toString(),
    'allocationDate': _toIsoDateT(
      _pickFieldValueT(row, [
        'allocation_date',
        'allocationdate',
      ], fallbackColumnIndex: 10),
    ),
    'allocationEta': _toIsoDateT(
      _pickFieldValueT(row, [
        'allocation_eta',
        'allocationeta',
        'alloc_eta',
      ], fallbackColumnIndex: 11),
    ),
    'startingDate': _toIsoDateT(
      _pickFieldValueT(row, [
        'starting_date',
        'start_date',
        'startingdate',
      ], fallbackColumnIndex: 12),
    ),
    'completeDate': _toIsoDateT(
      _pickFieldValueT(row, [
        'complete_date',
        'completion_date',
        'completed_date',
      ], fallbackColumnIndex: 13),
    ),
    'dailyWip': _toDoubleValueT(
      _pickFieldValueT(row, [
        'daily_wip',
        'dailywip',
        'wip',
        'daily_wip_%',
      ], fallbackColumnIndex: 14),
    ),
    'mandays': _toDoubleValueT(
      _pickFieldValueT(row, ['mandays', 'man_days'], fallbackColumnIndex: 15),
    ),
    'consumedMandays': _toDoubleValueT(
      _pickFieldValueT(row, [
        'consumed_mandays',
        'consumedmandays',
        'consumed_man_days',
      ], fallbackColumnIndex: 16),
    ),
    'savedMandays': _toDoubleValueT(
      _pickFieldValueT(row, [
        'saved_mandays',
        'savedmandays',
        'saved_man_days',
      ], fallbackColumnIndex: 17),
    ),
    'approvedVersion':
        (_pickFieldValueT(row, [
                  'approved_version',
                  'approvedversion',
                  'version',
                ], fallbackColumnIndex: 18) ??
                '')
            .toString(),
    'approvedBy':
        (_pickFieldValueT(row, [
                  'approved_by',
                  'approvedby',
                ], fallbackColumnIndex: 19) ??
                '')
            .toString(),
    'comments':
        (_pickFieldValueT(row, [
                  'comments',
                  'comment',
                ], fallbackColumnIndex: 20) ??
                '')
            .toString(),
    'complexity':
        (_pickFieldValueT(row, [
                  'complexity',
                  'shot_complexity',
                ], fallbackColumnIndex: 21) ??
                '')
            .toString(),
    'priority':
        (_pickFieldValueT(row, [
                  'priority',
                  'shot_priority',
                  'pipeline_priority',
                ]) ??
                '')
            .toString(),
    'notes': (_pickFieldValueT(row, ['notes', 'description', 'remarks']) ?? '')
        .toString(),
    'status': status,
    'artistId':
        (_pickFieldValueT(row, [
                  'artist_id',
                  'artistid',
                  'assigned_to',
                  'artist_user_id',
                ]) ??
                '')
            .toString(),
    'artistName':
        (_pickFieldValueT(row, [
                  'artist_name',
                  'artistname',
                  'artist',
                  'assigned_artist',
                  'roto_artist',
                  'paint_artist',
                  'comp_artist',
                  'mm_artist',
                  'artists',
                ]) ??
                '')
            .toString(),
    'fromRoto':
        (_pickFieldValueT(row, [
                  'from_roto',
                  'fromroto',
                ], fallbackColumnIndex: 23) ??
                '')
            .toString(),
    'fromPaint':
        (_pickFieldValueT(row, [
                  'from_paint',
                  'frompaint',
                ], fallbackColumnIndex: 24) ??
                '')
            .toString(),
    'fromMm':
        (_pickFieldValueT(row, [
                  'from_mm',
                  'frommm',
                ], fallbackColumnIndex: 25) ??
                '')
            .toString(),
    'fromComp':
        (_pickFieldValueT(row, [
                  'from_comp',
                  'fromcomp',
                ], fallbackColumnIndex: 26) ??
                '')
            .toString(),
    // Only sent when the file has the column, so importing an older file
    // never clears them.
    if (hasInternalStatus)
      'internalStatus': internalStatus == '-' ? '' : internalStatus,
    if (hasUploadedOn) 'uploadedOn': uploadedOn,
  };
}

@visibleForTesting
Map<String, dynamic> projectImportRowForTest(Map<String, dynamic> row) =>
    _toApiImportRowT(row, 'show-1', 'ROTO', AppConstants.shotStatuses);

/// Extracts the serializable shows list (id + name + client) that the caller
/// passed into the isolate args, as a plain list of string maps.
List<Map<String, String>> _showsListFromArgsT(dynamic rawShows) =>
    showsListFromArgs(rawShows);

/// Entry point for `compute()`.  Parses Excel/CSV bytes in a background isolate
/// AND uploads every row to the API in 100-row chunks.
/// Only a compact import summary is transferred back to the UI thread, so
/// large files never jank the app or flood main-thread GC.
/// All arguments must be serializable (no object references).
Future<Map<String, dynamic>> _parseAndSaveImportInIsolate(
  Map<String, dynamic> args,
) async {
  final bytes = Uint8List.fromList(List<int>.from(args['bytes'] as List));
  final extension = (args['extension'] as String?) ?? '';
  final showId = (args['showId'] as String?) ?? '';
  final department = (args['department'] as String?) ?? '';
  final shotStatuses = ((args['shotStatuses'] as List<dynamic>?) ?? const [])
      .map((e) => e.toString())
      .toList(growable: false);
  final baseUrl = (args['baseUrl'] as String?) ?? '';
  final endpoint = (args['endpoint'] as String?) ?? '';
  final token = args['token'] as String?;

  final showsList = _showsListFromArgsT(args['shows']);
  final clientsList = clientsListFromArgs(args['clients']);
  final targetShowId = (args['targetShowId'] as String?) ?? '';

  final List<Map<String, dynamic>> rows;
  if (extension == 'xlsx') {
    rows = _parseExcelRowsT(
      bytes,
      showId,
      department,
      shotStatuses,
      showsList: showsList,
      clientsList: clientsList,
      targetShowId: targetShowId,
    );
  } else if (extension == 'csv') {
    rows = _parseCsvRowsT(
      bytes,
      showId,
      department,
      shotStatuses,
      showsList: showsList,
      clientsList: clientsList,
      targetShowId: targetShowId,
    );
  } else {
    throw Exception('Unsupported format: .$extension');
  }

  var created = 0;
  var updated = 0;
  final errors = <String>[];
  final notes = <String>[];
  const chunkSize = 100;
  for (var i = 0; i < rows.length; i += chunkSize) {
    final end = (i + chunkSize).clamp(0, rows.length);
    final chunk = rows.sublist(i, end);
    final resp = await _postBulkUpsertT(baseUrl, endpoint, token, chunk);
    created += (resp['created'] as int?) ?? 0;
    updated += (resp['updated'] as int?) ?? 0;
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

/// Isolate-safe HTTP POST to the bulk-upsert endpoint. Uses `package:http`
/// directly because isolates share no state with the `ApiController` singleton.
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

/// Entry point for `compute()`.  Parses pasted CSV text in a background
/// isolate so the UI thread never blocks on large pastes.
List<Map<String, dynamic>> _parseCsvTextInIsolate(Map<String, dynamic> args) {
  final text = (args['text'] as String?) ?? '';
  final showId = (args['showId'] as String?) ?? '';
  final department = (args['department'] as String?) ?? '';
  final shotStatuses = ((args['shotStatuses'] as List<dynamic>?) ?? const [])
      .map((e) => e.toString())
      .toList(growable: false);
  final showsList = _showsListFromArgsT(args['shows']);
  final clientsList = clientsListFromArgs(args['clients']);
  final targetShowId = (args['targetShowId'] as String?) ?? '';
  return _parseCsvTextRowsT(
    text,
    showId,
    department,
    shotStatuses,
    showsList: showsList,
    clientsList: clientsList,
    targetShowId: targetShowId,
  );
}

/// Isolate-safe paste parser: locates the header row, splits the CSV, maps
/// every column to API fields and de-duplicates shot codes.
List<Map<String, dynamic>> _parseCsvTextRowsT(
  String csvText,
  String showId,
  String department,
  List<String> shotStatuses, {
  List<Map<String, String>>? showsList,
  List<Map<String, String>>? clientsList,
  String targetShowId = '',
}) {
  final lines = const LineSplitter().convert(csvText.trim());
  if (lines.isEmpty) {
    return const [];
  }

  final headerIndex = _findHeaderLineOrNoneT(lines);
  final hasHeader = headerIndex >= 0;
  final headers = hasHeader
      ? _splitCsvLineT(lines[headerIndex])
            .map(_normalizeHeaderT)
            .toList(growable: false)
      : const <String>[];
  final headerLabels = headers.where((h) => h.isNotEmpty).toSet();
  final out = <Map<String, dynamic>>[];
  // Rows are unique per (show, department, shot code) — matching the server's
  // upsert key — so the same shot code in different shows/departments imports
  // as separate records instead of being silently collapsed.
  final seenKeys = <String>{};

  // Data-only pastes (no header row) start at line 0 and map columns
  // positionally through [_projectPositionalTemplate].
  for (var i = hasHeader ? headerIndex + 1 : 0; i < lines.length; i++) {
    final line = lines[i].trim();
    if (line.isEmpty) continue;
    final values = _splitCsvLineT(lines[i]);
    // Skip rows whose cell values match header labels (duplicate header rows)
    if (hasHeader && _isHeaderLikeRowT(values, headerLabels)) continue;
    final raw = <String, dynamic>{};
    if (hasHeader) {
      for (var c = 0; c < headers.length; c++) {
        final key = headers[c];
        final value = c < values.length ? values[c].trim() : null;
        raw['col_$c'] = value;
        if (key.isEmpty) continue;
        raw[key] = value;
      }
    } else {
      // Positional mapping. `col_N` keys are intentionally NOT set so fields
      // outside the template (e.g. priority) resolve to '' instead of the
      // first column's value through `_toApiImportRowT`'s column fallbacks.
      for (var c = 0; c < values.length; c++) {
        final value = values[c].trim();
        if (value.isEmpty) continue;
        if (c < _projectPositionalTemplate.length) {
          raw[_projectPositionalTemplate[c]] = value;
        }
      }
    }

    final apiRow = _toApiImportRowT(
      raw,
      showId,
      department,
      shotStatuses,
      showsList: showsList,
      clientsList: clientsList,
      targetShowId: targetShowId,
    );
    final shotCode = (apiRow['shotCode'] ?? '').toString().trim();
    // Skip rows with no shot code, and rows whose client/show couldn't be
    // resolved from the file (empty showId) — the rest are processed.
    if (shotCode.isEmpty ||
        (apiRow['showId'] ?? '').toString().trim().isEmpty) {
      continue;
    }
    final key = '${apiRow['showId']}|${apiRow['department']}|$shotCode';
    if (seenKeys.contains(key)) continue;
    seenKeys.add(key);
    out.add(apiRow);
  }

  return out;
}

List<Map<String, dynamic>> _parseExcelRowsT(
  Uint8List bytes,
  String showId,
  String department,
  List<String> shotStatuses, {
  List<Map<String, String>>? showsList,
  List<Map<String, String>>? clientsList,
  String targetShowId = '',
}) {
  final excel = Excel.decodeBytes(bytes);
  if (excel.tables.isEmpty) return const [];
  final firstSheet = excel.tables.values.first;
  final rows = firstSheet.rows;
  if (rows.length < 2) return const [];
  final headerIndex = _findHeaderRowIndexT(rows);
  final headers = rows[headerIndex]
      .map((c) => _normalizeHeaderT(c?.value?.toString() ?? ''))
      .toList();
  final headerLabels = headers.where((h) => h.isNotEmpty).toSet();
  final out = <Map<String, dynamic>>[];
  final seenKeys = <String>{};
  for (var i = headerIndex + 1; i < rows.length; i++) {
    final r = rows[i];
    if (r.every((c) => (c?.value?.toString().trim() ?? '').isEmpty)) continue;
    final cellValues = r.map((c) => c?.value?.toString().trim() ?? '').toList();
    if (_isHeaderLikeRowT(cellValues, headerLabels)) continue;
    final raw = <String, dynamic>{};
    for (var c = 0; c < headers.length; c++) {
      final key = headers[c];
      final cell = c < r.length ? r[c] : null;
      raw['col_$c'] = cell?.value;
      if (key.isEmpty) continue;
      raw[key] = cell?.value;
    }
    final apiRow = _toApiImportRowT(
      raw,
      showId,
      department,
      shotStatuses,
      showsList: showsList,
      clientsList: clientsList,
      targetShowId: targetShowId,
    );
    final code = (apiRow['shotCode'] ?? '').toString().trim();
    // Skip rows with no shot code, and rows whose client/show couldn't be
    // resolved from the file (empty showId) — the rest are processed.
    if (code.isEmpty || (apiRow['showId'] ?? '').toString().trim().isEmpty) {
      continue;
    }
    final key = '${apiRow['showId']}|${apiRow['department']}|$code';
    if (seenKeys.contains(key)) continue;
    seenKeys.add(key);
    out.add(apiRow);
  }
  return out;
}

List<Map<String, dynamic>> _parseCsvRowsT(
  Uint8List bytes,
  String showId,
  String department,
  List<String> shotStatuses, {
  List<Map<String, String>>? showsList,
  List<Map<String, String>>? clientsList,
  String targetShowId = '',
}) {
  final csv = utf8.decode(bytes, allowMalformed: true);
  final lines = const LineSplitter().convert(csv);
  if (lines.length < 2) return const [];
  final headerIndex = _findHeaderRowIndexLinesT(lines);
  final headers = _splitCsvLineT(lines[headerIndex])
      .map(_normalizeHeaderT)
      .toList(growable: false);
  final headerLabels = headers.where((h) => h.isNotEmpty).toSet();
  final out = <Map<String, dynamic>>[];
  final seenKeys = <String>{};
  for (var i = headerIndex + 1; i < lines.length; i++) {
    final line = lines[i].trim();
    if (line.isEmpty) continue;
    final values = _splitCsvLineT(lines[i]);
    if (_isHeaderLikeRowT(values, headerLabels)) continue;
    final raw = <String, dynamic>{};
    for (var c = 0; c < headers.length; c++) {
      final key = headers[c];
      final value = c < values.length ? values[c].trim() : null;
      raw['col_$c'] = value;
      if (key.isEmpty) continue;
      raw[key] = value;
    }
    final apiRow = _toApiImportRowT(
      raw,
      showId,
      department,
      shotStatuses,
      showsList: showsList,
      clientsList: clientsList,
      targetShowId: targetShowId,
    );
    final code = (apiRow['shotCode'] ?? '').toString().trim();
    // Skip rows with no shot code, and rows whose client/show couldn't be
    // resolved from the file (empty showId) — the rest are processed.
    if (code.isEmpty || (apiRow['showId'] ?? '').toString().trim().isEmpty) {
      continue;
    }
    final key = '${apiRow['showId']}|${apiRow['department']}|$code';
    if (seenKeys.contains(key)) continue;
    seenKeys.add(key);
    out.add(apiRow);
  }
  return out;
}

class _ClientDialog extends StatefulWidget {
  final ProjectController controller;
  const _ClientDialog({required this.controller});

  @override
  State<_ClientDialog> createState() => _ClientDialogState();
}

class _ClientDialogState extends State<_ClientDialog> {
  final _name = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Client name is required');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final err = await widget.controller.createClient(name);
    if (!mounted) return;
    if (err == null) {
      Navigator.pop(context, true);
    } else {
      setState(() {
        _saving = false;
        _error = err;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('New Client'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CustomTextField(
            controller: _name,
            labelText: 'Client name',
            prefixIcon: Icons.business,
          ),
          if (_error != null) ...[
            SizedBox(height: SizeConfig.scaleHeight(context, 8)),
            Text(_error!, style: const TextStyle(color: Colors.red)),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? SizedBox(
                  width: SizeConfig.iconSize(context, 16),
                  height: SizeConfig.iconSize(context, 16),
                  child: CircularProgressIndicator(
                    strokeWidth: SizeConfig.scaleWidth(context, 2),
                  ),
                )
              : const Text('Create'),
        ),
      ],
    );
  }
}

class _ShowFormDialog extends StatefulWidget {
  final ProjectController controller;

  /// The client picked at first, when it exists.
  final String clientName;
  const _ShowFormDialog({required this.controller, required this.clientName});

  @override
  State<_ShowFormDialog> createState() => _ShowFormDialogState();
}

class _ShowFormDialogState extends State<_ShowFormDialog> {
  final _name = TextEditingController();
  late String? _clientId = widget.controller.clients
      .where((c) => c.clientName == widget.clientName)
      .firstOrNull
      ?.clientId;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final clientId = _clientId;
    if (clientId == null) {
      setState(() => _error = 'Select a client first');
      return;
    }
    if (name.isEmpty) {
      setState(() => _error = 'Show name is required');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final err = await widget.controller.createShow(clientId, name);
    if (!mounted) return;
    if (err == null) {
      Navigator.pop(context, true);
    } else {
      setState(() {
        _saving = false;
        _error = err;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('New Show'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CustomDropdown<String>(
            labelText: 'Client',
            value: _clientId,
            items: [for (final c in widget.controller.clients) c.clientId],
            itemToString: (id) => widget.controller.clients
                .firstWhere((c) => c.clientId == id)
                .clientName,
            onChanged: (id) => setState(() => _clientId = id),
          ),
          SizedBox(height: SizeConfig.scaleHeight(context, 12)),
          CustomTextField(
            controller: _name,
            labelText: 'Show name',
            prefixIcon: Icons.movie,
          ),
          if (_error != null) ...[
            SizedBox(height: SizeConfig.scaleHeight(context, 8)),
            Text(_error!, style: const TextStyle(color: Colors.red)),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? SizedBox(
                  width: SizeConfig.iconSize(context, 16),
                  height: SizeConfig.iconSize(context, 16),
                  child: CircularProgressIndicator(
                    strokeWidth: SizeConfig.scaleWidth(context, 2),
                  ),
                )
              : const Text('Create'),
        ),
      ],
    );
  }
}

class _ShotDialog extends StatefulWidget {
  final ProjectController controller;
  final String showId;

  /// Department picked with the show; empty when none was.
  final String department;
  const _ShotDialog({
    required this.controller,
    required this.showId,
    required this.department,
  });

  @override
  State<_ShotDialog> createState() => _ShotDialogState();
}

class _ShotDialogState extends State<_ShotDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _code;
  late final TextEditingController _coordinator;
  late final TextEditingController _frameIn;
  late final TextEditingController _frameOut;
  late final TextEditingController _totalFrames;
  late final TextEditingController _supBid;
  late final TextEditingController _cliBid;
  late final TextEditingController _mandays;
  late final TextEditingController _consumedMandays;
  late final TextEditingController _savedMandays;
  late final TextEditingController _notes;
  late final TextEditingController _comments;
  late final TextEditingController _description;
  late final TextEditingController _approvedVersion;
  late final TextEditingController _approvedBy;
  late final TextEditingController _dailyWip;
  late final TextEditingController _fromRoto;
  late final TextEditingController _fromPaint;
  late final TextEditingController _fromMm;
  late final TextEditingController _fromComp;
  // Date fields
  late final TextEditingController _clientEta;
  late final TextEditingController _dueDate;
  late final TextEditingController _allocationDate;
  late final TextEditingController _allocationEta;
  late final TextEditingController _startingDate;
  late final TextEditingController _completeDate;
  late final TextEditingController _uploadedOn;
  // Dropdown fields
  late final List<String> _accessibleDepartments;
  late Set<String> _departments = {};
  late String _status;
  late String _internalStatus;
  late String _levelOfShot;
  late String _complexity;
  String? _error;
  bool _saving = false;

  static const List<String> _levelOptions = [
    'Easy',
    'Medium',
    'Hard',
    'Key level shot',
  ];
  static const List<String> _complexityOptions = [
    'Low',
    'Medium',
    'High',
    'Critical',
  ];

  String _fmtDateInput(DateTime? d) {
    if (d == null) return '';
    return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  @override
  void initState() {
    super.initState();
    _code = TextEditingController();
    _coordinator = TextEditingController();
    _frameIn = TextEditingController();
    _frameOut = TextEditingController();
    _totalFrames = TextEditingController();
    _supBid = TextEditingController();
    _cliBid = TextEditingController();
    _mandays = TextEditingController();
    _consumedMandays = TextEditingController();
    _savedMandays = TextEditingController();
    _notes = TextEditingController();
    _comments = TextEditingController();
    _description = TextEditingController();
    _approvedVersion = TextEditingController();
    _approvedBy = TextEditingController();
    _dailyWip = TextEditingController();
    _fromRoto = TextEditingController();
    _fromPaint = TextEditingController();
    _fromMm = TextEditingController();
    _fromComp = TextEditingController();
    _clientEta = TextEditingController();
    _dueDate = TextEditingController();
    _allocationDate = TextEditingController();
    _allocationEta = TextEditingController();
    _startingDate = TextEditingController();
    _completeDate = TextEditingController();
    _uploadedOn = TextEditingController();

    final user = context.read<AuthController>().currentUser;
    final roleDepartments = AppConstants.accessiblePipelineDepartments(
      role: user?.role,
      department: user?.department,
    );
    final controllerDepartments = widget.controller.departments;
    if (controllerDepartments.isNotEmpty) {
      _accessibleDepartments = roleDepartments.isEmpty
          ? controllerDepartments
          : controllerDepartments
                .where((d) => roleDepartments.contains(d))
                .toList(growable: false);
    } else {
      _accessibleDepartments = roleDepartments.isEmpty
          ? AppConstants.pipelineDepartments
          : roleDepartments;
    }

    if (_accessibleDepartments.contains(widget.department)) {
      _departments = {widget.department};
    }
    if (_departments.isEmpty && _accessibleDepartments.isNotEmpty) {
      _departments = {_accessibleDepartments.first};
    }
    _status = AppConstants.shotStatuses[2];
    _internalStatus = '';
    _levelOfShot = _levelOptions.first;
    _complexity = _complexityOptions.first;
  }

  @override
  void dispose() {
    _code.dispose();
    _coordinator.dispose();
    _frameIn.dispose();
    _frameOut.dispose();
    _totalFrames.dispose();
    _supBid.dispose();
    _cliBid.dispose();
    _mandays.dispose();
    _consumedMandays.dispose();
    _savedMandays.dispose();
    _notes.dispose();
    _comments.dispose();
    _description.dispose();
    _approvedVersion.dispose();
    _approvedBy.dispose();
    _dailyWip.dispose();
    _fromRoto.dispose();
    _fromPaint.dispose();
    _fromMm.dispose();
    _fromComp.dispose();
    _clientEta.dispose();
    _dueDate.dispose();
    _allocationDate.dispose();
    _allocationEta.dispose();
    _startingDate.dispose();
    _completeDate.dispose();
    _uploadedOn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final availableWidth = MediaQuery.of(context).size.width;
    final dialogWidth = availableWidth < 760 ? availableWidth * 0.95 : 680.0;
    final halfWidth = (dialogWidth - 16) / 2;
    const narrowWidth = 180.0;

    return AlertDialog(
      title: const Text('New Shot'),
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
                // Row 1: Shot Code + Department
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _code,
                        labelText: 'Shot code *',
                        prefixIcon: Icons.confirmation_number_outlined,
                        validator: (v) =>
                            (v == null || v.isEmpty) ? 'Required' : null,
                      ),
                    ),
                    SizedBox(
                      width: halfWidth,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Departments *',
                          style: TextStyle(
                            fontSize: SizeConfig.fontSize(context, 12),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                // Department multi-select chips (a shot may span multiple
                // departments; stored comma-separated in the backend).
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final d in _accessibleDepartments)
                      FilterChip(
                        label: Text(d),
                        selected: _departments.contains(d),
                        onSelected: (sel) => setState(() {
                          if (sel) {
                            _departments.add(d);
                          } else {
                            _departments.remove(d);
                          }
                        }),
                      ),
                  ],
                ),
                // Row 2: Coordinator + Status
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _coordinator,
                        labelText: 'Coordinator',
                        prefixIcon: Icons.person_outline,
                      ),
                    ),
                    SizedBox(
                      width: halfWidth,
                      child: CustomDropdown<String>(
                        labelText: 'Client Status',
                        value: _status,
                        items: AppConstants.shotStatuses,
                        itemToString: (s) => s,
                        onChanged: (v) {
                          if (v != null) setState(() => _status = v);
                        },
                      ),
                    ),
                  ],
                ),
                // Internal Status + Uploaded on
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    SizedBox(
                      width: halfWidth,
                      child: CustomDropdown<String>(
                        labelText: 'Internal Status',
                        value: _internalStatus,
                        items: {
                          '',
                          ...AppConstants.shotStatuses,
                          _internalStatus,
                        }.toList(),
                        itemToString: (s) => s.isEmpty ? 'Not set' : s,
                        onChanged: (v) =>
                            setState(() => _internalStatus = v ?? ''),
                      ),
                    ),
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _uploadedOn,
                        labelText: 'Uploaded on',
                        isDateField: true,
                        onDateTap: (ctx) => _pickDate(ctx, _uploadedOn),
                      ),
                    ),
                  ],
                ),
                // Row 3: Start Frame, End Frame, Total Frames
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    SizedBox(
                      width: narrowWidth,
                      child: CustomTextField(
                        controller: _frameIn,
                        labelText: 'Start Frame',
                        keyboardType: TextInputType.number,
                      ),
                    ),
                    SizedBox(
                      width: narrowWidth,
                      child: CustomTextField(
                        controller: _frameOut,
                        labelText: 'End Frame',
                        keyboardType: TextInputType.number,
                      ),
                    ),
                    SizedBox(
                      width: narrowWidth,
                      child: CustomTextField(
                        controller: _totalFrames,
                        labelText: 'Total Frames',
                        keyboardType: TextInputType.number,
                      ),
                    ),
                  ],
                ),
                // Row 4: Level of Shot + Complexity
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    SizedBox(
                      width: halfWidth,
                      child: CustomDropdown<String>(
                        labelText: 'Level of Shot',
                        value: _levelOfShot,
                        items: _levelOptions,
                        itemToString: (l) => l,
                        onChanged: (v) {
                          if (v != null) setState(() => _levelOfShot = v);
                        },
                      ),
                    ),
                    SizedBox(
                      width: halfWidth,
                      child: CustomDropdown<String>(
                        labelText: 'Complexity',
                        value: _complexity,
                        items: _complexityOptions,
                        itemToString: (c) => c,
                        onChanged: (v) {
                          if (v != null) setState(() => _complexity = v);
                        },
                      ),
                    ),
                  ],
                ),
                // Row 5: Dates - Allocation, Allocation ETA
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _allocationDate,
                        labelText: 'Allocation Date',
                        isDateField: true,
                        onDateTap: (ctx) => _pickDate(ctx, _allocationDate),
                      ),
                    ),
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _allocationEta,
                        labelText: 'Allocation ETA',
                        isDateField: true,
                        onDateTap: (ctx) => _pickDate(ctx, _allocationEta),
                      ),
                    ),
                  ],
                ),
                // Row 6: Dates - Starting, Complete
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _startingDate,
                        labelText: 'Starting Date',
                        isDateField: true,
                        onDateTap: (ctx) => _pickDate(ctx, _startingDate),
                      ),
                    ),
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _completeDate,
                        labelText: 'Complete Date',
                        isDateField: true,
                        onDateTap: (ctx) => _pickDate(ctx, _completeDate),
                      ),
                    ),
                  ],
                ),
                // Row 7: Client ETA + Due Date
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _clientEta,
                        labelText: 'Client ETA',
                        isDateField: true,
                        onDateTap: (ctx) => _pickDate(ctx, _clientEta),
                      ),
                    ),
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _dueDate,
                        labelText: 'Due Date',
                        isDateField: true,
                        onDateTap: (ctx) => _pickDate(ctx, _dueDate),
                      ),
                    ),
                  ],
                ),
                // Row 8: Mandays fields
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    SizedBox(
                      width: narrowWidth,
                      child: CustomTextField(
                        controller: _mandays,
                        labelText: 'Mandays',
                        keyboardType: TextInputType.number,
                      ),
                    ),
                    SizedBox(
                      width: narrowWidth,
                      child: CustomTextField(
                        controller: _consumedMandays,
                        labelText: 'Consumed Mandays',
                        keyboardType: TextInputType.number,
                      ),
                    ),
                    SizedBox(
                      width: narrowWidth,
                      child: CustomTextField(
                        controller: _savedMandays,
                        labelText: 'Saved Mandays',
                        keyboardType: TextInputType.number,
                      ),
                    ),
                  ],
                ),
                // Row 9: Daily WIP + Supervisor Bid + Client Bid
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    SizedBox(
                      width: narrowWidth,
                      child: CustomTextField(
                        controller: _dailyWip,
                        labelText: 'Daily WIP %',
                        keyboardType: TextInputType.number,
                      ),
                    ),
                    SizedBox(
                      width: narrowWidth,
                      child: CustomTextField(
                        controller: _supBid,
                        labelText: 'Supervisor Bid',
                        keyboardType: TextInputType.number,
                      ),
                    ),
                    SizedBox(
                      width: narrowWidth,
                      child: CustomTextField(
                        controller: _cliBid,
                        labelText: 'Client Bid',
                        keyboardType: TextInputType.number,
                      ),
                    ),
                  ],
                ),
                // Row 10: Approved Version + Approved By
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _approvedVersion,
                        labelText: 'Approved Version',
                        prefixIcon: Icons.tag,
                      ),
                    ),
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _approvedBy,
                        labelText: 'Approved By',
                        prefixIcon: Icons.person,
                      ),
                    ),
                  ],
                ),
                // Notes, Comments, Description
                CustomTextField(
                  controller: _notes,
                  labelText: 'Notes',
                  maxLines: 2,
                ),
                CustomTextField(
                  controller: _comments,
                  labelText: 'Comments',
                  maxLines: 2,
                ),
                CustomTextField(
                  controller: _description,
                  labelText: 'Description',
                  maxLines: 2,
                ),
                // From Roto / Paint / MM / Comp
                const Divider(),
                Text(
                  'Cross-Department Work Notes',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: SizeConfig.fontSize(context, 13),
                  ),
                ),
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _fromRoto,
                        labelText: 'From Roto',
                        prefixIcon: Icons.swap_horiz,
                      ),
                    ),
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _fromPaint,
                        labelText: 'From Paint',
                        prefixIcon: Icons.swap_horiz,
                      ),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _fromMm,
                        labelText: 'From MM',
                        prefixIcon: Icons.swap_horiz,
                      ),
                    ),
                    SizedBox(
                      width: halfWidth,
                      child: CustomTextField(
                        controller: _fromComp,
                        labelText: 'From Comp',
                        prefixIcon: Icons.swap_horiz,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? const SizedBox(
                  height: 18,
                  width: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Save'),
        ),
      ],
    );
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    if (_departments.isEmpty) {
      setState(() => _error = 'Select at least one department.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final body = <String, dynamic>{
      'shotCode': _code.text.trim(),
      'department': _departments.join(','),
      'coordinator': _coordinator.text.trim().isEmpty
          ? null
          : _coordinator.text.trim(),
      'frameIn': int.tryParse(_frameIn.text) ?? 0,
      'frameOut': int.tryParse(_frameOut.text) ?? 0,
      'totalFrames': int.tryParse(_totalFrames.text) ?? 0,
      'supervisorBid': double.tryParse(_supBid.text) ?? 0,
      'clientBid': double.tryParse(_cliBid.text) ?? 0,
      'mandays': double.tryParse(_mandays.text) ?? 0,
      'consumedMandays': double.tryParse(_consumedMandays.text) ?? 0,
      'savedMandays': double.tryParse(_savedMandays.text) ?? 0,
      'dailyWip': double.tryParse(_dailyWip.text) ?? 0,
      'status': _status,
      'internalStatus': _internalStatus,
      'uploadedOn': _uploadedOn.text.trim().isEmpty
          ? null
          : _uploadedOn.text.trim(),
      'levelOfShot': _levelOfShot,
      'complexity': _complexity,
      'approvedVersion': _approvedVersion.text.trim().isEmpty
          ? null
          : _approvedVersion.text.trim(),
      'approvedBy': _approvedBy.text.trim().isEmpty
          ? null
          : _approvedBy.text.trim(),
      'clientEta': _clientEta.text.trim().isEmpty
          ? null
          : _clientEta.text.trim(),
      'dueDate': _dueDate.text.trim().isEmpty ? null : _dueDate.text.trim(),
      'allocationDate': _allocationDate.text.trim().isEmpty
          ? null
          : _allocationDate.text.trim(),
      'allocationEta': _allocationEta.text.trim().isEmpty
          ? null
          : _allocationEta.text.trim(),
      'startingDate': _startingDate.text.trim().isEmpty
          ? null
          : _startingDate.text.trim(),
      'completeDate': _completeDate.text.trim().isEmpty
          ? null
          : _completeDate.text.trim(),
      'notes': _notes.text.trim(),
      'comments': _comments.text.trim().isEmpty ? null : _comments.text.trim(),
      'description': _description.text.trim(),
      'fromRoto': _fromRoto.text.trim().isEmpty ? null : _fromRoto.text.trim(),
      'fromPaint': _fromPaint.text.trim().isEmpty
          ? null
          : _fromPaint.text.trim(),
      'fromMm': _fromMm.text.trim().isEmpty ? null : _fromMm.text.trim(),
      'fromComp': _fromComp.text.trim().isEmpty ? null : _fromComp.text.trim(),
      'showId': widget.showId,
    };
    final err = await widget.controller.createShot(body);
    if (!mounted) return;
    if (err == null) {
      Navigator.pop(context, true);
    } else {
      setState(() {
        _saving = false;
        _error = err;
      });
    }
  }

  Future<void> _pickDate(
    BuildContext context,
    TextEditingController ctrl,
  ) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: SheetValues.pickerInitialDate(ctrl.text),
      firstDate: SheetValues.pickerFirstDate,
      lastDate: SheetValues.pickerLastDate,
    );
    if (picked != null) {
      ctrl.text = _fmtDateInput(picked);
    }
  }
}

/// Resolved show/department that imported rows will be saved under.
class _ImportTargetResult {
  final String showId;
  final String department;

  const _ImportTargetResult({required this.showId, required this.department});
}

/// Asks the user which show (and optionally department) imported rows should
/// be written to.
class _ImportTargetDialog extends StatefulWidget {
  final ProjectController controller;

  final String title;

  /// Show and department picked at first, when they exist.
  final String showName;
  final String? department;

  const _ImportTargetDialog({
    required this.controller,
    required this.title,
    required this.showName,
    required this.department,
  });

  @override
  State<_ImportTargetDialog> createState() => _ImportTargetDialogState();
}

class _ImportTargetDialogState extends State<_ImportTargetDialog> {
  /// Sentinel department option: let rows use the file's department column,
  /// leaving the department blank when the file has no such column.
  static const String _deptFromFile = '(from file / blank)';

  late String? _showId;
  late String _department;

  @override
  void initState() {
    super.initState();
    final shows = widget.controller.shows;
    _showId =
        (shows.where((s) => s.showName == widget.showName).firstOrNull ??
                shows.firstOrNull)
            ?.showId;
    final own = widget.department;
    _department = widget.controller.departments.contains(own)
        ? own!
        : _deptFromFile;
  }

  String _showLabel(String showId) {
    try {
      return widget.controller.shows
          .firstWhere((s) => s.showId == showId)
          .showName;
    } catch (_) {
      return showId;
    }
  }

  @override
  Widget build(BuildContext context) {
    final shows = widget.controller.shows;
    final departments = widget.controller.departments;
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: SizeConfig.scaleWidth(context, 400),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'These shots go to the Tasks page. The Projects grid lists the '
              'shots of Production Management.',
              style: TextStyle(fontSize: 13),
            ),
            SizedBox(height: SizeConfig.scaleHeight(context, 12)),
            if (shows.isEmpty)
              const Text(
                'No shows available. Create a show first.',
                style: TextStyle(color: Colors.red, fontSize: 13),
              )
            else
              CustomDropdown<String>(
                labelText: 'Show',
                value: _showId,
                items: shows.map((s) => s.showId).toList(growable: false),
                itemToString: _showLabel,
                onChanged: (v) => setState(() => _showId = v),
              ),
            SizedBox(height: SizeConfig.scaleHeight(context, 12)),
            CustomDropdown<String>(
              labelText: 'Department',
              value: _department,
              items: [_deptFromFile, ...departments],
              itemToString: (v) => v,
              onChanged: (v) =>
                  setState(() => _department = v ?? _deptFromFile),
            ),
            SizedBox(height: SizeConfig.scaleHeight(context, 6)),
            const Text(
              'Rows use the department column from the file when present; '
              'otherwise this department is applied.',
              style: TextStyle(fontSize: 11),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.brandGreen,
            foregroundColor: Colors.white,
          ),
          onPressed: _showId == null
              ? null
              : () => Navigator.pop(
                  context,
                  _ImportTargetResult(
                    showId: _showId!,
                    department: _department == _deptFromFile ? '' : _department,
                  ),
                ),
          child: const Text('Continue'),
        ),
      ],
    );
  }
}
