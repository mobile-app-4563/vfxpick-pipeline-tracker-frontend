import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/utils/excel_date_utils.dart';
import '../../../core/utils/size_config.dart';
import '../../../shared/widgets/dynamic_data_table.dart';
import '../../../shared/widgets/module_ui.dart';
import '../controller/bidding_controller.dart';

/// Bidding page showing production-grid shots flagged as 'Bidding'
/// (JAN-DEC status column on the Production Management screen).
class BiddingScreen extends StatefulWidget {
  const BiddingScreen({super.key});

  @override
  State<BiddingScreen> createState() => _BiddingScreenState();
}

class _BiddingScreenState extends State<BiddingScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<BiddingController>().fetchGridBids();
      if (mounted) setState(() {});
    });
  }

  String _fmt(String? iso) {
    if (iso == null || iso.isEmpty) return '—';
    final d = DateTime.tryParse(iso);
    if (d == null) return iso;
    // Month + day only — the years are always skipped, so a bid date is never
    // rendered as a month-year (which reads as the year, not the day).
    return monthDayLabel(d);
  }

  /// Live numbers for the page header.
  List<GridStat> _headerStats(List<Map<String, dynamic>> bids) {
    final clients = <String>{};
    final shows = <String>{};
    final months = <String>{};
    var frames = 0;
    var noEta = 0;
    for (final b in bids) {
      final c = (b['client'] ?? '').toString().trim();
      final s = (b['show'] ?? '').toString().trim();
      final m = (b['month'] ?? '').toString().trim();
      if (c.isNotEmpty) clients.add(c);
      if (s.isNotEmpty) shows.add('$c/$s');
      if (m.isNotEmpty) months.add(m);
      frames += int.tryParse((b['frames'] ?? '').toString().trim()) ?? 0;
      if ((b['eta'] ?? '').toString().trim().isEmpty) noEta++;
    }
    return [
      GridStat(
        label: 'bidding shots',
        value: '${bids.length}',
        icon: Icons.gavel,
      ),
      GridStat(
        label: 'clients',
        value: '${clients.length}',
        icon: Icons.business_outlined,
        color: GridPalette.info,
      ),
      GridStat(
        label: 'shows',
        value: '${shows.length}',
        icon: Icons.movie_outlined,
        color: GridPalette.info,
      ),
      if (frames > 0)
        GridStat(
          label: 'frames',
          value: '$frames',
          icon: Icons.filter_frames_outlined,
        ),
      GridStat(
        label: months.length == 1 ? 'month' : 'months',
        value: '${months.length}',
        icon: Icons.calendar_month_outlined,
      ),
      GridStat(
        label: 'no ETA',
        value: '$noEta',
        icon: Icons.event_busy_outlined,
        color: noEta > 0 ? GridPalette.warning : GridPalette.muted,
        highlight: noEta > 0,
        tooltip: 'Bidding shots without an ETA',
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<BiddingController>(
      builder: (context, controller, child) {
        final loading = controller.gridBidsLoading;
        final error = controller.gridBidsError;
        final bids = controller.gridBids;

        final header = GridPageHeader(
          title: 'Bidding',
          icon: Icons.gavel,
          subtitle: loading
              ? 'Loading…'
              : 'Shots flagged “Bidding” in Production Management (JAN–DEC)',
          stats: loading || error != null ? const [] : _headerStats(bids),
        );

        final toolbar = GridToolbar(
          groups: [
            GridToolbarGroup(
              children: [
                GridButton(
                  icon: Icons.refresh,
                  label: 'Refresh',
                  busy: loading,
                  onPressed: loading ? null : controller.fetchGridBids,
                ),
              ],
            ),
          ],
        );

        Widget body;
        if (loading) {
          body = const SizedBox(
            height: 360,
            child: GridLoadingState(message: 'Loading bidding shots…'),
          );
        } else if (error != null) {
          body = SizedBox(
            height: 360,
            child: GridEmptyState(
              icon: Icons.error_outline,
              title: 'Could not load bidding shots',
              message: error,
              color: GridPalette.danger,
              action: GridButton(
                icon: Icons.refresh,
                label: 'Retry',
                kind: GridButtonKind.primary,
                onPressed: controller.fetchGridBids,
              ),
            ),
          );
        } else if (bids.isEmpty) {
          body = const SizedBox(
            height: 360,
            child: GridEmptyState(
              icon: Icons.gavel,
              title: 'No bidding shots',
              message:
                  'Shots marked as "Bidding" in the Production '
                  'Management grid will appear here.',
            ),
          );
        } else {
          final rows = bids
              .map(
                (b) => <String, dynamic>{
                  'sno': (b['sNo'] ?? 0).toString(),
                  'client': b['client'] ?? '—',
                  'show': b['show'] ?? '—',
                  'shot': b['shotCode'] ?? b['shotId'] ?? '—',
                  'month': b['month'] ?? '—',
                  'frames': b['frames'] ?? '—',
                  'tasks': b['tasks'] ?? '—',
                  'eta': _fmt(b['eta']),
                  'workStation': b['workStation'] ?? '—',
                  'reviewNotes': b['reviewNotes'] ?? '—',
                },
              )
              .toList(growable: false);
          body = SectionCard(
            title: 'Bidding shots',
            subtitle: '${rows.length} shot(s)',
            icon: Icons.table_rows_outlined,
            padding: const EdgeInsets.all(12),
            child: DynamicDataTable(
              fields: [
                DynamicTableField(
                  key: 'sno',
                  label: 'S.No',
                  width: SizeConfig.scaleWidth(context, 75),
                ),
                DynamicTableField(
                  key: 'client',
                  label: 'Client',
                  width: SizeConfig.scaleWidth(context, 130),
                ),
                DynamicTableField(
                  key: 'show',
                  label: 'Show',
                  width: SizeConfig.scaleWidth(context, 150),
                ),
                DynamicTableField(
                  key: 'shot',
                  label: 'Shot',
                  width: SizeConfig.scaleWidth(context, 130),
                ),
                DynamicTableField(
                  key: 'month',
                  label: 'Month',
                  width: SizeConfig.scaleWidth(context, 90),
                ),
                DynamicTableField(
                  key: 'frames',
                  label: 'Frames',
                  width: SizeConfig.scaleWidth(context, 80),
                ),
                DynamicTableField(
                  key: 'tasks',
                  label: 'Tasks',
                  width: SizeConfig.scaleWidth(context, 140),
                ),
                DynamicTableField(
                  key: 'eta',
                  label: 'ETA',
                  width: SizeConfig.scaleWidth(context, 110),
                ),
                DynamicTableField(
                  key: 'workStation',
                  label: 'Work Station',
                  width: SizeConfig.scaleWidth(context, 130),
                ),
                DynamicTableField(
                  key: 'reviewNotes',
                  label: 'Review Notes',
                  width: SizeConfig.scaleWidth(context, 180),
                ),
              ],
              rows: rows,
              showCellBorders: true,
            ),
          );
        }

        return RefreshIndicator(
          onRefresh: controller.fetchGridBids,
          child: ModulePage(header: header, toolbar: toolbar, child: body),
        );
      },
    );
  }
}
