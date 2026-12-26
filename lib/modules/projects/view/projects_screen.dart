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
import '../../../core/models/shot_model.dart';
import '../../../core/providers/access_provider.dart';
import '../../../core/services/api_controller.dart';
import '../../../core/services/grid_session_store.dart';
import '../../../core/services/presence_service.dart';
import '../../../core/services/project_service.dart';
import '../../../core/services/team_service.dart';
import '../../../core/utils/excel_date_utils.dart';
import '../../../core/utils/excel_export_utils.dart';
import '../../../core/utils/grid_filter_utils.dart';
import '../../../core/utils/show_resolver.dart';
import '../../../core/utils/size_config.dart';
import '../../../shared/widgets/custom_dropdown.dart';
import '../../../shared/widgets/custom_text_field.dart';
import '../../../shared/widgets/sheet_grid/grid_page_chrome.dart';
import '../../../shared/widgets/sheet_grid/sheet_grid.dart';
import '../../auth/controller/auth_controller.dart';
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

/// Dropdown options for the PRIORITY grid column. 'None' is the default and
/// represents an unset/null priority value (cleared to '' on the backend).
const List<String> _priorityOptions = [
  'None',
  'Priority 1',
  'Priority 2',
  'Priority 3',
];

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
  final TextEditingController _csvPasteController = TextEditingController();

  // ── Text-based filters (freeform search) ──
  String _shotIdFilter = '';
  String _startFrameFilter = '';
  String _endFrameFilter = '';
  String _totalFramesFilter = '';
  String _allocationDateFilter = '';
  String _allocationEtaFilter = '';
  String _startingDateFilter = '';
  String _completeDateFilter = '';
  String _clientEtaFilter = '';
  String _dueDateFilter = '';
  String _dailyWipFilter = '';
  String _mandaysFilter = '';
  String _consumedMandaysFilter = '';
  String _savedMandaysFilter = '';
  String _approvedVersionFilter = '';
  String _commentsFilter = '';
  String _uploadedOnFilter = '';

  // ── Chip-based filters (multi-select from unique values) ──
  Set<String> _coordinatorChips = {};
  Set<String> _artistNameChips = {};
  Set<String> _levelOfShotChips = {};
  Set<String> _approvedByChips = {};
  Set<String> _complexityChips = {};
  Set<String> _statusChips = {};
  Set<String> _internalStatusChips = {};
  Set<String> _priorityChips = {};
  Set<String> _fromRotoChips = {};
  Set<String> _fromPaintChips = {};
  Set<String> _fromMmChips = {};
  Set<String> _fromCompChips = {};

  bool _isImporting = false;
  bool _isSavingImport = false;
  final List<String> _importFeedback = [];
  bool _isExporting = false;
  bool _isBroadAccess = false;
  bool _isArtist = false;
  bool _canCreateClientShow = false;
  bool _canCreateShot = false;
  bool _isDeleting = false;
  // Per-department delete switch from the Access Provider page. When the
  // user's department is disabled, bulk delete is hidden for them.
  bool _deleteEnabled = true;
  // Keeps [_deleteEnabled] in sync when an Admin toggles the kill-switch on
  // the Access Provider page while this screen is mounted.
  VoidCallback? _deleteEnabledListener;
  // Per-department import switch from the Access Provider page. When the
  // user's department is disabled, Import File / Paste CSV / New Shot are
  // hidden for them.
  bool _importEnabled = true;
  // Keeps [_importEnabled] (and the create FAB that follows it) in sync when
  // an Admin toggles the import switch on the Access Provider page while this
  // screen is mounted.
  VoidCallback? _importEnabledListener;
  String? _roleDepartment;

  // Existing artist / coordinator names for the grid's dropdowns. Loaded
  // once from /teams; an empty artist list falls back to free text.
  final TeamService _teamService = TeamService();
  List<String> _artistNames = const [];
  List<String> _coordinatorNames = const [];

  // Show/hide the spreadsheet-style cell borders on the grid (toggled via the
  // "Cell Borders" button in the toolbar).
  bool _showCellBorders = true;

  // ── Spreadsheet grid ──
  // Every edit (typing, paste, fill, bulk edit, replace, undo) saves straight
  // to the backend through [_onSheetCommit].
  late final SheetController _sheet = SheetController(
    columns: _sheetColumns(context.read<ProjectController>()),
    onCommit: _onSheetCommit,
    createDraftRow: _newDraftRow,
  );
  GridPresenceClient? _presence;
  StreamSubscription<PresenceRowUpdate>? _rowUpdateSub;
  StreamSubscription<String>? _rowsChangedSub;
  String _userId = '';
  String? _userRole;
  int _draftSeq = 0;
  bool _isSavingDrafts = false;
  // What was last pushed into [_sheet] (rows and dropdown option lists).
  String _sheetRowsSignature = '';
  String _sheetColumnsSignature = '';
  List<Map<String, dynamic>> _pendingSheetRows = const [];
  bool _sheetSyncScheduled = false;

  /// Checked rows that exist on the server.
  Set<String> get _selectedShotIds =>
      _sheet.checkedRowIds.where((id) => !id.startsWith('draft-')).toSet();

  // ── Row cache to avoid rebuilding all row Maps on every setState ──
  List<Map<String, dynamic>>? _cachedRows;
  int _cachedShotsLength = -1;
  int _cachedShotsRevision = -1;

  // ── Filtered-grid cache: filtered rows are re-computed ONLY when the shots
  //    list or any filter (Filters dialog) changes. ──
  List<Map<String, dynamic>>? _cachedFilteredRows;
  String _filterSignature = '';

  /// Signature of everything that affects the main grid's filtered rows.
  /// Page changes are deliberately NOT included — the filtered list is reused
  /// across page flips, only the visible slice changes.
  String _buildShotFilterSignature(ProjectController controller) {
    String join(Set<String> s) =>
        s.isEmpty ? '' : (s.toList()..sort()).join(',');
    return [
      controller.shots.length,
      _shotIdFilter,
      _startFrameFilter,
      _endFrameFilter,
      _totalFramesFilter,
      _allocationDateFilter,
      _allocationEtaFilter,
      _startingDateFilter,
      _completeDateFilter,
      _clientEtaFilter,
      _dueDateFilter,
      _dailyWipFilter,
      _mandaysFilter,
      _consumedMandaysFilter,
      _savedMandaysFilter,
      _approvedVersionFilter,
      _commentsFilter,
      _uploadedOnFilter,
      join(_coordinatorChips),
      join(_artistNameChips),
      join(_levelOfShotChips),
      join(_approvedByChips),
      join(_complexityChips),
      join(_statusChips),
      join(_internalStatusChips),
      join(_priorityChips),
      join(_fromRotoChips),
      join(_fromPaintChips),
      join(_fromMmChips),
      join(_fromCompChips),
    ].join('|');
  }

  @override
  void initState() {
    super.initState();
    _userId = context.read<AuthController>().currentUser?.userId ?? '';
    // Grid edits / new rows are worth remembering across a reload.
    _sheet.addListener(_scheduleSessionSave);
    _loadTeamMemberNames();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _setupRoleAccess();
    });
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
      final coordinators =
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
      setState(() {
        _artistNames = names;
        _coordinatorNames = coordinators;
      });
    } catch (_) {
      // Keep the list empty — the Artist Name cell then edits as free text.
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
    if (_sessionReady && _userId.isNotEmpty) GridSessionStore.flush(_sessionKey);
    _sheet.dispose();
    _csvPasteController.dispose();
    super.dispose();
  }

  Future<void> _setupRoleAccess() async {
    final auth = context.read<AuthController>();
    final user = auth.currentUser;

    _isArtist = user?.role == AppConstants.roleArtist;
    // Artists view the grid but cannot edit cells.
    _sheet.readOnly = _isArtist;
    _userId = user?.userId ?? '';
    _userRole = user?.role;
    // Live presence: cursors/locks of other users, and shots they save.
    if (_presence == null) {
      final presence = GridPresenceClient(grid: _gridId)..connect();
      final projects = context.read<ProjectController>();
      _rowUpdateSub = presence.rowUpdates.listen(
        (u) => projects.applyRemoteShot(u.row),
      );
      _rowsChangedSub = presence.rowsChanged.listen(_onRemoteRowsChanged);
      _presence = presence;
    }
    _isBroadAccess = AppConstants.broadAccessRoles.contains(user?.role);
    _roleDepartment =
        AppConstants.pipelineDepartments.contains(user?.department)
        ? user?.department
        : null;
    _deleteEnabled = context.read<AccessProvider>().deleteEnabledForDepartment(
      user?.department,
    );
    _importEnabled = context.read<AccessProvider>().importEnabledForDepartment(
      user?.department,
    );
    final access = context.read<AccessProvider>();
    _deleteEnabledListener = () {
      if (!mounted) return;
      final enabled = context.read<AccessProvider>().deleteEnabledForDepartment(
        user?.department,
      );
      if (enabled != _deleteEnabled) {
        setState(() => _deleteEnabled = enabled);
      }
    };
    access.addListener(_deleteEnabledListener!);
    // Import switch drives Import File / Paste CSV AND New Shot — mirror the
    // delete listener so toggling it live hides/shows the affordances.
    _importEnabledListener = () {
      if (!mounted) return;
      final enabled = context.read<AccessProvider>().importEnabledForDepartment(
        user?.department,
      );
      if (enabled != _importEnabled) {
        setState(() {
          _importEnabled = enabled;
          _canCreateShot = enabled;
        });
      }
    };
    access.addListener(_importEnabledListener!);

    _canCreateClientShow = _isBroadAccess;
    // Import switch is the data-entry gate: users granted the module (via the
    // Access Provider matrix) whose department has import enabled can create
    // shots, and see the Import File / Paste CSV toolbar.
    _canCreateShot = _importEnabled;

    final controller = context.read<ProjectController>();
    final uri = GoRouterState.of(context).uri;
    final query = uri.queryParameters;
    _lastRouteQuery = uri.query;
    final session = _userId.isEmpty
        ? null
        : await GridSessionStore.load(_sessionKey);
    if (!mounted) return;
    await controller.init();
    if (!mounted) return;

    // A link (e.g. from the Dashboard) decides the scope; otherwise the
    // department / client / show the user last worked in comes back.
    final fromLink = const ['department', 'clientId', 'showId'].any(
      query.containsKey,
    );
    final savedScope = session?['scope'];
    await _applyScope(
      controller,
      fromLink || savedScope is! Map
          ? query
          : Map<String, dynamic>.from(savedScope),
    );
    if (!mounted) return;
    if (session != null) _applySession(session);
    _sessionReady = true;
    setState(() {});
  }

  /// Selects department / client / show from [scope] (ids or 'All'),
  /// skipping values that no longer exist or the user may not open.
  Future<void> _applyScope(
    ProjectController controller,
    Map<String, dynamic> scope,
  ) async {
    const all = ProjectController.allOption;
    final dept = scope['department']?.toString();
    final clientId = scope['clientId']?.toString();
    final showId = scope['showId']?.toString();
    if (!_isBroadAccess && _roleDepartment != null) {
      controller.selectDepartment(_roleDepartment!);
    } else if (dept != null &&
        (dept == all || controller.departments.contains(dept))) {
      controller.selectDepartment(dept);
    }
    if (clientId != null &&
        clientId != all &&
        clientId != controller.selectedClientId &&
        controller.clients.any((c) => c.clientId == clientId)) {
      await controller.selectClient(clientId);
    }
    if (showId != null &&
        showId != all &&
        showId != controller.selectedShowId &&
        controller.shows.any((s) => s.showId == showId)) {
      await controller.selectShow(showId);
    }
  }

  // ─── Session persistence (survives a page reload) ─────────────────────────
  bool _sessionReady = false;
  String? _lastRouteQuery;

  String get _sessionKey => 'projects.$_userId';

  /// Filters-dialog text fields: key -> (read, write).
  Map<String, (String Function(), void Function(String))> get _textFilters => {
    'shotId': (() => _shotIdFilter, (v) => _shotIdFilter = v),
    'startFrame': (() => _startFrameFilter, (v) => _startFrameFilter = v),
    'endFrame': (() => _endFrameFilter, (v) => _endFrameFilter = v),
    'totalFrames': (() => _totalFramesFilter, (v) => _totalFramesFilter = v),
    'allocationDate': (() => _allocationDateFilter, (v) => _allocationDateFilter = v),
    'allocationEta': (() => _allocationEtaFilter, (v) => _allocationEtaFilter = v),
    'startingDate': (() => _startingDateFilter, (v) => _startingDateFilter = v),
    'completeDate': (() => _completeDateFilter, (v) => _completeDateFilter = v),
    'clientEta': (() => _clientEtaFilter, (v) => _clientEtaFilter = v),
    'dueDate': (() => _dueDateFilter, (v) => _dueDateFilter = v),
    'dailyWip': (() => _dailyWipFilter, (v) => _dailyWipFilter = v),
    'mandays': (() => _mandaysFilter, (v) => _mandaysFilter = v),
    'consumedMandays': (() => _consumedMandaysFilter, (v) => _consumedMandaysFilter = v),
    'savedMandays': (() => _savedMandaysFilter, (v) => _savedMandaysFilter = v),
    'approvedVersion': (() => _approvedVersionFilter, (v) => _approvedVersionFilter = v),
    'comments': (() => _commentsFilter, (v) => _commentsFilter = v),
    'uploadedOn': (() => _uploadedOnFilter, (v) => _uploadedOnFilter = v),
  };

  /// Filters-dialog chip fields: key -> (read, write).
  Map<String, (Set<String> Function(), void Function(Set<String>))>
  get _chipFilters => {
    'coordinator': (() => _coordinatorChips, (v) => _coordinatorChips = v),
    'artistName': (() => _artistNameChips, (v) => _artistNameChips = v),
    'levelOfShot': (() => _levelOfShotChips, (v) => _levelOfShotChips = v),
    'approvedBy': (() => _approvedByChips, (v) => _approvedByChips = v),
    'complexity': (() => _complexityChips, (v) => _complexityChips = v),
    'status': (() => _statusChips, (v) => _statusChips = v),
    'internalStatus': (() => _internalStatusChips, (v) => _internalStatusChips = v),
    'priority': (() => _priorityChips, (v) => _priorityChips = v),
    'fromRoto': (() => _fromRotoChips, (v) => _fromRotoChips = v),
    'fromPaint': (() => _fromPaintChips, (v) => _fromPaintChips = v),
    'fromMm': (() => _fromMmChips, (v) => _fromMmChips = v),
    'fromComp': (() => _fromCompChips, (v) => _fromCompChips = v),
  };

  Map<String, dynamic> _sessionJson() {
    final controller = context.read<ProjectController>();
    return {
      'scope': {
        'department': controller.selectedDepartment,
        'clientId': controller.selectedClientId,
        'showId': controller.selectedShowId,
      },
      'text': {
        for (final e in _textFilters.entries)
          if (e.value.$1().isNotEmpty) e.key: e.value.$1(),
      },
      'chips': {
        for (final e in _chipFilters.entries)
          if (e.value.$1().isNotEmpty) e.key: e.value.$1().toList(),
      },
      'borders': _showCellBorders,
      'drafts': [
        for (final d in _sheet.drafts) {'id': d.id, 'values': d.values},
      ],
      'draftSeq': _draftSeq,
    };
  }

  void _applySession(Map<String, dynamic> session) {
    final text = session['text'] is Map ? session['text'] as Map : const {};
    final chips = session['chips'] is Map ? session['chips'] as Map : const {};
    for (final e in _textFilters.entries) {
      e.value.$2((text[e.key] ?? '').toString());
    }
    for (final e in _chipFilters.entries) {
      final v = chips[e.key];
      e.value.$2(v is List ? v.map((x) => x.toString()).toSet() : <String>{});
    }
    _showCellBorders = session['borders'] != false;
    _draftSeq = (session['draftSeq'] as num?)?.toInt() ?? _draftSeq;
    final drafts = session['drafts'];
    if (drafts is List && drafts.isNotEmpty) {
      _sheet.addDraftRows([
        for (final d in drafts)
          if (d is Map && d['values'] is Map)
            SheetRow(
              id: d['id'].toString(),
              isDraft: true,
              values: Map<String, Object?>.from(d['values'] as Map),
            ),
      ]);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Restored ${_sheet.drafts.length} unsaved new row(s) from your '
            'last session.',
          ),
        ),
      );
    }
  }

  void _scheduleSessionSave() {
    if (!_sessionReady || _userId.isEmpty || !mounted) return;
    GridSessionStore.save(_sessionKey, _sessionJson());
  }

  /// While the page is kept alive in the background, a link to it with new
  /// query parameters (e.g. from the Dashboard) switches the scope.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final uri = GoRouterState.of(context).uri;
    if (uri.path != '/projects' || _lastRouteQuery == null) return;
    if (uri.query == _lastRouteQuery) return;
    _lastRouteQuery = uri.query;
    if (uri.query.isEmpty) return;
    final controller = context.read<ProjectController>();
    _applyScope(controller, uri.queryParameters).then((_) {
      if (!mounted) return;
      setState(() {});
      _scheduleSessionSave();
    });
  }

  /// Names of the filterable fields that have no column in the table.
  static const Map<String, String> _hiddenFieldLabels = {
    'allocationDate': 'Allocation Date',
    'allocationEta': 'Allocation ETA',
    'completeDate': 'Complete Date',
    'clientEta': 'Client ETA',
    'dueDate': 'Due Date',
    'dailyWip': 'Daily WIP %',
    'consumedMandays': 'Consumed Mandays',
    'savedMandays': 'Saved Mandays',
    'approvedVersion': 'Approved Version',
    'approvedBy': 'Approved By',
    'priority': 'Priority',
    'fromRoto': 'From Roto',
    'fromPaint': 'From Paint',
    'fromMm': 'From MM',
    'fromComp': 'From Comp',
  };

  /// Filters-dialog filters and the scope as removable chips.
  List<ActiveFilter> _activeFilterChips(ProjectController controller) {
    const all = ProjectController.allOption;
    String label(String key) =>
        _sheet.column(key)?.label ?? _hiddenFieldLabels[key] ?? key;
    void update(VoidCallback change) {
      setState(change);
      _scheduleSessionSave();
    }

    final client = controller.clients
        .where((c) => c.clientId == controller.selectedClientId)
        .firstOrNull;
    final show = controller.shows
        .where((s) => s.showId == controller.selectedShowId)
        .firstOrNull;
    return [
      if (_isBroadAccess &&
          controller.selectedDepartment != null &&
          controller.selectedDepartment != all)
        ActiveFilter(
          label: 'Department',
          value: controller.selectedDepartment!,
          onRemove: () {
            controller.selectDepartment(all);
            controller.loadShots();
            _scheduleSessionSave();
          },
        ),
      if (client != null)
        ActiveFilter(
          label: 'Client',
          value: client.clientName,
          onRemove: () => controller.selectClient(all).then((_) => _scheduleSessionSave()),
        ),
      if (show != null)
        ActiveFilter(
          label: 'Show',
          value: show.showName,
          onRemove: () => controller.selectShow(all).then((_) => _scheduleSessionSave()),
        ),
      for (final e in _chipFilters.entries)
        if (e.value.$1().isNotEmpty)
          ActiveFilter(
            label: label(e.key),
            value: e.value.$1().join(', '),
            onRemove: () => update(() => e.value.$2(<String>{})),
          ),
      for (final e in _textFilters.entries)
        if (e.value.$1().trim().isNotEmpty)
          ActiveFilter(
            label: label(e.key),
            value: '“${e.value.$1()}”',
            onRemove: () => update(() => e.value.$2('')),
          ),
    ];
  }

  void _clearAllFilters(ProjectController controller) {
    const all = ProjectController.allOption;
    setState(() {
      for (final f in _textFilters.values) {
        f.$2('');
      }
      for (final f in _chipFilters.values) {
        f.$2(<String>{});
      }
    });
    if (_isBroadAccess) controller.selectDepartment(all);
    controller.selectClient(all).then((_) => _scheduleSessionSave());
  }

  // ─── Spreadsheet grid ─────────────────────────────────────────────────────
  static const String _gridId = 'projects';

  static String? _iso(DateTime? d) => d == null ? null : SheetValues.isoDate(d);

  static String? _text(String? s) {
    final t = s?.trim() ?? '';
    return t.isEmpty || t == '-' || t == '—' ? null : t;
  }

  /// One shot as a grid row. Keys match the grid columns (and the field
  /// names the backend writes to the cell change history).
  SheetRow _shotRow(ShotModel s, int sno) => SheetRow(
    id: s.shotId,
    data: s,
    values: {
      'sno': sno,
      'shotId': s.shotCode,
      'priority': _text(s.priority),
      'coordinator': _text(s.coordinator),
      'clientName': _text(s.clientName),
      'showName': _text(s.showName),
      'startFrame': s.frameIn,
      'endFrame': s.frameOut,
      'totalFrames': s.totalFrames > 0
          ? s.totalFrames
          : (s.frameOut - s.frameIn + 1),
      'artistName': _text(s.artistName),
      'levelOfShot': _text(s.levelOfShot),
      'allocationDate': _iso(s.allocationDate),
      'allocationEta': _iso(s.allocationEta),
      'startingDate': _iso(s.startingDate),
      'completeDate': _iso(s.completeDate),
      'clientEta': _iso(s.clientEta),
      'dueDate': _iso(s.dueDate),
      'dailyWip': s.dailyWip,
      'mandays': s.mandays,
      'consumedMandays': s.consumedMandays,
      'savedMandays': s.savedMandays,
      'approvedVersion': _text(s.approvedVersion),
      'approvedBy': _text(s.approvedBy),
      'comments': _text(s.comments),
      'complexity': _text(s.complexity),
      'department': _text(s.department),
      'fromRoto': _text(s.fromRoto),
      'fromPaint': _text(s.fromPaint),
      'fromMm': _text(s.fromMm),
      'fromComp': _text(s.fromComp),
      'status': _text(s.status),
      'internalStatus': _text(s.internalStatus),
      'uploadedOn': _iso(s.uploadedOn),
    },
  );

  /// New rows (paste / fill past the last row) start in the filtered show
  /// and department; saved with "Save new rows".
  SheetRow? _newDraftRow() {
    if (!_canCreateShot || _isArtist) return null;
    final controller = context.read<ProjectController>();
    String? specific(String? v) =>
        v == null || v == ProjectController.allOption ? null : v;
    final showId = specific(controller.selectedShowId);
    final show = controller.shows.where((s) => s.showId == showId).firstOrNull;
    return SheetRow(
      id: 'draft-${++_draftSeq}',
      isDraft: true,
      values: {
        'showName': show?.showName,
        'department':
            specific(controller.selectedDepartment) ?? _roleDepartment,
        'status': 'Awaiting Approval',
      },
    );
  }

  List<String> _distinct(ProjectController controller, String? Function(ShotModel) pick) {
    final seen = <String>{};
    final out = <String>[];
    for (final s in controller.shots) {
      final v = pick(s)?.trim() ?? '';
      if (v.isNotEmpty && seen.add(v.toLowerCase())) out.add(v);
    }
    return out..sort();
  }

  List<SheetColumn> _sheetColumns(ProjectController controller) {
    const artist = {AppConstants.roleArtist};
    SheetColumn date(String key, String label) => SheetColumn(
      key: key,
      label: label,
      type: SheetColumnType.date,
      width: 118,
    );
    SheetColumn integer(String key, String label) => SheetColumn(
      key: key,
      label: label,
      type: SheetColumnType.integer,
      width: 96,
    );
    final showNames = {for (final s in controller.shows) s.showName}.toList()..sort();
    final clientNames =
        {for (final c in controller.clients) c.clientName}.toList()..sort();
    // S.No … Shot ID stay in view while scrolling sideways. Pinned columns come
    // first, so they must be the leading ones; small screens pin S.No only.
    final view = WidgetsBinding.instance.platformDispatcher.views.first;
    final pinLeading = view.physicalSize.width / view.devicePixelRatio >= 1100;
    // Fields that are not listed here (priority, allocation dates, approval,
    // cross-department notes, …) are still stored, filterable and exported.
    return [
      const SheetColumn(
        key: 'sno',
        label: 'S.No',
        type: SheetColumnType.integer,
        width: 62,
        editable: false,
        pinnedByDefault: true,
      ),
      SheetColumn(
        key: 'coordinator',
        label: 'Coordinator',
        type: SheetColumnType.select,
        width: 130,
        options: _coordinatorNames,
        pinnedByDefault: pinLeading,
        bulkEditable: true,
      ),
      // Changing the client moves the shot to the same-named show under it.
      SheetColumn(
        key: 'clientName',
        label: 'Client',
        type: SheetColumnType.select,
        width: 120,
        options: clientNames,
        strictOptions: clientNames.isNotEmpty,
        pinnedByDefault: pinLeading,
        bulkEditable: true,
      ),
      SheetColumn(
        key: 'showName',
        label: 'Show',
        type: SheetColumnType.select,
        width: 140,
        options: showNames,
        strictOptions: showNames.isNotEmpty,
        pinnedByDefault: pinLeading,
      ),
      SheetColumn(
        key: 'shotId',
        label: 'Shot ID',
        width: 150,
        required: true,
        pinnedByDefault: pinLeading,
      ),
      integer('startFrame', 'Start Frame'),
      integer('endFrame', 'End Frame'),
      integer('totalFrames', 'Total Frames'),
      SheetColumn(
        key: 'artistName',
        label: 'Artist Name',
        type: SheetColumnType.select,
        width: 130,
        options: _artistNames,
        // The backend only accepts existing artists.
        strictOptions: _artistNames.isNotEmpty,
        bulkEditable: true,
      ),
      SheetColumn(
        key: 'levelOfShot',
        label: 'Level of Shot',
        type: SheetColumnType.select,
        width: 110,
        options: _distinct(controller, (s) => s.levelOfShot),
        bulkEditable: true,
      ),
      date('startingDate', 'Starting Date'),
      // Bidding man-days: hidden for Artists by default.
      const SheetColumn(
        key: 'mandays',
        label: 'Mandays',
        type: SheetColumnType.decimal,
        width: 120,
        hiddenForRoles: artist,
      ),
      const SheetColumn(key: 'comments', label: 'Comments', width: 200),
      const SheetColumn(
        key: 'complexity',
        label: 'Complexity',
        type: SheetColumnType.select,
        width: 110,
        options: ['Low', 'Medium', 'High', 'Critical'],
        strictOptions: true,
        bulkEditable: true,
      ),
      SheetColumn(
        key: 'department',
        label: 'Department',
        type: SheetColumnType.select,
        width: 110,
        // Multi-department shots ("ROTO,PAINT") stay free text.
        options: controller.departments,
        bulkEditable: true,
      ),
      SheetColumn(
        key: 'status',
        label: 'Client Status',
        type: SheetColumnType.select,
        width: 170,
        options: AppConstants.shotStatuses,
        strictOptions: true,
        styler: SheetStatusStyles.statusPill,
        bulkEditable: true,
      ),
      // The studio's own status: never changes the Client Status.
      SheetColumn(
        key: 'internalStatus',
        label: 'Internal Status',
        type: SheetColumnType.select,
        width: 170,
        options: {
          ...AppConstants.shotStatuses,
          ..._distinct(controller, (s) => s.internalStatus),
        }.toList(),
        styler: SheetStatusStyles.statusPill,
        bulkEditable: true,
      ),
      date('uploadedOn', 'Uploaded on'),
    ];
  }

  /// The show id for a Show name, preferring a show of the row's client.
  String? _showIdFor(Object? name, SheetRow row, ProjectController controller) {
    final text = (name ?? '').toString().trim();
    if (text.isEmpty) return null;
    final shot = row.data is ShotModel ? row.data as ShotModel : null;
    final matches = controller.shows.where((s) => s.showName == text).toList();
    if (matches.isEmpty) return null;
    return (matches.where((s) => s.clientId == shot?.clientId).firstOrNull ??
            matches.first)
        .showId;
  }

  /// A grid cell as the `PUT /projects/shots/<id>` body expects it, or null
  /// when it can't be mapped (unknown show).
  Map<String, dynamic>? _apiUpdate(
    String key,
    Object? value,
    SheetRow row,
    ProjectController controller,
  ) {
    final text = value == null
        ? ''
        : (value is num ? SheetValues.formatNumber(value) : value.toString());
    switch (key) {
      case 'shotId':
        return {'shotCode': text};
      case 'startFrame':
        return {'frameIn': text};
      case 'endFrame':
        return {'frameOut': text};
      case 'showName':
        final id = _showIdFor(text, row, controller);
        return id == null ? null : {'showId': id};
      case 'clientName':
        final client = controller.clients
            .where((c) => c.clientName.trim() == text.trim())
            .firstOrNull;
        return client == null ? null : {'clientId': client.clientId};
      default:
        return {key: text};
    }
  }

  /// Saves every committed grid change, one request per row (a few rows in
  /// parallel). Cells the backend refuses come back as failures and the
  /// grid reverts them.
  Future<SheetCommitResult> _onSheetCommit(SheetChangeBatch batch) async {
    final controller = context.read<ProjectController>();
    final byRow = <String, List<SheetCellChange>>{};
    for (final c in batch.changes) {
      if (c.rowId.startsWith('draft-')) continue; // saved by "Save new rows"
      byRow.putIfAbsent(c.rowId, () => []).add(c);
    }
    final failures = <SheetCommitFailure>[];
    // Shot id -> previous Client Status, for shots that leave the listing.
    final left = <String, String>{};
    final entries = byRow.entries.toList();
    const parallel = 6;
    for (var i = 0; i < entries.length; i += parallel) {
      await Future.wait(
        entries.skip(i).take(parallel).map((entry) async {
          final row = _sheet.rowById(entry.key);
          if (row == null) return;
          final body = <String, dynamic>{
            '_source': batch.source.name,
            '_batchId': batch.id,
          };
          final sent = <SheetCellChange>[];
          for (final c in entry.value) {
            final update = _apiUpdate(c.key, c.newValue, row, controller);
            if (update == null) {
              failures.add(
                SheetCommitFailure(c.rowId, c.key, 'Unknown ${c.key}: ${c.newValue}'),
              );
              continue;
            }
            body.addAll(update);
            sent.add(c);
          }
          if (sent.isEmpty) return;
          final error = await controller.updateShot(entry.key, body);
          if (error != null) {
            failures.addAll(
              sent.map((c) => SheetCommitFailure(c.rowId, c.key, error)),
            );
          } else {
            for (final c in sent) {
              if (c.key == 'status' &&
                  !AppConstants.isProjectListingStatus(c.newValue?.toString())) {
                left[c.rowId] = (c.oldValue ?? '').toString();
              }
            }
          }
        }),
      );
    }
    if (left.isNotEmpty) _announceLeftListing(controller, left);
    return SheetCommitResult(failures);
  }

  /// The rows are gone from the grid, so its own undo can't reach them.
  void _announceLeftListing(
    ProjectController controller,
    Map<String, String> previousStatus,
  ) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          '${previousStatus.length} shot(s) saved and moved out of Projects, '
          'which lists only WIP and Awaiting Approval.',
        ),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () async {
            final errors = <String>[];
            for (final e in previousStatus.entries) {
              final error = await controller.updateShot(e.key, {
                'status': e.value,
              });
              if (error != null) errors.add(error);
            }
            await controller.loadShots();
            if (errors.isNotEmpty && messenger.mounted) {
              messenger.showSnackBar(
                SnackBar(content: Text('Undo failed: ${errors.first}')),
              );
            }
          },
        ),
      ),
    );
  }

  /// Creates the new rows added by paste/fill. Each needs a Shot ID, a Show
  /// and a Department.
  Future<void> _saveDraftShots(ProjectController controller) async {
    final drafts = _sheet.drafts;
    if (drafts.isEmpty || _isSavingDrafts) return;
    setState(() => _isSavingDrafts = true);
    final service = ProjectService();
    var created = 0;
    final problems = <String>[];
    final done = <String>[];
    for (var i = 0; i < drafts.length; i++) {
      final row = drafts[i];
      final v = row.values;
      if (v.entries
          .where((e) => e.key != 'status' && e.key != 'department' && e.key != 'showName')
          .every((e) => SheetValues.isBlank(e.value))) {
        done.add(row.id); // nothing typed: drop it
        continue;
      }
      final showId = _showIdFor(v['showName'], row, controller);
      final code = (v['shotId'] ?? '').toString().trim();
      final dept = (v['department'] ?? '').toString().trim();
      if (code.isEmpty || showId == null || dept.isEmpty) {
        problems.add('New row ${i + 1} needs a Shot ID, Show and Department');
        continue;
      }
      final body = <String, dynamic>{};
      for (final entry in v.entries) {
        if (const {'sno', 'clientName', 'showName', 'shotId', 'department', 'artistName'}
            .contains(entry.key)) {
          continue;
        }
        if (SheetValues.isBlank(entry.value)) continue;
        body.addAll(_apiUpdate(entry.key, entry.value, row, controller) ?? const {});
      }
      body.addAll({'showId': showId, 'department': dept, 'shotCode': code});
      try {
        await service.createShot(body);
        created++;
        done.add(row.id);
      } on ApiException catch (e) {
        problems.add('New row ${i + 1}: ${e.message}');
      } catch (e) {
        problems.add('New row ${i + 1}: $e');
      }
    }
    if (done.isNotEmpty) _sheet.removeRows(done);
    if (!mounted) return;
    setState(() => _isSavingDrafts = false);
    if (created > 0) await controller.loadShots();
    if (!mounted) return;
    final parts = [
      if (created > 0) 'Created $created shot(s)',
      ...problems.take(3),
    ];
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(parts.isEmpty ? 'Nothing to save.' : parts.join(' · ')),
      ),
    );
  }

  /// Pushes the filtered rows / option lists into the grid after this frame
  /// (the grid can't be told to rebuild while the screen is building).
  void _scheduleSheetSync(ProjectController controller) {
    if (_sheetSyncScheduled) return;
    _sheetSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _sheetSyncScheduled = false;
      if (!mounted) return;
      final columnsSignature = [
        controller.shows.length,
        controller.clients.length,
        controller.departments.length,
        _artistNames.length,
        _coordinatorNames.length,
        controller.shotsRevision,
      ].join('|');
      if (columnsSignature != _sheetColumnsSignature) {
        _sheetColumnsSignature = columnsSignature;
        _sheet.setColumns(_sheetColumns(controller));
      }
      _sheet.setRows([
        for (final map in _pendingSheetRows)
          _shotRow(map['shot'] as ShotModel, (map['sno'] as int?) ?? 0),
      ]);
    });
  }

  void _onRemoteRowsChanged(String byName) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('$byName added or removed shots.'),
        action: SnackBarAction(
          label: 'Reload',
          onPressed: () => context.read<ProjectController>().loadShots(),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<ProjectController>();

    return GridPageTheme(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: Stack(
          children: [
            LayoutBuilder(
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
                        title: widget.moduleLabel,
                        icon: Icons.movie_filter_outlined,
                        subtitle: controller.isLoading && controller.clients.isEmpty
                            ? 'Loading…'
                            : _scopeLabel(controller),
                        stats: controller.clients.isEmpty
                            ? const []
                            : _headerStats(controller),
                      ),
                      const SizedBox(height: 14),
                      _importActions(context, controller),
                      ActiveFilterBar(
                        filters: _activeFilterChips(controller),
                        onClearAll: () => _clearAllFilters(controller),
                        onEdit: () => _showFilterDialog(context, controller),
                      ),
                      const SizedBox(height: 12),
                      Expanded(child: _shots(context, controller)),
                    ],
                  ),
                );
                // The grid fills the page; on very short windows the page
                // scrolls and the grid keeps a usable height.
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
            if (_isImporting)
              Positioned.fill(
                child: ColoredBox(
                  color: Colors.black54,
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 22),
                      decoration: BoxDecoration(
                        color: GridPalette.surfaceRaised,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: GridPalette.border),
                      ),
                      child: const Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          CircularProgressIndicator(color: AppColors.brandGreen),
                          SizedBox(height: 14),
                          Text(
                            'Importing data…',
                            style: TextStyle(color: GridPalette.text, fontWeight: FontWeight.w600),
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

  /// Live numbers for the page header.
  List<GridStat> _headerStats(ProjectController controller) {
    final shots = controller.shots;
    final drafts = _sheet.drafts.length;
    final visible = _sheet.rowCount - drafts;
    var wip = 0;
    var awaiting = 0;
    var overdue = 0;
    var unassigned = 0;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    for (final s in shots) {
      final status = s.status.trim().toLowerCase();
      if (status == 'wip' || status.contains('progress')) wip++;
      if (status.contains('approval')) awaiting++;
      if ((s.artistName ?? '').trim().isEmpty) unassigned++;
      final due = s.clientEta ?? s.dueDate;
      if (due != null &&
          !SheetStatusStyles.isClosed(s.status) &&
          DateTime(due.year, due.month, due.day).isBefore(today)) {
        overdue++;
      }
    }
    final others = _presence?.others.map((u) => u.userId).toSet().length ?? 0;
    return [
      GridStat(
        label: visible == shots.length ? 'shots' : 'of ${shots.length} shown',
        value: '${visible == shots.length ? shots.length : visible}',
        icon: Icons.movie_outlined,
      ),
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
        tooltip: 'Client ETA (or due date) has passed and the shot is open',
      ),
      GridStat(
        label: 'unassigned',
        value: '$unassigned',
        color: unassigned > 0 ? GridPalette.warning : GridPalette.muted,
        icon: Icons.person_off_outlined,
        tooltip: 'Shots with no artist',
      ),
      if (drafts > 0)
        GridStat(
          label: 'new rows unsaved',
          value: '$drafts',
          color: GridPalette.warning,
          icon: Icons.fiber_new_outlined,
          highlight: true,
          tooltip: 'Use “Save new rows” in the grid toolbar',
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

  String _scopeLabel(ProjectController controller) {
    const all = ProjectController.allOption;
    final dept = controller.selectedDepartment;
    final client = controller.clients
        .where((c) => c.clientId == controller.selectedClientId)
        .firstOrNull;
    final show = controller.shows
        .where((s) => s.showId == controller.selectedShowId)
        .firstOrNull;
    return [
      dept == null || dept == all ? 'All departments' : dept,
      client?.clientName ?? 'All clients',
      show?.showName ?? 'All shows',
    ].join('  ·  ');
  }

  Widget _importActions(BuildContext context, ProjectController controller) {
    final checked = _selectedShotIds.length;
    final busy = _isImporting || _isExporting || _isSavingImport;
    final filterCount = _activeFilterChips(controller).length;
    const all = ProjectController.allOption;
    final showPicked = controller.selectedShowId != all;
    return GridToolbar(
      groups: [
        if (_canCreateClientShow || _canCreateShot)
          GridToolbarGroup(
            children: [
              GridMenuButton(
                icon: Icons.add,
                label: 'Create',
                entries: [
                  if (_canCreateShot)
                    GridMenuEntry(
                      icon: Icons.add_photo_alternate_outlined,
                      label: 'New shot',
                      description: showPicked
                          ? 'Add a shot to the selected show'
                          : 'Pick a show in Filters first',
                      enabled: showPicked,
                      onSelected: () => _openShotDialog(context, controller),
                    ),
                  if (_canCreateClientShow) ...[
                    GridMenuEntry(
                      icon: Icons.business_outlined,
                      label: 'New client',
                      onSelected: () => _openClientDialog(context, controller),
                    ),
                    GridMenuEntry(
                      icon: Icons.movie_outlined,
                      label: 'New show',
                      description: controller.selectedClientId == all
                          ? 'Pick a client in Filters first'
                          : 'Add a show to the selected client',
                      enabled: controller.selectedClientId != all,
                      onSelected: () => _openShowDialog(context, controller),
                    ),
                  ],
                ],
              ),
            ],
          ),
        GridToolbarGroup(
          children: [
            if (_canCreateShot)
              GridMenuButton(
                icon: Icons.upload_file_outlined,
                label: 'Import',
                busy: _isImporting,
                entries: [
                  GridMenuEntry(
                    icon: Icons.content_paste_go_outlined,
                    label: 'Paste CSV',
                    description: 'Paste rows copied from a spreadsheet',
                    onSelected: () => _openPasteCsvDialog(controller),
                  ),
                  GridMenuEntry(
                    icon: Icons.upload_file_outlined,
                    label: 'Import file',
                    description: 'Excel or CSV (.xlsx, .xls, .csv)',
                    onSelected: () => _pickAndParseExcel(controller),
                  ),
                ],
              ),
            GridButton(
              icon: Icons.download_outlined,
              label: 'Export',
              busy: _isExporting,
              tooltip: 'Download the shots as Excel',
              onPressed: () => _exportShotsAsExcel(controller),
            ),
          ],
        ),
        GridToolbarGroup(
          children: [
            GridButton(
              icon: Icons.filter_alt_outlined,
              label: 'Filters',
              kind: GridButtonKind.toggle,
              selected: filterCount > 0,
              badge: filterCount,
              tooltip: 'Department, client, show and field filters',
              onPressed: busy ? null : () => _showFilterDialog(context, controller),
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
              tooltip: 'Reload shots from the server',
              onPressed: controller.isLoading ? null : controller.loadShots,
            ),
          ],
        ),
        if (_deleteEnabled && _sheet.rowCount > 0)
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
                  label: checked == 1 ? 'Delete shot' : 'Delete $checked shots',
                  kind: GridButtonKind.danger,
                  busy: _isDeleting,
                  onPressed: () => _confirmBulkDelete(context, controller),
                ),
            ],
          ),
      ],
    );
  }

  Future<void> _openClientDialog(
    BuildContext context,
    ProjectController controller,
  ) async {
    final created = await showDialog<bool>(
      context: context,
      builder: (_) => _ClientDialog(controller: controller),
    );
    if (created == true && context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Client created')));
    }
  }

  Future<void> _openShowDialog(
    BuildContext context,
    ProjectController controller,
  ) async {
    final created = await showDialog<bool>(
      context: context,
      builder: (_) => _ShowFormDialog(controller: controller),
    );
    if (created == true && context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Show created')));
    }
  }

  Future<void> _showFilterDialog(
    BuildContext context,
    ProjectController controller,
  ) async {
    final result = await showDialog<_ProjectFilterResult>(
      context: context,
      builder: (ctx) => _ProjectFilterDialog(
        controller: controller,
        initialShotId: _shotIdFilter,
        initialCoordinatorChips: _coordinatorChips,
        initialStartFrame: _startFrameFilter,
        initialEndFrame: _endFrameFilter,
        initialTotalFrames: _totalFramesFilter,
        initialArtistNameChips: _artistNameChips,
        initialLevelOfShotChips: _levelOfShotChips,
        initialAllocationDate: _allocationDateFilter,
        initialAllocationEta: _allocationEtaFilter,
        initialStartingDate: _startingDateFilter,
        initialCompleteDate: _completeDateFilter,
        initialClientEta: _clientEtaFilter,
        initialDueDate: _dueDateFilter,
        initialDailyWip: _dailyWipFilter,
        initialMandays: _mandaysFilter,
        initialConsumedMandays: _consumedMandaysFilter,
        initialSavedMandays: _savedMandaysFilter,
        initialApprovedVersion: _approvedVersionFilter,
        initialApprovedByChips: _approvedByChips,
        initialComments: _commentsFilter,
        initialUploadedOn: _uploadedOnFilter,
        initialComplexityChips: _complexityChips,
        initialStatusChips: _statusChips,
        initialInternalStatusChips: _internalStatusChips,
        initialPriorityChips: _priorityChips,
        initialFromRotoChips: _fromRotoChips,
        initialFromPaintChips: _fromPaintChips,
        initialFromMmChips: _fromMmChips,
        initialFromCompChips: _fromCompChips,
      ),
    );
    if (result == null || !mounted) return;

    if (result.department != null &&
        result.department != controller.selectedDepartment) {
      controller.selectDepartment(result.department);
    }
    if (result.clientId != null &&
        result.clientId != controller.selectedClientId) {
      await controller.selectClient(result.clientId);
    }
    if (result.showId != null && result.showId != controller.selectedShowId) {
      controller.selectShow(result.showId);
    }

    setState(() {
      _shotIdFilter = result.shotId;
      _coordinatorChips = result.coordinatorChips;
      _startFrameFilter = result.startFrame;
      _endFrameFilter = result.endFrame;
      _totalFramesFilter = result.totalFrames;
      _artistNameChips = result.artistNameChips;
      _levelOfShotChips = result.levelOfShotChips;
      _allocationDateFilter = result.allocationDate;
      _allocationEtaFilter = result.allocationEta;
      _startingDateFilter = result.startingDate;
      _completeDateFilter = result.completeDate;
      _clientEtaFilter = result.clientEta;
      _dueDateFilter = result.dueDate;
      _dailyWipFilter = result.dailyWip;
      _mandaysFilter = result.mandays;
      _consumedMandaysFilter = result.consumedMandays;
      _savedMandaysFilter = result.savedMandays;
      _approvedVersionFilter = result.approvedVersion;
      _approvedByChips = result.approvedByChips;
      _commentsFilter = result.comments;
      _uploadedOnFilter = result.uploadedOn;
      _complexityChips = result.complexityChips;
      _statusChips = result.statusChips;
      _internalStatusChips = result.internalStatusChips;
      _priorityChips = result.priorityChips;
      _fromRotoChips = result.fromRotoChips;
      _fromPaintChips = result.fromPaintChips;
      _fromMmChips = result.fromMmChips;
      _fromCompChips = result.fromCompChips;
    });
    _scheduleSessionSave();
  }

  Widget _shots(BuildContext context, ProjectController controller) {
    if (controller.isLoading) {
      return const GridLoadingState(message: 'Loading shots…');
    }
    if (controller.selectedDepartment == null ||
        controller.selectedShowId == null ||
        controller.shots.isEmpty) {
      return GridEmptyState(
        icon: Icons.movie_outlined,
        title: 'No shots here yet',
        message: controller.error != null
            ? 'Couldn’t load shots: ${controller.error}'
            : 'Projects lists shots with Client Status WIP or Awaiting '
                  'Approval. Pick another department, client or show in '
                  'Filters, or create / import shots.',
        action: OutlinedButton.icon(
          onPressed: () => _showFilterDialog(context, controller),
          icon: const Icon(Icons.filter_alt_outlined, size: 18),
          label: const Text('Open filters'),
        ),
      );
    }

    // ── Rebuild cache only when shots list changes ──────────────────
    if (_cachedShotsRevision != controller.shotsRevision ||
        _cachedShotsLength != controller.shots.length ||
        _cachedRows == null) {
      _cachedShotsRevision = controller.shotsRevision;
      _cachedShotsLength = controller.shots.length;
      _cachedRows = List<Map<String, dynamic>>.generate(
        controller.shots.length,
        (index) {
          final shot = controller.shots[index];
          return {
            'sno': index + 1,
            'shotId': shot.shotCode,
            'coordinator': shot.coordinator ?? '-',
            'clientName': shot.clientName ?? '-',
            'showName': shot.showName ?? '-',
            'startFrame': shot.frameIn,
            'endFrame': shot.frameOut,
            'totalFrames': shot.totalFrames > 0
                ? shot.totalFrames
                : (shot.frameOut - shot.frameIn + 1),
            'artistName': shot.artistName ?? '-',
            'levelOfShot': shot.levelOfShot ?? '-',
            'allocationDate': _fmtDate(shot.allocationDate),
            'allocationEta': _fmtDate(shot.allocationEta),
            'startingDate': _fmtDate(shot.startingDate),
            'completeDate': _fmtDate(shot.completeDate),
            'clientEta': _fmtDate(shot.clientEta),
            'dueDate': _fmtDate(shot.dueDate),
            'dailyWip': shot.dailyWip.toStringAsFixed(1),
            'mandays': shot.mandays.toStringAsFixed(1),
            'consumedMandays': shot.consumedMandays.toStringAsFixed(1),
            'savedMandays': shot.savedMandays.toStringAsFixed(1),
            'approvedVersion': shot.approvedVersion ?? '-',
            'approvedBy': shot.approvedBy ?? '-',
            'comments': shot.comments ?? '-',
            'complexity': shot.complexity ?? '-',
            'department': shot.department,
            'fromRoto': shot.fromRoto ?? '-',
            'fromPaint': shot.fromPaint ?? '-',
            'fromMm': shot.fromMm ?? '-',
            'fromComp': shot.fromComp ?? '-',
            'status': shot.status,
            'internalStatus': shot.internalStatus ?? '-',
            'uploadedOn': _fmtDate(shot.uploadedOn),
            'priority': (shot.priority == null || shot.priority!.isEmpty)
                ? 'None'
                : shot.priority!,
            'shot': shot,
          };
        },
        growable: false,
      );
    }

    final cachedRows = _cachedRows!;

    // ── Filters-dialog filters, computed once per shots/filter change. The
    //    grid's own column filters apply on top of this. ──
    final signature =
        '${_buildShotFilterSignature(controller)}#rev${controller.shotsRevision}';
    if (_filterSignature != signature || _cachedFilteredRows == null) {
      _filterSignature = signature;
      _cachedFilteredRows = cachedRows
          .where((row) {
            // Case-insensitive + date-aware matching (see grid_filter_utils).
            bool contains(String key, String query) =>
                gridTextContains(row[key], query);

            bool chipMatch(String key, Set<String> selected) {
              if (selected.isEmpty) return true;
              final value = (row[key] ?? '').toString();
              if (selected.contains(value)) return true;
              // Values may hold a comma-separated list (e.g. multi-department
              // shots) — match if any part matches any selected chip, after
              // normalizing case/whitespace so chip labels like "Inhouse / FL"
              // match stored values like "Inhouse/FL".
              final parts = value
                  .split(',')
                  .map((p) => _normalizeChipValue(p))
                  .where((p) => p.isNotEmpty)
                  .toList();
              for (final p in parts) {
                for (final s in selected) {
                  if (p == _normalizeChipValue(s)) return true;
                }
              }
              return false;
            }

            return contains('shotId', _shotIdFilter) &&
                chipMatch('coordinator', _coordinatorChips) &&
                contains('startFrame', _startFrameFilter) &&
                contains('endFrame', _endFrameFilter) &&
                contains('totalFrames', _totalFramesFilter) &&
                chipMatch('artistName', _artistNameChips) &&
                chipMatch('levelOfShot', _levelOfShotChips) &&
                contains('allocationDate', _allocationDateFilter) &&
                contains('allocationEta', _allocationEtaFilter) &&
                contains('startingDate', _startingDateFilter) &&
                contains('completeDate', _completeDateFilter) &&
                contains('clientEta', _clientEtaFilter) &&
                contains('dueDate', _dueDateFilter) &&
                contains('dailyWip', _dailyWipFilter) &&
                contains('mandays', _mandaysFilter) &&
                contains('consumedMandays', _consumedMandaysFilter) &&
                contains('savedMandays', _savedMandaysFilter) &&
                contains('approvedVersion', _approvedVersionFilter) &&
                chipMatch('approvedBy', _approvedByChips) &&
                contains('comments', _commentsFilter) &&
                chipMatch('complexity', _complexityChips) &&
                chipMatch('status', _statusChips) &&
                chipMatch('internalStatus', _internalStatusChips) &&
                contains('uploadedOn', _uploadedOnFilter) &&
                chipMatch('priority', _priorityChips) &&
                chipMatch('fromRoto', _fromRotoChips) &&
                chipMatch('fromPaint', _fromPaintChips) &&
                chipMatch('fromMm', _fromMmChips) &&
                chipMatch('fromComp', _fromCompChips);
          })
          .toList(growable: false);
    }

    final filteredRows = _cachedFilteredRows!;
    final rowsSignature = '$signature#${filteredRows.length}';
    if (rowsSignature != _sheetRowsSignature) {
      _sheetRowsSignature = rowsSignature;
      _pendingSheetRows = filteredRows;
      _scheduleSheetSync(controller);
    }

    return ListenableBuilder(
        listenable: _sheet,
        builder: (context, _) {
          final drafts = _sheet.drafts.length;
          return SheetGrid(
            controller: _sheet,
            gridId: _gridId,
            presence: _presence,
            // v2: layouts saved for the old columns would undo the new order.
            layoutStorageKey: 'projects.v2.$_userId',
            userRole: _userRole,
            showCellBorders: _showCellBorders,
            rowHeight: 34,
            rowLabel: (row) => (row.values['shotId'] ?? row.id).toString(),
            emptyMessage: 'No shots match the filters.',
            toolbarLeading: [
              if (drafts > 0)
                Padding(
                  padding: const EdgeInsets.only(right: 8, top: 3, bottom: 3),
                  child: GridButton(
                    icon: Icons.save_outlined,
                    label: 'Save $drafts new row(s)',
                    kind: GridButtonKind.primary,
                    busy: _isSavingDrafts,
                    tooltip: 'Create the rows added by paste or fill',
                    onPressed: () => _saveDraftShots(controller),
                  ),
                ),
            ],
          );
        },
    );
  }

  /// Resolves the show/department the import rows will be written to.
  ///
  /// When the toolbar filter already has a specific show + department the
  /// import proceeds with those. When either is on "All", a small picker asks
  /// the user for the target before any parsing/saving happens — so imports
  /// are never blocked by the current filter selection.
  /// Resolves the show/department that import rows are written to.
  ///
  /// When the toolbar filter already has a specific show + department the
  /// import proceeds with those.  When [promptIfUnresolved] is true and either
  /// is on "All", a small picker asks the user for the target — kept only for
  /// the paste-CSV flow, whose rows carry no client/show columns.  Excel
  /// imports pass `false`: client + show are resolved per row from the file
  /// itself, so the user is never asked.
  Future<_ImportTargetResult?> _resolveImportTarget(
    ProjectController controller, {
    bool promptIfUnresolved = true,
  }) async {
    final showSpecific =
        controller.selectedShowId != null &&
        controller.selectedShowId != ProjectController.allOption;
    final deptSpecific =
        controller.selectedDepartment != null &&
        controller.selectedDepartment != ProjectController.allOption;
    if (showSpecific && deptSpecific) {
      return _ImportTargetResult(
        showId: controller.selectedShowId!,
        department: controller.selectedDepartment!,
      );
    }
    if (!promptIfUnresolved) {
      // No dialog: rows resolve client/show from the file.  The toolbar
      // selection (if any) is only used as a fallback for rows whose file
      // has no usable client/show value.
      return _ImportTargetResult(
        showId: showSpecific ? controller.selectedShowId! : '',
        department: deptSpecific ? controller.selectedDepartment! : '',
      );
    }
    if (!mounted) return null;
    return showDialog<_ImportTargetResult>(
      context: context,
      builder: (dialogContext) => _ImportTargetDialog(controller: controller),
    );
  }

  Future<void> _pickAndParseExcel(ProjectController controller) async {
    // Never ask the user for client/show — everything comes from the file.
    final target = await _resolveImportTarget(
      controller,
      promptIfUnresolved: false,
    );
    if (target == null || !mounted) return;
    setState(() => _isImporting = true);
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
          'showId': target.showId,
          'department': target.department,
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
          'targetShowId': target.showId,
        },
      );

      if (!mounted) return;

      // Refresh the grid ONCE with all the newly-saved rows (instead of after
      // every 100-row chunk, which used to rebuild the whole table repeatedly).
      await controller.loadShots();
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
            'Saved $total rows to the server '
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

  Future<void> _exportShotsAsExcel(ProjectController controller) async {
    final shots = controller.shots;
    if (shots.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No rows available to export.')),
      );
      return;
    }

    const totalCols = 31;
    const lastCol = totalCols - 1;

    setState(() => _isExporting = true);
    try {
      final excel = Excel.createExcel();
      final sheetName = excel.getDefaultSheet() ?? 'Shots';
      final sheet = excel[sheetName];
      final titleStyle = ExcelExportUtils.titleCellStyle();
      final labelStyle = ExcelExportUtils.metaLabelStyle();
      final valueStyle = ExcelExportUtils.metaValueStyle();
      final headerStyle = ExcelExportUtils.tableHeaderStyle();
      final dataStyle = ExcelExportUtils.dataCellStyle();

      final totalMandays = shots.fold<double>(0, (s, r) => s + r.mandays);
      final dept = controller.selectedDepartment ?? 'All';
      final client = controller.selectedClientId == ProjectController.allOption
          ? 'All'
          : (controller.clients
                .firstWhere(
                  (c) => c.clientId == controller.selectedClientId,
                  orElse: () => controller.clients.first,
                )
                .clientName);
      final show = controller.selectedShowId == ProjectController.allOption
          ? 'All'
          : (controller.shows
                .firstWhere(
                  (s) => s.showId == controller.selectedShowId,
                  orElse: () => controller.shows.first,
                )
                .showName);

      // Column widths
      ExcelExportUtils.setColumnWidths(sheet, [
        8,
        14,
        14,
        14,
        14,
        12,
        12,
        12,
        14,
        14,
        14,
        14,
        14,
        14,
        12,
        10,
        14,
        12,
        14,
        14,
        18,
        12,
        14,
        12,
        12,
        10,
        10,
        14,
        12,
        16,
        14,
      ]);

      // ---- Title row ----
      final titleRow = sheet.maxRows;
      final titleCells = List<CellValue>.filled(totalCols, TextCellValue(''));
      titleCells[0] = TextCellValue('Shots Export');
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
      metaLabels[0] = TextCellValue('DEPARTMENT');
      metaLabels[1] = TextCellValue('CLIENT');
      metaLabels[2] = TextCellValue('SHOW');
      metaLabels[3] = TextCellValue('TOTAL SHOTS');
      metaLabels[4] = TextCellValue('TOTAL MANDAYS');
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
      metaValues[0] = TextCellValue(dept);
      metaValues[1] = TextCellValue(client);
      metaValues[2] = TextCellValue(show);
      metaValues[3] = IntCellValue(shots.length);
      metaValues[4] = DoubleCellValue(totalMandays);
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

      // ---- Table header row ----
      final headerRow = sheet.maxRows;
      sheet.appendRow([
        TextCellValue('S.No'),
        TextCellValue('Coordinator'),
        TextCellValue('Client'),
        TextCellValue('Show'),
        TextCellValue('Shot ID'),
        TextCellValue('Start Frame'),
        TextCellValue('End Frame'),
        TextCellValue('Total Frames'),
        TextCellValue('Artist Name'),
        TextCellValue('Level of Shot'),
        TextCellValue('Allocation Date'),
        TextCellValue('Allocation ETA'),
        TextCellValue('Starting Date'),
        TextCellValue('Complete Date'),
        TextCellValue('Daily WIP %'),
        TextCellValue('Mandays'),
        TextCellValue('Consumed Mandays'),
        TextCellValue('Saved Mandays'),
        TextCellValue('Approved Version'),
        TextCellValue('Approved By'),
        TextCellValue('Comments'),
        TextCellValue('Complexity'),
        TextCellValue('Department'),
        TextCellValue('From Roto'),
        TextCellValue('From Paint'),
        TextCellValue('From MM'),
        TextCellValue('From Comp'),
        TextCellValue('Client Status'),
        TextCellValue('Priority'),
        TextCellValue('Internal Status'),
        TextCellValue('Uploaded on'),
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
      for (var i = 0; i < shots.length; i++) {
        final shot = shots[i];
        final totalFrames = shot.totalFrames > 0
            ? shot.totalFrames
            : (shot.frameOut - shot.frameIn + 1);
        final dataRowIndex = sheet.maxRows;
        sheet.appendRow([
          IntCellValue(i + 1),
          TextCellValue(shot.coordinator ?? '-'),
          TextCellValue(shot.clientName ?? '-'),
          TextCellValue(shot.showName ?? '-'),
          TextCellValue(shot.shotCode),
          IntCellValue(shot.frameIn),
          IntCellValue(shot.frameOut),
          IntCellValue(totalFrames),
          TextCellValue(shot.artistName ?? '-'),
          TextCellValue(shot.levelOfShot ?? '-'),
          TextCellValue(formatDateLikeExcelD(shot.allocationDate)),
          TextCellValue(formatDateLikeExcelD(shot.allocationEta)),
          TextCellValue(formatDateLikeExcelD(shot.startingDate)),
          TextCellValue(formatDateLikeExcelD(shot.completeDate)),
          DoubleCellValue(shot.dailyWip),
          DoubleCellValue(shot.mandays),
          DoubleCellValue(shot.consumedMandays),
          DoubleCellValue(shot.savedMandays),
          TextCellValue(shot.approvedVersion ?? '-'),
          TextCellValue(shot.approvedBy ?? '-'),
          TextCellValue(shot.comments ?? '-'),
          TextCellValue(shot.complexity ?? '-'),
          TextCellValue(shot.department),
          TextCellValue(shot.fromRoto ?? '-'),
          TextCellValue(shot.fromPaint ?? '-'),
          TextCellValue(shot.fromMm ?? '-'),
          TextCellValue(shot.fromComp ?? '-'),
          TextCellValue(shot.status),
          TextCellValue(
            (shot.priority == null || shot.priority!.isEmpty)
                ? 'None'
                : shot.priority!,
          ),
          TextCellValue(shot.internalStatus ?? '-'),
          TextCellValue(formatDateLikeExcelD(shot.uploadedOn)),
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
        prefix: 'shots_export',
        department: controller.selectedDepartment,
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
        // reload:false → no full network refetch + grid rebuild after every
        // chunk (that was the main source of UI jank during big imports).
        final response = await controller.bulkUpsertShots(chunk, reload: false);

        if (!mounted) return;

        if (response == null) {
          final message =
              controller.error ?? 'Unable to save batch $batchLabel';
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

      // One single grid refresh AFTER all chunks complete (not per chunk).
      if (!failed) {
        await controller.loadShots();
        if (!mounted) return;
      }

      if (!failed && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Import complete. Created: $totalCreated, Updated: $totalUpdated, Errors: $totalErrors',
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

  String _fmtDate(DateTime? d) => d == null
      ? '—'
      : '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// Lower-cases and strips whitespace/trailing punctuation so chip labels
  /// ('Inhouse / FL', 'WIP') match stored values ('Inhouse/FL', 'Wip').
  static String _normalizeChipValue(String s) {
    final t = s.toLowerCase();
    return t.replaceAll(RegExp(r'[.\s]+$'), '').replaceAll(RegExp(r'\s+'), '');
  }

  Future<void> _confirmBulkDelete(
    BuildContext context,
    ProjectController controller,
  ) async {
    final count = _selectedShotIds.length;
    if (count == 0 || !_deleteEnabled) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Bulk Delete Shots'),
        content: Text(
          'Are you sure you want to delete $count selected shot(s)? '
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
      final shotIds = _selectedShotIds.toList();
      final error = await controller.bulkDeleteShots(shotIds);
      if (!context.mounted) return;
      if (error != null) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Bulk delete failed: $error')));
      } else {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$count shot(s) deleted.')));
        _sheet.clearChecked();
      }
    } finally {
      if (mounted) setState(() => _isDeleting = false);
    }
  }

  Future<void> _openShotDialog(
    BuildContext context,
    ProjectController controller, {
    ShotModel? shot,
  }) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (_) => _ShotDialog(controller: controller, shot: shot),
    );
    if (result == true && context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Shot saved')));
    }
  }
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

// ─────────────────────────────────────────────────────────────────────────────
// Chip-filter sub-page — navigated to from the filter dialog ListTiles.
// Shows a search bar at the top, filtered chip grids, and a loader.
// ─────────────────────────────────────────────────────────────────────────────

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
  const _ShowFormDialog({required this.controller});

  @override
  State<_ShowFormDialog> createState() => _ShowFormDialogState();
}

class _ShowFormDialogState extends State<_ShowFormDialog> {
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
    final clientId = widget.controller.selectedClientId;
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
  final ShotModel? shot;
  const _ShotDialog({required this.controller, this.shot});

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
    final s = widget.shot;
    _code = TextEditingController(text: s?.shotCode ?? '');
    _coordinator = TextEditingController(text: s?.coordinator ?? '');
    _frameIn = TextEditingController(text: s != null ? '${s.frameIn}' : '');
    _frameOut = TextEditingController(text: s != null ? '${s.frameOut}' : '');
    _totalFrames = TextEditingController(
      text: s != null ? '${s.totalFrames}' : '',
    );
    _supBid = TextEditingController(
      text: s != null ? '${s.supervisorBid}' : '',
    );
    _cliBid = TextEditingController(text: s != null ? '${s.clientBid}' : '');
    _mandays = TextEditingController(text: s != null ? '${s.mandays}' : '');
    _consumedMandays = TextEditingController(
      text: s != null ? '${s.consumedMandays}' : '',
    );
    _savedMandays = TextEditingController(
      text: s != null ? '${s.savedMandays}' : '',
    );
    _notes = TextEditingController(text: s?.notes ?? '');
    _comments = TextEditingController(text: s?.comments ?? '');
    _description = TextEditingController(text: s?.description ?? '');
    _approvedVersion = TextEditingController(text: s?.approvedVersion ?? '');
    _approvedBy = TextEditingController(text: s?.approvedBy ?? '');
    _dailyWip = TextEditingController(text: s != null ? '${s.dailyWip}' : '');
    _fromRoto = TextEditingController(text: s?.fromRoto ?? '');
    _fromPaint = TextEditingController(text: s?.fromPaint ?? '');
    _fromMm = TextEditingController(text: s?.fromMm ?? '');
    _fromComp = TextEditingController(text: s?.fromComp ?? '');
    _clientEta = TextEditingController(text: _fmtDateInput(s?.clientEta));
    _dueDate = TextEditingController(text: _fmtDateInput(s?.dueDate));
    _allocationDate = TextEditingController(
      text: _fmtDateInput(s?.allocationDate),
    );
    _allocationEta = TextEditingController(
      text: _fmtDateInput(s?.allocationEta),
    );
    _startingDate = TextEditingController(text: _fmtDateInput(s?.startingDate));
    _completeDate = TextEditingController(text: _fmtDateInput(s?.completeDate));
    _uploadedOn = TextEditingController(text: _fmtDateInput(s?.uploadedOn));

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

    final defaultDepartment =
        s?.department ?? widget.controller.selectedDepartment;
    if (defaultDepartment != null && defaultDepartment.isNotEmpty) {
      // A shot may belong to multiple comma-separated departments.
      _departments = defaultDepartment
          .split(',')
          .map((d) => d.trim())
          .where((d) => d.isNotEmpty)
          .where(_accessibleDepartments.contains)
          .toSet();
    }
    if (_departments.isEmpty && _accessibleDepartments.isNotEmpty) {
      _departments = {_accessibleDepartments.first};
    }
    _status = s?.status ?? AppConstants.shotStatuses[2];
    _internalStatus = s?.internalStatus ?? '';
    _levelOfShot = s?.levelOfShot ?? _levelOptions.first;
    _complexity = s?.complexity ?? _complexityOptions.first;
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
      title: Text(widget.shot == null ? 'New Shot' : 'Edit Shot'),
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
      if (widget.shot == null) 'showId': widget.controller.selectedShowId,
    };
    final err = widget.shot == null
        ? await widget.controller.createShot(body)
        : await widget.controller.updateShot(widget.shot!.shotId, body);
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
    final dateStr = ctrl.text.trim();
    DateTime initialDate = DateTime.now();
    try {
      if (dateStr.isNotEmpty) {
        initialDate = DateTime.parse(dateStr);
      }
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
}

// ─────────────────────────────────────────────────────────────────────────────
// Project filter dialog data & widget
// ─────────────────────────────────────────────────────────────────────────────

class _ProjectFilterResult {
  final String? department;
  final String? clientId;
  final String? showId;
  final String shotId;
  final String startFrame;
  final String endFrame;
  final String totalFrames;
  final String allocationDate;
  final String allocationEta;
  final String startingDate;
  final String completeDate;
  final String clientEta;
  final String dueDate;
  final String dailyWip;
  final String mandays;
  final String consumedMandays;
  final String savedMandays;
  final String approvedVersion;
  final String comments;
  final String uploadedOn;
  // Chip-based (multi-select)
  final Set<String> coordinatorChips;
  final Set<String> artistNameChips;
  final Set<String> levelOfShotChips;
  final Set<String> approvedByChips;
  final Set<String> complexityChips;
  final Set<String> statusChips;
  final Set<String> internalStatusChips;
  final Set<String> priorityChips;
  final Set<String> fromRotoChips;
  final Set<String> fromPaintChips;
  final Set<String> fromMmChips;
  final Set<String> fromCompChips;

  const _ProjectFilterResult({
    this.department,
    this.clientId,
    this.showId,
    required this.shotId,
    required this.startFrame,
    required this.endFrame,
    required this.totalFrames,
    required this.allocationDate,
    required this.allocationEta,
    required this.startingDate,
    required this.completeDate,
    required this.clientEta,
    required this.dueDate,
    required this.dailyWip,
    required this.mandays,
    required this.consumedMandays,
    required this.savedMandays,
    required this.approvedVersion,
    required this.comments,
    required this.uploadedOn,
    required this.coordinatorChips,
    required this.artistNameChips,
    required this.levelOfShotChips,
    required this.approvedByChips,
    required this.complexityChips,
    required this.statusChips,
    required this.internalStatusChips,
    required this.priorityChips,
    required this.fromRotoChips,
    required this.fromPaintChips,
    required this.fromMmChips,
    required this.fromCompChips,
  });
}

// ─────────────────────────────────────────────────────────────────────────────
// Project filter dialog — chip-based multi-select for discrete fields,
// text fields for freeform / numeric / date fields.
// ─────────────────────────────────────────────────────────────────────────────

class _ProjectFilterDialog extends StatefulWidget {
  final ProjectController controller;
  // Text fields
  final String initialShotId;
  final String initialStartFrame;
  final String initialEndFrame;
  final String initialTotalFrames;
  final String initialAllocationDate;
  final String initialAllocationEta;
  final String initialStartingDate;
  final String initialCompleteDate;
  final String initialClientEta;
  final String initialDueDate;
  final String initialDailyWip;
  final String initialMandays;
  final String initialConsumedMandays;
  final String initialSavedMandays;
  final String initialApprovedVersion;
  final String initialComments;
  final String initialUploadedOn;
  // Chip fields
  final Set<String> initialCoordinatorChips;
  final Set<String> initialArtistNameChips;
  final Set<String> initialLevelOfShotChips;
  final Set<String> initialApprovedByChips;
  final Set<String> initialComplexityChips;
  final Set<String> initialStatusChips;
  final Set<String> initialInternalStatusChips;
  final Set<String> initialPriorityChips;
  final Set<String> initialFromRotoChips;
  final Set<String> initialFromPaintChips;
  final Set<String> initialFromMmChips;
  final Set<String> initialFromCompChips;

  const _ProjectFilterDialog({
    required this.controller,
    required this.initialShotId,
    required this.initialStartFrame,
    required this.initialEndFrame,
    required this.initialTotalFrames,
    required this.initialAllocationDate,
    required this.initialAllocationEta,
    required this.initialStartingDate,
    required this.initialCompleteDate,
    required this.initialClientEta,
    required this.initialDueDate,
    required this.initialDailyWip,
    required this.initialMandays,
    required this.initialConsumedMandays,
    required this.initialSavedMandays,
    required this.initialApprovedVersion,
    required this.initialComments,
    required this.initialUploadedOn,
    required this.initialCoordinatorChips,
    required this.initialArtistNameChips,
    required this.initialLevelOfShotChips,
    required this.initialApprovedByChips,
    required this.initialComplexityChips,
    required this.initialStatusChips,
    required this.initialInternalStatusChips,
    required this.initialPriorityChips,
    required this.initialFromRotoChips,
    required this.initialFromPaintChips,
    required this.initialFromMmChips,
    required this.initialFromCompChips,
  });

  @override
  State<_ProjectFilterDialog> createState() => _ProjectFilterDialogState();
}

class _ProjectFilterDialogState extends State<_ProjectFilterDialog> {
  late String? _selectedDept;
  late String? _selectedClientId;
  late String? _selectedShowId;

  // ── Text controllers ──
  late final Map<String, TextEditingController> _controllers;

  // ── Chip selections (multi-select) ──
  late Set<String> _coordinatorChips;
  late Set<String> _artistNameChips;
  late Set<String> _levelOfShotChips;
  late Set<String> _approvedByChips;
  late Set<String> _complexityChips;
  late Set<String> _statusChips;
  late Set<String> _internalStatusChips;
  late Set<String> _priorityChips;
  late Set<String> _fromRotoChips;
  late Set<String> _fromPaintChips;
  late Set<String> _fromMmChips;
  late Set<String> _fromCompChips;

  // ── Unique values extracted from loaded shots ──
  List<String> _uniqueStatuses = [];
  List<String> _uniqueInternalStatuses = [];
  List<String> _uniqueCoordinators = [];
  List<String> _uniqueArtists = [];
  List<String> _uniqueLevels = [];
  List<String> _uniqueComplexities = [];
  List<String> _uniqueApprovers = [];
  List<String> _uniquePriorities = [];
  List<String> _uniqueFromRoto = [];
  List<String> _uniqueFromPaint = [];
  List<String> _uniqueFromMm = [];
  List<String> _uniqueFromComp = [];

  /// Shows a loader while unique values are being parsed from shot data.
  bool _isLoadingValues = true;

  /// When non-null a sub-page is shown inside the dialog instead of the main
  /// ListTile list.  Values: 'status', 'internalStatus', 'personnel', 'classification',
  /// 'crossDept', 'search'.
  ///
  /// Keep this list in sync with the tiles built in [_buildMainList] and the
  /// cases handled by [_buildSubPageBody]; every key in [_controllers] must be
  /// reachable from the 'search' sub-page or its filter UI would be dead.
  String? _subPageKey;

  @override
  void initState() {
    super.initState();
    _selectedDept = widget.controller.selectedDepartment;
    _selectedClientId = widget.controller.selectedClientId;
    _selectedShowId = widget.controller.selectedShowId;

    _controllers = {
      'shotId': TextEditingController(text: widget.initialShotId),
      'startFrame': TextEditingController(text: widget.initialStartFrame),
      'endFrame': TextEditingController(text: widget.initialEndFrame),
      'totalFrames': TextEditingController(text: widget.initialTotalFrames),
      'allocationDate': TextEditingController(
        text: widget.initialAllocationDate,
      ),
      'allocationEta': TextEditingController(text: widget.initialAllocationEta),
      'startingDate': TextEditingController(text: widget.initialStartingDate),
      'completeDate': TextEditingController(text: widget.initialCompleteDate),
      'clientEta': TextEditingController(text: widget.initialClientEta),
      'dueDate': TextEditingController(text: widget.initialDueDate),
      'dailyWip': TextEditingController(text: widget.initialDailyWip),
      'mandays': TextEditingController(text: widget.initialMandays),
      'consumedMandays': TextEditingController(
        text: widget.initialConsumedMandays,
      ),
      'savedMandays': TextEditingController(text: widget.initialSavedMandays),
      'approvedVersion': TextEditingController(
        text: widget.initialApprovedVersion,
      ),
      'comments': TextEditingController(text: widget.initialComments),
      'uploadedOn': TextEditingController(text: widget.initialUploadedOn),
    };

    _coordinatorChips = Set<String>.from(widget.initialCoordinatorChips);
    _artistNameChips = Set<String>.from(widget.initialArtistNameChips);
    _levelOfShotChips = Set<String>.from(widget.initialLevelOfShotChips);
    _approvedByChips = Set<String>.from(widget.initialApprovedByChips);
    _complexityChips = Set<String>.from(widget.initialComplexityChips);
    _statusChips = Set<String>.from(widget.initialStatusChips);
    _internalStatusChips = Set<String>.from(widget.initialInternalStatusChips);
    _priorityChips = Set<String>.from(widget.initialPriorityChips);
    _fromRotoChips = Set<String>.from(widget.initialFromRotoChips);
    _fromPaintChips = Set<String>.from(widget.initialFromPaintChips);
    _fromMmChips = Set<String>.from(widget.initialFromMmChips);
    _fromCompChips = Set<String>.from(widget.initialFromCompChips);

    // Defer computation so the loader is visible while parsing shot data.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _computeUniqueValues();
    });
  }

  void _computeUniqueValues() {
    final shots = widget.controller.shots;
    Set<String> uq(String? Function(ShotModel) fn) => shots
        .map((s) => (fn(s) ?? '').trim())
        .where((v) => v.isNotEmpty)
        .toSet();

    _uniqueStatuses = _dedupeSorted([
      ...AppConstants.shotStatuses.where(AppConstants.isProjectListingStatus),
      ...uq((s) => s.status),
    ]);
    _uniqueInternalStatuses = _dedupeSorted([
      ...AppConstants.shotStatuses,
      ...uq((s) => s.internalStatus),
    ]);
    _uniqueCoordinators = _sorted(uq((s) => s.coordinator));
    _uniqueArtists = _sorted(uq((s) => s.artistName));
    _uniqueLevels = _sorted(uq((s) => s.levelOfShot));
    _uniqueComplexities = _sorted(uq((s) => s.complexity));
    _uniqueApprovers = _sorted(uq((s) => s.approvedBy));
    _uniquePriorities = _dedupeSorted([
      ..._priorityOptions,
      ...uq((s) => s.priority),
    ]);
    _uniqueFromRoto = _sorted(uq((s) => s.fromRoto));
    _uniqueFromPaint = _sorted(uq((s) => s.fromPaint));
    _uniqueFromMm = _sorted(uq((s) => s.fromMm));
    _uniqueFromComp = _sorted(uq((s) => s.fromComp));

    if (mounted) {
      setState(() => _isLoadingValues = false);
    }
  }

  List<String> _sorted(Set<String> s) => s.toList()..sort();
  List<String> _dedupeSorted(List<String> items) {
    final seen = <String>{};
    return items.where(seen.add).toList();
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    _subSearchCtrl.dispose();
    super.dispose();
  }

  void _clearAll() {
    setState(() {
      _selectedDept = ProjectController.allOption;
      _selectedClientId = ProjectController.allOption;
      _selectedShowId = ProjectController.allOption;
      for (final c in _controllers.values) {
        c.clear();
      }
      _coordinatorChips.clear();
      _artistNameChips.clear();
      _levelOfShotChips.clear();
      _approvedByChips.clear();
      _complexityChips.clear();
      _statusChips.clear();
      _internalStatusChips.clear();
      _priorityChips.clear();
      _fromRotoChips.clear();
      _fromPaintChips.clear();
      _fromMmChips.clear();
      _fromCompChips.clear();
    });
  }

  /// Number of freeform Search sub-page fields that currently hold a value.
  int get _textFilterCount {
    var count = 0;
    for (final c in _controllers.values) {
      if (c.text.trim().isNotEmpty) count++;
    }
    return count;
  }

  void _apply() {
    Navigator.pop(
      context,
      _ProjectFilterResult(
        department: _selectedDept != widget.controller.selectedDepartment
            ? _selectedDept
            : null,
        clientId: _selectedClientId != widget.controller.selectedClientId
            ? _selectedClientId
            : null,
        showId: _selectedShowId != widget.controller.selectedShowId
            ? _selectedShowId
            : null,
        shotId: _controllers['shotId']!.text,
        startFrame: _controllers['startFrame']!.text,
        endFrame: _controllers['endFrame']!.text,
        totalFrames: _controllers['totalFrames']!.text,
        allocationDate: _controllers['allocationDate']!.text,
        allocationEta: _controllers['allocationEta']!.text,
        startingDate: _controllers['startingDate']!.text,
        completeDate: _controllers['completeDate']!.text,
        clientEta: _controllers['clientEta']!.text,
        dueDate: _controllers['dueDate']!.text,
        dailyWip: _controllers['dailyWip']!.text,
        mandays: _controllers['mandays']!.text,
        consumedMandays: _controllers['consumedMandays']!.text,
        savedMandays: _controllers['savedMandays']!.text,
        approvedVersion: _controllers['approvedVersion']!.text,
        comments: _controllers['comments']!.text,
        uploadedOn: _controllers['uploadedOn']!.text,
        coordinatorChips: _coordinatorChips,
        artistNameChips: _artistNameChips,
        levelOfShotChips: _levelOfShotChips,
        approvedByChips: _approvedByChips,
        complexityChips: _complexityChips,
        statusChips: _statusChips,
        internalStatusChips: _internalStatusChips,
        priorityChips: _priorityChips,
        fromRotoChips: _fromRotoChips,
        fromPaintChips: _fromPaintChips,
        fromMmChips: _fromMmChips,
        fromCompChips: _fromCompChips,
      ),
    );
  }

  String _clientName(String clientId) {
    if (clientId == ProjectController.allOption) return clientId;
    try {
      return widget.controller.clients
          .firstWhere((c) => c.clientId == clientId)
          .clientName;
    } catch (_) {
      return clientId;
    }
  }

  String _showName(String showId) {
    if (showId == ProjectController.allOption) return showId;
    try {
      return widget.controller.shows
          .firstWhere((s) => s.showId == showId)
          .showName;
    } catch (_) {
      return showId;
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Build — flat ListTile list with inline sub-page switching
  // ─────────────────────────────────────────────────────────────────────────

  // ── Sub-page title / subtitle lookup ──
  String get _subPageTitle {
    switch (_subPageKey) {
      case 'status':
        return 'Client Status';
      case 'internalStatus':
        return 'Internal Status';
      case 'personnel':
        return 'Personnel';
      case 'classification':
        return 'Classification';
      case 'crossDept':
        return 'Cross-Department';
      case 'search':
        return 'Search';
      default:
        return 'Filter Projects';
    }
  }

  String get _subPageSubtitle {
    switch (_subPageKey) {
      case 'status':
        return 'Filter by client status';
      case 'internalStatus':
        return 'Filter by internal status';
      case 'personnel':
        return 'Filter by coordinator, artist & approver';
      case 'classification':
        return 'Filter by level of shot & complexity';
      case 'crossDept':
        return 'Filter by cross-department work notes';
      case 'search':
        return 'Shot ID, frames, ETA / dates & numbers';
      default:
        return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    final availableWidth = MediaQuery.of(context).size.width;
    final dialogWidth = availableWidth < 600 ? availableWidth * 0.92 : 560.0;

    final showSubPage = _subPageKey != null;

    return AlertDialog(
      title: Row(
        children: [
          if (showSubPage)
            IconButton(
              icon: Icon(
                Icons.arrow_back,
                size: SizeConfig.iconSize(context, 18),
              ),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(),
              onPressed: () => setState(() => _subPageKey = null),
            ),
          if (showSubPage) SizedBox(width: SizeConfig.scaleWidth(context, 8)),
          Expanded(
            child: Text(
              showSubPage ? _subPageTitle : 'Filter Projects',
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (!showSubPage) ...[
            const Spacer(),
            TextButton(onPressed: _clearAll, child: const Text('Clear All')),
          ],
        ],
      ),
      content: SingleChildScrollView(
        child: SizedBox(
          width: dialogWidth,
          height: showSubPage ? SizeConfig.scaleHeight(context, 400) : null,
          child: _isLoadingValues
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 48),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const CircularProgressIndicator(
                          color: AppColors.brandGreen,
                        ),
                        const SizedBox(height: 16),
                        Text(
                          'Parsing filter values…',
                          style: TextStyle(
                            fontSize: SizeConfig.fontSize(context, 13),
                            color: Colors.white70,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : showSubPage
              ? _buildSubPageBody()
              : _buildMainList(),
        ),
      ),
      actions: [
        OutlinedButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _apply,
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.brandGreen,
            foregroundColor: Colors.white,
          ),
          child: const Text('Apply'),
        ),
      ],
    );
  }

  /// Main ListTile list (when no sub-page is open).
  Widget _buildMainList() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // ── Data Source (inline single-select chips) ──
        _labeledChipRow(
          'Department',
          [ProjectController.allOption, ...widget.controller.departments],
          _selectedDept,
          (v) => setState(() => _selectedDept = v),
        ),
        SizedBox(height: SizeConfig.scaleHeight(context, 8)),
        _labeledChipRow(
          'Client',
          [
            ProjectController.allOption,
            ...widget.controller.clients.map((c) => c.clientId),
          ],
          _selectedClientId,
          (v) => setState(() => _selectedClientId = v),
          labelFn: _clientName,
        ),
        SizedBox(height: SizeConfig.scaleHeight(context, 8)),
        _labeledChipRow(
          'Show',
          [
            ProjectController.allOption,
            ...widget.controller.shows.map((s) => s.showId),
          ],
          _selectedShowId,
          (v) => setState(() => _selectedShowId = v),
          labelFn: _showName,
        ),
        const Divider(height: 24),

        // ── Client Status / Internal Status ──
        _filterListTile(
          'Client Status',
          subtitle: _statusChips.isEmpty
              ? null
              : '${_statusChips.length} selected',
          activeCount: _statusChips.length,
          onTap: () => setState(() => _subPageKey = 'status'),
        ),
        _filterListTile(
          'Internal Status',
          subtitle: _internalStatusChips.isEmpty
              ? null
              : '${_internalStatusChips.length} selected',
          activeCount: _internalStatusChips.length,
          onTap: () => setState(() => _subPageKey = 'internalStatus'),
        ),

        // ── Personnel ──
        _filterListTile(
          'Personnel',
          subtitle: _personnelSummary,
          activeCount:
              _coordinatorChips.length +
              _artistNameChips.length +
              _approvedByChips.length,
          onTap: () => setState(() => _subPageKey = 'personnel'),
        ),

        // ── Classification ──
        _filterListTile(
          'Classification',
          subtitle: _classificationSummary,
          activeCount:
              _levelOfShotChips.length +
              _complexityChips.length +
              _priorityChips.length,
          onTap: () => setState(() => _subPageKey = 'classification'),
        ),

        // ── Cross-Department ──
        _filterListTile(
          'Cross-Department',
          subtitle: _crossDeptSummary,
          activeCount:
              _fromRotoChips.length +
              _fromPaintChips.length +
              _fromMmChips.length +
              _fromCompChips.length,
          onTap: () => setState(() => _subPageKey = 'crossDept'),
        ),

        // ── Search (freeform text / ETA / date / number columns) ──
        // Mirrors the Production module's Search sub-page so every column
        // that has no chip list (Allocation ETA, Client ETA, Due Date, …)
        // stays filterable.
        _filterListTile(
          'Search',
          subtitle: 'Shot ID, frames, ETA / dates & numbers',
          activeCount: _textFilterCount,
          hasText: _textFilterCount > 0,
          onTap: () => setState(() => _subPageKey = 'search'),
        ),
      ],
    );
  }

  /// Builds the inline sub-page body based on [_subPageKey].
  Widget _buildSubPageBody() {
    switch (_subPageKey) {
      case 'status':
        return _buildChipSubPageBody([
          _ChipFieldGroup(
            label: 'Client Status',
            allItems: _uniqueStatuses,
            selected: _statusChips,
            onChanged: (v) => setState(() => _statusChips = v),
          ),
        ]);
      case 'internalStatus':
        return _buildChipSubPageBody([
          _ChipFieldGroup(
            label: 'Internal Status',
            allItems: _uniqueInternalStatuses,
            selected: _internalStatusChips,
            onChanged: (v) => setState(() => _internalStatusChips = v),
          ),
        ]);
      case 'personnel':
        return _buildChipSubPageBody([
          _ChipFieldGroup(
            label: 'Coordinator',
            allItems: _uniqueCoordinators,
            selected: _coordinatorChips,
            onChanged: (v) => setState(() => _coordinatorChips = v),
          ),
          _ChipFieldGroup(
            label: 'Artist Name',
            allItems: _uniqueArtists,
            selected: _artistNameChips,
            onChanged: (v) => setState(() => _artistNameChips = v),
          ),
          _ChipFieldGroup(
            label: 'Approved By',
            allItems: _uniqueApprovers,
            selected: _approvedByChips,
            onChanged: (v) => setState(() => _approvedByChips = v),
          ),
        ]);
      case 'classification':
        return _buildChipSubPageBody([
          _ChipFieldGroup(
            label: 'Level of Shot',
            allItems: _uniqueLevels,
            selected: _levelOfShotChips,
            onChanged: (v) => setState(() => _levelOfShotChips = v),
          ),
          _ChipFieldGroup(
            label: 'Complexity',
            allItems: _uniqueComplexities,
            selected: _complexityChips,
            onChanged: (v) => setState(() => _complexityChips = v),
          ),
          _ChipFieldGroup(
            label: 'Priority',
            allItems: _uniquePriorities,
            selected: _priorityChips,
            onChanged: (v) => setState(() => _priorityChips = v),
          ),
        ]);
      case 'crossDept':
        return _buildChipSubPageBody([
          _ChipFieldGroup(
            label: 'From Roto',
            allItems: _uniqueFromRoto,
            selected: _fromRotoChips,
            onChanged: (v) => setState(() => _fromRotoChips = v),
          ),
          _ChipFieldGroup(
            label: 'From Paint',
            allItems: _uniqueFromPaint,
            selected: _fromPaintChips,
            onChanged: (v) => setState(() => _fromPaintChips = v),
          ),
          _ChipFieldGroup(
            label: 'From MM',
            allItems: _uniqueFromMm,
            selected: _fromMmChips,
            onChanged: (v) => setState(() => _fromMmChips = v),
          ),
          _ChipFieldGroup(
            label: 'From Comp',
            allItems: _uniqueFromComp,
            selected: _fromCompChips,
            onChanged: (v) => setState(() => _fromCompChips = v),
          ),
        ]);

      // Freeform Search — same single-page pattern as the Production filter
      // dialog's Search page: every text / ETA / date / number column is a
      // case-insensitive substring filter.
      case 'search':
        return _buildSearchBody();

      default:
        return const SizedBox.shrink();
    }
  }

  /// Freeform fields shown on the Search sub-page, in grid-column order.
  static const List<(String, String)> _searchFields = [
    ('shotId', 'Shot ID'),
    ('startFrame', 'Start Frame'),
    ('endFrame', 'End Frame'),
    ('totalFrames', 'Total Frames'),
    ('allocationDate', 'Allocation Date'),
    ('allocationEta', 'Allocation ETA'),
    ('startingDate', 'Starting Date'),
    ('completeDate', 'Complete Date'),
    ('clientEta', 'Client ETA'),
    ('dueDate', 'Due Date'),
    ('dailyWip', 'Daily WIP %'),
    ('mandays', 'Mandays'),
    ('consumedMandays', 'Consumed Mandays'),
    ('savedMandays', 'Saved Mandays'),
    ('approvedVersion', 'Approved Version'),
    ('comments', 'Comments'),
    ('uploadedOn', 'Uploaded on'),
  ];

  Widget _buildSearchBody() {
    return SingleChildScrollView(
      padding: EdgeInsets.symmetric(
        horizontal: SizeConfig.scaleWidth(context, 4),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Type part of any value — rows match as a case-insensitive '
            'substring.',
            style: TextStyle(
              fontSize: SizeConfig.fontSize(context, 12),
              color: Colors.white54,
            ),
          ),
          SizedBox(height: SizeConfig.scaleHeight(context, 12)),
          for (final (key, label) in _searchFields) ...[
            TextField(
              controller: _controllers[key],
              style: TextStyle(fontSize: SizeConfig.fontSize(context, 13)),
              decoration: InputDecoration(
                labelText: label,
                isDense: true,
                border: const OutlineInputBorder(),
              ),
            ),
            SizedBox(height: SizeConfig.scaleHeight(context, 10)),
          ],
        ],
      ),
    );
  }

  // ── Searchable chip-grid sub-page body ──
  final _subSearchCtrl = TextEditingController();
  String _subQuery = '';

  List<String> _filteredItems(List<String> items) {
    if (_subQuery.isEmpty) return items;
    final q = _subQuery.toLowerCase();
    return items.where((i) => i.toLowerCase().contains(q)).toList();
  }

  Widget _buildChipSubPageBody(List<_ChipFieldGroup> groups) {
    return SingleChildScrollView(
      padding: EdgeInsets.symmetric(
        horizontal: SizeConfig.scaleWidth(context, 4),
        vertical: SizeConfig.scaleWidth(context, 4),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Search bar
          Padding(
            padding: EdgeInsets.fromLTRB(
              0,
              0,
              0,
              SizeConfig.scaleHeight(context, 4),
            ),
            child: TextField(
              controller: _subSearchCtrl,
              decoration: InputDecoration(
                hintText: 'Search…',
                prefixIcon: Icon(
                  Icons.search,
                  size: SizeConfig.iconSize(context, 20),
                ),
                suffixIcon: _subQuery.isNotEmpty
                    ? IconButton(
                        icon: Icon(
                          Icons.clear,
                          size: SizeConfig.iconSize(context, 18),
                        ),
                        onPressed: () {
                          _subSearchCtrl.clear();
                          setState(() => _subQuery = '');
                        },
                      )
                    : null,
                isDense: true,
                contentPadding: EdgeInsets.symmetric(
                  horizontal: SizeConfig.scaleWidth(context, 10),
                  vertical: SizeConfig.scaleWidth(context, 10),
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(
                    SizeConfig.scaleWidth(context, 2),
                  ),
                ),
                filled: true,
                fillColor: Colors.white.withValues(alpha: 0.05),
              ),
              style: TextStyle(fontSize: SizeConfig.fontSize(context, 13)),
              onChanged: (v) => setState(() => _subQuery = v.trim()),
            ),
          ),
          Text(
            _subPageSubtitle,
            style: TextStyle(
              fontSize: SizeConfig.fontSize(context, 11),
              color: Colors.white54,
            ),
          ),
          const Divider(),
          for (final group in groups) ...[
            _buildGroupHeader(group),
            SizedBox(height: SizeConfig.scaleHeight(context, 4)),
            _buildChipGridInline(
              _filteredItems(group.allItems),
              group.selected,
              group.onChanged,
            ),
            SizedBox(height: SizeConfig.scaleHeight(context, 14)),
          ],
        ],
      ),
    );
  }

  Widget _buildGroupHeader(_ChipFieldGroup group) {
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: SizeConfig.scaleWidth(context, 4),
      ),
      child: Text(
        '${group.label}  (${group.selected.length} selected)',
        style: TextStyle(
          fontSize: SizeConfig.fontSize(context, 12),
          fontWeight: FontWeight.w600,
          color: group.selected.isNotEmpty
              ? AppColors.brandGreen
              : Colors.white70,
        ),
      ),
    );
  }

  Widget _buildChipGridInline(
    List<String> items,
    Set<String> selected,
    ValueChanged<Set<String>> onChanged,
  ) {
    if (items.isEmpty) {
      return Padding(
        padding: EdgeInsets.symmetric(
          horizontal: SizeConfig.scaleWidth(context, 4),
          vertical: SizeConfig.scaleHeight(context, 8),
        ),
        child: Text(
          'No matching values',
          style: TextStyle(
            fontSize: SizeConfig.fontSize(context, 11),
            color: Colors.white38,
          ),
        ),
      );
    }
    return Wrap(
      spacing: SizeConfig.scaleWidth(context, 4),
      runSpacing: SizeConfig.scaleWidth(context, 4),
      children: items.map((item) {
        final isSelected = selected.contains(item);
        return FilterChip(
          label: Text(
            item,
            style: TextStyle(
              fontSize: SizeConfig.fontSize(context, 11),
              color: isSelected ? Colors.white : null,
            ),
          ),
          selected: isSelected,
          onSelected: (checked) {
            final updated = Set<String>.from(selected);
            if (checked) {
              updated.add(item);
            } else {
              updated.remove(item);
            }
            onChanged(updated);
            setState(() {}); // refresh header counts
          },
          selectedColor: AppColors.brandGreen,
          checkmarkColor: Colors.white,
          side: BorderSide(
            color: isSelected
                ? AppColors.brandGreen
                : Colors.white.withValues(alpha: 0.2),
          ),
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          visualDensity: VisualDensity.compact,
        );
      }).toList(),
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Summary getters for ListTile subtitles
  // ─────────────────────────────────────────────────────────────────────────

  String? get _personnelSummary {
    final parts = <String>[];
    if (_coordinatorChips.isNotEmpty) {
      parts.add('Coordinator (${_coordinatorChips.length})');
    }
    if (_artistNameChips.isNotEmpty) {
      parts.add('Artist (${_artistNameChips.length})');
    }
    if (_approvedByChips.isNotEmpty) {
      parts.add('Approver (${_approvedByChips.length})');
    }
    return parts.isEmpty ? null : parts.join(', ');
  }

  String? get _classificationSummary {
    final parts = <String>[];
    if (_levelOfShotChips.isNotEmpty) {
      parts.add('Level (${_levelOfShotChips.length})');
    }
    if (_complexityChips.isNotEmpty) {
      parts.add('Complexity (${_complexityChips.length})');
    }
    if (_priorityChips.isNotEmpty) {
      parts.add('Priority (${_priorityChips.length})');
    }
    return parts.isEmpty ? null : parts.join(', ');
  }

  String? get _crossDeptSummary {
    final parts = <String>[];
    if (_fromRotoChips.isNotEmpty) parts.add('Roto (${_fromRotoChips.length})');
    if (_fromPaintChips.isNotEmpty) {
      parts.add('Paint (${_fromPaintChips.length})');
    }
    if (_fromMmChips.isNotEmpty) parts.add('MM (${_fromMmChips.length})');
    if (_fromCompChips.isNotEmpty) {
      parts.add('Comp (${_fromCompChips.length})');
    }
    return parts.isEmpty ? null : parts.join(', ');
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Widget helpers
  // ─────────────────────────────────────────────────────────────────────────

  Widget _filterListTile(
    String title, {
    String? subtitle,
    int activeCount = 0,
    bool hasText = false,
    VoidCallback? onTap,
  }) {
    final hasActive = activeCount > 0 || hasText;
    return ListTile(
      contentPadding: EdgeInsets.symmetric(
        horizontal: SizeConfig.scaleWidth(context, 4),
      ),
      visualDensity: VisualDensity.compact,
      title: Text(
        title,
        style: TextStyle(
          fontWeight: FontWeight.w600,
          fontSize: SizeConfig.fontSize(context, 14),
          color: hasActive ? AppColors.brandGreen : null,
        ),
      ),
      subtitle: subtitle != null
          ? Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: SizeConfig.fontSize(context, 12),
                color: hasActive ? AppColors.brandGreen : Colors.white54,
              ),
            )
          : null,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (activeCount > 0)
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: SizeConfig.scaleWidth(context, 8),
                vertical: SizeConfig.scaleHeight(context, 2),
              ),
              decoration: BoxDecoration(
                color: AppColors.brandGreen,
                borderRadius: BorderRadius.circular(
                  SizeConfig.scaleWidth(context, 10),
                ),
              ),
              child: Text(
                '$activeCount',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: SizeConfig.fontSize(context, 11),
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          SizedBox(width: SizeConfig.scaleWidth(context, 4)),
          Icon(Icons.chevron_right, size: SizeConfig.iconSize(context, 20)),
        ],
      ),
      onTap: onTap,
    );
  }

  Widget _labeledChipRow(
    String label,
    List<String> items,
    String? selected,
    ValueChanged<String> onSelect, {
    String Function(String)? labelFn,
  }) {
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
              final display = labelFn != null ? labelFn(item) : item;
              return Padding(
                padding: const EdgeInsets.all(3),
                child: FilterChip(
                  label: Text(
                    display,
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

/// Resolved show/department that imported rows will be saved under.
class _ImportTargetResult {
  final String showId;
  final String department;

  const _ImportTargetResult({required this.showId, required this.department});
}

/// Asks the user which show (and optionally department) imported rows should
/// be written to when the toolbar filter is left on "All".
class _ImportTargetDialog extends StatefulWidget {
  final ProjectController controller;

  const _ImportTargetDialog({required this.controller});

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
    final curShow = widget.controller.selectedShowId;
    final hasSpecificShow =
        curShow != null &&
        curShow != ProjectController.allOption &&
        shows.any((s) => s.showId == curShow);
    _showId = hasSpecificShow
        ? curShow
        : (shows.isEmpty ? null : shows.first.showId);
    final curDept = widget.controller.selectedDepartment;
    _department = (curDept != null && curDept != ProjectController.allOption)
        ? curDept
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
      title: const Text('Import Target'),
      content: SizedBox(
        width: SizeConfig.scaleWidth(context, 400),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'The toolbar filter is on "All" — pick the show the imported '
              'rows should be saved to:',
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
