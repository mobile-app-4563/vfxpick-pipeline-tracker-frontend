import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/utils/excel_date_utils.dart';
import '../../../core/utils/size_config.dart';
import '../../../shared/widgets/custom_dropdown.dart';
import '../../../shared/widgets/dynamic_data_table.dart';
import '../../../shared/widgets/module_ui.dart';
import '../../../shared/widgets/stat_card.dart';
import '../controller/bidding_controller.dart';

/// Active Shows (formerly Bidding): shows whose Client Status is WIP in
/// Production Management, one row per client delivery (Client + Show + Pkg).
class ActiveShowsScreen extends StatefulWidget {
  const ActiveShowsScreen({super.key});

  @override
  State<ActiveShowsScreen> createState() => _ActiveShowsScreenState();
}

class _ActiveShowsScreenState extends State<ActiveShowsScreen> {
  static const String _allClients = 'All clients';
  static const String _allTasks = 'All tasks';
  static const int _rowsPerPage = 50;

  int _page = 0;

  late final TextEditingController _search;
  Timer? _searchDebounce;

  @override
  void initState() {
    super.initState();
    final controller = context.read<BiddingController>();
    _search = TextEditingController(text: controller.activeSearch);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) controller.fetchActiveShows();
    });
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _onSearch(String value) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
      if (mounted) context.read<BiddingController>().setActiveSearch(value);
    });
  }

  void _clearFilters(BiddingController controller) {
    _searchDebounce?.cancel();
    _search.clear();
    controller.clearActiveShowFilters();
  }

  Widget _dropdown({
    required String all,
    required String? value,
    required List<String> options,
    required ValueChanged<String?> onChanged,
  }) {
    return SizedBox(
      width: 180,
      child: CustomDropdown<String>(
        labelText: all,
        compact: true,
        value: value ?? all,
        // Keep the picked value listed even when no WIP row has it any more.
        items: [
          all,
          ...options,
          if (value != null && !options.contains(value)) value,
        ],
        itemToString: (v) => v,
        onChanged: (v) => onChanged(v == null || v == all ? null : v),
      ),
    );
  }

  Widget _toolbar(BiddingController controller) {
    return GridToolbar(
      groups: [
        GridToolbarGroup(
          children: [
            GridButton(
              icon: Icons.refresh,
              label: 'Refresh',
              busy: controller.activeShowsLoading,
              onPressed: controller.activeShowsLoading
                  ? null
                  : controller.fetchActiveShows,
            ),
          ],
        ),
        GridToolbarGroup(
          children: [
            ToolbarSearchField(
              controller: _search,
              hint: 'Search client, show, pkg, task…',
              onChanged: _onSearch,
            ),
          ],
        ),
        GridToolbarGroup(
          children: [
            _dropdown(
              all: _allClients,
              value: controller.activeClient,
              options: controller.activeClientOptions,
              onChanged: controller.setActiveClient,
            ),
          ],
        ),
        GridToolbarGroup(
          children: [
            _dropdown(
              all: _allTasks,
              value: controller.activeTask,
              options: controller.activeTaskOptions,
              onChanged: controller.setActiveTask,
            ),
          ],
        ),
        if (controller.hasActiveShowFilters)
          GridToolbarGroup(
            children: [
              GridButton(
                icon: Icons.filter_alt_off_outlined,
                label: 'Clear filters',
                onPressed: () => _clearFilters(controller),
              ),
            ],
          ),
      ],
    );
  }

  /// The department table with the three totals at its right. They count
  /// every row that passes the filters, on all pages.
  Widget _summaryCards(BiddingController controller) {
    // Nothing to show yet (first load) or the request failed.
    final known =
        controller.activeShowsError == null &&
        !(controller.activeShowsLoading && controller.activeShows.isEmpty);
    String text(int n) => known ? '$n' : '—';
    final cards = [
      StatCard(
        title: 'Active Clients',
        value: text(controller.activeClientCount),
        icon: Icons.business_outlined,
        iconColor: GridPalette.info,
      ),
      StatCard(
        title: 'Active Shows',
        value: text(controller.activeShowCount),
        icon: Icons.live_tv_outlined,
      ),
      StatCard(
        title: 'Active Shots',
        value: text(controller.activeShotCount),
        icon: Icons.movie_outlined,
        iconColor: GridPalette.warning,
      ),
    ];
    Widget totals(double maxWidth, {required bool stacked}) => Wrap(
      direction: stacked ? Axis.vertical : Axis.horizontal,
      spacing: 12,
      runSpacing: 12,
      children: [
        for (final card in cards)
          SizedBox(width: maxWidth < 220 ? maxWidth : 210, child: card),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final max = constraints.maxWidth;
        if (max < 860) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _departmentTable(controller, known: known),
              const SizedBox(height: 12),
              totals(max, stacked: false),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: _departmentTable(controller, known: known)),
            const SizedBox(width: 14),
            totals(210, stacked: true),
          ],
        );
      },
    );
  }

  static const List<String> _departments = [
    'ROTO', 'PAINT', 'MM', 'COMP', 'CGI', //
  ];

  /// Shows, man-days and the next ETA per department, over every row that
  /// passes the filters.
  Widget _departmentTable(BiddingController controller, {required bool known}) {
    final byName = {
      for (final d in controller.activeDepartments) '${d['department']}': d,
    };
    String shows(Map<String, dynamic>? d) => '${d?['totalShows'] ?? 0}';
    String mandays(Map<String, dynamic>? d) {
      final n = num.tryParse('${d?['mandays'] ?? 0}') ?? 0;
      return n == n.roundToDouble() ? '${n.toInt()}' : n.toStringAsFixed(2);
    }

    String eta(Map<String, dynamic>? d) {
      final date = DateTime.tryParse('${d?['eta'] ?? ''}');
      return date == null ? '—' : displayDate(date);
    }

    Widget cell(String text, {bool head = false, bool first = false}) =>
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 13),
          child: Text(
            text,
            textAlign: first ? TextAlign.left : TextAlign.center,
            style: TextStyle(
              fontSize: head ? 12 : 13.5,
              fontWeight: head || first ? FontWeight.w700 : FontWeight.w500,
              color: head || first ? GridPalette.muted : GridPalette.text,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        );
    TableRow line(String label, String Function(Map<String, dynamic>?) value) =>
        TableRow(
          children: [
            cell(label, first: true),
            for (final d in _departments) cell(known ? value(byName[d]) : '—'),
          ],
        );
    return SectionCard(
      title: 'By department',
      subtitle: 'ETA is the earliest one still open',
      icon: Icons.groups_outlined,
      padding: const EdgeInsets.all(12),
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: constraints.maxWidth < 620 ? 620 : constraints.maxWidth,
              maxWidth: constraints.maxWidth < 620 ? 620 : constraints.maxWidth,
            ),
            child: Table(
              columnWidths: const {0: FixedColumnWidth(132)},
              defaultVerticalAlignment: TableCellVerticalAlignment.middle,
              border: TableBorder.all(
                color: GridPalette.border,
                borderRadius: BorderRadius.circular(8),
              ),
              children: [
                TableRow(
                  decoration: const BoxDecoration(
                    color: GridPalette.surfaceHigh,
                  ),
                  children: [
                    cell('', head: true),
                    for (final d in _departments) cell(d, head: true),
                  ],
                ),
                line('TOTAL SHOWS', shows),
                line('MAN DAYS', mandays),
                line('ETA', eta),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _pager(int page, int lastPage, int total) {
    final first = page * _rowsPerPage + 1;
    final last = page == lastPage ? total : first + _rowsPerPage - 1;
    return [
      Text(
        '$first–$last of $total',
        style: const TextStyle(fontSize: 12.5, color: GridPalette.muted),
      ),
      IconButton(
        tooltip: 'Previous page',
        icon: const Icon(Icons.chevron_left, size: 20),
        onPressed: page == 0 ? null : () => setState(() => _page = page - 1),
      ),
      IconButton(
        tooltip: 'Next page',
        icon: const Icon(Icons.chevron_right, size: 20),
        onPressed: page == lastPage
            ? null
            : () => setState(() => _page = page + 1),
      ),
    ];
  }

  Widget _table(BiddingController controller) {
    if (controller.activeShowsLoading && controller.activeShows.isEmpty) {
      return const SizedBox(
        height: 360,
        child: GridLoadingState(message: 'Loading active shows…'),
      );
    }
    final error = controller.activeShowsError;
    if (error != null) {
      return SizedBox(
        height: 360,
        child: GridEmptyState(
          icon: Icons.error_outline,
          title: 'Could not load active shows',
          message: error,
          color: GridPalette.danger,
          action: GridButton(
            icon: Icons.refresh,
            label: 'Retry',
            kind: GridButtonKind.primary,
            onPressed: controller.fetchActiveShows,
          ),
        ),
      );
    }
    final rows = controller.activeShows;
    final lastPage = rows.isEmpty ? 0 : (rows.length - 1) ~/ _rowsPerPage;
    // Filters may have left fewer pages than the one being viewed.
    final page = _page > lastPage ? lastPage : _page;
    if (rows.isEmpty) {
      final filtered = controller.hasActiveShowFilters;
      return SizedBox(
        height: 360,
        child: GridEmptyState(
          icon: Icons.live_tv_outlined,
          title: filtered ? 'No matching shows' : 'No active shows',
          message: filtered
              ? 'No active show matches the search and filters.'
              : 'Shows with Client Status “WIP” in Production Management '
                    'appear here.',
          action: filtered
              ? GridButton(
                  icon: Icons.filter_alt_off_outlined,
                  label: 'Clear filters',
                  onPressed: () => _clearFilters(controller),
                )
              : null,
        ),
      );
    }
    DynamicTableField field(
      String key,
      String label,
      double width, {
      DynamicFieldBuilder? builder,
    }) => DynamicTableField(
      key: key,
      label: label,
      width: SizeConfig.scaleWidth(context, width),
      builder: builder,
    );
    return SectionCard(
      title: 'Active shows',
      subtitle: '${rows.length} row(s)',
      actions: [if (lastPage > 0) ..._pager(page, lastPage, rows.length)],
      icon: Icons.table_rows_outlined,
      padding: const EdgeInsets.all(12),
      child: DynamicDataTable(
        fields: [
          field('sNo', 'S.No', 75),
          field('client', 'Client', 150),
          field('show', 'Show', 200),
          field('pkg', 'Pkg', 110),
          field('tasks', 'Tasks', 180),
          // Rows hold the ISO date so the column sorts by date.
          field(
            'eta',
            'ETA',
            130,
            builder: (context, value, row, index) {
              final date = DateTime.tryParse((value ?? '').toString());
              return Text(
                date == null ? '-' : displayDate(date),
                style: TextStyle(
                  fontSize: SizeConfig.fontSize(context, 12),
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              );
            },
          ),
          field('totalShots', 'Total Shots', 110),
        ],
        rows: rows,
        rowsPerPage: _rowsPerPage,
        currentPage: page,
        onPageChanged: (p) => setState(() => _page = p),
        showCellBorders: true,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<BiddingController>(
      builder: (context, controller, child) => RefreshIndicator(
        onRefresh: controller.fetchActiveShows,
        child: ModulePage(
          header: const GridPageHeader(
            title: 'Active Shows',
            icon: Icons.live_tv_outlined,
            subtitle: 'Shows with Client Status “WIP” in Production Management',
          ),
          toolbar: _toolbar(controller),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _summaryCards(controller),
              const SizedBox(height: 14),
              _table(controller),
            ],
          ),
        ),
      ),
    );
  }
}
