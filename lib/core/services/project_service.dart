import '../constants/api_constants.dart';
import 'api_controller.dart';

/// Projects API calls — departments, clients, shows and shot CRUD.
class ProjectService {
  final ApiController _api = ApiController.instance;

  Future<Map<String, dynamic>> getDepartments() =>
      _api.get(ApiConstants.projectDepartments);

  Future<Map<String, dynamic>> getClients() =>
      _api.get(ApiConstants.projectClients);

  Future<Map<String, dynamic>> createClient(String clientName) =>
      _api.post(ApiConstants.projectClients, {'clientName': clientName});

  Future<Map<String, dynamic>> getShows(String clientId) =>
      _api.get(ApiConstants.projectShowsForClient(clientId));

  Future<Map<String, dynamic>> createShow(String clientId, String showName) =>
      _api.post(ApiConstants.projectShowsForClient(clientId), {
        'showName': showName,
      });

  /// With [scope] the live Production shots are returned, one row per artist
  /// assignment (the Projects grid): `'active'` = Client Status WIP or
  /// awaiting approval, `'all'` = every shot. Other modules leave it out and
  /// get the Tasks shots.
  Future<Map<String, dynamic>> getShots({
    String? department,
    String? clientId,
    String? showId,
    String? status,
    String? scope,
    int? limit,
    int? offset,
  }) {
    final params = <String, String>{};
    if (department != null) params['department'] = department;
    if (clientId != null) params['clientId'] = clientId;
    if (showId != null) params['showId'] = showId;
    if (status != null) params['status'] = status;
    if (scope != null) params['scope'] = scope;
    if (limit != null) params['limit'] = limit.toString();
    if (offset != null) params['offset'] = offset.toString();
    return _api.get(ApiConstants.projectShots, queryParams: params);
  }

  /// Saves cells of the Projects grid. [rows] hold `pmRowId`,
  /// `assignmentId` (null while the shot has none) and `updates`.
  Future<Map<String, dynamic>> saveAssignments(
    List<Map<String, dynamic>> rows, {
    String? source,
    String? batchId,
  }) => _api.patch(
    ApiConstants.projectAssignments,
    body: {'rows': rows, 'source': ?source, 'batchId': ?batchId},
  );

  /// Adds a row for another artist below [target]
  /// (`pmRowId` + `assignmentId`).
  Future<Map<String, dynamic>> duplicateAssignment(
    Map<String, dynamic> target,
  ) => _api.post(ApiConstants.projectAssignmentsDuplicate, target);

  Future<Map<String, dynamic>> deleteAssignments(
    List<Map<String, dynamic>> items,
  ) => _api.post(ApiConstants.projectAssignmentsDelete, {'items': items});

  Future<Map<String, dynamic>> clearAssignments(
    List<Map<String, dynamic>> items,
  ) => _api.post(ApiConstants.projectAssignmentsClear, {'items': items});

  Future<Map<String, dynamic>> createShot(Map<String, dynamic> body) =>
      _api.post(ApiConstants.projectShots, body);

  Future<Map<String, dynamic>> bulkUpsertShots(
    List<Map<String, dynamic>> rows,
  ) => _api.post(ApiConstants.projectShotsBulkUpsert, {'rows': rows});

  Future<Map<String, dynamic>> updateShot(
    String shotId,
    Map<String, dynamic> body,
  ) => _api.put(ApiConstants.projectShot(shotId), body);

  Future<Map<String, dynamic>> updateStatus(String shotId, String status) =>
      _api.patch(
        ApiConstants.projectShotStatus(shotId),
        body: {'status': status},
      );

  Future<Map<String, dynamic>> deleteShot(String shotId) =>
      _api.delete(ApiConstants.projectShot(shotId));

  Future<Map<String, dynamic>> bulkDeleteShots(List<String> shotIds) =>
      _api.post(ApiConstants.projectShotsBulkDelete, {'shotIds': shotIds});
}
