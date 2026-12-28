import 'dart:typed_data';

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:file_saver/file_saver.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/utils/grid_filter_utils.dart';
import '../../../core/utils/size_config.dart';
import '../../../shared/widgets/dynamic_data_table.dart';
import '../../../shared/widgets/module_ui.dart';
import '../../auth/controller/auth_controller.dart';
import '../controller/reports_controller.dart';
import 'team_trend_card.dart';

class ReportsScreen extends StatefulWidget {
  const ReportsScreen({super.key});

  @override
  State<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends State<ReportsScreen> {
  String _department = AppConstants.pipelineDepartments.first;
  List<String> _accessibleDepartments = AppConstants.pipelineDepartments;
  bool _exporting = false;
  bool _showCellBorders = true;
  String _clientNoFilter = '';
  String _showFilter = '';
  String _shotFilter = '';
  String _dateFilter = '';
  String _mandaysFilter = '';
  String _feedbackFilter = '';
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
      _reload(context.read<ReportController>());
      if (mounted) setState(() {});
    });
  }

  void _reload(ReportController controller) {
    controller.loadReport(
      _department,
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
    if (!mounted) return;
    final controller = context.read<ReportController>();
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
    _reload(controller);
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<ReportController>();
    return ModulePage(
      header: GridPageHeader(
        title: 'Reports',
        icon: Icons.analytics_outlined,
        subtitle: controller.isLoading
            ? 'Loading…'
            : '$_department  ·  ${_rangeLabel()}',
        stats: controller.isLoading || controller.items.isEmpty
            ? const []
            : _headerStats(controller),
      ),
      toolbar: _toolbar(context, controller),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const TeamTrendCard(),
          const SizedBox(height: 16),
          if (controller.isLoading)
            const SizedBox(
              height: 420,
              child: GridLoadingState(message: 'Loading report…'),
            )
          else ...[
            if (controller.items.isNotEmpty) ...[
              _mandaysChart(context, controller),
              const SizedBox(height: 16),
            ],
            _table(context, controller),
          ],
        ],
      ),
    );
  }

  String _rangeLabel() {
    if (_startDate == null && _endDate == null) return 'All dates';
    final from = _startDate == null ? '…' : _fmt(_startDate!);
    final to = _endDate == null ? '…' : _fmt(_endDate!);
    return '$from – $to';
  }

  /// Live numbers for the page header.
  List<GridStat> _headerStats(ReportController controller) {
    final items = controller.items;
    final totalMandays = items.fold<double>(0, (sum, r) => sum + r.mandays);
    final uniqueShows = items.map((r) => r.show).toSet().length;
    final uniqueShots = items.map((r) => r.shotId).toSet().length;
    var completed = 0.0;
    var inProgress = 0.0;
    var withFeedback = 0;
    for (final r in items) {
      if (r.progress == 'Completed') completed += r.mandays;
      if (r.progress == 'In Progress') inProgress += r.mandays;
      if ((r.clientFeedback ?? '').trim().isNotEmpty) withFeedback++;
    }
    return [
      GridStat(
        label: 'rows',
        value: '${items.length}',
        icon: Icons.table_rows_outlined,
      ),
      GridStat(
        label: uniqueShows == 1 ? 'show' : 'shows',
        value: '$uniqueShows',
        icon: Icons.movie_outlined,
        color: GridPalette.info,
        tooltip: '$uniqueShots distinct shot(s)',
      ),
      GridStat(
        label: 'mandays',
        value: totalMandays.toStringAsFixed(1),
        icon: Icons.timer_outlined,
        color: GridPalette.accent,
        highlight: true,
      ),
      GridStat(
        label: 'md completed',
        value: completed.toStringAsFixed(1),
        icon: Icons.check_circle_outline,
        color: GridPalette.accent,
      ),
      GridStat(
        label: 'md in progress',
        value: inProgress.toStringAsFixed(1),
        icon: Icons.play_circle_outline,
        color: inProgress > 0 ? GridPalette.warning : GridPalette.muted,
      ),
      GridStat(
        label: 'with feedback',
        value: '$withFeedback',
        icon: Icons.feedback_outlined,
        tooltip: 'Rows that carry client feedback',
      ),
    ];
  }

  Widget _toolbar(BuildContext context, ReportController controller) {
    final departmentIndex = _accessibleDepartments.indexOf(_department);
    final hasRange = _startDate != null || _endDate != null;
    return GridToolbar(
      groups: [
        // Placed directly in the toolbar (not a GridToolbarGroup) so its
        // horizontal scroller gets a bounded width.
        SegmentTabs(
          labels: _accessibleDepartments,
          selected: departmentIndex < 0 ? 0 : departmentIndex,
          onSelected: (i) {
            final v = _accessibleDepartments[i];
            if (v == _department) return;
            setState(() => _department = v);
            _reload(controller);
          },
        ),
        GridToolbarGroup(
          children: [
            GridButton(
              icon: Icons.date_range_outlined,
              label: _startDate == null ? 'Start Date' : _fmt(_startDate!),
              kind: GridButtonKind.toggle,
              selected: _startDate != null,
              onPressed: () => _pickDate(isStart: true),
            ),
            GridButton(
              icon: Icons.event_outlined,
              label: _endDate == null ? 'End Date' : _fmt(_endDate!),
              kind: GridButtonKind.toggle,
              selected: _endDate != null,
              onPressed: () => _pickDate(isStart: false),
            ),
            if (hasRange)
              GridButton(
                icon: Icons.close,
                label: 'Clear Range',
                onPressed: () {
                  setState(() {
                    _startDate = null;
                    _endDate = null;
                  });
                  _reload(controller);
                },
              ),
          ],
        ),
        GridToolbarGroup(
          children: [
            GridButton(
              icon: Icons.border_all,
              label: 'Cell Borders',
              kind: GridButtonKind.toggle,
              selected: _showCellBorders,
              onPressed: () =>
                  setState(() => _showCellBorders = !_showCellBorders),
            ),
            GridButton(
              icon: Icons.download,
              label: 'Export XLSX',
              kind: GridButtonKind.primary,
              busy: _exporting,
              onPressed: _exporting ? null : _export,
            ),
          ],
        ),
      ],
    );
  }

  Widget _table(BuildContext context, ReportController controller) {
    if (controller.items.isEmpty) {
      return const SizedBox(
        height: 340,
        child: GridEmptyState(
          icon: Icons.analytics_outlined,
          title: 'No report data',
          message: 'No shots were delivered for the selected period.',
        ),
      );
    }

    // Case-insensitive + date-aware matching (see grid_filter_utils).
    bool contains(dynamic value, String query) =>
        gridTextContains(value, query);

    final rows = controller.items
        .map(
          (item) => <String, dynamic>{
            'clientNo': item.clientNo,
            'show': item.show,
            'shot': item.shotId,
            'date': item.date != null ? _fmt(item.date!) : '—',
            'mandays': item.mandays.toStringAsFixed(1),
            'feedback': item.clientFeedback ?? '—',
          },
        )
        .toList(growable: false);

    final filteredRows = rows
        .where((row) {
          return contains(row['clientNo'], _clientNoFilter) &&
              contains(row['show'], _showFilter) &&
              contains(row['shot'], _shotFilter) &&
              contains(row['date'], _dateFilter) &&
              contains(row['mandays'], _mandaysFilter) &&
              contains(row['feedback'], _feedbackFilter);
        })
        .toList(growable: false);

    return SectionCard(
      title: 'Delivered shots',
      subtitle: filteredRows.length == rows.length
          ? '${rows.length} row(s)'
          : '${filteredRows.length} of ${rows.length} row(s) shown',
      icon: Icons.table_rows_outlined,
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DynamicDataTable(
            showDesktopFilterButton: true,
            showCellBorders: _showCellBorders,
            fields: [
              DynamicTableField(
                key: 'clientNo',
                label: 'Client No',
                width: SizeConfig.scaleWidth(context, 120),
              ),
              DynamicTableField(
                key: 'show',
                label: 'Show',
                width: SizeConfig.scaleWidth(context, 160),
              ),
              DynamicTableField(
                key: 'shot',
                label: 'Shot',
                width: SizeConfig.scaleWidth(context, 120),
              ),
              DynamicTableField(
                key: 'date',
                label: 'Date',
                width: SizeConfig.scaleWidth(context, 120),
              ),
              DynamicTableField(
                key: 'mandays',
                label: 'Mandays',
                width: SizeConfig.scaleWidth(context, 110),
                numeric: true,
              ),
              DynamicTableField(
                key: 'feedback',
                label: 'Client Feedback',
                width: SizeConfig.scaleWidth(context, 220),
              ),
            ],
            rows: filteredRows,
            onFilterChanged: (fieldKey, value) {
              final filter = (value ?? '').toString();
              setState(() {
                switch (fieldKey) {
                  case 'clientNo':
                    _clientNoFilter = filter;
                  case 'show':
                    _showFilter = filter;
                  case 'shot':
                    _shotFilter = filter;
                  case 'date':
                    _dateFilter = filter;
                  case 'mandays':
                    _mandaysFilter = filter;
                  case 'feedback':
                    _feedbackFilter = filter;
                }
              });
            },
          ),
        ],
      ),
    );
  }

  Future<void> _export() async {
    final controller = context.read<ReportController>();
    setState(() => _exporting = true);
    try {
      final (fileName, bytes) = await controller.exportReport(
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
      if (mounted) setState(() => _exporting = false);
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

  Widget _mandaysChart(BuildContext context, ReportController controller) {
    // Aggregate mandays per day, bucketed by progress.
    final byDate = <DateTime, Map<String, double>>{};
    for (final item in controller.items) {
      final d = item.date;
      if (d == null) continue;
      final day = DateTime(d.year, d.month, d.day);
      final key = item.progress == 'Completed'
          ? 'Completed'
          : item.progress == 'In Progress'
          ? 'In Progress'
          : 'Remaining';
      final bucket = byDate.putIfAbsent(
        day,
        () => {'Completed': 0.0, 'In Progress': 0.0, 'Remaining': 0.0},
      );
      bucket[key] = (bucket[key] ?? 0.0) + item.mandays;
    }
    if (byDate.isEmpty) return const SizedBox.shrink();

    final dates = byDate.keys.toList()..sort();
    const completedColor = GridPalette.accent;
    const inProgressColor = GridPalette.warning;
    const remainingColor = GridPalette.faint;

    double maxY = 0;
    for (final bucket in byDate.values) {
      final total =
          (bucket['Completed'] ?? 0) +
          (bucket['In Progress'] ?? 0) +
          (bucket['Remaining'] ?? 0);
      if (total > maxY) maxY = total;
    }
    final maxYCeil = maxY <= 0 ? 1.0 : (maxY + 1).ceilToDouble();
    final labelStep = (dates.length / 8).ceil().clamp(1, dates.length);

    Widget legendDot(Color color, String label) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: const TextStyle(fontSize: 12, color: GridPalette.muted),
          ),
        ],
      );
    }

    return SectionCard(
      title: 'Mandays by day',
      subtitle: 'Completed / In Progress / Remaining',
      icon: Icons.bar_chart,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 16,
            runSpacing: 4,
            children: [
              legendDot(completedColor, 'Completed'),
              legendDot(inProgressColor, 'In Progress'),
              legendDot(remainingColor, 'Remaining'),
            ],
          ),
          SizedBox(height: SizeConfig.scaleHeight(context, 12)),
          SizedBox(
            height: SizeConfig.scaleHeight(context, 260),
            width: double.infinity,
            child: BarChart(
              BarChartData(
                maxY: maxYCeil,
                alignment: BarChartAlignment.spaceAround,
                barGroups: [
                  for (var i = 0; i < dates.length; i++)
                    BarChartGroupData(
                      x: i,
                      barRods: [
                        BarChartRodData(
                          toY: byDate[dates[i]]!['Completed']!,
                          color: completedColor,
                          width: 12,
                        ),
                        BarChartRodData(
                          toY: byDate[dates[i]]!['In Progress']!,
                          color: inProgressColor,
                          width: 12,
                        ),
                        BarChartRodData(
                          toY: byDate[dates[i]]!['Remaining']!,
                          color: remainingColor,
                          width: 12,
                        ),
                      ],
                    ),
                ],
                titlesData: FlTitlesData(
                  topTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  rightTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  leftTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 36,
                      getTitlesWidget: (value, meta) => SideTitleWidget(
                        meta: meta,
                        child: Text(
                          value.toInt().toString(),
                          style: TextStyle(
                            fontSize: SizeConfig.fontSize(context, 11),
                          ),
                        ),
                      ),
                    ),
                  ),
                  bottomTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 30,
                      interval: labelStep.toDouble(),
                      getTitlesWidget: (value, meta) {
                        final idx = value.toInt();
                        if (idx < 0 ||
                            idx >= dates.length ||
                            idx % labelStep != 0) {
                          return const SizedBox.shrink();
                        }
                        final d = dates[idx];
                        return SideTitleWidget(
                          meta: meta,
                          child: Text(
                            '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}',
                            style: TextStyle(
                              fontSize: SizeConfig.fontSize(context, 11),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
                gridData: FlGridData(
                  show: true,
                  drawVerticalLine: false,
                  getDrawingHorizontalLine: (value) => FlLine(
                    color: GridPalette.border,
                    strokeWidth: 1,
                  ),
                ),
                borderData: FlBorderData(show: false),
                barTouchData: BarTouchData(
                  touchTooltipData: BarTouchTooltipData(
                    getTooltipColor: (group) => GridPalette.surfaceHigh,
                    getTooltipItem: (group, groupIndex, rod, rodIndex) {
                      final d = dates[group.x];
                      const labels = ['Completed', 'In Progress', 'Remaining'];
                      return BarTooltipItem(
                        '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}\n${labels[rodIndex]}: ${rod.toY.toStringAsFixed(1)} md',
                        const TextStyle(color: Colors.white, fontSize: 12),
                      );
                    },
                  ),
                ),
              ),
            ),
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
