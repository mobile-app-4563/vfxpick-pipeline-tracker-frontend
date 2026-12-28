import 'package:flutter/foundation.dart';

import '../../../core/models/report_trend_model.dart';
import '../../../core/services/report_service.dart';

/// State of the team trend chart on the Reports page. Owned by the chart, so
/// it never affects the rest of the page (or outlives a signed-in session).
class ReportTrendController extends ChangeNotifier {
  ReportTrendController({this._today}) {
    _anchor = _now;
  }

  final ReportService _service = ReportService();
  final DateTime? _today;
  late DateTime _anchor;

  TrendPeriod _period = TrendPeriod.week;
  TrendMetric _metric = TrendMetric.shows;
  Set<String> _selectedTeams = {};
  ReportTrend? _trend;
  bool _isLoading = false;
  String? _error;
  int _requestId = 0;
  bool _disposed = false;

  TrendPeriod get period => _period;
  TrendMetric get metric => _metric;

  /// The last loaded data; kept while the next period is loading.
  ReportTrend? get trend => _trend;
  bool get isLoading => _isLoading;
  String? get error => _error;

  bool get allTeams => _selectedTeams.isEmpty;
  bool isTeamSelected(String team) => _selectedTeams.contains(team);

  /// The series to draw: every team, or only the selected ones.
  List<TrendSeries> get visibleTeams => [
    for (final t in _trend?.teams ?? const <TrendSeries>[])
      if (allTeams || _selectedTeams.contains(t.team)) t,
  ];

  DateTime get _now {
    final now = _today ?? DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  DateTime _startOf(DateTime d) => switch (_period) {
    TrendPeriod.week => DateTime(d.year, d.month, d.day - (d.weekday - 1)),
    TrendPeriod.month => DateTime(d.year, d.month),
    TrendPeriod.year => DateTime(d.year),
  };

  DateTime get periodStart => _startOf(_anchor);
  bool get isCurrentPeriod => periodStart == _startOf(_now);

  void setPeriod(TrendPeriod value) {
    if (value == _period) return;
    _period = value;
    load();
  }

  void setMetric(TrendMetric value) {
    if (value == _metric) return;
    _metric = value;
    load();
  }

  /// Move [delta] weeks / months / years.
  void step(int delta) {
    final start = periodStart;
    _anchor = switch (_period) {
      TrendPeriod.week => DateTime(
        start.year,
        start.month,
        start.day + 7 * delta,
      ),
      TrendPeriod.month => DateTime(start.year, start.month + delta),
      TrendPeriod.year => DateTime(start.year + delta),
    };
    // Back on the current period: anchor on today, so switching from Year to
    // Week opens this week and not the first week of January.
    if (isCurrentPeriod) _anchor = _now;
    load();
  }

  void goToCurrent() {
    if (isCurrentPeriod) return;
    _anchor = _now;
    load();
  }

  void showAllTeams() {
    _selectedTeams = {};
    notifyListeners();
  }

  /// From "All Teams" a tap shows just that team; further taps add or remove
  /// teams to compare. Removing the last one goes back to all.
  void toggleTeam(String team) {
    final next = {..._selectedTeams};
    if (!next.remove(team)) next.add(team);
    _selectedTeams = next;
    notifyListeners();
  }

  Future<void> load() async {
    final id = ++_requestId;
    _isLoading = true;
    _error = null;
    notifyListeners();
    ReportTrend? trend;
    String? error;
    try {
      trend = ReportTrend.fromJson(
        await _service.getTrends(
          period: _period,
          metric: _metric,
          date: _anchor,
        ),
      );
    } catch (e) {
      error = e.toString();
    }
    // A newer selection was made while this one was loading.
    if (_disposed || id != _requestId) return;
    _trend = trend;
    _error = error;
    _isLoading = false;
    if (trend != null) {
      final known = {for (final t in trend.teams) t.team};
      _selectedTeams = _selectedTeams.intersection(known);
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
