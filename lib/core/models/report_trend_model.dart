/// X-axis range of the Reports trend chart. [name] is the API value.
enum TrendPeriod {
  week('Week'),
  month('Month'),
  year('Year');

  const TrendPeriod(this.label);
  final String label;
}

/// What the Reports trend chart counts. [name] is the API value.
enum TrendMetric {
  shows('Shows'),
  shots('Shots'),
  clients('Clients');

  const TrendMetric(this.label);
  final String label;
}

/// One line of the chart: a count per bucket and the distinct count of the
/// whole period (not the sum of [values]: a client seen on three days is one).
class TrendSeries {
  const TrendSeries({
    required this.team,
    required this.values,
    required this.total,
  });

  final String team;
  final List<int> values;
  final int total;

  factory TrendSeries.fromJson(Map<String, dynamic> json) => TrendSeries(
    team: json['team']?.toString() ?? '',
    values: [
      for (final v in (json['values'] as List<dynamic>?) ?? const [])
        (v as num).toInt(),
    ],
    total: (json['total'] as num?)?.toInt() ?? 0,
  );
}

/// Response of `GET /reports/trends`.
class ReportTrend {
  const ReportTrend({
    required this.period,
    required this.metric,
    required this.startDate,
    required this.endDate,
    required this.buckets,
    required this.teams,
    required this.combined,
  });

  final TrendPeriod period;
  final TrendMetric metric;
  final DateTime startDate;
  final DateTime endDate;

  /// Start date of every point: each day, or the 1st of each month.
  final List<DateTime> buckets;
  final List<TrendSeries> teams;

  /// All teams together, with work shared by several teams counted once.
  final TrendSeries combined;

  factory ReportTrend.fromJson(Map<String, dynamic> json) => ReportTrend(
    period: TrendPeriod.values.byName(json['period'] as String),
    metric: TrendMetric.values.byName(json['metric'] as String),
    startDate: DateTime.parse(json['startDate'] as String),
    endDate: DateTime.parse(json['endDate'] as String),
    buckets: [
      for (final b in json['buckets'] as List<dynamic>)
        DateTime.parse(b as String),
    ],
    teams: [
      for (final t in json['teams'] as List<dynamic>)
        TrendSeries.fromJson(t as Map<String, dynamic>),
    ],
    combined: TrendSeries.fromJson(json['combined'] as Map<String, dynamic>),
  );
}
