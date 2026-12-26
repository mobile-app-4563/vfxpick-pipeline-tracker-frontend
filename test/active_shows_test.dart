import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:vfxpick_pipeline/modules/bidding/controller/bidding_controller.dart';
import 'package:vfxpick_pipeline/modules/bidding/view/active_shows_screen.dart';
import 'package:vfxpick_pipeline/modules/projects/controller/projects_controller.dart';

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

Map<String, dynamic> _shows(int count) => {
  'success': true,
  'rows': [
    for (var i = 1; i <= count; i++)
      {
        'sNo': i,
        'client': 'Client $i',
        'show': 'Show $i',
        'pkg': 'Pkg_$i',
        'tasks': 'ROTO',
        'eta': '2026-12-13',
        'totalShots': 7,
      },
  ],
  'summary': {'activeClients': 11, 'activeShows': 22, 'activeShots': 333},
  'options': {
    'clients': ['Client 1'],
    'tasks': ['ROTO'],
  },
};

Future<void> _pump(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(1400, 900));
  await tester.pumpWidget(
    ChangeNotifierProvider(
      create: (_) => BiddingController(),
      child: MaterialApp(
        theme: ThemeData.dark(),
        home: const Scaffold(body: ActiveShowsScreen()),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  testWidgets('shows the seven columns, right-aligned totals and pages', (
    tester,
  ) async {
    final requests = <Uri>[];
    await http.runWithClient(() async {
      await _pump(tester);
      for (final label in const [
        'S.No', 'Client', 'Show', 'Pkg', 'Tasks', 'ETA', 'Total Shots', //
      ]) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      expect(find.text('13-Dec-2026'), findsNWidgets(50));
      for (final value in const ['11', '22', '333']) {
        expect(find.text(value), findsWidgets);
      }
      expect(tester.getTopRight(find.text('Active Shots')).dx, greaterThan(1200));
      expect(
        tester.getBottomLeft(find.text('Active Clients')).dy,
        lessThan(tester.getTopLeft(find.text('Pkg')).dy),
      );

      expect(find.text('1–50 of 60'), findsOneWidget);
      expect(find.text('Client 60'), findsNothing);
      await tester.tap(find.byTooltip('Next page'));
      await tester.pump();
      expect(find.text('51–60 of 60'), findsOneWidget);
      expect(find.text('Client 60'), findsOneWidget);

      await tester.enterText(find.byType(TextField).first, 'shiver');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 50));
      expect(requests.last.path, endsWith('/bidding/active-shows'));
      expect(requests.last.queryParameters, {'search': 'shiver'});
    }, () => MockClient((request) async {
      requests.add(request.url);
      return _json(_shows(60));
    }));
  });

  testWidgets('reports a failed load', (tester) async {
    await http.runWithClient(() async {
      await _pump(tester);
      expect(find.text('Could not load active shows'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
    }, () => MockClient((_) async => _json({'success': false, 'error': 'No'}, 500)));
  });

  test('a slow earlier answer does not overwrite newer filters', () async {
    await http.runWithClient(() async {
      final controller = BiddingController()..setActiveSearch('slow');
      controller.setActiveSearch('fast');
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(controller.activeShows, hasLength(1));
      expect(controller.activeShowsLoading, isFalse);
    }, () => MockClient((request) async {
      final slow = request.url.queryParameters['search'] == 'slow';
      await Future<void>.delayed(Duration(milliseconds: slow ? 60 : 5));
      return _json(_shows(slow ? 9 : 1));
    }));
  });

  test('Projects asks for active shots and drops one that leaves', () async {
    Map<String, dynamic> shot(String id, String status) => {
      'shotId': id,
      'shotCode': id,
      'status': status,
    };
    final urls = <Uri>[];
    await http.runWithClient(() async {
      final controller = ProjectController();
      await controller.loadShots();
      expect(urls.single.queryParameters['scope'], 'active');
      expect(controller.shots, hasLength(2));

      await controller.updateShot('A', {'internalStatus': 'Hold'});
      expect(controller.shots, hasLength(2));
      controller.applyRemoteShot(shot('B', 'Delivered'));
      expect(controller.shots.map((s) => s.shotId), ['A']);
    }, () => MockClient((request) async {
      if (request.method == 'GET') {
        urls.add(request.url);
        return _json({
          'success': true,
          'shots': [shot('A', 'WIP'), shot('B', 'Awaiting Approval')],
        });
      }
      return _json({
        'success': true,
        'shot': {...shot('A', 'WIP'), 'internalStatus': 'Hold'},
      });
    }));
  });
}
