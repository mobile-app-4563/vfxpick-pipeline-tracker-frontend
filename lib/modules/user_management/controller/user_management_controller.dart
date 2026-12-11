import 'package:flutter/foundation.dart';

import '../../../core/constants/api_constants.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/services/api_controller.dart';
import '../../../core/services/user_management_service.dart';
import '../../users/model/user_model.dart';
import '../model/user_lookups.dart';

class UserImportReport {
  final int created;
  final int updated;
  final List<String> errors;

  const UserImportReport({
    required this.created,
    required this.updated,
    required this.errors,
  });
}

/// State for the User Management screen: the user list, its filters and the
/// role / department lookups. Write methods return null on success or an
/// error message to show.
class UserManagementController extends ChangeNotifier {
  final UserManagementService _service = UserManagementService();

  List<UserModel> _users = [];
  UserLookups _lookups = const UserLookups();
  bool _isLoading = false;
  String? _error;

  // Filters (applied by the backend).
  String _query = '';
  int? _roleFilter;
  int? _departmentFilter;
  String? _statusFilter;

  // Drops responses for filter sets the user has already moved past.
  int _requestId = 0;

  List<UserModel> get users => _users;
  UserLookups get lookups => _lookups;
  bool get isLoading => _isLoading;
  String? get error => _error;
  String get query => _query;
  int? get roleFilter => _roleFilter;
  int? get departmentFilter => _departmentFilter;
  String? get statusFilter => _statusFilter;
  bool get hasFilters =>
      _query.isNotEmpty ||
      _roleFilter != null ||
      _departmentFilter != null ||
      _statusFilter != null;

  /// Loads lookups and the user list (first open / refresh).
  Future<void> load() async {
    _isLoading = true;
    _error = null;
    notifyListeners();
    try {
      final response = await _service.getLookups();
      _lookups = UserLookups.fromJson(response);
    } on ApiException catch (e) {
      _error = e.message;
      _isLoading = false;
      notifyListeners();
      return;
    } catch (e) {
      _error = e.toString();
      _isLoading = false;
      notifyListeners();
      return;
    }
    await fetchUsers();
  }

  Future<void> fetchUsers() async {
    final requestId = ++_requestId;
    _isLoading = true;
    _error = null;
    notifyListeners();
    try {
      final response = await _service.getUsers(
        query: _query,
        roleId: _roleFilter,
        departmentId: _departmentFilter,
        status: _statusFilter,
      );
      if (requestId != _requestId) return;
      _users = ((response['users'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => UserModel.fromJson(Map<String, dynamic>.from(e)))
          .toList(growable: false);
    } on ApiException catch (e) {
      if (requestId != _requestId) return;
      _error = e.message;
    } catch (e) {
      if (requestId != _requestId) return;
      _error = e.toString();
    } finally {
      if (requestId == _requestId) {
        _isLoading = false;
        notifyListeners();
      }
    }
  }

  void setFilters({
    String? query,
    int? roleId,
    int? departmentId,
    String? status,
    bool clearRole = false,
    bool clearDepartment = false,
    bool clearStatus = false,
  }) {
    if (query != null) _query = query.trim();
    if (clearRole) {
      _roleFilter = null;
    } else if (roleId != null) {
      _roleFilter = roleId;
    }
    if (clearDepartment) {
      _departmentFilter = null;
    } else if (departmentId != null) {
      _departmentFilter = departmentId;
    }
    if (clearStatus) {
      _statusFilter = null;
    } else if (status != null) {
      _statusFilter = status;
    }
    fetchUsers();
  }

  void clearFilters() {
    _query = '';
    _roleFilter = null;
    _departmentFilter = null;
    _statusFilter = null;
    fetchUsers();
  }

  Future<String?> createUser(Map<String, dynamic> body) =>
      _write(() => _service.createUser(body));

  Future<String?> updateUser(String userId, Map<String, dynamic> body) =>
      _write(() => _service.updateUser(userId, body));

  Future<String?> setStatus(String userId, String status) =>
      _write(() => _service.setStatus(userId, status));

  /// Imports users one at a time through the supported user endpoints.
  /// Existing accounts are matched by email and updated; new accounts require
  /// role, department and a password supplied in the import.
  Future<UserImportReport> importUsers(
    List<Map<String, dynamic>> rows, {
    required String? currentUserId,
  }) async {
    final existingByEmail = <String, UserModel>{};
    try {
      final response = await _service.getUsers();
      for (final userJson
          in (response['users'] as List? ?? const []).whereType<Map>()) {
        final user = UserModel.fromJson(Map<String, dynamic>.from(userJson));
        final email = user.email.trim().toLowerCase();
        if (email.isNotEmpty) existingByEmail[email] = user;
      }
    } on ApiException catch (e) {
      return UserImportReport(
        created: 0,
        updated: 0,
        errors: ['Unable to check existing users: ${e.message}'],
      );
    } catch (e) {
      return UserImportReport(
        created: 0,
        updated: 0,
        errors: ['Unable to check existing users: $e'],
      );
    }

    var created = 0;
    var updated = 0;
    final errors = <String>[];
    final seenEmails = <String>{};
    const importableFields = {
      'name',
      'email',
      'phone',
      'employeeId',
      'roleId',
      'departmentId',
      'level',
      'status',
      'password',
    };

    for (var index = 0; index < rows.length; index++) {
      final row = rows[index];
      final excelRow = row['sourceRow'] as int? ?? index + 1;
      final body = <String, dynamic>{
        for (final field in importableFields)
          if (row.containsKey(field)) field: row[field],
      };
      final name = body['name']?.toString().trim() ?? '';
      final email = body['email']?.toString().trim() ?? '';
      final normalizedEmail = email.toLowerCase();
      if (name.isEmpty || email.isEmpty) {
        errors.add('Row $excelRow: Name and Email are required.');
        continue;
      }
      if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
        errors.add('Row $excelRow: "$email" is not a valid email address.');
        continue;
      }
      if (!seenEmails.add(normalizedEmail)) {
        errors.add('Row $excelRow: duplicate email "$email" in the file.');
        continue;
      }

      final existing = existingByEmail[normalizedEmail];
      final roleId = (body['roleId'] as num?)?.toInt();
      final effectiveRoleName = roleId != null
          ? _lookups.roleById(roleId)?.name
          : existing?.role;
      if (body.containsKey('level') &&
          effectiveRoleName != null &&
          effectiveRoleName != AppConstants.roleArtist) {
        body['level'] = null;
      }
      if (roleId != null &&
          _lookups.roleById(roleId)?.name == AppConstants.roleAdmin &&
          !_lookups.canAssignAdmin) {
        errors.add('Row $excelRow: only an Admin can assign the Admin role.');
        continue;
      }
      if (existing != null &&
          existing.role == AppConstants.roleAdmin &&
          !_lookups.canAssignAdmin) {
        errors.add('Row $excelRow: only an Admin can edit an Admin account.');
        continue;
      }
      if (existing != null &&
          existing.userId == currentUserId &&
          ((body.containsKey('roleId') && body['roleId'] != existing.roleId) ||
              (body.containsKey('departmentId') &&
                  body['departmentId'] != existing.departmentId) ||
              (body.containsKey('status') &&
                  body['status'] != existing.status))) {
        errors.add(
          'Row $excelRow: you cannot change your own role, department or status.',
        );
        continue;
      }

      if (existing == null) {
        final password = body['password']?.toString() ?? '';
        if (roleId == null ||
            (body['departmentId'] as num?) == null ||
            password.isEmpty) {
          errors.add(
            'Row $excelRow: a new account needs Role, Department and Password.',
          );
          continue;
        }
        body.putIfAbsent('status', () => 'Active');
      }

      try {
        if (existing == null) {
          await _service.createUser(body);
          created++;
        } else {
          await _service.updateUser(existing.userId, body);
          updated++;
        }
      } on ApiException catch (e) {
        errors.add('Row $excelRow: ${e.message}');
      } catch (e) {
        errors.add('Row $excelRow: $e');
      }
    }

    await fetchUsers();
    if (_error != null) {
      errors.add(
        'Users were processed, but refreshing the list failed: $_error',
      );
    }
    return UserImportReport(created: created, updated: updated, errors: errors);
  }

  /// Creates a role and reloads lookups. The new role also becomes a column
  /// in the Access Provider matrix (callers refresh AccessProvider).
  Future<String?> addRole(String name) => _write(() async {
    final response = await _service.addRole(name);
    await _refreshLookups();
    return response;
  }, refreshUsers: false);

  Future<String?> addDepartment(String name, {required bool isPipeline}) =>
      _write(() async {
        final response = await _service.addDepartment(
          name,
          isPipeline: isPipeline,
        );
        await _refreshLookups();
        return response;
      }, refreshUsers: false);

  Future<void> _refreshLookups() async {
    _lookups = UserLookups.fromJson(await _service.getLookups());
    // Keep the app-wide dropdown options (Teams, Projects, ...) in sync with
    // the roles / departments tables.
    try {
      AppConstants.applyDynamicOptions(
        await ApiController.instance.get(
          ApiConstants.authOptions,
          queryParams: {'refresh': '1'},
        ),
      );
    } catch (_) {
      // Non-fatal: the next options fetch picks the change up.
    }
    notifyListeners();
  }

  Future<String?> _write(
    Future<Map<String, dynamic>> Function() call, {
    bool refreshUsers = true,
  }) async {
    try {
      await call();
      if (refreshUsers) await fetchUsers();
      return null;
    } on ApiException catch (e) {
      return e.message;
    } catch (e) {
      return e.toString();
    }
  }
}
