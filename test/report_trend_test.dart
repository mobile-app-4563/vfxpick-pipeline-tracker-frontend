import 'dart:async';
import 'dart:convert';

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vfxpick_pipeline/core/models/report_trend_model.dart';
import 'package:vfxpick_pipeline/modules/auth/controller/auth_controller.dart';
import 'package:vfxpick_pipeline/modules/reports/controller/report_trend_controller.dart';
import 'package:vfxpick_pipeline/modules/reports/controller/reports_controller.dart';
import 'package:vfxpick_pipeline/modules/reports/view/reports_screen.dart';
import 'package:vfxpick_pipeline/modules/reports/view/team_trend_card.dart';

final _today = DateTime(2026, 12, 27); // a Sunday

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

String _iso(DateTime d) => d.toIso8601String().substring(0, 10);

/// What the backend answers: ROTO has 3 on the second point, PAINT 1.
Map<String, dynamic> _trend(Map<String, String> q, {bool empty = false}) {
  final d = DateTime.parse(q['date']!);
  final buckets = switch (q['period']) {
    'week' => [
      for (var i = 0; i < 7; i++)
        DateTime(d.year, d.month, d.day - d.weekday + 1 + i),
    ],
    'month' => [
      for (var i = 1; i <= DateTime(d.year, d.month + 1, 0).day; i++)
        DateTime(d.year, d.month, i),
    ],
    _ => [for (var m = 1; m <= 12; m++) DateTime(d.year, m)],
  };
  Map<String, dynamic> series(int n) => {
    'values': [
      for (var i = 0; i < buckets.length; i++) i == 1 && !empty ? n : 0,
    ],
    'total': empty ? 0 : n,
  };
  return {
    'success': true,
    'period': q['period'],
    'metric': q['metric'],
    'startDate': _iso(buckets.first),
    'endDate': _iso(buckets.last),
    'buckets': [for (final b in buckets) _iso(b)],
    'teams': [
      {'team': 'ROTO', ...series(3)},
      {'team': 'PAINT', ...series(1)},
    ],
    'combined': series(3),
  };
}

Future<void> _pumpCard(WidgetTester tester, {double width = 1300}) async {
  await tester.binding.setSurfaceSize(Size(width, 900));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData.dark(),
      home: Scaffold(
        body: SingleChildScrollView(child: TeamTrendCard(today: _today)),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

LineChartData _chart(WidgetTester tester) =>
    tester.widget<LineChart>(find.byType(LineChart)).data;

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('week, month and year show every label and point', (t) async {
    final requests = <Map<String, String>>[];
    await http.runWithClient(() async {
      await _pumpCard(t);
      expect(requests.single, {
        'period': 'week',
        'metric': 'shows',
        'date': '2026-12-27',
      });
      expect(find.text('21 Dec – 27 Dec 2026'), findsOneWidget);
      for (final day in ['Monday', 'Tuesday', 'Wednesday', 'Thursday']) {
        expect(find.text(day), findsOneWidget);
      }
      for (final day in ['Friday', 'Saturday', 'Sunday']) {
        expect(find.text(day), findsOneWidget);
      }
      expect(_chart(t).lineBarsData.first.spots, hasLength(7));
      expect(_chart(t).lineBarsData.first.spots.map((s) => s.y), [
        0, 3, 0, 0, 0, 0, 0, //
      ]);

      await _tap(t, find.text('Month'));
      expect(_chart(t).lineBarsData.first.spots, hasLength(31));
      // Dates 6+ can't be confused with the Y-axis numbers 0-3.
      for (var d = 6; d <= 31; d++) {
        expect(find.text('$d'), findsOneWidget, reason: 'date $d');
      }

      await _tap(t, find.text('Year'));
      for (final month in ['January', 'June', 'December']) {
        expect(find.text(month), findsOneWidget);
      }
      expect(_chart(t).lineBarsData.first.spots, hasLength(12));
    }, () => MockClient((r) async {
      requests.add(r.url.queryParameters);
      return _json(_trend(r.url.queryParameters));
    }));
  });

  testWidgets('narrow screens scroll and keep every label', (t) async {
    await http.runWithClient(() async {
      await _pumpCard(t, width: 390);
      expect(t.takeException(), isNull);
      expect(find.text('Mon'), findsOneWidget);
      expect(find.text('Sun'), findsOneWidget);
      await _tap(t, find.text('Month'));
      expect(t.takeException(), isNull);
      expect(find.text('31'), findsOneWidget);
    }, () => MockClient((r) async => _json(_trend(r.url.queryParameters))));
  });

  testWidgets('metric and previous / next reload the data', (t) async {
    final requests = <Map<String, String>>[];
    await http.runWithClient(() async {
      await _pumpCard(t);
      await _tap(t, find.text('Clients'));
      expect(requests.last['metric'], 'clients');
      await _tap(t, find.text('Month'));
      await _tap(t, find.byTooltip('Next month'));
      expect(requests.last['date'], '2027-01-01');
      expect(find.text('January 2027'), findsOneWidget);
      await _tap(t, find.byTooltip('Previous month'));
      expect(requests.last['date'], '2026-12-27'); // back on today
      await _tap(t, find.byTooltip('Previous month'));
      expect(find.text('November 2026'), findsOneWidget);
      await _tap(t, find.text('This month'));
      expect(find.text('December 2026'), findsOneWidget);
    }, () => MockClient((r) async {
      requests.add(r.url.queryParameters);
      return _json(_trend(r.url.queryParameters));
    }));
  });

  testWidgets('teams can be viewed alone, compared and reset', (t) async {
    await http.runWithClient(() async {
      await _pumpCard(t);
      final colors = _chart(t).lineBarsData.map((b) => b.color).toList();
      expect(colors.toSet(), hasLength(2));

      await _tap(t, find.text('PAINT'));
      expect(_chart(t).lineBarsData.single.spots[1].y, 1);
      expect(_chart(t).lineBarsData.single.color, colors[1]);
      await _tap(t, find.text('ROTO'));
      expect(_chart(t).lineBarsData, hasLength(2));
      await _tap(t, find.text('PAINT'));
      expect(_chart(t).lineBarsData.single.spots[1].y, 3);
      await _tap(t, find.text('All Teams'));
      expect(_chart(t).lineBarsData, hasLength(2));
    }, () => MockClient((r) async => _json(_trend(r.url.queryParameters))));
  });

  testWidgets('lines grow from zero whenever data loads', (t) async {
    await http.runWithClient(() async {
      double y() => _chart(t).lineBarsData.first.spots[1].y;
      Future<void> expectGrowth() async {
        // Until the response is drawn, then midway, then settled.
        for (var i = 0; i < 5; i++) {
          await t.pump();
        }
        expect(y(), 0);
        final top = _chart(t).maxY;
        await t.pump(const Duration(milliseconds: 200));
        expect(y(), allOf(greaterThan(0), lessThan(3)));
        expect(_chart(t).maxY, top); // the axis doesn't move
        await t.pumpAndSettle();
        expect(y(), 3);
      }

      for (var open = 0; open < 2; open++) {
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: TeamTrendCard(key: ValueKey(open), today: _today),
            ),
          ),
        );
        await expectGrowth();
      }
      await t.tap(find.text('Clients'));
      await expectGrowth();

      // Filtering teams doesn't replay it.
      await t.tap(find.text('ROTO'));
      await t.pump();
      expect(y(), 3);
    }, () => MockClient((r) async => _json(_trend(r.url.queryParameters))));
  });

  testWidgets('hovering lists the date, teams and combined count', (t) async {
    await http.runWithClient(() async {
      await _pumpCard(t);
      final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(t.getCenter(find.byType(LineChart)));
      await t.pumpAndSettle();
      final data = _chart(t);
      final items = data.lineTouchData.touchTooltipData.getTooltipItems([
        for (final (i, bar) in data.lineBarsData.indexed)
          LineBarSpot(bar, i, bar.spots[1]),
      ]);
      final text = [
        for (final i in items)
          '${i!.text}${i.children!.map((c) => c.text).join()}',
      ].join('\n');
      expect(text, contains('Tuesday, 22 December 2026'));
      expect(text, contains('3  ROTO'));
      expect(text, contains('1  PAINT'));
      expect(text, contains('3  shows across all teams'));
      expect(t.takeException(), isNull);
    }, () => MockClient((r) async => _json(_trend(r.url.queryParameters))));
  });

  testWidgets('empty periods keep the axis; errors can be retried', (t) async {
    var fail = true;
    await http.runWithClient(() async {
      await _pumpCard(t);
      expect(find.text('Could not load the chart'), findsOneWidget);
      fail = false;
      await _tap(t, find.text('Retry'));
      expect(
        find.text('No Delivered or WIP shows were received in this period.'),
        findsOneWidget,
      );
      expect(find.text('Monday'), findsOneWidget);
      expect(_chart(t).lineBarsData.first.spots, hasLength(7));
    }, () => MockClient((r) async => fail
        ? _json({'success': false, 'error': 'boom'}, 500)
        : _json(_trend(r.url.queryParameters, empty: true))));
  });

  test('a slow older response never replaces a newer selection', () async {
    final gates = <String, Completer<void>>{};
    await http.runWithClient(() async {
      final c = ReportTrendController(today: _today)..load();
      c.setPeriod(TrendPeriod.year);
      await pumpEventQueue();
      gates['year']!.complete();
      await pumpEventQueue();
      gates['week']!.complete();
      await pumpEventQueue();
      expect(c.trend!.period, TrendPeriod.year);
      expect(c.isLoading, isFalse);
      c.dispose();
    }, () => MockClient((r) async {
      final q = r.url.queryParameters;
      await (gates[q['period']!] = Completer<void>()).future;
      return _json(_trend(q));
    }));
  });

  testWidgets('Reports page keeps its own chart and table', (t) async {
    SharedPreferences.setMockInitialValues({});
    await t.binding.setSurfaceSize(const Size(1400, 1500));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await http.runWithClient(() async {
      await t.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => AuthController()),
            ChangeNotifierProvider(create: (_) => ReportController()),
          ],
          child: MaterialApp.router(
            theme: ThemeData.dark(),
            routerConfig: GoRouter(
              initialLocation: '/reports',
              routes: [
                GoRoute(
                  path: '/reports',
                  builder: (_, _) => const Scaffold(body: ReportsScreen()),
                ),
              ],
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('Team trends'), findsOneWidget);
      expect(find.text('Mandays by day'), findsOneWidget);
      expect(find.text('Delivered shots'), findsOneWidget);
      expect(find.text('Shiver'), findsOneWidget);
      expect(t.takeException(), isNull);
    }, () => MockClient((r) async {
      if (r.url.path.endsWith('/reports/trends')) {
        return _json(_trend(r.url.queryParameters));
      }
      return _json({
        'success': true,
        'items': [
          {
            'clientNo': '120',
            'show': 'Shiver',
            'shotId': 'SH1',
            'date': '2026-12-20',
            'mandays': 2.0,
            'progress': 'Completed',
          },
        ],
      });
    }));
  });
}
