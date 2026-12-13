import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/providers/access_provider.dart';
import '../../../core/utils/size_config.dart';
import '../../../shared/widgets/module_ui.dart';
import '../../../shared/widgets/sortable_header.dart';
import '../../../shared/widgets/dark_grid.dart';
import '../../auth/controller/auth_controller.dart';

class AuditLogsScreen extends StatefulWidget {
  const AuditLogsScreen({super.key});

  @override
  State<AuditLogsScreen> createState() => _AuditLogsScreenState();
}

class _AuditLogsScreenState extends State<AuditLogsScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<AccessProvider>().loadAuditLogs();
    });
  }

  @override
  Widget build(BuildContext context) {
    final role = context.watch<AuthController>().currentUser?.role ?? '';
    final access = context.watch<AccessProvider>();

    if (!access.isAdminRole(role)) {
      return const ModulePage(
        scrollable: false,
        header: GridPageHeader(
          title: 'Audit Logs',
          icon: Icons.security_outlined,
          subtitle: 'Activity across all modules',
        ),
        child: GridEmptyState(
          icon: Icons.lock_outline,
          title: 'Access denied',
          message: 'Only Admin can view audit logs.',
          color: GridPalette.danger,
        ),
      );
    }

    final logs = access.auditLogs;
    final Widget body;
    if (access.isAuditLoading && !access.auditLoaded) {
      body = const GridLoadingState(message: 'Loading audit logs…');
    } else if (access.auditErrorMessage != null && !access.auditLoaded) {
      body = GridEmptyState(
        icon: Icons.error_outline,
        title: 'Unable to load audit logs',
        message: access.auditErrorMessage!,
        color: GridPalette.danger,
        action: GridButton(
          icon: Icons.refresh,
          label: 'Retry',
          kind: GridButtonKind.primary,
          onPressed: () => access.loadAuditLogs(),
        ),
      );
    } else if (logs.isEmpty) {
      body = const GridEmptyState(
        icon: Icons.history,
        title: 'No activity yet',
        message: 'Changes made across modules will be recorded here.',
      );
    } else {
      body = SectionCard(
        title: 'Activity',
        subtitle: '${logs.length} log entries',
        icon: Icons.list_alt_outlined,
        expandChild: true,
        padding: const EdgeInsets.all(12),
        child: _AuditLogTable(logs: logs),
      );
    }

    return ModulePage(
      scrollable: false,
      header: GridPageHeader(
        title: 'Audit Logs',
        icon: Icons.security_outlined,
        subtitle: access.isAuditLoading && !access.auditLoaded
            ? 'Loading…'
            : '${logs.length} activity logs across all modules',
        stats: logs.isEmpty ? const [] : _headerStats(logs),
      ),
      toolbar: GridToolbar(
        groups: [
          GridToolbarGroup(
            children: [
              GridButton(
                icon: Icons.refresh,
                label: 'Refresh',
                tooltip: 'Refresh audit logs',
                busy: access.isAuditLoading,
                onPressed: access.isAuditLoading
                    ? null
                    : () => access.loadAuditLogs(),
              ),
            ],
          ),
        ],
      ),
      child: body,
    );
  }

  /// Live numbers for the page header.
  List<GridStat> _headerStats(List<Map<String, dynamic>> logs) {
    final modules = <String>{};
    final users = <String>{};
    final now = DateTime.now();
    var today = 0;
    var enabled = 0;
    var disabled = 0;
    for (final row in logs) {
      modules.add((row['module'] ?? 'Access Provider').toString());
      final user = (row['changedByUsername'] ?? row['changedByUserId'] ?? '')
          .toString();
      if (user.isNotEmpty) users.add(user);
      final at = DateTime.tryParse((row['changedAt'] ?? '').toString())
          ?.toLocal();
      if (at != null &&
          at.year == now.year &&
          at.month == now.month &&
          at.day == now.day) {
        today++;
      }
      if (row['oldAllowed'] is bool) {
        if (row['newAllowed'] == true) {
          enabled++;
        } else {
          disabled++;
        }
      }
    }
    return [
      GridStat(
        label: 'entries',
        value: '${logs.length}',
        icon: Icons.receipt_long_outlined,
      ),
      GridStat(
        label: 'today',
        value: '$today',
        icon: Icons.today_outlined,
        color: today > 0 ? GridPalette.info : GridPalette.muted,
        highlight: today > 0,
      ),
      GridStat(
        label: modules.length == 1 ? 'module' : 'modules',
        value: '${modules.length}',
        icon: Icons.apps_outlined,
      ),
      GridStat(
        label: users.length == 1 ? 'user' : 'users',
        value: '${users.length}',
        icon: Icons.people_alt_outlined,
        color: GridPalette.info,
      ),
      GridStat(
        label: 'enabled',
        value: '$enabled',
        icon: Icons.toggle_on_outlined,
        color: GridPalette.accent,
        tooltip: 'Permission changes that enabled access',
      ),
      GridStat(
        label: 'disabled',
        value: '$disabled',
        icon: Icons.toggle_off_outlined,
        color: disabled > 0 ? GridPalette.warning : GridPalette.muted,
        tooltip: 'Permission changes that disabled access',
      ),
    ];
  }
}

class _AuditLogTable extends StatefulWidget {
  final List<Map<String, dynamic>> logs;

  const _AuditLogTable({required this.logs});

  @override
  State<_AuditLogTable> createState() => _AuditLogTableState();
}

class _AuditLogTableState extends State<_AuditLogTable> {
  int? _sortColumnIndex;
  bool _sortAscending = true;

  void _toggleSort(int index) {
    setState(() {
      if (_sortColumnIndex == index) {
        _sortAscending = !_sortAscending;
      } else {
        _sortColumnIndex = index;
        _sortAscending = true;
      }
    });
  }

  dynamic _sortValue(int index, Map<String, dynamic> row) {
    switch (index) {
      case 0:
        return row['module'] ?? 'Access Provider';
      case 1:
        return row['entityType'] ?? row['route'] ?? '-';
      case 2:
        return row['action'] ?? '-';
      case 3:
        return row['role'] ?? '-';
      case 4:
        return row['changedByUsername'] ?? row['changedByUserId'] ?? '-';
      case 5:
        return row['newAllowed'] is bool ? row['newAllowed'] : '-';
      case 6:
        if (row['details'] is Map) {
          return (row['details'] as Map).entries
              .map((entry) => '${entry.key}: ${entry.value}')
              .join(', ');
        }
        return '-';
      case 7:
      default:
        return row['changedAt'] ?? '';
    }
  }

  List<Map<String, dynamic>> get _sortedLogs {
    final index = _sortColumnIndex;
    if (index == null) return widget.logs;
    final sorted = [...widget.logs];
    sorted.sort((a, b) {
      final cmp = compareCellValues(_sortValue(index, a), _sortValue(index, b));
      return _sortAscending ? cmp : -cmp;
    });
    return sorted;
  }

  @override
  Widget build(BuildContext context) {
    final sortedLogs = _sortedLogs;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        border: Border.all(color: GridPalette.border),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Scrollbar(
        thumbVisibility: true,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: RefreshIndicator(
            onRefresh: () => context.read<AccessProvider>().loadAuditLogs(),
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              child: DarkDataTable(
                dataRowMinHeight: 56,
                dataRowMaxHeight: 64,
                columnSpacing: SizeConfig.scaleWidth(context, 28),
                border: TableBorder(
                  borderRadius: BorderRadius.all(Radius.circular(0)),
                  horizontalInside: BorderSide(
                    color: GridPalette.border,
                    width: 1,
                  ),
                ),
                columns: [
                  DataColumn(
                    label: SortableHeader(
                      label: 'Module',
                      isSorted: _sortColumnIndex == 0,
                      sortAscending: _sortAscending,
                      onTap: () => _toggleSort(0),
                    ),
                  ),
                  DataColumn(
                    label: SortableHeader(
                      label: 'Entity',
                      isSorted: _sortColumnIndex == 1,
                      sortAscending: _sortAscending,
                      onTap: () => _toggleSort(1),
                    ),
                  ),
                  DataColumn(
                    label: SortableHeader(
                      label: 'Action',
                      isSorted: _sortColumnIndex == 2,
                      sortAscending: _sortAscending,
                      onTap: () => _toggleSort(2),
                    ),
                  ),
                  DataColumn(
                    label: SortableHeader(
                      label: 'Role',
                      isSorted: _sortColumnIndex == 3,
                      sortAscending: _sortAscending,
                      onTap: () => _toggleSort(3),
                    ),
                  ),
                  DataColumn(
                    label: SortableHeader(
                      label: 'Username',
                      isSorted: _sortColumnIndex == 4,
                      sortAscending: _sortAscending,
                      onTap: () => _toggleSort(4),
                    ),
                  ),
                  DataColumn(
                    label: SortableHeader(
                      label: 'Change',
                      isSorted: _sortColumnIndex == 5,
                      sortAscending: _sortAscending,
                      onTap: () => _toggleSort(5),
                    ),
                  ),
                  DataColumn(
                    label: SortableHeader(
                      label: 'Details',
                      isSorted: _sortColumnIndex == 6,
                      sortAscending: _sortAscending,
                      onTap: () => _toggleSort(6),
                    ),
                  ),
                  DataColumn(
                    label: SortableHeader(
                      label: 'Changed At',
                      isSorted: _sortColumnIndex == 7,
                      sortAscending: _sortAscending,
                      onTap: () => _toggleSort(7),
                    ),
                  ),
                ],
                rows: sortedLogs
                    .map((row) {
                      final hasPermissionChange = row['oldAllowed'] is bool;
                      final enabled = row['newAllowed'] == true;
                      final username =
                          (row['changedByUsername'] ??
                                  row['changedByUserId'] ??
                                  '-')
                              .toString();
                      final details = row['details'] is Map
                          ? (row['details'] as Map).entries
                                .map((entry) => '${entry.key}: ${entry.value}')
                                .join(', ')
                          : '-';
                      return DataRow(
                        cells: [
                          DataCell(
                            Text(
                              (row['module'] ?? 'Access Provider').toString(),
                            ),
                          ),
                          DataCell(
                            Text(
                              (row['entityType'] ?? row['route'] ?? '-')
                                  .toString(),
                            ),
                          ),
                          DataCell(
                            Text(
                              (row['action'] ?? '-').toString().toUpperCase(),
                            ),
                          ),
                          DataCell(Text((row['role'] ?? '-').toString())),
                          DataCell(Text(username)),
                          DataCell(
                            hasPermissionChange
                                ? StatusBadge(
                                    label: enabled ? 'Enabled' : 'Disabled',
                                    color: enabled
                                        ? GridPalette.accent
                                        : GridPalette.danger,
                                    dot: true,
                                  )
                                : const Text('-'),
                          ),
                          DataCell(Text(details)),
                          DataCell(
                            Text(
                              _formatDateTime(
                                (row['changedAt'] ?? '').toString(),
                              ),
                            ),
                          ),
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
  }
}

String _formatDateTime(String raw) {
  if (raw.isEmpty) return 'Unknown time';
  final parsed = DateTime.tryParse(raw)?.toLocal();
  if (parsed == null) return raw;
  final date =
      '${parsed.year}-${parsed.month.toString().padLeft(2, '0')}-'
      '${parsed.day.toString().padLeft(2, '0')}';
  final time =
      '${parsed.hour.toString().padLeft(2, '0')}:${parsed.minute.toString().padLeft(2, '0')}';
  return '$date $time';
}
