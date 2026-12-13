import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vfxpick_pipeline/core/services/grid_session_store.dart';
import 'package:vfxpick_pipeline/shared/widgets/sheet_grid/grid_page_chrome.dart';
import 'package:vfxpick_pipeline/shared/widgets/sheet_grid/sheet_grid.dart';

const _cols = [
  SheetColumn(key: 'shot', label: 'Shot ID', width: 120, pinnedByDefault: true),
  SheetColumn(key: 'frames', label: 'Frames', type: SheetColumnType.integer, width: 90),
  SheetColumn(
    key: 'status',
    label: 'Status',
    type: SheetColumnType.select,
    options: ['WIP', 'Hold'],
    width: 120,
  ),
];

SheetController _controller() {
  final c = SheetController(columns: _cols);
  c.setRows([
    for (var i = 1; i <= 80; i++)
      SheetRow(id: 'R$i', values: {
        'shot': 'SH_$i',
        'frames': i,
        'status': i.isEven ? 'Hold' : 'WIP',
      }),
  ]);
  return c;
}

Widget _app(Widget child) => MaterialApp(
  theme: ThemeData.dark(),
  home: Scaffold(body: GridPageTheme(child: child)),
);

void main() {
  testWidgets('filters, sort, selection, checks and scroll survive a remount', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.binding.setSurfaceSize(const Size(1100, 600));

    final first = _controller();
    await tester.pumpWidget(_app(SheetGrid(controller: first, layoutStorageKey: 'u1')));
    await tester.pumpAndSettle();
    first.setFilter('status', SheetFilter(values: {'Hold'}));
    first.sortBy('frames', ascending: false);
    first.selectCell(const CellRef(5, 1)); // R70 after filter+sort
    first.toggleChecked(0);
    await tester.pump();
    final scrollable = find.byType(Scrollable).last;
    await tester.drag(scrollable, const Offset(0, -200), kind: PointerDeviceKind.touch);
    await tester.pumpAndSettle(const Duration(seconds: 1));
    final focusedId = first.rowAt(first.focusCell!.row)!.id;

    // Leave the page (dispose) and come back with a fresh controller.
    await tester.pumpWidget(_app(const SizedBox()));
    await tester.pumpAndSettle();
    final second = _controller();
    await tester.pumpWidget(_app(SheetGrid(controller: second, layoutStorageKey: 'u1')));
    await tester.pumpAndSettle();

    expect(second.filterFor('status')?.values, {'Hold'});
    expect(second.sorts.single.key, 'frames');
    expect(second.sorts.single.ascending, isFalse);
    expect(second.viewRows.first.id, 'R80');
    expect(second.rowAt(second.focusCell!.row)!.id, focusedId);
    expect(second.checkedRowIds, {'R80'});
    expect(tester.takeException(), isNull);
  });

  testWidgets('another user key does not see this state', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final a = _controller();
    await tester.pumpWidget(_app(SheetGrid(controller: a, layoutStorageKey: 'ua')));
    await tester.pumpAndSettle();
    a.setFilter('status', SheetFilter(values: {'WIP'}));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(_app(const SizedBox()));
    final b = _controller();
    await tester.pumpWidget(_app(SheetGrid(controller: b, layoutStorageKey: 'ub')));
    await tester.pumpAndSettle();
    expect(b.activeFilterCount, 0);
  });

  test('GridSessionStore round-trips JSON', () async {
    SharedPreferences.setMockInitialValues({});
    GridSessionStore.save('k', {
      'pending': {
        'GRID1': {'status': 'WIP'},
      },
      'borders': false,
    });
    await GridSessionStore.flush('k');
    final loaded = await GridSessionStore.load('k');
    expect(loaded?['borders'], isFalse);
    expect((loaded?['pending'] as Map)['GRID1'], {'status': 'WIP'});
  });

  Widget chrome() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const GridPageHeader(
        title: 'Production Management',
        icon: Icons.precision_manufacturing_outlined,
        subtitle: 'Jan–Dec working grid · edits are saved when you Sync',
        stats: [
          GridStat(label: 'shots', value: '1240'),
          GridStat(label: 'WIP', value: '310'),
          GridStat(label: 'overdue ETA', value: '12', highlight: true),
          GridStat(label: 'unsynced', value: '4', highlight: true),
        ],
      ),
      GridToolbar(
        groups: [
          GridToolbarGroup(children: [
            GridButton(icon: Icons.cloud_upload_outlined, label: 'Sync', kind: GridButtonKind.primary, badge: 4, onPressed: () {}),
            GridButton(icon: Icons.bolt, label: 'Auto-save', kind: GridButtonKind.toggle, onPressed: () {}),
          ]),
          GridToolbarGroup(children: [
            GridMenuButton(icon: Icons.upload_file_outlined, label: 'Import', entries: [
              GridMenuEntry(icon: Icons.content_paste, label: 'Paste CSV', onSelected: () {}),
            ]),
            GridButton(icon: Icons.download_outlined, label: 'Export', onPressed: () {}),
          ]),
          GridToolbarGroup(children: [
            GridButton(icon: Icons.filter_alt_outlined, label: 'Filters', badge: 3, onPressed: () {}),
            GridButton(icon: Icons.delete_outline, label: 'Delete 3 rows', kind: GridButtonKind.danger, onPressed: () {}),
          ]),
        ],
      ),
      ActiveFilterBar(
        filters: [
          ActiveFilter(label: 'Status', value: 'WIP, Hold', onRemove: () {}),
          ActiveFilter(label: 'Coordinator', value: 'Sangeetha', onRemove: () {}),
        ],
        onClearAll: () {},
      ),
      const Expanded(
        child: GridEmptyState(icon: Icons.movie_outlined, title: 'No shots', message: 'Nothing here'),
      ),
    ],
  );

  for (final width in [1400.0, 760.0]) {
    testWidgets('page chrome lays out at ${width.toInt()} px', (tester) async {
      await tester.binding.setSurfaceSize(Size(width, 800));
      await tester.pumpWidget(_app(chrome()));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Production Management'), findsOneWidget);
      expect(find.text('Clear all'), findsOneWidget);
    });
  }

  testWidgets('loading state renders skeleton rows', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 700));
    await tester.pumpWidget(_app(const GridLoadingState(message: 'Loading shots…')));
    await tester.pump();
    expect(find.text('Loading shots…'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('hidden page drops presence focus and keeps state', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final c = _controller();
    Widget host(bool active) => _app(
      TickerMode(enabled: active, child: SheetGrid(controller: c, layoutStorageKey: 'k3')),
    );
    await tester.pumpWidget(host(true));
    await tester.pumpAndSettle();
    c.selectCell(const CellRef(2, 1));
    await tester.pump();
    await tester.pumpWidget(host(false));
    await tester.pump();
    await tester.pumpWidget(host(true));
    await tester.pump();
    expect(c.focusCell, const CellRef(2, 1));
    // Still responds to the keyboard after coming back.
    await tester.tap(find.text('SH_3'));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(c.focusCell?.row, 3);
  });
}
