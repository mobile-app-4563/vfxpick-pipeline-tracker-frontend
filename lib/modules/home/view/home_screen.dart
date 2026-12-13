import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/models/domain_models.dart';
import '../../../shared/widgets/empty_state_widget.dart';
import '../../../shared/widgets/loading_widget.dart';
import '../../../shared/widgets/module_ui.dart';
import '../../auth/controller/auth_controller.dart';
import '../controller/home_controller.dart';
import '../controller/home_pickout_item.dart';

/// Priority colours for pickouts (1 = critical … 4 = low), tuned for the dark
/// page surface.
Color _priorityColor(int rank) {
  switch (rank) {
    case 1:
      return GridPalette.danger;
    case 2:
      return const Color(0xFFF97316);
    case 3:
      return GridPalette.warning;
    default:
      return GridPalette.info;
  }
}

/// Home page with pickouts, department quick filter and analytics cards.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final user = context.read<AuthController>().currentUser;
      context.read<HomeController>().fetchTodaysPickouts(
        role: user?.role,
        department: user?.department,
      );
    });
  }

  String _greeting() {
    final h = DateTime.now().hour;
    if (h < 12) return 'Good morning';
    if (h < 17) return 'Good afternoon';
    return 'Good evening';
  }

  @override
  Widget build(BuildContext context) {
    final authController = context.read<AuthController>();
    final user = authController.currentUser;
    final userDepartment = user?.department ?? '';
    final userRole = user?.role ?? '';
    final firstName = (user?.name ?? '').trim().split(RegExp(r'\s+')).first;

    return Consumer<HomeController>(
      builder: (context, controller, child) {
        // Every user gets the same home layout: pickouts shown as one merged
        // list (Production + Project pickouts) plus the InventActive shows
        // card. The mandays chart has been removed.
        final pickoutsCard = _AnimatedEntry(
          order: 0,
          child: _buildPickoutsCard(controller),
        );

        final inventCard = _AnimatedEntry(
          order: 1,
          child: _InventActiveShowsCard(
            isLoading: controller.isInventActiveLoading,
            data: controller.inventActiveShowsByStatus,
            errorMessage:
                controller.inventActiveError ?? controller.errorMessage,
          ),
        );

        Future<void> refresh() => controller.fetchTodaysPickouts(
          role: userRole,
          department: userDepartment,
        );
        final busy =
            controller.isLoading ||
            controller.isProductionLoading ||
            controller.isInventActiveLoading;

        final scope = [
          if (userDepartment.isNotEmpty) userDepartment,
          if (userRole.isNotEmpty) userRole,
          _todayLabel(),
        ].join('  ·  ');

        return RefreshIndicator(
          onRefresh: refresh,
          child: ModulePage(
            header: GridPageHeader(
              title: firstName.isEmpty
                  ? _greeting()
                  : '${_greeting()}, $firstName',
              icon: Icons.space_dashboard_outlined,
              subtitle: scope,
              stats: _headerStats(controller),
              trailing: [
                GridButton(
                  icon: Icons.refresh,
                  label: 'Refresh',
                  busy: busy,
                  onPressed: refresh,
                ),
              ],
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth;
                final isWide = width >= 1180;

                if (isWide) {
                  return SizedBox(
                    height: (MediaQuery.sizeOf(context).height * 0.72).clamp(
                      460.0,
                      900.0,
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(child: pickoutsCard),
                        const SizedBox(width: 16),
                        Expanded(child: inventCard),
                      ],
                    ),
                  );
                }

                final cards = <Widget>[pickoutsCard, inventCard];
                final crossAxisCount = width >= 760 ? 2 : 1;

                return GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: cards.length,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: crossAxisCount,
                    crossAxisSpacing: 16,
                    mainAxisSpacing: 16,
                    mainAxisExtent: 460,
                  ),
                  itemBuilder: (context, index) => cards[index],
                );
              },
            ),
          ),
        );
      },
    );
  }

  String _todayLabel() {
    const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    final d = DateTime.now();
    return '${days[d.weekday - 1]}, ${d.day} ${months[d.month - 1]}';
  }

  /// Live numbers for the page header.
  List<GridStat> _headerStats(HomeController controller) {
    if (controller.isLoading && controller.combinedPickouts.isEmpty) {
      return const [];
    }
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final tomorrow = today.add(const Duration(days: 1));
    var dueToday = 0;
    var dueTomorrow = 0;
    var urgent = 0;
    for (final item in controller.combinedPickouts) {
      final isToday = _isSameDay(item.dueDate, today);
      final isTomorrow = _isSameDay(item.dueDate, tomorrow);
      if (isToday) dueToday++;
      if (isTomorrow) dueTomorrow++;
      if ((isToday || isTomorrow) && item.priorityRank <= 2) urgent++;
    }
    final shows = controller.inventActiveShowsByStatus.values.fold<int>(
      0,
      (sum, list) => sum + list.length,
    );
    return [
      GridStat(
        label: 'due today',
        value: '$dueToday',
        icon: Icons.today_outlined,
        color: dueToday > 0 ? GridPalette.warning : GridPalette.muted,
        highlight: dueToday > 0,
      ),
      GridStat(
        label: 'due tomorrow',
        value: '$dueTomorrow',
        icon: Icons.event_outlined,
        color: GridPalette.info,
      ),
      GridStat(
        label: 'high priority',
        value: '$urgent',
        icon: Icons.priority_high,
        color: urgent > 0 ? GridPalette.danger : GridPalette.muted,
        highlight: urgent > 0,
        tooltip: 'Critical or high priority pickouts due today / tomorrow',
      ),
      GridStat(
        label: 'active shows',
        value: '$shows',
        icon: Icons.movie_filter_outlined,
        color: GridPalette.accent,
        tooltip: 'InventActive shows (Approved + Approved Internal)',
      ),
    ];
  }

  Widget _buildPickoutsCard(HomeController controller) {
    final isLoading = controller.isLoading || controller.isProductionLoading;
    final error = controller.errorMessage ?? controller.productionError;

    return SectionCard(
      title: "Today's Pickouts",
      subtitle: 'Project and production shots due today and tomorrow',
      icon: Icons.local_fire_department_outlined,
      iconColor: GridPalette.warning,
      expandChild: true,
      child: isLoading
          ? const Center(child: LoadingWidget())
          : error != null
          ? EmptyStateWidget(
              title: "Error Loading Pickouts",
              description: error,
              icon: Icons.error_outline,
            )
          : _buildCombinedPickouts(controller),
    );
  }

  /// Builds the single merged pickouts list inside the card. Project shots
  /// and production-grid rows are combined per shot (see
  /// [HomeController.combinedPickouts]) and bucketed into Due Today / Due
  /// Tomorrow. Each tile shows the data the API returned for that shot from
  /// whichever module(s) reported it.
  Widget _buildCombinedPickouts(HomeController controller) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final tomorrow = today.add(const Duration(days: 1));

    final dueToday = <Widget>[];
    final dueTomorrow = <Widget>[];

    for (final item in controller.combinedPickouts) {
      final tile = _CombinedPickoutTile(
        item: item,
        onTap: () {
          final shotId = item.shot?.shot.shotId;
          if (shotId != null && shotId.isNotEmpty) {
            Navigator.of(
              context,
            ).pushNamed('/tasks', arguments: {'selectedShot': shotId});
          } else {
            Navigator.of(context).pushNamed('/production-management');
          }
        },
      );
      if (_isSameDay(item.dueDate, today)) {
        dueToday.add(tile);
      } else if (_isSameDay(item.dueDate, tomorrow)) {
        dueTomorrow.add(tile);
      }
    }

    return ListView(
      padding: EdgeInsets.zero,
      children: [
        _sectionHeader('Due Today', dueToday.length, GridPalette.warning),
        if (dueToday.isEmpty)
          _compactEmpty('Nothing due today.', Icons.today)
        else
          ...dueToday,
        const SizedBox(height: 6),
        _sectionHeader('Due Tomorrow', dueTomorrow.length, GridPalette.info),
        if (dueTomorrow.isEmpty)
          _compactEmpty('Nothing due tomorrow.', Icons.event)
        else
          ...dueTomorrow,
      ],
    );
  }

  /// True when [due] falls on the same MONTH+DAY as [day]. Imported Excel
  /// dates carry meaningless years, so the year is deliberately ignored
  /// (a 2022-09-09 ETA still counts as "Due Tomorrow" for 2026-09-09).
  bool _isSameDay(DateTime? due, DateTime day) {
    if (due == null) return false;
    return due.month == day.month && due.day == day.day;
  }

  /// Compact section header inside the pickouts card.
  Widget _sectionHeader(String title, int count, Color color) {
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 8),
      child: Row(
        children: [
          Text(
            title.toUpperCase(),
            style: const TextStyle(
              fontSize: 11.5,
              letterSpacing: 0.6,
              fontWeight: FontWeight.w700,
              color: GridPalette.muted,
            ),
          ),
          const SizedBox(width: 8),
          StatusBadge(label: '$count', color: count > 0 ? color : GridPalette.faint),
          const SizedBox(width: 10),
          const Expanded(child: Divider()),
        ],
      ),
    );
  }

  /// Compact inline empty message used inside the two pickout sections.
  Widget _compactEmpty(String message, IconData icon) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: GridPalette.border),
      ),
      child: Row(
        children: [
          Icon(icon, size: 17, color: GridPalette.faint),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(fontSize: 13, color: GridPalette.muted),
            ),
          ),
        ],
      ),
    );
  }
}

/// A single merged pickout row. Displays all the data the API returned for
/// the shot — whichever module(s) it came from (project shots and/or the
/// production grid row).
class _CombinedPickoutTile extends StatelessWidget {
  final HomePickoutItem item;
  final VoidCallback? onTap;

  const _CombinedPickoutTile({required this.item, this.onTap});

  String _formatDate(DateTime? date) {
    if (date == null) return 'N/A';
    final mm = date.month.toString().padLeft(2, '0');
    final dd = date.day.toString().padLeft(2, '0');
    return '$dd/$mm/${date.year}';
  }

  @override
  Widget build(BuildContext context) {
    final priorityColor = _priorityColor(item.priorityRank);

    final metaChips = <Widget>[
      if (item.hasProject)
        const StatusBadge(label: 'Project', color: GridPalette.accent),
      if (item.hasProduction)
        const StatusBadge(label: 'Production', color: GridPalette.info),
      if ((item.department ?? '').isNotEmpty)
        StatusBadge(label: item.department!, color: const Color(0xFF60A5FA)),
      if ((item.task ?? '').isNotEmpty)
        StatusBadge(label: item.task!, color: const Color(0xFFA78BFA)),
      if ((item.status ?? '').isNotEmpty)
        StatusBadge(label: item.status!, color: const Color(0xFF10B981), dot: true),
    ];

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: GridPalette.surfaceRaised,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: const BorderSide(color: GridPalette.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          hoverColor: GridPalette.surfaceHigh,
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Priority accent
                Container(width: 3, color: priorityColor),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Row 1: Shot code + Priority label
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                item.shotCode.isEmpty
                                    ? (item.shot?.shot.shotCode ??
                                          item.concern?.shotId ??
                                          'Shot')
                                    : item.shotCode,
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                  color: GridPalette.text,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 8),
                            StatusBadge(
                              label: item.priorityLabel,
                              color: priorityColor,
                              dot: true,
                            ),
                          ],
                        ),
                        // Row 2: Show name + module/department/task/status chips
                        if (item.showName.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              item.showName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12,
                                color: GridPalette.muted,
                              ),
                            ),
                          ),
                        if (metaChips.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Wrap(spacing: 6, runSpacing: 6, children: metaChips),
                        ],
                        const SizedBox(height: 8),
                        // Row 3: Priority reason + Due date
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                item.priorityReason,
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  color: GridPalette.faint,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const Icon(
                              Icons.schedule,
                              size: 13,
                              color: GridPalette.faint,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              'Due ${_formatDate(item.dueDate)}',
                              style: const TextStyle(
                                fontSize: 11.5,
                                color: GridPalette.muted,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AnimatedEntry extends StatefulWidget {
  final int order;
  final Widget child;
  const _AnimatedEntry({required this.order, required this.child});

  @override
  State<_AnimatedEntry> createState() => _AnimatedEntryState();
}

class _AnimatedEntryState extends State<_AnimatedEntry> {
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    Future.delayed(Duration(milliseconds: 80 * widget.order), () {
      if (!mounted) return;
      setState(() => _visible = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedOpacity(
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOut,
      opacity: _visible ? 1 : 0,
      child: AnimatedSlide(
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
        offset: _visible ? Offset.zero : const Offset(0, 0.03),
        child: widget.child,
      ),
    );
  }
}

class _InventActiveShowsCard extends StatefulWidget {
  final bool isLoading;
  final String? errorMessage;
  final Map<String, List<InventActiveShow>> data;

  const _InventActiveShowsCard({
    required this.isLoading,
    required this.errorMessage,
    required this.data,
  });

  @override
  State<_InventActiveShowsCard> createState() => _InventActiveShowsCardState();
}

class _InventActiveShowsCardState extends State<_InventActiveShowsCard> {
  static const _statuses = ['Approved', 'Approved Internal'];
  int _selected = 0;

  String _dateLabel(DateTime? value) {
    if (value == null) return '-';
    final mm = value.month.toString().padLeft(2, '0');
    final dd = value.day.toString().padLeft(2, '0');
    return '${value.year}-$mm-$dd';
  }

  @override
  Widget build(BuildContext context) {
    final Widget body;
    if (widget.isLoading) {
      body = const Center(child: LoadingWidget());
    } else if (widget.errorMessage != null) {
      body = EmptyStateWidget(
        icon: Icons.error_outline,
        title: 'Unable to load InventActive shows',
        description: widget.errorMessage!,
      );
    } else {
      body = _showList(_statuses[_selected]);
    }

    return SectionCard(
      title: 'InventActive Shows',
      subtitle: 'Approved shows and their open shots',
      icon: Icons.movie_filter_outlined,
      expandChild: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: SegmentTabs(
              labels: _statuses,
              selected: _selected,
              counts: widget.isLoading
                  ? null
                  : [
                      for (final s in _statuses)
                        (widget.data[s] ?? const <InventActiveShow>[]).length,
                    ],
              onSelected: (i) => setState(() => _selected = i),
            ),
          ),
          const SizedBox(height: 12),
          Expanded(child: body),
        ],
      ),
    );
  }

  Widget _showList(String status) {
    final items = widget.data[status] ?? const <InventActiveShow>[];
    if (items.isEmpty) {
      return const EmptyStateWidget(
        icon: Icons.layers_clear,
        title: 'No shows found',
        description: 'No show data available for this project status.',
      );
    }

    return ListView.separated(
      itemCount: items.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final show = items[index];
        return Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: GridPalette.surfaceRaised,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: GridPalette.border),
          ),
          child: ExpansionTile(
            shape: const Border(),
            collapsedShape: const Border(),
            iconColor: GridPalette.accent,
            collapsedIconColor: GridPalette.muted,
            tilePadding: const EdgeInsets.symmetric(horizontal: 12),
            childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            title: Text(
              show.showName,
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: GridPalette.text,
              ),
            ),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    show.clientName,
                    style: const TextStyle(fontSize: 12, color: GridPalette.muted),
                  ),
                  StatusBadge(
                    label: '${show.shotCount} shots',
                    color: GridPalette.info,
                  ),
                  StatusBadge(
                    label: '${show.totalMandays.toStringAsFixed(1)} MD',
                    color: GridPalette.accent,
                  ),
                ],
              ),
            ),
            children: [
              _DetailRow(label: 'Client ID', value: show.clientId),
              _DetailRow(label: 'Show ID', value: show.showId),
              _DetailRow(label: 'Status', value: show.status),
              _DetailRow(
                label: 'Departments',
                value: show.departments.join(', '),
              ),
              _DetailRow(
                label: 'Due Window',
                value:
                    '${_dateLabel(show.minDueDate)} to ${_dateLabel(show.maxDueDate)}',
              ),
              _DetailRow(
                label: 'Last Updated',
                value: _dateLabel(show.lastUpdatedAt),
              ),
              const SizedBox(height: 10),
              const Divider(height: 1),
              const SizedBox(height: 10),
              const Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'SHOTS',
                  style: TextStyle(
                    fontSize: 11.5,
                    letterSpacing: 0.6,
                    fontWeight: FontWeight.w700,
                    color: GridPalette.muted,
                  ),
                ),
              ),
              const SizedBox(height: 6),
              if (show.shots.isEmpty)
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'No shot rows in this status.',
                    style: TextStyle(color: GridPalette.faint, fontSize: 12.5),
                  ),
                )
              else
                ...show.shots.map((shot) {
                  return Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(top: 6),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      color: GridPalette.surfaceHigh.withValues(alpha: 0.6),
                      border: Border.all(color: GridPalette.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          shot.shotCode,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: GridPalette.text,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '${shot.department} • ${shot.mandays.toStringAsFixed(1)} MD • Due ${_dateLabel(shot.dueDate)}',
                          style: const TextStyle(
                            fontSize: 12,
                            color: GridPalette.muted,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Artist: ${shot.artistName?.isNotEmpty == true ? shot.artistName : '-'}',
                          style: const TextStyle(
                            fontSize: 12,
                            color: GridPalette.muted,
                          ),
                        ),
                      ],
                    ),
                  );
                }),
            ],
          ),
        );
      },
    );
  }
}

class _DetailRow extends StatelessWidget {
  final String label;
  final String value;
  const _DetailRow({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 110,
            child: Text(
              label,
              style: const TextStyle(fontSize: 12.5, color: GridPalette.faint),
            ),
          ),
          Expanded(
            child: Text(
              value.isEmpty ? '-' : value,
              style: const TextStyle(fontSize: 12.5, color: GridPalette.text),
            ),
          ),
        ],
      ),
    );
  }
}
