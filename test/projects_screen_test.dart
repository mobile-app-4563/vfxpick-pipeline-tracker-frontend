import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vfxpick_pipeline/core/providers/access_provider.dart';
import 'package:vfxpick_pipeline/modules/auth/controller/auth_controller.dart';
import 'package:vfxpick_pipeline/modules/projects/controller/projects_controller.dart';
import 'package:vfxpick_pipeline/modules/projects/view/projects_screen.dart';
import 'package:vfxpick_pipeline/shared/widgets/custom_dropdown.dart';
import 'package:vfxpick_pipeline/shared/widgets/sheet_grid/grid_page_chrome.dart';
import 'package:vfxpick_pipeline/shared/widgets/sheet_grid/sheet_grid.dart';

Map<String, dynamic> _row(
  String shot, {
  String? assignment,
  String client = 'ACME',
  String show = 'Dawn',
  int package = 1,
  String department = 'Roto',
  String? artist,
  num? mandays,
  int count = 1,
}) => {
  'rowId': assignment ?? 'first-$shot',
  'assignmentId': assignment,
  'pmRowId': shot,
  'assignmentCount': count,
  'packageId': package,
  'packageName': show,
  'sNo': 1,
  'client': client,
  'show': show,
  'shotCode': shot,
  'frames': 100,
  'tasks': department,
  'clientStatus': 'WIP',
  'artistName': artist,
  'mandays': mandays,
  'department': department,
  'completeDate': '2026-09-27',
};

http.Response _json(Object body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json'},
);

void main() {
  Future<SheetController> pump(
    WidgetTester tester,
    List<Map<String, dynamic>> rows,
    List<http.Request> requests,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await tester.binding.setSurfaceSize(const Size(1500, 850));
    final router = GoRouter(
      initialLocation: '/projects',
      routes: [
        GoRoute(path: '/projects', builder: (_, _) => const ProjectsScreen()),
      ],
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => AuthController()),
          ChangeNotifierProvider(create: (_) => AccessProvider()),
          ChangeNotifierProvider(create: (_) => ProjectController()),
        ],
        child: MaterialApp.router(
          theme: ThemeData.dark(),
          routerConfig: router,
        ),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    return tester.widget<SheetGrid>(find.byType(SheetGrid)).controller;
  }

  Future<void> withServer(
    WidgetTester tester,
    List<Map<String, dynamic>> rows,
    Future<void> Function(SheetController sheet, List<http.Request> requests)
    body,
  ) async {
    final requests = <http.Request>[];
    await http.runWithClient(
      () async => body(await pump(tester, rows, requests), requests),
      () => MockClient((request) async {
        requests.add(request);
        final path = request.url.path;
        if (path.endsWith('/projects/shots')) {
          return _json({'success': true, 'shots': rows});
        }
        if (path.endsWith('/assignments/duplicate')) {
          return _json({
            'success': true,
            'assignmentId': 'new',
            'rows': [rows.first, _row('SH1', assignment: 'new', count: 2)],
          });
        }
        if (path.endsWith('/assignments')) {
          final sent = (jsonDecode(request.body)['rows'] as List).single as Map;
          final row = rows.firstWhere((r) => r['pmRowId'] == sent['pmRowId']);
          return _json({
            'success': true,
            'cellErrors': <Object>[],
            'rows': [
              {...row, ...Map<String, dynamic>.from(sent['updates'] as Map)},
            ],
          });
        }
        return _json({'success': true});
      }),
    );
    // Let the session-save and presence timers end with the page.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  }

  Finder summary(String text) => find.descendant(
    of: find.byWidgetPredicate((w) => '${w.runtimeType}' == '_SummaryNumber'),
    matching: find.text(text),
  );

  testWidgets('lists the layout columns with live, read-only shot fields', (
    tester,
  ) async {
    await withServer(
      tester,
      [
        _row('SH1', artist: 'Ann', mandays: 2, count: 2, assignment: 'a1'),
        _row('SH1', artist: 'Bob', mandays: 3, count: 2, assignment: 'a2'),
        _row('SH2', show: 'Dusk', package: 2, department: 'MM', mandays: 2.5),
      ],
      (sheet, requests) async {
        expect(tester.takeException(), isNull);
        expect(sheet.allColumns.map((c) => c.label), const [
          'S.No', 'Coordinator', 'Client', 'Show', 'Shot ID', 'Frames', //
          'Artist Name', 'Level of Shot', 'Starting Date', 'Complete Date',
          'Mandays', 'Comments', 'Complexity', 'Department', 'Support',
          'Status', 'Uploaded on',
        ]);
        expect(
          sheet.allColumns.where((c) => !c.editable).map((c) => c.key),
          const ['sNo', 'coordinator', 'client', 'show', 'shotCode', 'frames'],
        );
        // Two packages, three rows, two shots.
        expect(sheet.displayItems.where((d) => d.isHeader), hasLength(2));
        expect(sheet.rowCount, 3);
        expect(summary('2'), findsOneWidget);
        expect(summary('7.5'), findsOneWidget);

        // A department filter narrows rows and totals.
        final department = tester.widget<CustomDropdown<String>>(
          find.byType(CustomDropdown<String>).first,
        );
        expect(department.items, containsAll(['All', 'Roto', 'MM']));
        department.onChanged!('MM');
        await tester.pump();
        await tester.pump();
        expect(sheet.rowCount, 1);
        expect(summary('1'), findsOneWidget);
        expect(summary('2.5'), findsOneWidget);
      },
    );
  });

  testWidgets('an edit is saved with one request for the shot', (tester) async {
    await withServer(tester, [_row('SH1')], (sheet, requests) async {
      requests.clear();
      sheet.selectCell(CellRef(0, sheet.columnIndexOf('mandays')));
      expect(sheet.beginEdit(), isTrue);
      expect(sheet.commitEdit('1.5'), isTrue);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump();
      final save = requests.where((r) => r.method == 'PATCH').single;
      expect(jsonDecode(save.body)['rows'], [
        {
          'pmRowId': 'SH1',
          'assignmentId': null,
          'updates': {'mandays': '1.5'},
        },
      ]);
      expect(sheet.rowById('first-SH1')!.values['mandays'], 1.5);
      // Production's fields can't be edited here.
      sheet.selectCell(CellRef(0, sheet.columnIndexOf('shotCode')));
      expect(sheet.beginEdit(), isFalse);
      await tester.pump(const Duration(seconds: 5));
    });
  });

  testWidgets('a shot’s only row can be cleared but not deleted', (
    tester,
  ) async {
    await withServer(tester, [_row('SH1')], (sheet, requests) async {
      final actions = tester
          .widget<SheetGrid>(find.byType(SheetGrid))
          .rowActions!(sheet.rowAt(0)!, sheet.allColumns.first);
      bool enabled(String start) =>
          actions.firstWhere((a) => a.label.startsWith(start)).enabled;
      expect(enabled('Add artist'), isTrue);
      expect(enabled('Clear assignment'), isTrue);
      expect(enabled('Delete row'), isFalse);
      expect(find.byType(GridPageBody), findsOneWidget);

      // Adding an artist goes to the new row's Artist Name.
      actions.first.onSelected();
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(sheet.rowCount, 2);
      expect(
        sheet.focusCell,
        CellRef(sheet.viewIndexOf('new'), sheet.columnIndexOf('artistName')),
      );
      await tester.pump(const Duration(seconds: 5));
    });
  });
}
