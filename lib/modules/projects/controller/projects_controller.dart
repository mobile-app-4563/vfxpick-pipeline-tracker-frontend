import 'package:flutter/material.dart';

import '../../../core/models/domain_models.dart';
import '../../../core/services/api_controller.dart';
import '../../../core/services/project_service.dart';
import '../../../shared/widgets/sheet_grid/sheet_values.dart';

/// Which Production shots the Projects grid lists.
enum ProjectScope {
  /// Client Status WIP or awaiting approval.
  active('active', 'WIP / Awaiting Approval'),
  all('all', 'All shots');

  const ProjectScope(this.apiValue, this.label);
  final String apiValue;
  final String label;

  static ProjectScope fromApi(Object? value) =>
      values.where((s) => s.apiValue == value).firstOrNull ?? active;
}

/// One edited cell of the Projects grid.
typedef ProjectCellEdit = ({String rowId, String field, Object? value});

/// Rows of the Projects grid: live Production shots, one row per artist
/// assignment (see `projects/assignments.py` in the backend). Also holds the
/// client / show lookups and the create / import calls for the Tasks module's
/// shots.
class ProjectController extends ChangeNotifier {
  final ProjectService _service = ProjectService();

  /// "All" value of the filter dropdowns.
  static const String allOption = 'All';

  // ─── Rows ────────────────────────────────────────────────────────────────
  List<Map<String, dynamic>> _rows = [];
  ProjectScope _scope = ProjectScope.active;
  bool _isLoading = true;
  String? _error;
  int _loadGeneration = 0;
  int _rowsRevision = 0;

  /// Rows in package order; a shot's artist rows follow each other.
  List<Map<String, dynamic>> get rows => _rows;
  ProjectScope get scope => _scope;
  bool get isLoading => _isLoading;
  String? get error => _error;

  /// Bumped whenever [rows] change, also in place.
  int get rowsRevision => _rowsRevision;

  // Cells being saved ("rowId|field" -> value). Server rows that arrive in
  // the meantime must not put the old value back on screen.
  final Map<String, Object?> _saving = {};
  int _writeCount = 0;

  static String cellKey(String rowId, String field) => '$rowId|$field';

  Map<String, dynamic>? rowById(String rowId) =>
      _rows.where((r) => r['rowId'] == rowId).firstOrNull;

  Future<void> setScope(ProjectScope scope) async {
    if (scope == _scope) return;
    _scope = scope;
    await loadRows();
  }

  /// Fetches the grid. [silent] refreshes in the background: the rows on
  /// screen stay until the new ones are in, and a failure keeps them.
  Future<void> loadRows({bool silent = false}) async {
    final generation = ++_loadGeneration;
    if (!silent) {
      _isLoading = true;
      _error = null;
      notifyListeners();
    }
    try {
      List<Map<String, dynamic>> rows;
      int writes;
      var attempts = 0;
      do {
        // A save that overlapped the request may be missing from its answer.
        writes = _writeCount;
        final resp = await _service.getShots(scope: _scope.apiValue);
        if (generation != _loadGeneration) return;
        rows = _maps(resp['shots']);
      } while (writes != _writeCount && ++attempts < 3);
      _rows = [for (final row in rows) _withSavingCells(row)];
      _rowsRevision++;
      _error = null;
    } catch (e) {
      if (generation != _loadGeneration) return;
      if (!silent) {
        _error = e is ApiException ? e.message : '$e';
        _rows = [];
        _rowsRevision++;
      }
    }
    _isLoading = false;
    notifyListeners();
  }

  /// Saves [edits] in one request. Returns the refused cells as
  /// {[cellKey]: reason}; the others are saved.
  Future<Map<String, String>> saveCells(
    List<ProjectCellEdit> edits, {
    String? source,
    String? batchId,
  }) async {
    final refused = <String, String>{};
    final updates = <String, Map<String, dynamic>>{};
    for (final e in edits) {
      if (rowById(e.rowId) == null) {
        refused[cellKey(e.rowId, e.field)] = 'This row is no longer listed';
        continue;
      }
      (updates[e.rowId] ??= {})[e.field] = _apiValue(e.value);
      _saving[cellKey(e.rowId, e.field)] = e.value;
    }
    if (updates.isEmpty) return refused;
    _writeCount++;
    final body = [
      for (final e in updates.entries) {..._target(e.key), 'updates': e.value},
    ];
    Map<String, dynamic>? resp;
    String? failure;
    try {
      resp = await _service.saveAssignments(
        body,
        source: source,
        batchId: batchId,
      );
    } on ApiException catch (e) {
      failure = e.message;
    } catch (e) {
      failure = '$e';
    }
    _writeCount++;
    for (final e in edits) {
      final key = cellKey(e.rowId, e.field);
      // Edited again while this request ran: that newer save still counts.
      if (_saving[key] == e.value) _saving.remove(key);
      if (failure != null) refused.putIfAbsent(key, () => failure!);
    }
    for (final e in _maps(resp?['cellErrors'])) {
      refused[cellKey('${e['rowId']}', '${e['field']}')] =
          (e['error'] ?? 'Refused by the server').toString();
    }
    if (resp != null) _replaceShots(_maps(resp['rows']));
    return refused;
  }

  /// Adds a row for another artist below [rowId]. Returns the new row's id,
  /// or the reason it was refused.
  Future<({String? rowId, String? error})> duplicateRow(String rowId) async {
    try {
      final resp = await _write(
        () => _service.duplicateAssignment(_target(rowId)),
      );
      return (rowId: resp['assignmentId']?.toString(), error: null);
    } on ApiException catch (e) {
      return (rowId: null, error: e.message);
    } catch (e) {
      return (rowId: null, error: '$e');
    }
  }

  /// Removes artist rows. A shot's only row is skipped by the server.
  Future<({int done, List<String> errors})> deleteRows(List<String> ids) =>
      _bulk(ids, _service.deleteAssignments, 'deleted');

  /// Blanks the Projects fields of rows and keeps the rows.
  Future<({int done, List<String> errors})> clearRows(List<String> ids) =>
      _bulk(ids, _service.clearAssignments, 'cleared');

  Future<({int done, List<String> errors})> _bulk(
    List<String> ids,
    Future<Map<String, dynamic>> Function(List<Map<String, dynamic>>) send,
    String countKey,
  ) async {
    final items = [
      for (final id in ids)
        if (rowById(id) != null) _target(id),
    ];
    if (items.isEmpty) return (done: 0, errors: const <String>[]);
    try {
      final resp = await _write(() => send(items));
      return (
        done: (resp[countKey] as num?)?.toInt() ?? 0,
        errors: [for (final e in _maps(resp['errors'])) '${e['error']}'],
      );
    } on ApiException catch (e) {
      return (done: 0, errors: [e.message]);
    } catch (e) {
      return (done: 0, errors: ['$e']);
    }
  }

  /// Runs a write and shows the rows it returns.
  Future<Map<String, dynamic>> _write(
    Future<Map<String, dynamic>> Function() send,
  ) async {
    _writeCount++;
    try {
      final resp = await send();
      _replaceShots(_maps(resp['rows']));
      return resp;
    } finally {
      _writeCount++;
    }
  }

  /// A row another user saved (live presence socket).
  void applyRemoteRow(Map<String, dynamic> row) {
    final index = _rows.indexWhere((r) => r['rowId'] == row['rowId']);
    if (index < 0) return;
    _rows[index] = _withSavingCells(row);
    _rowsRevision++;
    notifyListeners();
  }

  /// Puts the server's current rows of some shots in place of the old ones
  /// (an added or removed artist changes how many there are).
  void _replaceShots(List<Map<String, dynamic>> fresh) {
    if (fresh.isEmpty) return;
    final byShot = <Object?, List<Map<String, dynamic>>>{};
    for (final row in fresh) {
      byShot.putIfAbsent(row['pmRowId'], () => []).add(_withSavingCells(row));
    }
    final next = <Map<String, dynamic>>[];
    for (final row in _rows) {
      final shot = row['pmRowId'];
      if (!byShot.containsKey(shot)) {
        next.add(row);
        continue;
      }
      // The first old row makes room for all new ones; the rest go.
      next.addAll(byShot[shot]!);
      byShot[shot] = const [];
    }
    _rows = next;
    _rowsRevision++;
    notifyListeners();
  }

  Map<String, dynamic> _withSavingCells(Map<String, dynamic> row) {
    final prefix = '${row['rowId']}|';
    for (final e in _saving.entries) {
      if (e.key.startsWith(prefix)) {
        row[e.key.substring(prefix.length)] = e.value;
      }
    }
    return row;
  }

  Map<String, dynamic> _target(String rowId) {
    final row = rowById(rowId)!;
    return {'pmRowId': row['pmRowId'], 'assignmentId': row['assignmentId']};
  }

  static String _apiValue(Object? value) => value == null
      ? ''
      : value is num
      ? SheetValues.formatNumber(value)
      : value.toString();

  static List<Map<String, dynamic>> _maps(Object? raw) => [
    for (final e in (raw as List?) ?? const [])
      if (e is Map) Map<String, dynamic>.from(e),
  ];

  // ─── Clients, shows and the Tasks module's shots ─────────────────────────
  List<String> _departments = [];
  List<ClientModel> _clients = [];
  List<ShowModel> _shows = [];
  Future<void>? _lookups;

  List<String> get departments => _departments;
  List<ClientModel> get clients => _clients;
  List<ShowModel> get shows => _shows;

  /// Loads departments, clients and shows once. Only links from other pages
  /// and the create / import dialogs need them, so the grid never waits.
  Future<void> ensureLookups() => _lookups ??= _loadLookups();

  Future<void> _loadLookups() async {
    try {
      final resp = await Future.wait([
        _service.getDepartments(),
        _service.getClients(),
      ]);
      _departments = ((resp[0]['departments'] as List?) ?? const [])
          .map((e) => '$e')
          .toList();
      _clients = _maps(resp[1]['clients']).map(ClientModel.fromJson).toList();
      await _loadShows();
    } catch (e) {
      _lookups = null; // the next caller tries again
      debugPrint('ProjectController lookups error: $e');
    }
    notifyListeners();
  }

  Future<void> _loadShows() async {
    final perClient = await Future.wait([
      for (final client in _clients)
        _service
            .getShows(client.clientId)
            .then(
              (resp) => _maps(resp['shows']).map(ShowModel.fromJson).toList(),
            )
            // Skip a client that fails; the others stay usable.
            .catchError((Object _) => <ShowModel>[]),
    ]);
    _shows = [for (final shows in perClient) ...shows];
  }

  Future<String?> createClient(String clientName) => _attempt(() async {
    await _service.createClient(clientName);
    _lookups = null;
    await ensureLookups();
  });

  Future<String?> createShow(String clientId, String showName) =>
      _attempt(() async {
        await _service.createShow(clientId, showName);
        _lookups = null;
        await ensureLookups();
      });

  /// Creates a shot for the Tasks module.
  Future<String?> createShot(Map<String, dynamic> body) =>
      _attempt(() => _service.createShot(body));

  /// Imports shots for the Tasks module. Returns null and sets
  /// [importError] when the batch failed.
  Future<Map<String, dynamic>?> bulkUpsertShots(
    List<Map<String, dynamic>> rows,
  ) async {
    Map<String, dynamic>? resp;
    importError = await _attempt(() async {
      resp = await _service.bulkUpsertShots(rows);
    });
    return resp;
  }

  String? importError;

  /// Runs [action]; returns null, or the error message.
  static Future<String?> _attempt(Future<void> Function() action) async {
    try {
      await action();
      return null;
    } on ApiException catch (e) {
      return e.message;
    } catch (e) {
      return '$e';
    }
  }
}
