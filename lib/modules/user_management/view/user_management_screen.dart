import 'dart:async';

import 'package:excel/excel.dart' hide Border;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/providers/access_provider.dart';
import '../../../core/utils/size_config.dart';
import '../../../shared/widgets/custom_dropdown.dart';
import '../../../shared/widgets/custom_text_field.dart';
import '../../../shared/widgets/dynamic_data_table.dart';
import '../../../shared/widgets/module_ui.dart';
import '../../auth/controller/auth_controller.dart';
import '../../users/model/user_model.dart';
import '../controller/user_management_controller.dart';
import '../model/user_lookups.dart';
import '../utils/user_import_parser.dart';

/// User Management: every user with their role and department, plus
/// Add / Edit / Enable-Disable and creation of roles and departments.
///
/// Reached through the `/user-management` menu, which the Access Provider
/// grants per role and department (the backend enforces the same rule).
class UserManagementScreen extends StatefulWidget {
  const UserManagementScreen({super.key});

  @override
  State<UserManagementScreen> createState() => _UserManagementScreenState();
}

class _UserManagementScreenState extends State<UserManagementScreen> {
  final TextEditingController _searchController = TextEditingController();
  Timer? _searchDebounce;
  bool _isImportingUsers = false;

  @override
  void initState() {
    super.initState();
    final controller = context.read<UserManagementController>();
    _searchController.text = controller.query;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) controller.load();
    });
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) {
        context.read<UserManagementController>().setFilters(query: value);
      }
    });
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  // ─── Actions ──────────────────────────────────────────────────────────────

  Future<void> _openUserForm({UserModel? user}) async {
    final controller = context.read<UserManagementController>();
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ChangeNotifierProvider.value(
        value: controller,
        child: _UserFormDialog(
          user: user,
          currentUserId: context.read<AuthController>().currentUser?.userId,
        ),
      ),
    );
    if (saved == true) {
      _showMessage(user == null ? 'User created.' : 'User updated.');
    }
  }

  Future<void> _toggleStatus(UserModel user) async {
    final disable = user.isActive;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(disable ? 'Disable user?' : 'Enable user?'),
        content: Text(
          disable
              ? '${user.name} will be signed out and can no longer log in.'
              : '${user.name} will be able to log in again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(disable ? 'Disable' : 'Enable'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final error = await context.read<UserManagementController>().setStatus(
      user.userId,
      disable ? 'Disabled' : 'Active',
    );
    _showMessage(error ?? '${user.name} ${disable ? 'disabled' : 'enabled'}.');
  }

  Future<void> _addRole() async {
    final result = await showDialog<_NewEntry>(
      context: context,
      builder: (_) => const _NewEntryDialog(
        title: 'Add Role',
        label: 'Role name',
        hint: 'e.g. Coordinator',
      ),
    );
    if (result == null || !mounted) return;
    final error = await context.read<UserManagementController>().addRole(
      result.name,
    );
    if (error == null && mounted) {
      // New roles appear as a column in the Access Provider matrix.
      unawaited(context.read<AccessProvider>().loadPermissions());
    }
    _showMessage(
      error ??
          'Role "${result.name}" added. Set its menus on the Access Provider '
              'screen.',
    );
  }

  Future<void> _addDepartment() async {
    final result = await showDialog<_NewEntry>(
      context: context,
      builder: (_) => const _NewEntryDialog(
        title: 'Add Department',
        label: 'Department name',
        hint: 'e.g. FX',
        pipelineOption: true,
      ),
    );
    if (result == null || !mounted) return;
    final error = await context.read<UserManagementController>().addDepartment(
      result.name,
      isPipeline: result.isPipeline,
    );
    if (error == null && mounted) {
      unawaited(context.read<AccessProvider>().loadPermissions());
    }
    _showMessage(error ?? 'Department "${result.name}" added.');
  }

  Future<void> _pickAndImportUsers() async {
    if (_isImportingUsers) return;
    setState(() => _isImportingUsers = true);
    try {
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['xlsx'],
        withData: true,
      );
      if (result == null || result.files.isEmpty || !mounted) return;
      final bytes = result.files.first.bytes;
      if (bytes == null || bytes.isEmpty) {
        throw const FormatException('The selected file contains no data.');
      }

      final workbook = Excel.decodeBytes(bytes);
      ParsedUserImport? parsed;
      FormatException? parseError;
      for (final sheet in workbook.sheets.values) {
        try {
          parsed = parseUserImportRows(
            sheet.rows
                .map(
                  (row) => row
                      .map((cell) => cell?.value?.toString() ?? '')
                      .toList(growable: false),
                )
                .toList(growable: false),
          );
          break;
        } on FormatException catch (error) {
          parseError = error;
        }
      }
      if (parsed == null) {
        throw parseError ??
            const FormatException('No worksheet was found in the file.');
      }

      final confirmed = await _confirmUserImport(parsed);
      if (confirmed != true || !mounted) return;

      final controller = context.read<UserManagementController>();
      final lookups = controller.lookups;
      final importRows = <Map<String, dynamic>>[];
      final mappingErrors = <String>[];
      for (var index = 0; index < parsed.rows.length; index++) {
        final values = parsed.valuesForRow(parsed.rows[index]);
        final excelRow = parsed.headerRowNumber + index + 1;
        final rowErrorCount = mappingErrors.length;
        final row = <String, dynamic>{
          'sourceRow': excelRow,
          for (final field in const [
            'name',
            'email',
            'phone',
            'employeeId',
            'level',
            'password',
          ])
            if (parsed.fieldColumns.containsKey(field))
              field: values[field] ?? '',
        };

        final roleName = values['role']?.trim() ?? '';
        final rawRoleId = values['roleId']?.trim() ?? '';
        if (roleName.isNotEmpty) {
          final role = lookups.roles.where(
            (option) => option.name.toLowerCase() == roleName.toLowerCase(),
          );
          if (role.isEmpty) {
            mappingErrors.add('Row $excelRow: unknown role "$roleName".');
          } else {
            row['roleId'] = role.first.roleId;
          }
        } else if (rawRoleId.isNotEmpty) {
          final roleId = int.tryParse(rawRoleId);
          if (roleId == null || lookups.roleById(roleId) == null) {
            mappingErrors.add('Row $excelRow: unknown Role ID "$rawRoleId".');
          } else {
            row['roleId'] = roleId;
          }
        }

        final departmentName = values['department']?.trim() ?? '';
        final rawDepartmentId = values['departmentId']?.trim() ?? '';
        if (departmentName.isNotEmpty) {
          final department = lookups.departments.where(
            (option) =>
                option.name.toLowerCase() == departmentName.toLowerCase(),
          );
          if (department.isEmpty) {
            mappingErrors.add(
              'Row $excelRow: unknown department "$departmentName".',
            );
          } else {
            row['departmentId'] = department.first.departmentId;
          }
        } else if (rawDepartmentId.isNotEmpty) {
          final departmentId = int.tryParse(rawDepartmentId);
          if (departmentId == null ||
              lookups.departmentById(departmentId) == null) {
            mappingErrors.add(
              'Row $excelRow: unknown Department ID "$rawDepartmentId".',
            );
          } else {
            row['departmentId'] = departmentId;
          }
        }

        final rawStatus = values['status']?.trim() ?? '';
        if (rawStatus.isNotEmpty) {
          final normalizedStatus = rawStatus.toLowerCase();
          if (['active', 'enabled', 'true', '1'].contains(normalizedStatus)) {
            row['status'] = 'Active';
          } else if ([
            'disabled',
            'inactive',
            'false',
            '0',
          ].contains(normalizedStatus)) {
            row['status'] = 'Disabled';
          } else {
            mappingErrors.add('Row $excelRow: unknown status "$rawStatus".');
          }
        }
        if (mappingErrors.length == rowErrorCount) importRows.add(row);
      }

      final report = importRows.isEmpty
          ? const UserImportReport(created: 0, updated: 0, errors: [])
          : await controller.importUsers(
              importRows,
              currentUserId: context.read<AuthController>().currentUser?.userId,
            );
      if (!mounted) return;
      await _showUserImportReport(report, [...mappingErrors, ...report.errors]);
    } on FormatException catch (error) {
      _showMessage(error.message);
    } catch (error) {
      _showMessage('Could not import users: $error');
    } finally {
      if (mounted) setState(() => _isImportingUsers = false);
    }
  }

  Future<bool?> _confirmUserImport(ParsedUserImport parsed) {
    final previewCount = parsed.rows.length < 50 ? parsed.rows.length : 50;
    final fields = [
      for (var index = 0; index < parsed.headers.length; index++)
        DynamicTableField(
          key: 'column_$index',
          label: parsed.headers[index].isEmpty
              ? 'Column ${index + 1}'
              : parsed.headers[index],
          width: 150,
        ),
    ];
    final previewRows = [
      for (final values in parsed.rows.take(previewCount))
        <String, dynamic>{
          for (var index = 0; index < parsed.headers.length; index++)
            'column_$index': index < values.length ? values[index] : '',
        },
    ];
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Preview user import'),
        content: SizedBox(
          width: MediaQuery.of(context).size.width * 0.8,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${parsed.rows.length} row(s) found. Existing emails will be '
                'updated; new accounts need Role, Department and Password.',
              ),
              if (parsed.rows.length > previewCount)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text('Showing the first $previewCount rows.'),
                ),
              const SizedBox(height: 10),
              SizedBox(
                height: 330,
                child: SingleChildScrollView(
                  child: DynamicDataTable(
                    fields: fields,
                    rows: previewRows,
                    rowsPerPage: 0,
                  ),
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
            child: Text('Import ${parsed.rows.length} users'),
          ),
        ],
      ),
    );
  }

  Future<void> _showUserImportReport(
    UserImportReport report,
    List<String> errors,
  ) async {
    final summary =
        '${report.created} created, ${report.updated} updated, '
        '${errors.length} row(s) with issues.';
    if (errors.isEmpty) {
      _showMessage('User import complete: $summary');
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('User import completed with issues'),
        content: SizedBox(
          width: 520,
          height: 320,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(summary),
              const SizedBox(height: 8),
              Expanded(
                child: ListView.builder(
                  itemCount: errors.length,
                  itemBuilder: (context, index) => Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Text(errors[index]),
                  ),
                ),
              ),
            ],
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

  // ─── Build ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<UserManagementController>();
    final currentUserId = context.watch<AuthController>().currentUser?.userId;
    final lookups = controller.lookups;
    final loadingFirst = controller.isLoading && controller.users.isEmpty;

    final page = ModulePage(
      scrollable: false,
      header: GridPageHeader(
        title: 'User Management',
        icon: Icons.manage_accounts_outlined,
        subtitle: loadingFirst
            ? 'Loading…'
            : 'Accounts, roles and departments  ·  '
                  '${controller.hasFilters ? 'Filtered view' : 'All users'}',
        stats: loadingFirst ? const [] : _headerStats(controller),
      ),
      toolbar: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _toolbar(context, controller),
          ActiveFilterBar(
            filters: _activeFilters(controller, lookups),
            onClearAll: () {
              _searchController.clear();
              controller.clearFilters();
            },
          ),
        ],
      ),
      child: _body(context, controller, currentUserId),
    );
    // The table fills the page; on short or narrow windows (where the toolbar
    // wraps) the page scrolls instead and the table keeps a usable height.
    return LayoutBuilder(
      builder: (context, constraints) =>
          constraints.maxHeight >= 560 && constraints.maxWidth >= 700
          ? page
          : SingleChildScrollView(child: SizedBox(height: 760, child: page)),
    );
  }

  /// Live numbers for the page header.
  List<GridStat> _headerStats(UserManagementController controller) {
    final users = controller.users;
    final active = users.where((u) => u.isActive).length;
    final disabled = users.length - active;
    return [
      GridStat(
        label: controller.hasFilters
            ? (users.length == 1 ? 'user matches' : 'users match')
            : (users.length == 1 ? 'user' : 'users'),
        value: '${users.length}',
        icon: Icons.people_alt_outlined,
      ),
      GridStat(
        label: 'active',
        value: '$active',
        color: GridPalette.accent,
        icon: Icons.check_circle_outline,
      ),
      GridStat(
        label: 'disabled',
        value: '$disabled',
        color: disabled > 0 ? GridPalette.danger : GridPalette.muted,
        icon: Icons.person_off_outlined,
        tooltip: 'Accounts that can no longer log in',
      ),
      GridStat(
        label: 'roles',
        value: '${controller.lookups.roles.length}',
        color: GridPalette.info,
        icon: Icons.badge_outlined,
      ),
      GridStat(
        label: 'departments',
        value: '${controller.lookups.departments.length}',
        color: GridPalette.info,
        icon: Icons.apartment_outlined,
      ),
      if (controller.error != null && controller.users.isNotEmpty)
        const GridStat(
          label: 'refresh failed',
          value: '!',
          color: GridPalette.warning,
          icon: Icons.warning_amber_rounded,
          highlight: true,
        ),
    ];
  }

  Widget _toolbar(BuildContext context, UserManagementController controller) {
    final lookups = controller.lookups;
    return GridToolbar(
      groups: [
        GridToolbarGroup(
          children: [
            GridButton(
              icon: Icons.person_add_alt_1_outlined,
              label: 'Add User',
              kind: GridButtonKind.primary,
              onPressed: lookups.roles.isEmpty ? null : () => _openUserForm(),
            ),
            GridButton(
              icon: Icons.upload_file_outlined,
              label: 'Import Excel',
              busy: _isImportingUsers,
              onPressed: controller.isLoading || _isImportingUsers
                  ? null
                  : _pickAndImportUsers,
            ),
          ],
        ),
        GridToolbarGroup(
          children: [
            GridButton(
              icon: Icons.badge_outlined,
              label: 'Add Role',
              onPressed: controller.isLoading ? null : _addRole,
            ),
            GridButton(
              icon: Icons.apartment_outlined,
              label: 'Add Department',
              onPressed: controller.isLoading ? null : _addDepartment,
            ),
          ],
        ),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ToolbarSearchField(
              controller: _searchController,
              onChanged: _onSearchChanged,
              hint: 'Search name, email or employee ID',
              width: 280,
            ),
            SizedBox(
              width: 170,
              child: CustomDropdown<int?>(
                compact: true,
                labelText: 'Role',
                prefixIcon: Icons.badge_outlined,
                value: controller.roleFilter,
                items: [null, ...lookups.roles.map((r) => r.roleId)],
                itemToString: (id) => id == null
                    ? 'All roles'
                    : (lookups.roleById(id)?.name ?? ''),
                onChanged: (id) =>
                    controller.setFilters(roleId: id, clearRole: id == null),
              ),
            ),
            SizedBox(
              width: 190,
              child: CustomDropdown<int?>(
                compact: true,
                labelText: 'Department',
                prefixIcon: Icons.apartment_outlined,
                value: controller.departmentFilter,
                items: [
                  null,
                  ...lookups.departments.map((d) => d.departmentId),
                ],
                itemToString: (id) => id == null
                    ? 'All departments'
                    : (lookups.departmentById(id)?.name ?? ''),
                onChanged: (id) => controller.setFilters(
                  departmentId: id,
                  clearDepartment: id == null,
                ),
              ),
            ),
            SizedBox(
              width: 160,
              child: CustomDropdown<String?>(
                compact: true,
                labelText: 'Status',
                prefixIcon: Icons.toggle_on_outlined,
                value: controller.statusFilter,
                items: const [null, 'Active', 'Disabled'],
                itemToString: (s) => s ?? 'All statuses',
                onChanged: (s) =>
                    controller.setFilters(status: s, clearStatus: s == null),
              ),
            ),
          ],
        ),
        GridToolbarGroup(
          children: [
            GridButton(
              icon: Icons.refresh_rounded,
              label: 'Refresh',
              busy: controller.isLoading,
              onPressed: controller.isLoading ? null : controller.load,
            ),
          ],
        ),
      ],
    );
  }

  List<ActiveFilter> _activeFilters(
    UserManagementController controller,
    UserLookups lookups,
  ) {
    return [
      if (controller.query.isNotEmpty)
        ActiveFilter(
          label: 'Search',
          value: controller.query,
          onRemove: () {
            _searchController.clear();
            controller.setFilters(query: '');
          },
        ),
      if (controller.roleFilter != null)
        ActiveFilter(
          label: 'Role',
          value: lookups.roleById(controller.roleFilter)?.name ?? '—',
          onRemove: () => controller.setFilters(clearRole: true),
        ),
      if (controller.departmentFilter != null)
        ActiveFilter(
          label: 'Department',
          value:
              lookups.departmentById(controller.departmentFilter)?.name ?? '—',
          onRemove: () => controller.setFilters(clearDepartment: true),
        ),
      if (controller.statusFilter != null)
        ActiveFilter(
          label: 'Status',
          value: controller.statusFilter!,
          onRemove: () => controller.setFilters(clearStatus: true),
        ),
    ];
  }

  Widget _body(
    BuildContext context,
    UserManagementController controller,
    String? currentUserId,
  ) {
    if (controller.isLoading && controller.users.isEmpty) {
      return const GridLoadingState(message: 'Loading users…');
    }
    if (controller.error != null && controller.users.isEmpty) {
      return GridEmptyState(
        icon: Icons.lock_outline,
        title: 'Could not load users',
        message: controller.error!,
        color: GridPalette.danger,
        action: GridButton(
          icon: Icons.refresh_rounded,
          label: 'Retry',
          onPressed: controller.load,
        ),
      );
    }
    if (controller.users.isEmpty) {
      return GridEmptyState(
        icon: Icons.person_search_outlined,
        title: controller.hasFilters ? 'No matching users' : 'No users yet',
        message: controller.hasFilters
            ? 'No user matches the current filters.'
            : 'Use Add User to create the first account.',
      );
    }

    final canAssignAdmin = controller.lookups.canAssignAdmin;
    final rows = [
      for (final user in controller.users)
        <String, dynamic>{
          'user': user,
          'name': user.name,
          'email': user.email,
          'role': user.role,
          'department': user.department,
          'level': user.level,
          'employeeId': user.employeeId,
          'status': user.status,
        },
    ];

    return SectionCard(
      padding: const EdgeInsets.all(4),
      expandChild: true,
      child: SingleChildScrollView(
        child: DynamicDataTable(
          rows: rows,
          fitToWidth: true,
          enableMobileFilterFab: false,
          fields: [
            DynamicTableField(
              key: 'name',
              label: 'Name',
              width: 220,
              builder: (context, value, row, _) =>
                  _nameCell(context, row['user'] as UserModel),
            ),
            DynamicTableField(key: 'role', label: 'Role', width: 120),
            DynamicTableField(
              key: 'department',
              label: 'Department',
              width: 120,
            ),
            DynamicTableField(key: 'level', label: 'Level', width: 80),
            DynamicTableField(
              key: 'employeeId',
              label: 'Employee ID',
              width: 110,
            ),
            DynamicTableField(
              key: 'status',
              label: 'Status',
              width: 100,
              builder: (context, value, row, _) =>
                  _statusChip((row['user'] as UserModel).isActive),
            ),
            DynamicTableField(
              key: 'actions',
              label: 'Actions',
              width: 110,
              sortable: false,
              filterRequired: false,
              builder: (context, value, row, _) {
                final user = row['user'] as UserModel;
                final isSelf = user.userId == currentUserId;
                // Only an Admin may edit or disable another Admin.
                final locked =
                    user.role == AppConstants.roleAdmin && !canAssignAdmin;
                return Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: locked
                          ? 'Only an Admin can edit Admins'
                          : 'Edit',
                      onPressed: locked
                          ? null
                          : () => _openUserForm(user: user),
                      icon: const Icon(Icons.edit_outlined, size: 20),
                    ),
                    IconButton(
                      tooltip: isSelf
                          ? 'You cannot disable your own account'
                          : (user.isActive ? 'Disable' : 'Enable'),
                      onPressed: (locked || isSelf)
                          ? null
                          : () => _toggleStatus(user),
                      icon: Icon(
                        user.isActive
                            ? Icons.person_off_outlined
                            : Icons.person_outline,
                        size: 20,
                        color: (locked || isSelf)
                            ? null
                            : (user.isActive
                                  ? GridPalette.danger
                                  : GridPalette.accent),
                      ),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _nameCell(BuildContext context, UserModel user) {
    return Row(
      children: [
        CircleAvatar(
          radius: 15,
          backgroundColor: GridPalette.accent.withValues(alpha: 0.18),
          child: Text(
            user.avatar.isNotEmpty ? user.avatar : '?',
            style: TextStyle(
              fontSize: SizeConfig.fontSize(context, 11),
              fontWeight: FontWeight.bold,
              color: GridPalette.accent,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                user.name,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  color: GridPalette.text,
                ),
              ),
              Text(
                user.email,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: SizeConfig.fontSize(context, 11),
                  color: GridPalette.muted,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _statusChip(bool active) {
    return Align(
      alignment: Alignment.centerLeft,
      child: StatusBadge(
        label: active ? 'Active' : 'Disabled',
        color: active ? GridPalette.accent : GridPalette.danger,
        dot: true,
      ),
    );
  }
}

// ─── Add / edit user dialog ───────────────────────────────────────────────────

class _UserFormDialog extends StatefulWidget {
  /// null = create a new user.
  final UserModel? user;
  final String? currentUserId;

  const _UserFormDialog({this.user, this.currentUserId});

  @override
  State<_UserFormDialog> createState() => _UserFormDialogState();
}

class _UserFormDialogState extends State<_UserFormDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _email;
  late final TextEditingController _phone;
  late final TextEditingController _employeeId;
  final TextEditingController _password = TextEditingController();

  int? _roleId;
  int? _departmentId;
  String? _level;
  String _status = 'Active';
  bool _saving = false;
  String? _error;

  bool get _isEdit => widget.user != null;

  /// Users cannot change their own role, department or status (prevents
  /// self-lockout and self-promotion; the backend enforces it too).
  bool get _isSelf => _isEdit && widget.user!.userId == widget.currentUserId;

  @override
  void initState() {
    super.initState();
    final user = widget.user;
    _name = TextEditingController(text: user?.name ?? '');
    _email = TextEditingController(text: user?.email ?? '');
    _phone = TextEditingController(text: user?.phone ?? '');
    _employeeId = TextEditingController(text: user?.employeeId ?? '');
    _roleId = user?.roleId;
    _departmentId = user?.departmentId;
    _level = (user?.level.isNotEmpty ?? false) ? user!.level : null;
    _status = user?.status ?? 'Active';
  }

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _phone.dispose();
    _employeeId.dispose();
    _password.dispose();
    super.dispose();
  }

  List<RoleOption> _roleChoices(UserLookups lookups) {
    // Only an Admin may grant the Admin role; keep the current value visible
    // so an existing selection never disappears from the dropdown.
    return lookups.roles
        .where(
          (r) =>
              lookups.canAssignAdmin ||
              r.name != AppConstants.roleAdmin ||
              r.roleId == _roleId,
        )
        .toList(growable: false);
  }

  bool _isArtist(UserLookups lookups) =>
      lookups.roleById(_roleId)?.name == AppConstants.roleArtist;

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final controller = context.read<UserManagementController>();
    final lookups = controller.lookups;
    setState(() {
      _saving = true;
      _error = null;
    });
    final body = <String, dynamic>{
      'name': _name.text.trim(),
      'email': _email.text.trim(),
      'phone': _phone.text.trim(),
      'employeeId': _employeeId.text.trim(),
      'roleId': _roleId,
      'departmentId': _departmentId,
      'level': _isArtist(lookups) ? _level : null,
      'status': _status,
      if (_password.text.isNotEmpty) 'password': _password.text,
    };
    final error = _isEdit
        ? await controller.updateUser(widget.user!.userId, body)
        : await controller.createUser(body);
    if (!mounted) return;
    if (error == null) {
      Navigator.pop(context, true);
    } else {
      setState(() {
        _saving = false;
        _error = error;
      });
    }
  }

  String? _required(String? value, String label) =>
      (value == null || value.trim().isEmpty) ? '$label is required' : null;

  @override
  Widget build(BuildContext context) {
    final lookups = context.watch<UserManagementController>().lookups;
    final roles = _roleChoices(lookups);
    final gap = SizedBox(height: SizeConfig.scaleHeight(context, 12));

    return AlertDialog(
      title: Text(_isEdit ? 'Edit User' : 'Add User'),
      content: SizedBox(
        width: SizeConfig.scaleWidth(context, 440),
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CustomTextField(
                  controller: _name,
                  labelText: 'Full name',
                  prefixIcon: Icons.person_outline,
                  validator: (v) => _required(v, 'Name'),
                ),
                gap,
                CustomTextField(
                  controller: _email,
                  labelText: 'Email',
                  prefixIcon: Icons.email_outlined,
                  keyboardType: TextInputType.emailAddress,
                  validator: (v) {
                    final missing = _required(v, 'Email');
                    if (missing != null) return missing;
                    return RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$')
                            .hasMatch(v!.trim())
                        ? null
                        : 'Enter a valid email';
                  },
                ),
                gap,
                Row(
                  children: [
                    Expanded(
                      child: CustomTextField(
                        controller: _phone,
                        labelText: 'Phone',
                        keyboardType: TextInputType.phone,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: CustomTextField(
                        controller: _employeeId,
                        labelText: 'Employee ID',
                      ),
                    ),
                  ],
                ),
                gap,
                Row(
                  children: [
                    Expanded(
                      child: IgnorePointer(
                        ignoring: _isSelf,
                        child: CustomDropdown<int>(
                          labelText: 'Role',
                          value: roles.any((r) => r.roleId == _roleId)
                              ? _roleId
                              : null,
                          items: roles.map((r) => r.roleId).toList(),
                          itemToString: (id) =>
                              lookups.roleById(id)?.name ?? '',
                          validator: (v) => v == null ? 'Select a role' : null,
                          onChanged: (id) => setState(() => _roleId = id),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: IgnorePointer(
                        ignoring: _isSelf,
                        child: CustomDropdown<int>(
                          labelText: 'Department',
                          value: lookups.departmentById(_departmentId) != null
                              ? _departmentId
                              : null,
                          items: lookups.departments
                              .map((d) => d.departmentId)
                              .toList(),
                          itemToString: (id) =>
                              lookups.departmentById(id)?.name ?? '',
                          validator: (v) =>
                              v == null ? 'Select a department' : null,
                          onChanged: (id) => setState(() => _departmentId = id),
                        ),
                      ),
                    ),
                  ],
                ),
                if (_isArtist(lookups) && lookups.levels.isNotEmpty) ...[
                  gap,
                  CustomDropdown<String>(
                    labelText: 'Level',
                    value: lookups.levels.contains(_level) ? _level : null,
                    items: lookups.levels,
                    itemToString: (v) => v,
                    onChanged: (v) => setState(() => _level = v),
                  ),
                ],
                if (_isEdit) ...[
                  gap,
                  IgnorePointer(
                    ignoring: _isSelf,
                    child: CustomDropdown<String>(
                      labelText: 'Status',
                      value: _status,
                      items: const ['Active', 'Disabled'],
                      itemToString: (v) => v,
                      onChanged: (v) => setState(() => _status = v ?? _status),
                    ),
                  ),
                ],
                gap,
                CustomTextField(
                  controller: _password,
                  labelText: _isEdit
                      ? 'New password (leave blank to keep)'
                      : 'Password',
                  prefixIcon: Icons.lock_outline,
                  isPassword: true,
                  validator: (v) {
                    final value = v ?? '';
                    if (!_isEdit && value.isEmpty) {
                      return 'Password is required';
                    }
                    if (value.isNotEmpty && value.length < 6) {
                      return 'At least 6 characters';
                    }
                    return null;
                  },
                ),
                if (_isSelf) ...[
                  gap,
                  Text(
                    'You cannot change your own role, department or status.',
                    style: TextStyle(
                      fontSize: SizeConfig.fontSize(context, 12),
                      color: GridPalette.muted,
                    ),
                  ),
                ],
                if (_error != null) ...[
                  gap,
                  Text(
                    _error!,
                    style: const TextStyle(color: GridPalette.danger),
                  ),
                ],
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
          onPressed: _saving ? null : _save,
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(_isEdit ? 'Save' : 'Create'),
        ),
      ],
    );
  }
}

// ─── Add role / department dialog ─────────────────────────────────────────────

class _NewEntry {
  final String name;
  final bool isPipeline;
  const _NewEntry(this.name, this.isPipeline);
}

class _NewEntryDialog extends StatefulWidget {
  final String title;
  final String label;
  final String hint;

  /// Show the "shot pipeline department" switch (departments only).
  final bool pipelineOption;

  const _NewEntryDialog({
    required this.title,
    required this.label,
    required this.hint,
    this.pipelineOption = false,
  });

  @override
  State<_NewEntryDialog> createState() => _NewEntryDialogState();
}

class _NewEntryDialogState extends State<_NewEntryDialog> {
  final TextEditingController _name = TextEditingController();
  bool _isPipeline = true;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _name.text.trim();
    if (name.isEmpty) return;
    Navigator.pop(context, _NewEntry(name, _isPipeline));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _name,
              autofocus: true,
              maxLength: 50,
              decoration: InputDecoration(
                labelText: widget.label,
                hintText: widget.hint,
              ),
              onSubmitted: (_) => _submit(),
            ),
            if (widget.pipelineOption)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _isPipeline,
                onChanged: (v) => setState(() => _isPipeline = v),
                title: const Text('Shot pipeline department'),
                subtitle: const Text(
                  'Shots can be assigned to it and it appears in imports.',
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
        ElevatedButton(onPressed: _submit, child: const Text('Add')),
      ],
    );
  }
}
