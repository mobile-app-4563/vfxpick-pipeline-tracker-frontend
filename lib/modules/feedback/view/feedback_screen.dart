import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/utils/grid_filter_utils.dart';
import '../../../core/utils/size_config.dart';
import '../../../core/models/shot_model.dart';
import '../../../shared/widgets/custom_dropdown.dart';
import '../../../shared/widgets/custom_text_field.dart';
import '../../../shared/widgets/dynamic_data_table.dart';
import '../../../shared/widgets/filter_icon.dart';
import '../../../shared/widgets/glass_container.dart';
import '../../../shared/widgets/module_ui.dart';
import '../controller/feedback_controller.dart';
import '../../../core/models/domain_models.dart';
import '../../tasks/controller/tasks_controller.dart';

class FeedbackScreen extends StatefulWidget {
  const FeedbackScreen({super.key});

  @override
  State<FeedbackScreen> createState() => _FeedbackScreenState();
}

class _FeedbackScreenState extends State<FeedbackScreen> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  String _departmentFilter = '';
  final String _clientFilter = '';
  final String _showFilter = '';
  String _statusFilter = '';
  final String _artistFilter = '';
  final String _artistEtaFilter = '';
  String _supervisorStatusFilter = '';
  String _artistStatusFilter = '';
  bool _showCellBorders = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<FeedbackController>().init();
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  /// Compact labelled decoration for the toolbar dropdowns; the rest of the
  /// look comes from the page theme.
  InputDecoration _toolbarDecoration(String label) => InputDecoration(
    labelText: label,
    floatingLabelBehavior: FloatingLabelBehavior.always,
    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
  );

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<FeedbackController>();
    final rows = _buildTableRows(controller.feedbackShots);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: RefreshIndicator(
        onRefresh: controller.loadFeedbacks,
        child: ModulePage(
          scrollable: false,
          header: GridPageHeader(
            title: 'Client Feedback',
            icon: Icons.forum_outlined,
            subtitle: controller.isLoading && controller.feedbackShots.isEmpty
                ? 'Loading…'
                : _scopeLabel(controller),
            stats: controller.feedbackShots.isEmpty
                ? const []
                : _headerStats(controller.feedbackShots, rows.length),
          ),
          toolbar: _buildToolbar(context, controller),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ActiveFilterBar(
                filters: _activeFilters(),
                onClearAll: _clearLocalFilters,
              ),
              _buildLegend(),
              const SizedBox(height: 10),
              Expanded(child: _buildBody(context, controller, rows)),
            ],
          ),
        ),
      ),
    );
  }

  String _scopeLabel(FeedbackController controller) {
    final client = controller.clients
        .where((c) => c.clientId == controller.selectedClientId)
        .firstOrNull;
    final show = controller.shows
        .where((s) => s.showId == controller.selectedShowId)
        .firstOrNull;
    return [
      controller.selectedDepartment ?? 'All departments',
      client?.clientName ?? 'All clients',
      show?.showName ?? 'All shows',
      controller.selectedStatus ?? 'All statuses',
    ].join('  ·  ');
  }

  /// Live numbers for the page header.
  List<GridStat> _headerStats(List<ShotModel> shots, int shown) {
    var awaiting = 0;
    var hold = 0;
    var approved = 0;
    var noFeedback = 0;
    for (final s in shots) {
      final status = s.status.trim().toLowerCase();
      if (status.contains('awaiting')) awaiting++;
      if (status.contains('hold')) hold++;
      if (status.startsWith('approved')) approved++;
      if ((s.clientFeedback ?? '').trim().isEmpty) noFeedback++;
    }
    return [
      GridStat(
        label: shown == shots.length ? 'shots' : 'of ${shots.length} shown',
        value: '$shown',
        icon: Icons.movie_outlined,
      ),
      GridStat(
        label: 'awaiting approval',
        value: '$awaiting',
        icon: Icons.hourglass_top,
        color: awaiting > 0 ? GridPalette.warning : GridPalette.muted,
        highlight: awaiting > 0,
      ),
      GridStat(
        label: 'on hold',
        value: '$hold',
        icon: Icons.pause_circle_outline,
        color: hold > 0 ? GridPalette.danger : GridPalette.muted,
      ),
      GridStat(
        label: 'approved',
        value: '$approved',
        icon: Icons.verified_outlined,
        color: GridPalette.accent,
      ),
      if (noFeedback > 0)
        GridStat(
          label: 'without notes',
          value: '$noFeedback',
          icon: Icons.speaker_notes_off_outlined,
          color: GridPalette.info,
          tooltip: 'Shots with no client feedback text yet',
        ),
    ];
  }

  List<ActiveFilter> _activeFilters() => [
    if (_searchQuery.trim().isNotEmpty)
      ActiveFilter(
        label: 'Search',
        value: _searchQuery.trim(),
        onRemove: () => setState(() {
          _searchController.clear();
          _searchQuery = '';
        }),
      ),
    if (_departmentFilter.isNotEmpty)
      ActiveFilter(
        label: 'Department',
        value: _departmentFilter,
        onRemove: () => setState(() => _departmentFilter = ''),
      ),
    if (_statusFilter.isNotEmpty)
      ActiveFilter(
        label: 'Status',
        value: _statusFilter,
        onRemove: () => setState(() => _statusFilter = ''),
      ),
    if (_supervisorStatusFilter.isNotEmpty)
      ActiveFilter(
        label: 'Supervisor status',
        value: _supervisorStatusFilter,
        onRemove: () => setState(() => _supervisorStatusFilter = ''),
      ),
    if (_artistStatusFilter.isNotEmpty)
      ActiveFilter(
        label: 'Artist status',
        value: _artistStatusFilter,
        onRemove: () => setState(() => _artistStatusFilter = ''),
      ),
  ];

  void _clearLocalFilters() => setState(() {
    _searchController.clear();
    _searchQuery = '';
    _departmentFilter = '';
    _statusFilter = '';
    _supervisorStatusFilter = '';
    _artistStatusFilter = '';
  });

  Widget _buildToolbar(BuildContext context, FeedbackController controller) {
    final departmentItems = <String?>[null, ...controller.departments];
    final clientItems = <String?>[
      null,
      ...controller.clients.map((c) => c.clientId),
    ];
    final showItems = <String?>[null, ...controller.shows.map((s) => s.showId)];
    final statusItems = <String?>[null, ...AppConstants.shotStatuses];

    Widget dropdown({
      required String label,
      required String? value,
      required List<String?> items,
      required String Function(String?) itemLabel,
      required ValueChanged<String?> onChanged,
      double width = 170,
    }) {
      return SizedBox(
        width: width,
        child: DropdownButtonFormField<String?>(
          value: value,
          isExpanded: true,
          isDense: true,
          decoration: _toolbarDecoration(label),
          style: const TextStyle(fontSize: 13, color: GridPalette.text),
          items: items
              .map(
                (v) => DropdownMenuItem<String?>(
                  value: v,
                  child: Text(itemLabel(v), overflow: TextOverflow.ellipsis),
                ),
              )
              .toList(),
          onChanged: onChanged,
        ),
      );
    }

    return GridToolbar(
      groups: [
        GridToolbarGroup(
          children: [
            GridButton(
              icon: Icons.add,
              label: 'New feedback',
              kind: GridButtonKind.primary,
              onPressed: () => _showCreateFeedbackDialog(context, controller),
              tooltip: 'Create new feedback',
            ),
            GridButton(
              icon: Icons.refresh,
              label: 'Refresh',
              busy: controller.isLoading && controller.feedbackShots.isNotEmpty,
              onPressed: controller.loadFeedbacks,
            ),
          ],
        ),
        GridToolbarGroup(
          children: [
            dropdown(
              label: 'Department',
              value: controller.selectedDepartment,
              items: departmentItems,
              itemLabel: (d) => d ?? 'All Departments',
              onChanged: (value) async {
                controller.selectDepartment(value);
                await controller.loadFeedbacks();
              },
            ),
            dropdown(
              label: 'Client',
              value: controller.selectedClientId,
              items: clientItems,
              itemLabel: (id) => id == null
                  ? 'All Clients'
                  : controller.clients
                        .firstWhere((c) => c.clientId == id)
                        .clientName,
              onChanged: (value) async {
                await controller.selectClient(value);
                await controller.loadFeedbacks();
              },
            ),
          ],
        ),
        GridToolbarGroup(
          children: [
            dropdown(
              label: 'Show',
              value: controller.selectedShowId,
              items: showItems,
              itemLabel: (id) => id == null
                  ? 'All Shows'
                  : controller.shows.firstWhere((s) => s.showId == id).showName,
              onChanged: (value) async {
                controller.selectShow(value);
                await controller.loadFeedbacks();
              },
            ),
            dropdown(
              label: 'Shot Status',
              value: controller.selectedStatus,
              items: statusItems,
              itemLabel: (s) => s ?? 'All Status',
              onChanged: (value) async {
                controller.selectStatus(value);
                await controller.loadFeedbacks();
              },
            ),
          ],
        ),
        GridToolbarGroup(
          children: [
            ToolbarSearchField(
              controller: _searchController,
              hint: 'Search shot / show / client / feedback',
              width: 280,
              onChanged: (value) {
                setState(() => _searchQuery = value);
              },
            ),
            GridButton(
              icon: Icons.border_all,
              label: 'Cell borders',
              kind: GridButtonKind.toggle,
              selected: _showCellBorders,
              onPressed: () =>
                  setState(() => _showCellBorders = !_showCellBorders),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildLegend() {
    return const Padding(
      padding: EdgeInsets.only(top: 10),
      child: Row(
        children: [
          Icon(Icons.info_outline, size: 15, color: GridPalette.warning),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              'Updating shot status from this module notifies the concerned team automatically.',
              style: TextStyle(fontSize: 12, color: GridPalette.muted),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(
    BuildContext context,
    FeedbackController controller,
    List<Map<String, dynamic>> rows,
  ) {
    if (controller.isLoading && controller.feedbackShots.isEmpty) {
      return const GridLoadingState(message: 'Loading client feedback…');
    }

    if (controller.error != null && controller.feedbackShots.isEmpty) {
      return GridEmptyState(
        icon: Icons.error_outline,
        title: 'Unable to load feedback',
        message: controller.error!,
        color: GridPalette.danger,
        action: GridButton(
          icon: Icons.refresh,
          label: 'Retry',
          onPressed: controller.loadFeedbacks,
        ),
      );
    }

    if (rows.isEmpty) {
      return const GridEmptyState(
        icon: Icons.forum_outlined,
        title: 'No client feedback found',
        message: 'Try changing filters to find feedback entries.',
      );
    }

    return GlassContainer(
      padding: EdgeInsets.all(SizeConfig.scaleWidth(context, 8)),
      child: DynamicDataTable(
        showDesktopFilterButton: true,
        headingRowHeight: MediaQuery.of(context).size.height * 42 / 768,
        dataRowMinHeight: MediaQuery.of(context).size.height * 44 / 768,
        dataRowMaxHeight: MediaQuery.of(context).size.height * 56 / 768,
        showCellBorders: _showCellBorders,
        fields: [
          DynamicTableField(
            key: 'sno',
            label: 'S.No',
            width: SizeConfig.scaleWidth(context, 75),
            numeric: true,
            filterRequired: false,
          ),
          DynamicTableField(
            key: 'shotId',
            label: 'Shot ID',
            width: SizeConfig.scaleWidth(context, 120),
            filterRequired: false,
          ),
          // ── Actions column positioned early so it is always visible ──
          DynamicTableField(
            key: 'actions',
            label: 'Actions',
            width: SizeConfig.scaleWidth(context, 90),
            filterRequired: false,
            builder: (context, value, row, rowIndex) {
              final shot = row['shot'] as ShotModel;
              return IconButton(
                tooltip: 'Update feedback',
                constraints: BoxConstraints(
                  minWidth: SizeConfig.scaleWidth(context, 36),
                  minHeight: SizeConfig.scaleHeight(context, 36),
                ),
                padding: EdgeInsets.zero,
                icon: Icon(
                  Icons.edit_outlined,
                  size: SizeConfig.iconSize(context, 18),
                ),
                onPressed: controller.isSaving
                    ? null
                    : () => _openUpdateDialog(shot, controller),
              );
            },
          ),
          DynamicTableField(
            key: 'department',
            label: 'Department',
            width: SizeConfig.scaleWidth(context, 120),
            filterOptions: _buildOptions(
              controller.departments,
              _departmentFilter,
            ),
          ),
          DynamicTableField(
            key: 'status',
            label: 'Status',
            width: SizeConfig.scaleWidth(context, 130),
            filterOptions: _buildOptions(
              AppConstants.shotStatuses,
              _statusFilter,
            ),
            builder: (context, value, row, rowIndex) {
              final status = (value ?? '—').toString();
              return Align(
                alignment: Alignment.centerLeft,
                child: StatusBadge(
                  label: status,
                  color: _statusColor(status),
                  dot: true,
                ),
              );
            },
          ),
          DynamicTableField(
            key: 'artist',
            label: 'Artist',
            width: SizeConfig.scaleWidth(context, 140),
            filterRequired: false,
          ),
          DynamicTableField(
            key: 'artistBid',
            label: 'Artist Bid',
            width: SizeConfig.scaleWidth(context, 90),
            numeric: true,
            filterRequired: false,
          ),
          DynamicTableField(
            key: 'artistEta',
            label: 'Artist ETA',
            width: SizeConfig.scaleWidth(context, 110),
            filterRequired: false,
          ),
          DynamicTableField(
            key: 'supervisorStatus',
            label: 'Supervisor Status',
            width: SizeConfig.scaleWidth(context, 145),
            filterOptions: _buildOptions(
              AppConstants.supervisorStatuses,
              _supervisorStatusFilter,
            ),
          ),
          DynamicTableField(
            key: 'artistStatus',
            label: 'Artist Status',
            width: SizeConfig.scaleWidth(context, 130),
            filterOptions: _buildOptions(
              AppConstants.artistStatuses,
              _artistStatusFilter,
            ),
          ),
          DynamicTableField(
            key: 'feedback',
            label: 'Client Feedback',
            width: SizeConfig.scaleWidth(context, 230),
            filterRequired: false,
            builder: (context, value, row, rowIndex) {
              final feedback = (value ?? '—').toString();
              return Tooltip(
                message: feedback,
                child: SizedBox(
                  width: SizeConfig.scaleWidth(context, 220),
                  child: Text(
                    feedback,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              );
            },
          ),
        ],
        rows: rows,
        onFilterChanged: (fieldKey, value) {
          setState(() {
            final query = value is String ? value : value.toString();
            switch (fieldKey) {
              case 'department':
                _departmentFilter = query;
                break;
              case 'status':
                _statusFilter = query;
                break;
              case 'supervisorStatus':
                _supervisorStatusFilter = query;
                break;
              case 'artistStatus':
                _artistStatusFilter = query;
                break;
            }
          });
        },
      ),
    );
  }

  /// A shot's ``department`` may hold a single department or a
  /// comma-separated multi-department list (e.g. "Roto,Paint") — match when
  /// any part equals the selected department filter (case-insensitive).
  static bool _matchesDepartment(String? department, String selected) {
    final wanted = selected.trim().toLowerCase();
    if (wanted.isEmpty) return true;
    return (department ?? '')
        .split(',')
        .map((p) => p.trim().toLowerCase())
        .where((p) => p.isNotEmpty)
        .any((p) => p == wanted);
  }

  List<Map<String, dynamic>> _buildTableRows(List<ShotModel> shots) {
    final filtered = shots.where((shot) {
      final query = _searchQuery.trim().toLowerCase();
      if (query.isNotEmpty &&
          !gridTextContains(shot.clientName, query) &&
          !gridTextContains(shot.showName, query) &&
          !gridTextContains(shot.shotCode, query) &&
          !gridTextContains(shot.clientFeedback, query)) {
        return false;
      }

      if (_departmentFilter.isNotEmpty &&
          !_matchesDepartment(shot.department, _departmentFilter)) {
        return false;
      }
      if (_clientFilter.isNotEmpty &&
          !gridEqualsIgnoreCase(shot.clientName, _clientFilter)) {
        return false;
      }
      if (_showFilter.isNotEmpty &&
          !gridEqualsIgnoreCase(shot.showName, _showFilter)) {
        return false;
      }
      if (_statusFilter.isNotEmpty &&
          !gridEqualsIgnoreCase(shot.status, _statusFilter)) {
        return false;
      }
      if (_artistFilter.isNotEmpty &&
          !gridTextContains(shot.artistName ?? 'Unassigned', _artistFilter)) {
        return false;
      }
      if (_artistEtaFilter.isNotEmpty &&
          !gridTextContains(shot.artistEta, _artistEtaFilter)) {
        return false;
      }
      if (_supervisorStatusFilter.isNotEmpty &&
          !gridEqualsIgnoreCase(
            shot.supervisorStatus,
            _supervisorStatusFilter,
          )) {
        return false;
      }
      if (_artistStatusFilter.isNotEmpty &&
          !gridEqualsIgnoreCase(shot.artistStatus, _artistStatusFilter)) {
        return false;
      }

      return true;
    }).toList();

    return filtered
        .asMap()
        .entries
        .map((entry) {
          final shot = entry.value;
          final index = entry.key;
          return {
            'sno': index + 1,
            'shotId': shot.shotCode,
            'department': shot.department,
            'status': shot.status,
            'feedback': shot.clientFeedback ?? '—',
            'artist': shot.artistName ?? 'Unassigned',
            'artistBid': shot.artistBid.toStringAsFixed(1),
            'artistEta': _fmtDate(shot.artistEta),
            'supervisorStatus': shot.supervisorStatus ?? '—',
            'artistStatus': shot.artistStatus,
            'shot': shot,
          };
        })
        .toList(growable: false);
  }

  String _fmtDate(DateTime? d) => d == null
      ? '—'
      : '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  List<FilterOption> _buildOptions(List<String> items, String currentValue) {
    final options = <String>{
      if (currentValue.isNotEmpty) currentValue,
      ...items.where((item) => item.isNotEmpty),
    };
    return options
        .map(
          (item) => FilterOption(
            label: item,
            value: item,
            isSelected: item == currentValue,
          ),
        )
        .toList();
  }

  Color _statusColor(String status) {
    switch (status) {
      case 'Approved':
      case 'Approved Internal':
        return GridPalette.accent;
      case 'Awaiting Approval':
        return GridPalette.warning;
      case 'Hold':
        return GridPalette.danger;
      default:
        return GridPalette.muted;
    }
  }

  Future<void> _openUpdateDialog(
    ShotModel shot,
    FeedbackController controller,
  ) async {
    final status = ValueNotifier<String>(shot.status);
    final feedbackText = TextEditingController(text: shot.clientFeedback ?? '');

    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Update Client Feedback'),
          content: SizedBox(
            width: SizeConfig.scaleWidth(context, 420),
            child: ValueListenableBuilder<String>(
              valueListenable: status,
              builder: (context, currentStatus, child) {
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  spacing: SizeConfig.scaleHeight(context, 12),
                  children: [
                    CustomDropdown<String>(
                      labelText: 'Shot Status',
                      value: currentStatus,
                      items: AppConstants.shotStatuses,
                      onChanged: (value) {
                        if (value != null) status.value = value;
                      },
                      itemToString: (item) => item,
                    ),
                    CustomTextField(
                      controller: feedbackText,
                      labelText: 'Client Feedback',
                      hintText: 'Enter latest client feedback',
                      maxLines: 4,
                    ),
                  ],
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Save'),
            ),
          ],
        );
      },
    );

    if (saved != true || !mounted) {
      feedbackText.dispose();
      status.dispose();
      return;
    }

    final error = await controller.updateFeedbackEntry(
      shot.shotId,
      status: status.value,
      clientFeedback: feedbackText.text.trim(),
    );

    feedbackText.dispose();
    status.dispose();

    if (!mounted) return;
    if (error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error), backgroundColor: AppColors.priorityHigh),
      );
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Feedback updated. Concerned team has been notified.'),
      ),
    );
  }

  Future<void> _showCreateFeedbackDialog(
    BuildContext context,
    FeedbackController controller,
  ) async {
    String? selectedClientId;
    String? selectedShowId;
    String? selectedDepartment;
    String? selectedStatus = 'Awaiting Approval';
    List<ShowModel> showsList = [];
    bool isShowsLoading = false;

    final shotIdController = TextEditingController();
    final feedbackController = TextEditingController();

    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext2, setState) {
          return AlertDialog(
            title: const Text('Create Client Feedback'),
            content: SizedBox(
              width: SizeConfig.scaleWidth(context, 500),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Client',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    SizedBox(height: SizeConfig.scaleHeight(dialogContext2, 6)),
                    DropdownButtonFormField<String>(
                      isExpanded: true,
                      value: selectedClientId,
                      hint: const Text('Select Client'),
                      decoration: const InputDecoration(
                        border: OutlineInputBorder(),
                      ),
                      items: controller.clients
                          .map(
                            (client) => DropdownMenuItem<String>(
                              value: client.clientId,
                              child: Text(client.clientName),
                            ),
                          )
                          .toList(),
                      onChanged: (value) async {
                        if (value == null) return;
                        setState(() {
                          selectedClientId = value;
                          selectedShowId = null;
                          showsList = [];
                          isShowsLoading = true;
                        });
                        final shows = await controller.getShowsForClient(value);
                        setState(() {
                          showsList = shows;
                          isShowsLoading = false;
                        });
                      },
                    ),
                    SizedBox(
                      height: SizeConfig.scaleHeight(dialogContext2, 12),
                    ),

                    Text('Show', style: TextStyle(fontWeight: FontWeight.bold)),
                    SizedBox(height: SizeConfig.scaleHeight(dialogContext2, 6)),
                    DropdownButtonFormField<String>(
                      isExpanded: true,
                      value: selectedShowId,
                      hint: isShowsLoading
                          ? const Text('Loading shows...')
                          : const Text('Select Show'),
                      decoration: const InputDecoration(
                        border: OutlineInputBorder(),
                      ),
                      items: showsList
                          .map(
                            (show) => DropdownMenuItem<String>(
                              value: show.showId,
                              child: Text(show.showName),
                            ),
                          )
                          .toList(),
                      onChanged: (value) {
                        setState(() {
                          selectedShowId = value;
                        });
                      },
                    ),
                    SizedBox(
                      height: SizeConfig.scaleHeight(dialogContext2, 12),
                    ),

                    Text(
                      'Department',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    SizedBox(height: SizeConfig.scaleHeight(dialogContext2, 6)),
                    DropdownButtonFormField<String>(
                      isExpanded: true,
                      value: selectedDepartment,
                      hint: const Text('Select Department'),
                      decoration: const InputDecoration(
                        border: OutlineInputBorder(),
                      ),
                      items: controller.departments
                          .map(
                            (dept) => DropdownMenuItem<String>(
                              value: dept,
                              child: Text(dept),
                            ),
                          )
                          .toList(),
                      onChanged: (value) {
                        setState(() {
                          selectedDepartment = value;
                        });
                      },
                    ),
                    SizedBox(
                      height: SizeConfig.scaleHeight(dialogContext2, 12),
                    ),

                    Text(
                      'Shot ID',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    SizedBox(height: SizeConfig.scaleHeight(dialogContext2, 6)),
                    TextField(
                      controller: shotIdController,
                      decoration: const InputDecoration(
                        border: OutlineInputBorder(),
                        hintText: 'Enter Shot ID (e.g. S01_shot10)',
                      ),
                    ),
                    SizedBox(
                      height: SizeConfig.scaleHeight(dialogContext2, 12),
                    ),

                    Text(
                      'Status',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    SizedBox(height: SizeConfig.scaleHeight(dialogContext2, 6)),
                    DropdownButtonFormField<String>(
                      isExpanded: true,
                      value: selectedStatus,
                      hint: const Text('Select Status'),
                      decoration: const InputDecoration(
                        border: OutlineInputBorder(),
                      ),
                      items: AppConstants.shotStatuses
                          .map(
                            (status) => DropdownMenuItem<String>(
                              value: status,
                              child: Text(status),
                            ),
                          )
                          .toList(),
                      onChanged: (value) {
                        setState(() {
                          selectedStatus = value;
                        });
                      },
                    ),
                    SizedBox(
                      height: SizeConfig.scaleHeight(dialogContext2, 12),
                    ),

                    Text(
                      'Client Feedback',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    SizedBox(height: SizeConfig.scaleHeight(dialogContext2, 6)),
                    TextField(
                      controller: feedbackController,
                      minLines: 3,
                      maxLines: 5,
                      decoration: InputDecoration(
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.all(
                            Radius.circular(
                              SizeConfig.scaleWidth(dialogContext2, 2),
                            ),
                          ),
                        ),
                        hintText: 'Enter client feedback...',
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              ElevatedButton(
                onPressed: () {
                  if (selectedClientId == null ||
                      selectedShowId == null ||
                      selectedDepartment == null ||
                      shotIdController.text.trim().isEmpty ||
                      selectedStatus == null ||
                      feedbackController.text.trim().isEmpty) {
                    ScaffoldMessenger.of(dialogContext).showSnackBar(
                      const SnackBar(content: Text('Please fill all fields')),
                    );
                    return;
                  }
                  Navigator.pop(dialogContext, true);
                },
                child: const Text('Save'),
              ),
            ],
          );
        },
      ),
    );

    if (saved != true ||
        selectedShowId == null ||
        selectedDepartment == null ||
        shotIdController.text.trim().isEmpty ||
        selectedStatus == null ||
        feedbackController.text.trim().isEmpty) {
      shotIdController.dispose();
      feedbackController.dispose();
      return;
    }

    try {
      final error = await controller.createFeedbackShot(
        showId: selectedShowId!,
        department: selectedDepartment!,
        shotCode: shotIdController.text.trim(),
        status: selectedStatus!,
        clientFeedback: feedbackController.text.trim(),
      );

      if (error != null) {
        if (context.mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('Error: $error')));
        }
      } else {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Feedback saved successfully')),
          );
          try {
            Provider.of<TaskController>(context, listen: false).loadShots();
          } catch (e) {
            debugPrint('Failed to refresh TaskController: $e');
          }
        }
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Error saving feedback: $e')));
      }
    } finally {
      shotIdController.dispose();
      feedbackController.dispose();
    }
  }
}
