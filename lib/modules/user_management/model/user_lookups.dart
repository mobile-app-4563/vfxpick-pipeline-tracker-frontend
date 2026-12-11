/// A row of the backend `roles` table.
class RoleOption {
  final int roleId;
  final String name;
  final bool isSystem;
  final int userCount;

  const RoleOption({
    required this.roleId,
    required this.name,
    this.isSystem = false,
    this.userCount = 0,
  });

  factory RoleOption.fromJson(Map<String, dynamic> json) => RoleOption(
    roleId: (json['roleId'] as num).toInt(),
    name: json['name']?.toString() ?? '',
    isSystem: json['isSystem'] == true,
    userCount: (json['userCount'] as num?)?.toInt() ?? 0,
  );
}

/// A row of the backend `departments` table.
class DepartmentOption {
  final int departmentId;
  final String name;
  final bool isPipeline;
  final int userCount;

  const DepartmentOption({
    required this.departmentId,
    required this.name,
    this.isPipeline = false,
    this.userCount = 0,
  });

  factory DepartmentOption.fromJson(Map<String, dynamic> json) =>
      DepartmentOption(
        departmentId: (json['departmentId'] as num).toInt(),
        name: json['name']?.toString() ?? '',
        isPipeline: json['isPipeline'] == true,
        userCount: (json['userCount'] as num?)?.toInt() ?? 0,
      );
}

/// Everything the user form needs, from `GET /users/lookups`.
class UserLookups {
  final List<RoleOption> roles;
  final List<DepartmentOption> departments;
  final List<String> levels;
  final List<String> statuses;

  /// Only an Admin may create Admin users or edit existing Admins.
  final bool canAssignAdmin;

  const UserLookups({
    this.roles = const [],
    this.departments = const [],
    this.levels = const [],
    this.statuses = const ['Active', 'Disabled'],
    this.canAssignAdmin = false,
  });

  factory UserLookups.fromJson(Map<String, dynamic> json) {
    List<T> list<T>(String key, T Function(Map<String, dynamic>) parse) =>
        ((json[key] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => parse(Map<String, dynamic>.from(e)))
            .toList(growable: false);
    List<String> strings(String key) => ((json[key] as List?) ?? const [])
        .map((e) => e.toString())
        .toList(growable: false);

    return UserLookups(
      roles: list('roles', RoleOption.fromJson),
      departments: list('departments', DepartmentOption.fromJson),
      levels: strings('levels'),
      statuses: strings('statuses'),
      canAssignAdmin: json['canAssignAdmin'] == true,
    );
  }

  RoleOption? roleById(int? id) {
    for (final role in roles) {
      if (role.roleId == id) return role;
    }
    return null;
  }

  DepartmentOption? departmentById(int? id) {
    for (final department in departments) {
      if (department.departmentId == id) return department;
    }
    return null;
  }
}
