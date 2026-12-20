import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vfxpick_pipeline/shared/widgets/sheet_grid/sheet_grid.dart';

const _cols = [
  SheetColumn(
    key: 'sNo',
    label: 'S.No',
    type: SheetColumnType.integer,
    width: 84,
    minWidth: 80,
    editable: false,
    pinnedByDefault: true,
  ),
  SheetColumn(key: 'shot', label: 'Shot ID', width: 140, pinnedByDefault: true),
  SheetColumn(key: 'task', label: 'Tasks', width: 900),
];

const _rowH = 34.0;
const _headerH = 40.0;

void main() {
  late SheetController c;
  final inserted = <String>[];

  Future<Offset> pump(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.binding.setSurfaceSize(const Size(1000, 600));
    c = SheetController(columns: _cols)
      ..groupOf = ((r) => (r.data as Map?)?['pkg'] as String?)
      ..groupLabel = ((k, rows) =>
          SheetGroupLabel(title: 'Pkg $k', subtitle: '${rows.length} rows'));
    c.setRows([
      for (var i = 1; i <= 4; i++)
        SheetRow(
          id: 'G$i',
          values: {'sNo': i <= 2 ? i : i - 2, 'shot': 'SH_$i', 'task': 'ROTO'},
          data: {'pkg': i <= 2 ? 'B' : 'A'},
        ),
    ]);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: SheetGrid(
            controller: c,
            layoutStorageKey: 'groups',
            rowActions: (row, col) => [
              SheetRowAction(
                label: 'Insert row above',
                icon: Icons.vertical_align_top,
                onSelected: () => inserted.add(row.id),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final pane = find.byWidgetPredicate(
      (w) => w is Listener && w.onPointerDown != null && w.key != null,
    );
    return tester.getTopLeft(pane.first);
  }

  testWidgets('package headers render, collapse on click, S.No header shows',
      (tester) async {
    final origin = await pump(tester);
    expect(find.textContaining('Pkg B', findRichText: true), findsOneWidget);
    expect(find.textContaining('Pkg A', findRichText: true), findsOneWidget);
    expect(find.text('S.No'), findsOneWidget);
    // The S.No header label is not squeezed to nothing.
    expect(tester.getSize(find.text('S.No')).width, greaterThan(20));

    // Click the first header line: package B collapses.
    await tester.tapAt(origin + const Offset(200, _headerH + _rowH / 2));
    await tester.pumpAndSettle();
    expect(c.isCollapsed('B'), isTrue);
    expect([for (final r in c.viewRows) r.id], ['G3', 'G4']);
    expect(find.text('SH_1'), findsNothing);
  });

  testWidgets('right-click a row offers the host row actions', (tester) async {
    final origin = await pump(tester);
    // Line 0 = header B, line 1 = G1.
    final gesture = await tester.startGesture(
      origin + const Offset(200, _headerH + _rowH * 1.5),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await gesture.up();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Insert row above'));
    await tester.pumpAndSettle();
    expect(inserted, ['G1']);
  });

  testWidgets('the scrollbars sit in their own gutters', (tester) async {
    final origin = await pump(tester);
    final pane = tester.getRect(
      find.byWidgetPredicate(
        (w) => w is Listener && w.onPointerDown != null && w.key != null,
      ),
    );
    expect(pane.topLeft, origin);
    // The scrolling cells end 14px before the pane's right and bottom edges,
    // where the vertical and horizontal thumbs are painted.
    final cells = tester.getRect(
      find.byWidgetPredicate(
        (w) => w is SingleChildScrollView && w.scrollDirection == Axis.horizontal,
      ),
    );
    expect(cells.right, closeTo(pane.right - 14, 0.5));
    expect(cells.bottom, closeTo(pane.bottom - 14, 0.5));
    expect(find.byType(Scrollbar), findsNWidgets(2));
  });
}
