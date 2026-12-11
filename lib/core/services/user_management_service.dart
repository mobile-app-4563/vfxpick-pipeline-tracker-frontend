import '../constants/api_constants.dart';
import 'api_controller.dart';

/// User Management API (/api/users) plus role / department creation.
///
/// Every call throws [ApiException] on failure (e.g. 403 when the
/// Access Provider does not grant the User Management menu).
class UserManagementService {
  final ApiController _api = ApiController.instance;

  Future<Map<String, dynamic>> getUsers({
    String? query,
    int? roleId,
    int? departmentId,
    String? status,
  }) {
    return _api.get(
      ApiConstants.users,
      queryParams: {
        if (query != null && query.trim().isNotEmpty) 'q': query.trim(),
        if (roleId != null) 'roleId': '$roleId',
        if (departmentId != null) 'departmentId': '$departmentId',
        if (status != null && status.isNotEmpty) 'status': status,
      },
    );
  }

  Future<Map<String, dynamic>> getLookups() =>
      _api.get(ApiConstants.usersLookups);

  Future<Map<String, dynamic>> createUser(Map<String, dynamic> body) =>
      _api.post(ApiConstants.users, body);

  Future<Map<String, dynamic>> updateUser(
    String userId,
    Map<String, dynamic> body,
  ) => _api.put(ApiConstants.user(userId), body);

  Future<Map<String, dynamic>> setStatus(String userId, String status) =>
      _api.patch(ApiConstants.userStatus(userId), body: {'status': status});

  Future<Map<String, dynamic>> addRole(String name) =>
      _api.post(ApiConstants.authAddRole, {'role': name});

  Future<Map<String, dynamic>> addDepartment(
    String name, {
    required bool isPipeline,
  }) => _api.post(ApiConstants.authAddDepartment, {
    'department': name,
    'isPipeline': isPipeline,
  });
}
