import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/providers/access_provider.dart';
import '../../../core/utils/size_config.dart';
import '../../../shared/widgets/empty_state_widget.dart';
import '../../../shared/widgets/module_ui.dart';
import '../../../shared/widgets/sortable_header.dart';
import '../../../shared/widgets/dark_grid.dart';
import '../../auth/controller/auth_controller.dart';

class AccessProviderScreen extends StatefulWidget {
  const AccessProviderScreen({super.key});

  @override
  State<AccessProviderScreen> createState() => _AccessProviderScreenState();
}

class _AccessProviderScreenState extends State<AccessProviderScreen> {
  bool _loadScheduled = false;

  // Table scrollbars: dedicated controllers so the Scrollbars inside the
  // nested horizontal/vertical scroll views attach and render correctly.
  final ScrollController _tableHScroll = ScrollController();
  final ScrollController _tableVScroll = ScrollController();

  // Permission-matrix column sorting (0 = Menu, 1..n = roles,
  // n+1..n+m = departments).
  int? _permissionSortIndex;
  bool _permissionSortAscending = true;

  String _deptKey(String department) =>
      'dept:${department.trim().toUpperCase()}';

  void _togglePermissionSort(int index) {
    setState(() {
      if (_permissionSortIndex == index) {
        _permissionSortAscending = !_permissionSortAscending;
      } else {
        _permissionSortIndex = index;
        _permissionSortAscending = true;
      }
    });
  }

  List<Map<String, dynamic>> _sortedPermissionRows(
    List<Map<String, dynamic>> rows,
    List<String> roles,
    List<String> departments,
    AccessProvider access,
  ) {
    final index = _permissionSortIndex;
    if (index == null) return rows;
    final sorted = [...rows];
    sorted.sort((a, b) {
      int cmp;
      if (index == 0) {
        final la = access.labelForRoute(a['route'].toString(), role: 'Admin');
        final lb = access.labelForRoute(b['route'].toString(), role: 'Admin');
        cmp = compareCellValues(la, lb);
      } else if (index <= roles.length) {
        final role = roles[index - 1];
        cmp = compareCellValues(a[role] == true, b[role] == true);
      } else {
        final dept = departments[index - 1 - roles.length];
        final key = _deptKey(dept);
        cmp = compareCellValues(a[key] == true, b[key] == true);
      }
      return _permissionSortAscending ? cmp : -cmp;
    });
    return sorted;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || _loadScheduled) return;
      _loadScheduled = true;
      final auth = context.read<AuthController>();
      final access = context.read<AccessProvider>();
      await auth.fetchRegistrationOptions();
      // Fresh load every time so brand-new roles/departments appear without
      // requiring a full app reload (ensureLoaded caches after first load).
      await access.loadPermissions();
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tableHScroll.dispose();
    _tableVScroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthController>();
    final access = context.watch<AccessProvider>();
    final role = auth.currentUser?.role ?? '';

    if (!access.isAdminRole(role)) {
      return const Center(
        child: EmptyStateWidget(
          icon: Icons.lock_outline,
          title: 'Access denied',
          description: 'Only Admin can manage menu permissions.',
        ),
      );
    }

    final roles = access.roles;
    final departments = List<String>.from(access.departments);
    final routes = AccessProvider.orderedMenuRoutes;
    final rows = routes
        .map(
          (route) => <String, dynamic>{
            'route': route,
            for (final item in roles) item: access.hasMenuAccess(item, route),
            for (final dept in departments)
              _deptKey(dept): access.hasDepartmentMenuAccess(dept, route),
          },
        )
        .toList(growable: false);
    final sortedRows = _sortedPermissionRows(rows, roles, departments, access);

    final page = ModulePage(
      scrollable: false,
      header: GridPageHeader(
        title: 'Permission Matrix',
        icon: Icons.admin_panel_settings_outlined,
        subtitle:
            '${routes.length} menus × ${roles.length} roles + '
            '${departments.length} departments',
        stats: _headerStats(access, routes.length, roles, departments),
      ),
      toolbar: _toolbar(context, access),
      child: rows.isEmpty
          ? const GridEmptyState(
              icon: Icons.rule_folder_outlined,
              title: 'No routes configured',
              message: 'Menu routes are unavailable right now.',
            )
          : SectionCard(
              padding: EdgeInsets.zero,
              expandChild: true,
              child: _permissionTable(
                context,
                access,
                roles,
                departments,
                sortedRows,
              ),
            ),
    );
    // The matrix fills the page; on short windows the page scrolls instead
    // and the matrix keeps a usable height.
    return LayoutBuilder(
      builder: (context, constraints) => constraints.maxHeight >= 520
          ? page
          : SingleChildScrollView(child: SizedBox(height: 640, child: page)),
    );
  }

  /// Live numbers for the page header.
  List<GridStat> _headerStats(
    AccessProvider access,
    int routeCount,
    List<String> roles,
    List<String> departments,
  ) {
    final importOn = departments
        .where((dept) => access.importEnabledForDepartment(dept))
        .length;
    final deleteOn = departments
        .where((dept) => access.deleteEnabledForDepartment(dept))
        .length;
    final importOff = departments.length - importOn;
    final deleteOff = departments.length - deleteOn;
    return [
      GridStat(
        label: 'menus',
        value: '$routeCount',
        icon: Icons.menu_open_rounded,
      ),
      GridStat(
        label: roles.length == 1 ? 'role' : 'roles',
        value: '${roles.length}',
        color: GridPalette.info,
        icon: Icons.badge_outlined,
      ),
      GridStat(
        label: departments.length == 1 ? 'department' : 'departments',
        value: '${departments.length}',
        color: GridPalette.info,
        icon: Icons.apartment_outlined,
      ),
      if (departments.isNotEmpty) ...[
        GridStat(
          label: 'import enabled',
          value: '$importOn/${departments.length}',
          color: importOff > 0 ? GridPalette.warning : GridPalette.accent,
          icon: Icons.upload_file_outlined,
          tooltip: 'Departments that may import files and create shots',
        ),
        GridStat(
          label: 'delete enabled',
          value: '$deleteOn/${departments.length}',
          color: deleteOff > 0 ? GridPalette.warning : GridPalette.accent,
          icon: Icons.delete_sweep_outlined,
          tooltip: 'Departments that see delete actions',
        ),
      ],
      if (access.isSaving || access.isSavingSettings)
        const GridStat(
          label: 'saving',
          value: '…',
          color: GridPalette.info,
          icon: Icons.cloud_upload_outlined,
          highlight: true,
        ),
    ];
  }

  Widget _toolbar(BuildContext context, AccessProvider access) {
    final allImport = _allDepartmentsImportEnabled(access);
    final allDelete = _allDepartmentsDeleteEnabled(access);
    return GridToolbar(
      groups: [
        GridToolbarGroup(
          children: [
            GridButton(
              icon: allImport
                  ? Icons.upload_file_outlined
                  : Icons.block_outlined,
              label: 'Import options',
              tooltip: 'Import options by department',
              kind: GridButtonKind.toggle,
              selected: allImport,
              onPressed: access.isSavingSettings
                  ? null
                  : () => _showImportOptionsDialog(context, access),
            ),
            GridButton(
              icon: allDelete
                  ? Icons.delete_sweep_outlined
                  : Icons.delete_forever_outlined,
              label: 'Delete options',
              tooltip: 'Delete options by department',
              kind: GridButtonKind.toggle,
              selected: allDelete,
              onPressed: access.isSavingSettings
                  ? null
                  : () => _showDeleteOptionsDialog(context, access),
            ),
          ],
        ),
        GridToolbarGroup(
          children: [
            GridButton(
              icon: Icons.restart_alt_rounded,
              label: 'Reset permissions',
              tooltip: 'Reset every menu permission to the defaults and save',
              kind: GridButtonKind.danger,
              busy: access.isSaving,
              onPressed: access.isSaving ? null : _resetPermissions,
            ),
          ],
        ),
      ],
    );
  }

  Widget _permissionTable(
    BuildContext context,
    AccessProvider access,
    List<String> roles,
    List<String> departments,
    List<Map<String, dynamic>> rows,
  ) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // Columns hug their content; the table still fills the available
        // width and scrolls horizontally/vertically inside this box when
        // the content is wider or taller than the viewport.
        return Scrollbar(
          controller: _tableHScroll,
          thumbVisibility: true,
          child: SingleChildScrollView(
            controller: _tableHScroll,
            scrollDirection: Axis.horizontal,
            child: ConstrainedBox(
              constraints: BoxConstraints(minWidth: constraints.maxWidth),
              child: Scrollbar(
                controller: _tableVScroll,
                thumbVisibility: true,
                child: SingleChildScrollView(
                  controller: _tableVScroll,
                  child: DarkDataTable(
                    dataRowMinHeight: 56,
                    border: const TableBorder(
                      horizontalInside: BorderSide(
                        color: GridPalette.border,
                        width: 1,
                      ),
                    ),
                    dataRowMaxHeight: 64,
                    columnSpacing: SizeConfig.scaleWidth(context, 28),
                    columns: [
                      DataColumn(
                        columnWidth: MaxColumnWidth(
                          IntrinsicColumnWidth(),
                          FixedColumnWidth(SizeConfig.scaleWidth(context, 180)),
                        ),
                        label: SortableHeader(
                          label: 'Menu',
                          isSorted: _permissionSortIndex == 0,
                          sortAscending: _permissionSortAscending,
                          onTap: () => _togglePermissionSort(0),
                        ),
                      ),
                      ...roles.map(
                        (item) => DataColumn(
                          columnWidth: IntrinsicColumnWidth(),
                          label: SortableHeader(
                            label: item,
                            isSorted:
                                _permissionSortIndex ==
                                roles.indexOf(item) + 1,
                            sortAscending: _permissionSortAscending,
                            onTap: () =>
                                _togglePermissionSort(roles.indexOf(item) + 1),
                          ),
                        ),
                      ),
                      ...departments.map(
                        (dept) => DataColumn(
                          columnWidth: IntrinsicColumnWidth(),
                          label: SortableHeader(
                            label: dept,
                            isSorted:
                                _permissionSortIndex ==
                                roles.length + departments.indexOf(dept) + 1,
                            sortAscending: _permissionSortAscending,
                            onTap: () => _togglePermissionSort(
                              roles.length + departments.indexOf(dept) + 1,
                            ),
                          ),
                        ),
                      ),
                    ],
                    rows: rows
                        .map((row) {
                          final route = row['route'].toString();
                          return DataRow(
                            cells: [
                              DataCell(
                                Text(
                                  access.labelForRoute(route, role: 'Admin'),
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                    color: GridPalette.text,
                                  ),
                                ),
                              ),
                              ...roles.map((item) {
                                final canEdit = !access.isAdminRole(item);
                                final color = _roleColor(item);
                                return DataCell(
                                  Switch(
                                    value: row[item] == true,
                                    onChanged: canEdit
                                        ? (enabled) => _updateMenuAccess(
                                            context,
                                            access,
                                            item,
                                            route,
                                            enabled,
                                          )
                                        : null,
                                    activeThumbColor: color,
                                    activeTrackColor: color.withValues(
                                      alpha: 0.45,
                                    ),
                                  ),
                                );
                              }),
                              ...departments.map((dept) {
                                final color = _departmentColor(dept);
                                return DataCell(
                                  Switch(
                                    value: row[_deptKey(dept)] == true,
                                    onChanged: (enabled) =>
                                        _updateDepartmentMenuAccess(
                                          context,
                                          access,
                                          dept,
                                          route,
                                          enabled,
                                        ),
                                    activeThumbColor: color,
                                    activeTrackColor: color.withValues(
                                      alpha: 0.45,
                                    ),
                                  ),
                                );
                              }),
                            ],
                          );
                        })
                        .toList(growable: false),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _resetPermissions() async {
    final access = context.read<AccessProvider>();
    final ok = await access.resetDefaults();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? 'Permissions reset and saved.'
              : (access.errorMessage ?? 'Reset failed.'),
        ),
      ),
    );
  }

  Future<void> _showImportOptionsDialog(
    BuildContext context,
    AccessProvider access,
  ) async {
    final departments = List<String>.from(access.departments);
    if (departments.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No departments available yet.')),
      );
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          return AlertDialog(
            title: Row(
              children: [
                Icon(Icons.upload_file_outlined, color: GridPalette.accent),
                const SizedBox(width: 10),
                const Expanded(child: Text('Import Options by Department')),
              ],
            ),
            contentPadding: const EdgeInsets.symmetric(vertical: 8),
            content: SizedBox(
              width: 460,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: Text(
                      'Enable or disable Import File / Paste CSV and '
                      'New Shot / create actions for each department. Users '
                      'see import and create buttons only when their '
                      'department is enabled.',
                      style: TextStyle(
                        fontSize: SizeConfig.fontSize(context, 13),
                        color: GridPalette.muted,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final dept in departments)
                          SwitchListTile(
                            dense: true,
                            title: Text(
                              dept,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Text(
                              access.importEnabledForDepartment(dept)
                                  ? 'Import enabled'
                                  : 'Import disabled',
                            ),
                            activeThumbColor: GridPalette.accent,
                            activeTrackColor: GridPalette.accent.withValues(
                              alpha: 0.45,
                            ),
                            value: access.importEnabledForDepartment(dept),
                            onChanged: (enabled) async {
                              await _setDepartmentImportOption(
                                dialogContext,
                                access,
                                dept,
                                enabled,
                              );
                              if (dialogContext.mounted) {
                                setDialogState(() {});
                              }
                            },
                          ),
                      ],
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
          );
        },
      ),
    );
  }

  bool _allDepartmentsImportEnabled(AccessProvider access) {
    final departments = access.departments;
    if (departments.isEmpty) return access.importEnabled;
    return departments.every((dept) => access.importEnabledForDepartment(dept));
  }

  Future<void> _setDepartmentImportOption(
    BuildContext context,
    AccessProvider access,
    String department,
    bool enabled,
  ) async {
    final ok = await access.setImportEnabled(enabled, department: department);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? '$department import ${enabled ? 'enabled' : 'disabled'}'
              : (access.errorMessage ?? 'Could not update import options.'),
        ),
      ),
    );
  }

  Future<void> _showDeleteOptionsDialog(
    BuildContext context,
    AccessProvider access,
  ) async {
    final departments = List<String>.from(access.departments);
    if (departments.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No departments available yet.')),
      );
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          return AlertDialog(
            title: Row(
              children: [
                Icon(Icons.delete_sweep_outlined, color: GridPalette.accent),
                const SizedBox(width: 10),
                const Expanded(child: Text('Delete Options by Department')),
              ],
            ),
            contentPadding: const EdgeInsets.symmetric(vertical: 8),
            content: SizedBox(
              width: 460,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: Text(
                      'Enable or disable delete actions for each department. '
                      'Users see delete buttons only when their department '
                      'is enabled.',
                      style: TextStyle(
                        fontSize: SizeConfig.fontSize(context, 13),
                        color: GridPalette.muted,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final dept in departments)
                          SwitchListTile(
                            dense: true,
                            title: Text(
                              dept,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Text(
                              access.deleteEnabledForDepartment(dept)
                                  ? 'Delete enabled'
                                  : 'Delete disabled',
                            ),
                            activeThumbColor: GridPalette.accent,
                            activeTrackColor: GridPalette.accent.withValues(
                              alpha: 0.45,
                            ),
                            value: access.deleteEnabledForDepartment(dept),
                            onChanged: (enabled) async {
                              await _setDepartmentDeleteOption(
                                dialogContext,
                                access,
                                dept,
                                enabled,
                              );
                              if (dialogContext.mounted) {
                                setDialogState(() {});
                              }
                            },
                          ),
                      ],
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
          );
        },
      ),
    );
  }

  bool _allDepartmentsDeleteEnabled(AccessProvider access) {
    final departments = access.departments;
    if (departments.isEmpty) return access.deleteEnabled;
    return departments.every((dept) => access.deleteEnabledForDepartment(dept));
  }

  Future<void> _setDepartmentDeleteOption(
    BuildContext context,
    AccessProvider access,
    String department,
    bool enabled,
  ) async {
    final ok = await access.setDeleteEnabled(enabled, department: department);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? '$department delete ${enabled ? 'enabled' : 'disabled'}'
              : (access.errorMessage ?? 'Could not update delete options.'),
        ),
      ),
    );
  }

  Future<void> _updateDepartmentMenuAccess(
    BuildContext context,
    AccessProvider access,
    String department,
    String route,
    bool enabled,
  ) async {
    final ok = await access.setDepartmentMenuAccess(
      department: department,
      route: route,
      allowed: enabled,
    );
    if (!context.mounted || ok) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          access.errorMessage ?? 'Could not save department permissions.',
        ),
      ),
    );
  }

  Future<void> _updateMenuAccess(
    BuildContext context,
    AccessProvider access,
    String role,
    String route,
    bool enabled,
  ) async {
    final ok = await access.setMenuAccess(
      role: role,
      route: route,
      allowed: enabled,
    );
    if (!context.mounted || ok) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(access.errorMessage ?? 'Could not save permissions.'),
      ),
    );
  }

  Color _roleColor(String role) {
    // Roles get their own tint so the role columns read as a separate group
    // from the department columns in the matrix.
    switch (role.toLowerCase()) {
      case 'artist':
        return const Color(0xFF3B82F6);
      case 'coordinator':
        return const Color(0xFF8B5CF6);
      case 'supervisor':
        return const Color(0xFFF59E0B);
      case 'team lead':
        return const Color(0xFF06B6D4);
      case 'admin':
        return const Color(0xFFEF4444);
      case 'manager':
        return const Color(0xFF10B981);
      case 'production':
        return const Color(0xFFF97316);
      case 'management':
        return const Color(0xFFEC4899);
      default:
        return GridPalette.accent;
    }
  }

  Color _departmentColor(String department) {
    // Departments get a distinct tint so each department column reads as a
    // separate group.
    switch (department.toLowerCase()) {
      case 'roto':
        return const Color(0xFF22C55E);
      case 'paint':
        return const Color(0xFFEF4444);
      case 'mm':
        return const Color(0xFFF59E0B);
      case 'comp':
        return const Color(0xFF3B82F6);
      case 'production':
        return const Color(0xFFF97316);
      case 'management':
        return const Color(0xFFEC4899);
      default:
        return GridPalette.accent;
    }
  }
}
