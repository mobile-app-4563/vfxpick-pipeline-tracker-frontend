import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vfxpick_pipeline/shared/widgets/sheet_grid/grid_page_chrome.dart';
import 'package:vfxpick_pipeline/shared/widgets/sheet_grid/sheet_grid.dart';

const _cols = [
  SheetColumn(key: 'shot', label: 'Shot ID', width: 120, pinnedByDefault: true),
  SheetColumn(key: 'frames', label: 'Frames', type: SheetColumnType.integer, width: 90),
  SheetColumn(key: 'md', label: 'Man-days', type: SheetColumnType.decimal, width: 100),
  SheetColumn(
    key: 'status',
    label: 'Status',
    type: SheetColumnType.select,
    options: ['WIP', 'Hold', 'Delivered'],
    strictOptions: true,
    styler: SheetStatusStyles.statusPill,
    width: 120,
  ),
  SheetColumn(key: 'eta', label: 'ETA', type: SheetColumnType.date, width: 130),
];

// Layout constants of the test grid.
const _rowH = 34.0;
const _headerH = 40.0;
const _checkW = 38.0;

late List<SheetChangeBatch> committed;

SheetController _controller() {
  committed = [];
  final c = SheetController(
    columns: _cols,
    onCommit: (b) async {
      committed.add(b);
      return const SheetCommitResult.ok();
    },
  );
  c.setRows([
    for (var i = 1; i <= 30; i++)
      SheetRow(id: 'R$i', values: {
        'shot': 'SH_${i.toString().padLeft(3, '0')}',
        'frames': i * 10,
        'md': 1.5,
        'status': i.isEven ? 'Hold' : 'WIP',
      }),
  ]);
  return c;
}

Future<SheetController> _pump(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
  await tester.binding.setSurfaceSize(const Size(1200, 700));
  final c = _controller();
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData.dark(),
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(10),
          child: SheetGrid(controller: c, layoutStorageKey: 'test'),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return c;
}

/// Global centre of a body cell (row, visible col) — derived from the grid's
/// pane, so it follows the real layout.
Offset _cellCenter(WidgetTester tester, SheetController c, int row, int col) {
  final pane = find.byWidgetPredicate((w) => w is Listener && w.onPointerDown != null && w.key != null);
  final origin = tester.getTopLeft(pane.first);
  var x = _checkW;
  for (var i = 0; i < col; i++) {
    x += c.widthOf(c.visibleColumns[i]);
  }
  x += c.widthOf(c.visibleColumns[col]) / 2;
  return origin + Offset(x, _headerH + row * _rowH + _rowH / 2);
}

Future<void> _click(WidgetTester tester, Offset at) async {
  final g = await tester.startGesture(at, kind: PointerDeviceKind.mouse, buttons: kPrimaryMouseButton);
  await g.up();
  await tester.pump();
}

void main() {
  testWidgets('renders headers, pinned column and status bar', (tester) async {
    await _pump(tester);
    expect(find.text('Shot ID'), findsOneWidget);
    expect(find.text('Status'), findsOneWidget);
    expect(find.text('SH_001'), findsOneWidget);
    expect(find.text('30 rows'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('click selects; typing edits; Enter commits and moves down', (tester) async {
    final c = await _pump(tester);
    await _click(tester, _cellCenter(tester, c, 0, 1));
    expect(c.focusCell, const CellRef(0, 1));

    await tester.sendKeyEvent(LogicalKeyboardKey.digit7);
    await tester.pump();
    expect(c.editing, const CellRef(0, 1));
    await tester.enterText(find.byType(TextField), '77');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(c.rowById('R1')!.values['frames'], 77);
    expect(c.focusCell, const CellRef(1, 1));
    expect(committed.single.changes.single.newValue, 77);
  });

  testWidgets(
    'the character that opens the editor is not selected, so typing appends',
    (tester) async {
      final c = await _pump(tester);
      await _click(tester, _cellCenter(tester, c, 0, 1));
      await tester.sendKeyEvent(LogicalKeyboardKey.digit4);
      await tester.pumpAndSettle();
      final text = tester.widget<TextField>(find.byType(TextField)).controller!;
      expect(text.text, '4');
      expect(text.selection, const TextSelection.collapsed(offset: 1));
    },
    // Desktop selects all text on focus by default, as web does.
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets('invalid value keeps the editor open with an error', (tester) async {
    final c = await _pump(tester);
    await _click(tester, _cellCenter(tester, c, 0, 1));
    await tester.sendKeyEvent(LogicalKeyboardKey.f2);
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'abc');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(c.editing, isNotNull);
    expect(find.textContaining('not a whole number'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(c.editing, isNull);
    expect(c.rowById('R1')!.values['frames'], 10);
  });

  testWidgets('type-ahead dropdown picks a status', (tester) async {
    final c = await _pump(tester);
    await _click(tester, _cellCenter(tester, c, 0, 3));
    await tester.sendKeyEvent(LogicalKeyboardKey.keyD);
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'del');
    await tester.pumpAndSettle();
    expect(find.text('Delivered'), findsWidgets);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(c.rowById('R1')!.values['status'], 'Delivered');
  });

  testWidgets('arrow keys, Tab and shift-extend selection with Sum', (tester) async {
    final c = await _pump(tester);
    await _click(tester, _cellCenter(tester, c, 0, 1));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(c.focusCell, const CellRef(1, 2));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(c.selection, const SheetRange(0, 1, 2, 2));
    // frames 10+20+30 + man-days 1.5*3
    expect(find.text('64.5'), findsOneWidget);
    expect(find.text('   Sum '), findsOneWidget);
    expect(find.text('   Average '), findsOneWidget);
  });

  testWidgets('drag selects a range', (tester) async {
    final c = await _pump(tester);
    final g = await tester.startGesture(_cellCenter(tester, c, 0, 1), kind: PointerDeviceKind.mouse, buttons: kPrimaryMouseButton);
    await g.moveTo(_cellCenter(tester, c, 3, 2));
    await g.up();
    await tester.pump();
    expect(c.selection, const SheetRange(0, 1, 3, 2));
  });

  testWidgets('fill handle drag extends a series', (tester) async {
    final c = await _pump(tester);
    c.rowById('R3')!.values['frames'] = 999;
    c.rowById('R4')!.values['frames'] = 999;
    // Select Frames rows 0-1 (10, 20), then drag the handle down 2 rows.
    final g1 = await tester.startGesture(_cellCenter(tester, c, 0, 1), kind: PointerDeviceKind.mouse, buttons: kPrimaryMouseButton);
    await g1.moveTo(_cellCenter(tester, c, 1, 1));
    await g1.up();
    await tester.pump();
    final pane = find.byWidgetPredicate((w) => w is Listener && w.onPointerDown != null && w.key != null);
    final origin = tester.getTopLeft(pane.first);
    final handle = origin +
        Offset(_checkW + c.widthOf(c.visibleColumns[0]) + c.widthOf(c.visibleColumns[1]) - 2,
            _headerH + 2 * _rowH - 2);
    final g2 = await tester.startGesture(handle, kind: PointerDeviceKind.mouse, buttons: kPrimaryMouseButton);
    await g2.moveTo(_cellCenter(tester, c, 3, 1));
    await g2.up();
    await tester.pumpAndSettle();
    expect([for (var i = 0; i < 4; i++) c.viewRows[i].values['frames']], [10, 20, 30, 40]);
    expect(committed.last.source, SheetChangeSource.fill);
  });

  testWidgets('checkbox column toggles rows with shift ranges', (tester) async {
    final c = await _pump(tester);
    final pane = find.byWidgetPredicate((w) => w is Listener && w.onPointerDown != null && w.key != null);
    final origin = tester.getTopLeft(pane.first);
    await _click(tester, origin + const Offset(_checkW / 2, _headerH + _rowH / 2));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await _click(tester, origin + const Offset(_checkW / 2, _headerH + 3 * _rowH + _rowH / 2));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(c.checkedRowIds, {'R1', 'R2', 'R3', 'R4'});
  });

  testWidgets('Delete clears, Ctrl+Z undoes, Ctrl+Y redoes', (tester) async {
    final c = await _pump(tester);
    await _click(tester, _cellCenter(tester, c, 0, 1));
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pumpAndSettle();
    expect(c.rowById('R1')!.values['frames'], isNull);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(c.rowById('R1')!.values['frames'], 10);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyY);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(c.rowById('R1')!.values['frames'], isNull);
  });

  testWidgets('Ctrl+F opens find; Ctrl+H replaces all', (tester) async {
    final c = await _pump(tester);
    await _click(tester, _cellCenter(tester, c, 0, 0));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyH);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'SH_');
    await tester.pumpAndSettle();
    expect(find.text('– of 30'), findsOneWidget);
    await tester.enterText(fields.at(1), 'B2_');
    await tester.tap(find.text('Replace all (30)'));
    await tester.pumpAndSettle();
    expect(c.rowById('R5')!.values['shot'], 'B2_005');
  });

  testWidgets('header click sorts; filter panel filters by value', (tester) async {
    final c = await _pump(tester);
    await tester.tap(find.text('Frames'));
    await tester.pump();
    await tester.tap(find.text('Frames'));
    await tester.pumpAndSettle();
    expect(c.viewRows.first.id, 'R30');

    // Open Status filter menu via its dropdown icon.
    final statusHeader = find.ancestor(of: find.text('Status'), matching: find.byType(Row)).first;
    await tester.tap(find.descendant(of: statusHeader, matching: find.byIcon(Icons.arrow_drop_down)));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull); // panel lays out without overflow
    final wip = find.widgetWithText(CheckboxListTile, 'WIP');
    await tester.ensureVisible(wip);
    await tester.tap(wip);
    await tester.pump();
    await tester.ensureVisible(find.text('Apply'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(c.viewRows.every((r) => r.values['status'] == 'Hold'), isTrue);
    expect(find.text('15 of 30 rows'), findsOneWidget);
  });

  testWidgets('columns dialog hides/pins; bulk edit applies to checked rows', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.binding.setSurfaceSize(const Size(1200, 760));
    final c = _controller();
    c.setColumns([
      for (final col in _cols)
        col.key == 'status'
            ? const SheetColumn(
                key: 'status',
                label: 'Status',
                type: SheetColumnType.select,
                options: ['WIP', 'Hold', 'Delivered'],
                strictOptions: true,
                bulkEditable: true,
              )
            : col,
    ]);
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData.dark(),
      home: Scaffold(body: SheetGrid(controller: c)),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Columns: show, hide, reorder, pin'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    // Untick "Man-days" (the 3rd checkbox), pin "Frames".
    await tester.tap(find.byType(Checkbox).at(2));
    await tester.pump();
    expect(c.isHidden('md'), isTrue);
    await tester.tap(find.byTooltip('Pin left').first);
    await tester.pump();
    expect(c.pinnedCount, 2);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();

    c.toggleChecked(0);
    c.toggleChecked(1);
    await tester.pump();
    await tester.tap(find.text('Bulk edit (2)'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.enterText(find.byType(TextField).last, 'Delivered');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply to 2 row(s)'));
    await tester.pumpAndSettle();
    expect(c.rowById('R1')!.values['status'], 'Delivered');
    expect(c.rowById('R2')!.values['status'], 'Delivered');
    expect(committed.last.source, SheetChangeSource.bulk);

    await tester.tap(find.byTooltip('Freeze columns'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('No frozen columns'));
    await tester.pumpAndSettle();
    expect(c.pinnedCount, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('remote cursor is drawn and blocks editing', (tester) async {
    final c = await _pump(tester);
    c.setRemoteCursors(const [
      RemoteCursor(connId: 'x', userId: 'U2', name: 'Ravi Kumar', color: Color(0xFFF97316), rowId: 'R1', field: 'frames', editing: true),
    ]);
    await tester.pump();
    expect(find.text('Ravi'), findsOneWidget);
    expect(find.text('RK'), findsOneWidget); // status-bar avatar
    await _click(tester, _cellCenter(tester, c, 0, 1));
    await tester.sendKeyEvent(LogicalKeyboardKey.f2);
    await tester.pump();
    expect(c.editing, isNull);
    expect(find.textContaining('Ravi Kumar is editing'), findsOneWidget);
  });

  testWidgets('the calendar icon of an open date cell picks a date', (
    tester,
  ) async {
    final c = await _pump(tester);
    await _click(tester, _cellCenter(tester, c, 0, 4));
    await tester.sendKeyEvent(LogicalKeyboardKey.f2);
    await tester.pumpAndSettle();
    await _click(
      tester,
      tester.getCenter(find.byIcon(Icons.calendar_today_outlined)),
    );
    await tester.pumpAndSettle();
    expect(find.byType(DatePickerDialog), findsOneWidget);
    await tester.tap(find.text('15'));
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    final now = DateTime.now();
    expect(
      c.rowById('R1')!.values['eta'],
      SheetValues.isoDate(DateTime(now.year, now.month, 15)),
    );
    expect(committed.single.changes.single.key, 'eta');
    expect(c.editing, isNull);
  });

  testWidgets('a date outside the calendar range still opens the picker', (
    tester,
  ) async {
    final c = await _pump(tester);
    c.rowById('R1')!.values['eta'] = '1926-12-13';
    await _click(tester, _cellCenter(tester, c, 0, 4));
    await tester.sendKeyEvent(LogicalKeyboardKey.f2);
    await tester.pumpAndSettle();
    await _click(
      tester,
      tester.getCenter(find.byIcon(Icons.calendar_today_outlined)),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(DatePickerDialog), findsOneWidget);
  });

  testWidgets('Unpin all releases every pinned column, hidden ones too', (
    tester,
  ) async {
    final c = await _pump(tester);
    c
      ..setPinned('md', true)
      ..setPinned('status', true)
      ..setHidden('status', true);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Unpin all (2)'));
    await tester.pumpAndSettle();
    expect(c.pinnedCount, 0);
    expect(c.allColumns.any((col) => c.isPinned(col.key)), isFalse);
    expect(find.textContaining('Unpin all'), findsNothing);
  });

  testWidgets('a short window keeps the whole grid on screen', (tester) async {
    await _pump(tester);
    final c = _controller();
    for (final height in const [420.0, 520.0, 800.0]) {
      await tester.binding.setSurfaceSize(Size(900, height));
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            body: GridPageBody(
              chrome: const [SizedBox(height: 260, child: Text('chrome'))],
              grid: SheetGrid(controller: c),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final grid = tester.getRect(find.byType(SheetGrid));
      expect(grid.bottom, lessThanOrEqualTo(height), reason: '$height');
      expect(grid.height, greaterThan(300), reason: '$height');
      expect(tester.takeException(), isNull);
    }
  });
}
