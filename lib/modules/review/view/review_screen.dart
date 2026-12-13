import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:file_saver/file_saver.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/utils/size_config.dart';
import '../../../shared/widgets/dynamic_data_table.dart';
import '../../../shared/widgets/module_ui.dart';
import '../../auth/controller/auth_controller.dart';
import '../controller/review_controller.dart';

class ReviewScreen extends StatefulWidget {
  const ReviewScreen({super.key});

  @override
  State<ReviewScreen> createState() => _ReviewScreenState();
}

class _ReviewScreenState extends State<ReviewScreen> {
  String _department = AppConstants.pipelineDepartments.first;
  List<String> _accessibleDepartments = AppConstants.pipelineDepartments;
  bool _exportingDept = false;
  bool _exportingIndividual = false;
  bool _expandDepartment = false;
  bool _expandIndividual = false;
  bool _showCellBorders = true;
  DateTime? _startDate;
  DateTime? _endDate;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final user = context.read<AuthController>().currentUser;
      final query = GoRouterState.of(context).uri.queryParameters;
      final dashboardDept = query['department'];
      final departments = AppConstants.accessiblePipelineDepartments(
        role: user?.role,
        department: user?.department,
      );
      _accessibleDepartments = departments.isEmpty
          ? AppConstants.pipelineDepartments
          : departments;

      if (dashboardDept != null &&
          _accessibleDepartments.contains(dashboardDept)) {
        _department = dashboardDept;
      } else {
        _department = _accessibleDepartments.first;
      }
      _reload();
      if (mounted) setState(() {});
    });
  }

  void _reload() {
    final controller = context.read<ReviewController>();
    controller.loadDepartmentReview(
      _department,
      startDate: _startDate != null ? _apiDate(_startDate!) : null,
      endDate: _endDate != null ? _apiDate(_endDate!) : null,
    );
    controller.loadIndividualReview(
      startDate: _startDate != null ? _apiDate(_startDate!) : null,
      endDate: _endDate != null ? _apiDate(_endDate!) : null,
    );
  }

  Future<void> _pickDate({required bool isStart}) async {
    final initial = isStart
        ? (_startDate ?? DateTime.now())
        : (_endDate ?? _startDate ?? DateTime.now());
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked == null) return;
    setState(() {
      if (isStart) {
        _startDate = picked;
        if (_endDate != null && _endDate!.isBefore(_startDate!)) {
          _endDate = _startDate;
        }
      } else {
        _endDate = picked;
        if (_startDate != null && _endDate!.isBefore(_startDate!)) {
          _startDate = _endDate;
        }
      }
    });
    _reload();
  }

  Future<void> _exportDept() async {
    final controller = context.read<ReviewController>();
    setState(() => _exportingDept = true);
    try {
      final (fileName, bytes) = await controller.exportDepartmentReview(
        _department,
        startDate: _startDate != null ? _apiDate(_startDate!) : null,
        endDate: _endDate != null ? _apiDate(_endDate!) : null,
      );
      await _downloadXlsx(fileName, bytes);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Downloaded: $fileName')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Export failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _exportingDept = false);
    }
  }

  Future<void> _exportIndividual() async {
    final controller = context.read<ReviewController>();
    setState(() => _exportingIndividual = true);
    try {
      final (fileName, bytes) = await controller.exportIndividualReview(
        startDate: _startDate != null ? _apiDate(_startDate!) : null,
        endDate: _endDate != null ? _apiDate(_endDate!) : null,
      );
      await _downloadXlsx(fileName, bytes);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Downloaded: $fileName')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Export failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _exportingIndividual = false);
    }
  }

  Future<void> _downloadXlsx(String fileName, Uint8List bytes) {
    final dot = fileName.lastIndexOf('.');
    final name = dot > 0 ? fileName.substring(0, dot) : fileName;
    return FileSaver.instance.saveFile(
      name: name,
      bytes: bytes,
      fileExtension: 'xlsx',
      mimeType: MimeType.microsoftExcel,
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<ReviewController>();

    return ModulePage(
      maxWidth: 1100,
      header: GridPageHeader(
        title: 'Review',
        icon: Icons.insights_outlined,
        subtitle: '$_department  ·  ${_rangeLabel()}',
        stats: _headerStats(controller),
      ),
      toolbar: _toolbar(controller),
      child: controller.isLoading
          ? const SizedBox(
              height: 360,
              child: GridLoadingState(message: 'Loading review…'),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _deptReview(context, controller),
                const SizedBox(height: 16),
                _individualReview(context, controller),
              ],
            ),
    );
  }

  String _rangeLabel() {
    if (_startDate == null && _endDate == null) return 'All dates';
    return '${_startDate == null ? '…' : _fmt(_startDate!)} – '
        '${_endDate == null ? '…' : _fmt(_endDate!)}';
  }

  /// Live numbers for the page header.
  List<GridStat> _headerStats(ReviewController controller) {
    final d = controller.departmentReview;
    final i = controller.individualReview;
    if (controller.isLoading && d == null && i == null) return const [];
    return [
      if (d != null) ...[
        GridStat(
          label: 'shows',
          value: '${d.totalShows}',
          icon: Icons.movie_filter_outlined,
        ),
        GridStat(
          label: 'dept shots',
          value: '${d.totalShots}',
          icon: Icons.movie_outlined,
          color: GridPalette.info,
        ),
        GridStat(
          label: 'dept mandays',
          value: d.totalMandays.toStringAsFixed(1),
          icon: Icons.timelapse,
          color: GridPalette.accent,
        ),
      ],
      if (i != null) ...[
        GridStat(
          label: 'my shots',
          value: '${i.shotsWorked}',
          icon: Icons.person_outline,
          color: GridPalette.info,
        ),
        GridStat(
          label: 'my mandays',
          value: i.mandaysDelivered.toStringAsFixed(1),
          icon: Icons.emoji_events_outlined,
          color: GridPalette.accent,
          highlight: true,
        ),
      ],
    ];
  }

  Widget _toolbar(ReviewController controller) {
    final hasRange = _startDate != null || _endDate != null;
    return GridToolbar(
      groups: [
        GridToolbarGroup(
          children: [
            if (_accessibleDepartments.length <= 8)
              // Bounded so the tabs scroll sideways on narrow windows.
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: (MediaQuery.sizeOf(context).width - 120).clamp(
                    200.0,
                    760.0,
                  ),
                ),
                child: SegmentTabs(
                  labels: _accessibleDepartments,
                  selected: _accessibleDepartments
                      .indexOf(_department)
                      .clamp(0, _accessibleDepartments.length - 1),
                  onSelected: (i) {
                    final v = _accessibleDepartments[i];
                    if (v == _department) return;
                    setState(() => _department = v);
                    _reload();
                  },
                ),
              )
            else
              SizedBox(
                width: 180,
                child: DropdownButtonFormField<String>(
                  key: ValueKey(_department),
                  initialValue: _department,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Department',
                    floatingLabelBehavior: FloatingLabelBehavior.always,
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 9,
                    ),
                  ),
                  items: _accessibleDepartments
                      .map((d) => DropdownMenuItem(value: d, child: Text(d)))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) {
                      setState(() => _department = v);
                      _reload();
                    }
                  },
                ),
              ),
          ],
        ),
        GridToolbarGroup(
          children: [
            GridButton(
              icon: Icons.date_range_outlined,
              label: _startDate == null ? 'Start date' : _fmt(_startDate!),
              kind: GridButtonKind.toggle,
              selected: _startDate != null,
              onPressed: () => _pickDate(isStart: true),
            ),
            GridButton(
              icon: Icons.event_outlined,
              label: _endDate == null ? 'End date' : _fmt(_endDate!),
              kind: GridButtonKind.toggle,
              selected: _endDate != null,
              onPressed: () => _pickDate(isStart: false),
            ),
            if (hasRange)
              TextButton(
                onPressed: () {
                  setState(() {
                    _startDate = null;
                    _endDate = null;
                  });
                  _reload();
                },
                child: const Text('Clear range'),
              ),
          ],
        ),
        GridToolbarGroup(
          children: [
            GridButton(
              icon: Icons.border_all,
              label: 'Cell borders',
              kind: GridButtonKind.toggle,
              selected: _showCellBorders,
              onPressed: () =>
                  setState(() => _showCellBorders = !_showCellBorders),
            ),
            GridButton(
              icon: Icons.refresh,
              label: 'Refresh',
              busy: controller.isLoading,
              onPressed: _reload,
            ),
          ],
        ),
      ],
    );
  }

  Widget _detailsToggle({
    required bool expanded,
    required VoidCallback onPressed,
  }) {
    return GridButton(
      icon: expanded ? Icons.unfold_less : Icons.unfold_more,
      label: expanded ? 'Hide details' : 'Details',
      kind: GridButtonKind.toggle,
      selected: expanded,
      onPressed: onPressed,
    );
  }

  Widget _noData() => const Padding(
    padding: EdgeInsets.symmetric(vertical: 8),
    child: Text(
      'No data',
      style: TextStyle(fontSize: 13, color: GridPalette.muted),
    ),
  );

  Widget _detailsHeading() => const Padding(
    padding: EdgeInsets.only(top: 16, bottom: 8),
    child: Text(
      'MANDAYS DETAILS',
      style: TextStyle(
        fontSize: 11.5,
        letterSpacing: 0.6,
        fontWeight: FontWeight.w700,
        color: GridPalette.muted,
      ),
    ),
  );

  Widget _emptyDetails() => const Padding(
    padding: EdgeInsets.all(12),
    child: Text(
      'No detail rows for selected range.',
      style: TextStyle(fontSize: 13, color: GridPalette.muted),
    ),
  );

  Widget _deptReview(BuildContext context, ReviewController controller) {
    final r = controller.departmentReview;
    return SectionCard(
      title: 'Department Review',
      subtitle: '$_department department output',
      icon: Icons.groups_2_outlined,
      actions: [
        if (r != null) ...[
          _detailsToggle(
            expanded: _expandDepartment,
            onPressed: () =>
                setState(() => _expandDepartment = !_expandDepartment),
          ),
          const SizedBox(width: 6),
        ],
        GridButton(
          icon: Icons.download,
          label: 'Export XLSX',
          kind: GridButtonKind.primary,
          busy: _exportingDept,
          onPressed: r == null ? null : _exportDept,
        ),
      ],
      child: r == null
          ? _noData()
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    _stat('Shows', '${r.totalShows}', Icons.movie_filter_outlined),
                    _stat('Shots', '${r.totalShots}', Icons.movie_outlined),
                    _stat(
                      'Mandays',
                      r.totalMandays.toStringAsFixed(1),
                      Icons.timelapse,
                    ),
                  ],
                ),
                AnimatedSize(
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeInOutCubic,
                  alignment: Alignment.topCenter,
                  child: _expandDepartment
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _detailsHeading(),
                            DynamicDataTable(
                              showCellBorders: _showCellBorders,
                              fields: [
                                DynamicTableField(
                                  key: 'clientNo',
                                  label: 'Client No',
                                  width: SizeConfig.scaleWidth(context, 110),
                                  filterRequired: false,
                                ),
                                DynamicTableField(
                                  key: 'show',
                                  label: 'Show',
                                  width: SizeConfig.scaleWidth(context, 160),
                                  filterRequired: false,
                                ),
                                DynamicTableField(
                                  key: 'shot',
                                  label: 'Shot',
                                  width: SizeConfig.scaleWidth(context, 130),
                                  filterRequired: false,
                                ),
                                DynamicTableField(
                                  key: 'date',
                                  label: 'Date',
                                  width: SizeConfig.scaleWidth(context, 110),
                                  filterRequired: false,
                                ),
                                DynamicTableField(
                                  key: 'mandays',
                                  label: 'Mandays',
                                  width: SizeConfig.scaleWidth(context, 100),
                                  numeric: true,
                                  filterRequired: false,
                                ),
                                DynamicTableField(
                                  key: 'artist',
                                  label: 'Artist',
                                  width: SizeConfig.scaleWidth(context, 120),
                                  filterRequired: false,
                                ),
                                DynamicTableField(
                                  key: 'clientFeedback',
                                  label: 'Client Feedback',
                                  width: SizeConfig.scaleWidth(context, 220),
                                  filterRequired: false,
                                ),
                              ],
                              rows: r.detailRows
                                  .map(
                                    (e) => <String, dynamic>{
                                      'clientNo': e.clientNo,
                                      'show': e.show,
                                      'shot': e.shot,
                                      'date': e.date != null
                                          ? _fmt(e.date!)
                                          : '—',
                                      'mandays': e.mandays.toStringAsFixed(1),
                                      'artist': e.artist,
                                      'clientFeedback': e.clientFeedback,
                                    },
                                  )
                                  .toList(growable: false),
                              empty: _emptyDetails(),
                            ),
                          ],
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            ),
    );
  }

  Widget _individualReview(BuildContext context, ReviewController controller) {
    final r = controller.individualReview;
    return SectionCard(
      title: 'My Review',
      subtitle: r == null || r.name.isEmpty ? 'Your delivered work' : r.name,
      icon: Icons.person_outline,
      iconColor: GridPalette.info,
      actions: [
        if (r != null) ...[
          _detailsToggle(
            expanded: _expandIndividual,
            onPressed: () =>
                setState(() => _expandIndividual = !_expandIndividual),
          ),
          const SizedBox(width: 6),
        ],
        GridButton(
          icon: Icons.download,
          label: 'Export XLSX',
          kind: GridButtonKind.primary,
          busy: _exportingIndividual,
          onPressed: r == null ? null : _exportIndividual,
        ),
      ],
      child: r == null
          ? _noData()
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    _stat('Name', r.name, Icons.badge_outlined),
                    _stat('Shots worked', '${r.shotsWorked}', Icons.movie_outlined),
                    _stat(
                      'Mandays',
                      r.mandaysDelivered.toStringAsFixed(1),
                      Icons.timelapse,
                    ),
                  ],
                ),
                AnimatedSize(
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeInOutCubic,
                  alignment: Alignment.topCenter,
                  child: _expandIndividual
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _detailsHeading(),
                            DynamicDataTable(
                              showCellBorders: _showCellBorders,
                              fields: [
                                DynamicTableField(
                                  key: 'clientNo',
                                  label: 'Client No',
                                  width: SizeConfig.scaleWidth(context, 110),
                                  filterRequired: false,
                                ),
                                DynamicTableField(
                                  key: 'show',
                                  label: 'Show',
                                  width: SizeConfig.scaleWidth(context, 160),
                                  filterRequired: false,
                                ),
                                DynamicTableField(
                                  key: 'shot',
                                  label: 'Shot',
                                  width: SizeConfig.scaleWidth(context, 130),
                                  filterRequired: false,
                                ),
                                DynamicTableField(
                                  key: 'date',
                                  label: 'Date',
                                  width: SizeConfig.scaleWidth(context, 110),
                                  filterRequired: false,
                                ),
                                DynamicTableField(
                                  key: 'mandays',
                                  label: 'Mandays',
                                  width: SizeConfig.scaleWidth(context, 100),
                                  numeric: true,
                                  filterRequired: false,
                                ),
                                DynamicTableField(
                                  key: 'artistStatus',
                                  label: 'Artist Status',
                                  width: SizeConfig.scaleWidth(context, 130),
                                  filterRequired: false,
                                ),
                                DynamicTableField(
                                  key: 'clientFeedback',
                                  label: 'Client Feedback',
                                  width: SizeConfig.scaleWidth(context, 220),
                                  filterRequired: false,
                                ),
                              ],
                              rows: r.detailRows
                                  .map(
                                    (e) => <String, dynamic>{
                                      'clientNo': e.clientNo,
                                      'show': e.show,
                                      'shot': e.shot,
                                      'date': e.date != null
                                          ? _fmt(e.date!)
                                          : '—',
                                      'mandays': e.mandays.toStringAsFixed(1),
                                      'artistStatus': e.artistStatus,
                                      'clientFeedback': e.clientFeedback,
                                    },
                                  )
                                  .toList(growable: false),
                              empty: _emptyDetails(),
                            ),
                          ],
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            ),
    );
  }

  /// One metric tile inside a review section.
  Widget _stat(String label, String value, IconData icon) {
    return Container(
      constraints: const BoxConstraints(minWidth: 150),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: GridPalette.surfaceRaised,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: GridPalette.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: GridPalette.accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, size: 17, color: GridPalette.accent),
          ),
          const SizedBox(width: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                value.isEmpty ? '—' : value,
                style: const TextStyle(
                  color: GridPalette.text,
                  fontWeight: FontWeight.w700,
                  fontSize: 18,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              Text(
                label,
                style: const TextStyle(fontSize: 12, color: GridPalette.muted),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _fmt(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';

  String _apiDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}
