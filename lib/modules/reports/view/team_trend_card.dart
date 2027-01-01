import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

import '../../../core/models/report_trend_model.dart';
import '../../../shared/widgets/module_ui.dart';
import '../controller/report_trend_controller.dart';

const _months = [
  'January', 'February', 'March', 'April', 'May', 'June', 'July', //
  'August', 'September', 'October', 'November', 'December',
];
const _weekdays = [
  'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', //
  'Sunday',
];

/// Line colours by team position. The order keeps neighbouring lines apart
/// for colour-blind readers, so extend it at the end only.
const _teamColors = [
  Color(0xFF338CED), // blue
  Color(0xFFE76624), // orange
  Color(0xFF00A888), // aqua
  Color(0xFFD28E05), // yellow
  Color(0xFFE24D8B), // magenta
  Color(0xFF0AAC23), // green
  Color(0xFF9887EF), // violet
  Color(0xFFEB6263), // red
];

/// Shows / shots / clients per team over a week, month or year.
///
/// Self-contained: it has its own period, metric and team controls and does
/// not react to the department and date filters of the Reports page.
class TeamTrendCard extends StatefulWidget {
  const TeamTrendCard({super.key, this.today});

  /// Overrides the current date (tests).
  final DateTime? today;

  @override
  State<TeamTrendCard> createState() => _TeamTrendCardState();
}

class _TeamTrendCardState extends State<TeamTrendCard> {
  static const _chartHeight = 300.0;
  static const _growDuration = Duration(milliseconds: 900);

  late final ReportTrendController _controller;
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _controller = ReportTrendController(today: widget.today)..load();
  }

  @override
  void dispose() {
    _controller.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final c = _controller;
        final unit = c.period == TrendPeriod.year ? 'month' : 'day';
        return SectionCard(
          title: 'Team trends',
          subtitle: '${c.metric.label} per $unit, by shots received date '
              '· Delivered and WIP',
          icon: Icons.show_chart,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _controls(c),
              const SizedBox(height: 12),
              if (c.trend != null && c.trend!.teams.isNotEmpty) ...[
                _teamSelector(c),
                const SizedBox(height: 16),
              ],
              _body(c),
            ],
          ),
        );
      },
    );
  }

  Widget _controls(ReportTrendController c) {
    return Wrap(
      spacing: 12,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        SegmentTabs(
          labels: [for (final p in TrendPeriod.values) p.label],
          selected: c.period.index,
          onSelected: (i) => c.setPeriod(TrendPeriod.values[i]),
        ),
        SegmentTabs(
          labels: [for (final m in TrendMetric.values) m.label],
          selected: c.metric.index,
          onSelected: (i) => c.setMetric(TrendMetric.values[i]),
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: 'Previous ${c.period.name}',
              icon: const Icon(Icons.chevron_left),
              onPressed: () => c.step(-1),
            ),
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 150),
                child: Text(
                  _periodLabel(c.period, c.periodStart),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: GridPalette.text,
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: 'Next ${c.period.name}',
              icon: const Icon(Icons.chevron_right),
              onPressed: () => c.step(1),
            ),
          ],
        ),
        if (!c.isCurrentPeriod)
          GridButton(
            icon: Icons.today_outlined,
            label: 'This ${c.period.name}',
            onPressed: c.goToCurrent,
          ),
      ],
    );
  }

  /// Team filter and chart legend in one, with each team's period total.
  Widget _teamSelector(ReportTrendController c) {
    final trend = c.trend!;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        if (trend.teams.length > 1)
          _TeamChip(
            label: 'All Teams',
            total: trend.combined.total,
            selected: c.allTeams,
            tooltip: 'Work shared by several teams is counted once',
            onTap: c.showAllTeams,
          ),
        for (var i = 0; i < trend.teams.length; i++)
          _TeamChip(
            label: trend.teams[i].team,
            total: trend.teams[i].total,
            color: _teamColors[i % _teamColors.length],
            dashed: i >= _teamColors.length,
            selected: c.allTeams || c.isTeamSelected(trend.teams[i].team),
            tooltip: 'Tap teams to view or compare them',
            onTap: trend.teams.length > 1
                ? () => c.toggleTeam(trend.teams[i].team)
                : null,
          ),
      ],
    );
  }

  Widget _body(ReportTrendController c) {
    final trend = c.trend;
    if (c.error != null && !c.isLoading) {
      return SizedBox(
        height: _chartHeight,
        child: GridEmptyState(
          icon: Icons.error_outline,
          color: GridPalette.danger,
          title: 'Could not load the chart',
          message: c.error!,
          action: GridButton(
            icon: Icons.refresh,
            label: 'Retry',
            onPressed: c.load,
          ),
        ),
      );
    }
    if (trend == null) {
      return const SizedBox(
        height: _chartHeight,
        child: GridLoadingState(message: 'Loading chart…'),
      );
    }
    if (trend.teams.isEmpty) {
      return const SizedBox(
        height: _chartHeight,
        child: GridEmptyState(
          icon: Icons.groups_outlined,
          title: 'No teams',
          message: 'There are no pipeline departments to report on yet.',
        ),
      );
    }
    final isEmpty = c.visibleTeams.every((t) => t.total == 0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 20,
          child: c.isLoading
              ? const Align(
                  alignment: Alignment.topCenter,
                  child: LinearProgressIndicator(minHeight: 2),
                )
              : isEmpty
              ? Text(
                  'No Delivered or WIP ${trend.metric.name} were received in this '
                  'period.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: GridPalette.muted,
                  ),
                )
              : null,
        ),
        // The previous period stays visible, dimmed, until the new one is in.
        Opacity(opacity: c.isLoading ? 0.45 : 1, child: _chart(c, trend)),
      ],
    );
  }

  Widget _chart(ReportTrendController c, ReportTrend trend) {
    final lastIndex = trend.buckets.length - 1;
    // Room every X label needs; narrow screens scroll instead of dropping any.
    final minSlot = trend.period == TrendPeriod.month ? 24.0 : 44.0;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = math.max(
          constraints.maxWidth,
          minSlot * trend.buckets.length + 60,
        );
        final wide = (width - 60) / trend.buckets.length >= 84;
        return Scrollbar(
          controller: _scroll,
          child: SingleChildScrollView(
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            // Headroom for the top Y label, which the scroller would clip.
            padding: const EdgeInsets.only(top: 8, bottom: 8),
            child: SizedBox(
              width: width,
              height: _chartHeight,
              child: Semantics(
                label:
                    '${trend.metric.label} per team. '
                    '${c.visibleTeams.map((t) => '${t.team}: ${t.total}').join(', ')}',
                // Keyed by the loaded data: the lines rise from zero whenever
                // the page opens or new data arrives, not on a team toggle.
                child: TweenAnimationBuilder<double>(
                  key: ObjectKey(trend),
                  tween: Tween(begin: 0, end: 1),
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : _growDuration,
                  curve: Curves.easeOutCubic,
                  builder: (context, growth, _) => LineChart(
                    _chartData(c, trend, lastIndex, wide, growth),
                    duration: Duration.zero,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  LineChartData _chartData(
    ReportTrendController c,
    ReportTrend trend,
    int lastIndex,
    bool wide,
    double growth,
  ) {
    final teams = c.visibleTeams;
    final highest = teams.expand((t) => t.values).fold(0, math.max);
    final step = _axisStep(highest);
    const axisStyle = TextStyle(fontSize: 11, color: GridPalette.muted);

    return LineChartData(
      minX: -0.5,
      maxX: lastIndex + 0.5,
      minY: 0,
      maxY: (math.max(highest, 1) / step).ceil() * step.toDouble(),
      lineBarsData: [
        for (var i = 0; i < trend.teams.length; i++)
          if (teams.contains(trend.teams[i])) _line(i, trend.teams[i], growth),
      ],
      gridData: FlGridData(
        drawVerticalLine: false,
        horizontalInterval: step.toDouble(),
        getDrawingHorizontalLine: (_) =>
            const FlLine(color: GridPalette.border, strokeWidth: 1),
      ),
      borderData: FlBorderData(show: false),
      titlesData: FlTitlesData(
        topTitles: const AxisTitles(),
        rightTitles: const AxisTitles(),
        leftTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            reservedSize: 44,
            interval: step.toDouble(),
            getTitlesWidget: (value, meta) => SideTitleWidget(
              meta: meta,
              child: Text('${value.toInt()}', style: axisStyle),
            ),
          ),
        ),
        bottomTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            reservedSize: 30,
            interval: 1,
            getTitlesWidget: (value, meta) {
              // The axis ends at half steps, which carry no label.
              if (value != value.roundToDouble()) {
                return const SizedBox.shrink();
              }
              final index = value.toInt();
              if (index < 0 || index > lastIndex) {
                return const SizedBox.shrink();
              }
              return SideTitleWidget(
                meta: meta,
                child: Text(
                  _bucketLabel(trend.period, trend.buckets[index], wide),
                  style: axisStyle,
                ),
              );
            },
          ),
        ),
      ),
      lineTouchData: LineTouchData(
        enabled: growth == 1, // no tooltips on half-grown lines
        touchSpotThreshold: 40,
        getTouchedSpotIndicator: (bar, indexes) => [
          for (final _ in indexes)
            TouchedSpotIndicatorData(
              const FlLine(color: GridPalette.borderStrong, strokeWidth: 1),
              FlDotData(
                getDotPainter: (_, _, _, _) => FlDotCirclePainter(
                  radius: 5,
                  color: bar.color ?? GridPalette.text,
                  strokeWidth: 2,
                  strokeColor: GridPalette.surface,
                ),
              ),
            ),
        ],
        touchTooltipData: LineTouchTooltipData(
          maxContentWidth: 240,
          fitInsideHorizontally: true,
          fitInsideVertically: true,
          tooltipBorder: const BorderSide(color: GridPalette.borderStrong),
          tooltipBorderRadius: BorderRadius.circular(8),
          getTooltipColor: (_) => GridPalette.surfaceHigh,
          getTooltipItems: (spots) => _tooltip(c, trend, spots),
        ),
      ),
    );
  }

  LineChartBarData _line(int teamIndex, TrendSeries series, double growth) {
    final color = _teamColors[teamIndex % _teamColors.length];
    return LineChartBarData(
      spots: [
        for (var x = 0; x < series.values.length; x++)
          FlSpot(x.toDouble(), series.values[x] * growth),
      ],
      color: color,
      barWidth: 2,
      // More teams than colours: the repeated colours are dashed.
      dashArray: teamIndex >= _teamColors.length ? const [6, 4] : null,
      dotData: FlDotData(
        getDotPainter: (_, _, _, _) => FlDotCirclePainter(
          radius: 4,
          color: color,
          strokeWidth: 1.5,
          strokeColor: GridPalette.surface,
        ),
      ),
    );
  }

  /// One box for the hovered date: a line per visible team, then the combined
  /// count when every team is shown.
  List<LineTooltipItem> _tooltip(
    ReportTrendController c,
    ReportTrend trend,
    List<LineBarSpot> spots,
  ) {
    const strong = TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w700,
      color: GridPalette.text,
    );
    const soft = TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w400,
      color: GridPalette.muted,
    );
    final teams = c.visibleTeams;
    return [
      for (final (i, spot) in spots.indexed)
        LineTooltipItem(
          i == 0
              ? '${_tooltipDate(trend.period, trend.buckets[spot.spotIndex])}\n'
              : '',
          strong,
          textAlign: TextAlign.left,
          children: [
            TextSpan(
              text: '●  ',
              style: TextStyle(fontSize: 12, color: spot.bar.color),
            ),
            TextSpan(text: '${spot.y.toInt()}', style: strong),
            TextSpan(text: '  ${teams[spot.barIndex].team}', style: soft),
            if (i == spots.length - 1 && c.allTeams && teams.length > 1) ...[
              TextSpan(
                text: '\n${trend.combined.values[spot.spotIndex]}',
                style: strong,
              ),
              TextSpan(
                text: '  ${trend.metric.name} across all teams',
                style: soft,
              ),
            ],
          ],
        ),
    ];
  }
}

/// A round step (1, 2, 5, 10, 20, 50, …) giving at most five grid lines.
int _axisStep(int highest) {
  for (var base = 1; ; base *= 10) {
    for (final factor in const [1, 2, 5]) {
      if (base * factor * 5 >= highest) return base * factor;
    }
  }
}

String _periodLabel(TrendPeriod period, DateTime start) {
  switch (period) {
    case TrendPeriod.week:
      final end = DateTime(start.year, start.month, start.day + 6);
      String day(DateTime d) => '${d.day} ${_months[d.month - 1].substring(0, 3)}';
      return start.year == end.year
          ? '${day(start)} – ${day(end)} ${end.year}'
          : '${day(start)} ${start.year} – ${day(end)} ${end.year}';
    case TrendPeriod.month:
      return '${_months[start.month - 1]} ${start.year}';
    case TrendPeriod.year:
      return '${start.year}';
  }
}

String _bucketLabel(TrendPeriod period, DateTime d, bool wide) {
  if (period == TrendPeriod.month) return '${d.day}';
  final name = period == TrendPeriod.week
      ? _weekdays[d.weekday - 1]
      : _months[d.month - 1];
  return wide ? name : name.substring(0, 3);
}

String _tooltipDate(TrendPeriod period, DateTime d) {
  final month = '${_months[d.month - 1]} ${d.year}';
  return period == TrendPeriod.year
      ? month
      : '${_weekdays[d.weekday - 1]}, ${d.day} $month';
}

class _TeamChip extends StatelessWidget {
  const _TeamChip({
    required this.label,
    required this.total,
    required this.selected,
    required this.tooltip,
    this.color,
    this.dashed = false,
    this.onTap,
  });

  final String label;
  final int total;
  final bool selected;
  final String tooltip;

  /// Line colour of the team; null for "All Teams".
  final Color? color;
  final bool dashed;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final color = this.color;
    final chip = Semantics(
      button: onTap != null,
      selected: selected,
      child: Material(
        color: selected ? GridPalette.surfaceHigh : Colors.transparent,
        shape: StadiumBorder(
          side: BorderSide(
            color: selected ? GridPalette.borderStrong : GridPalette.border,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (color != null) ...[
                  for (var i = 0; i < (dashed ? 2 : 1); i++)
                    Container(
                      width: dashed ? 6 : 14,
                      height: 3,
                      margin: EdgeInsets.only(left: i * 2),
                      color: color.withValues(alpha: selected ? 1 : 0.35),
                    ),
                  const SizedBox(width: 8),
                ],
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: selected ? GridPalette.text : GridPalette.faint,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '$total',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: selected ? GridPalette.text : GridPalette.faint,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return onTap == null ? chip : Tooltip(message: tooltip, child: chip);
  }
}
