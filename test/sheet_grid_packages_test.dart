import 'package:flutter_test/flutter_test.dart';
import 'package:vfxpick_pipeline/shared/widgets/sheet_grid/sheet_clipboard.dart';
import 'package:vfxpick_pipeline/shared/widgets/sheet_grid/sheet_controller.dart';
import 'package:vfxpick_pipeline/shared/widgets/sheet_grid/sheet_models.dart';
import 'package:vfxpick_pipeline/shared/widgets/sheet_grid/sheet_values.dart';

const _cols = [
  SheetColumn(
    key: 'sNo',
    label: 'S.No',
    type: SheetColumnType.integer,
    editable: false,
  ),
  SheetColumn(key: 'shot', label: 'Shot ID'),
  SheetColumn(key: 'task', label: 'Tasks'),
  SheetColumn(key: 'eta', label: 'ETA', type: SheetColumnType.date),
];

/// Rows as the server sends them: newest package (P2) first, S.No inside.
SheetRow _row(String id, String pkg, int sNo, String shot, String task) =>
    SheetRow(
      id: id,
      values: {'sNo': sNo, 'shot': shot, 'task': task},
      data: {'packageId': pkg},
    );

List<SheetRow> _serverRows() => [
  _row('G4', 'P2', 1, 'B_010', 'ROTO'),
  _row('G5', 'P2', 2, 'B_020', 'PAINT'),
  _row('G1', 'P1', 1, 'A_010', 'ROTO'),
  _row('G2', 'P1', 2, 'A_020', 'ROTO'),
  _row('G3', 'P1', 3, 'A_010', 'PAINT'),
];

SheetController _controller() {
  final c = SheetController(columns: _cols, onCommit: (_) async {
    return const SheetCommitResult.ok();
  })
    ..groupOf = ((r) => (r.data as Map?)?['packageId']?.toString())
    ..groupLabel = ((k, rows) => SheetGroupLabel(title: 'Package $k'))
    ..groupScopedSortKeys = const {'sNo'};
  c.setRows(_serverRows());
  return c;
}

List<String> _ids(SheetController c) => [for (final r in c.viewRows) r.id];

void main() {
  test('rows keep the server order: newest package first, S.No inside', () {
    final c = _controller();
    expect(_ids(c), ['G4', 'G5', 'G1', 'G2', 'G3']);
    // A header line before each package.
    final lines = c.displayItems;
    expect(lines.where((l) => l.isHeader).map((l) => l.groupKey), ['P2', 'P1']);
    expect(lines.first.isHeader, isTrue);
    expect(c.displayIndexOfRow(0), 1); // G4 sits under the P2 header
    expect(c.displayIndexOfRow(2), 4); // G1 under the P1 header
  });

  test('sorting S.No never mixes packages', () {
    final c = _controller()..grouping = false;
    c.sortBy('sNo', ascending: false);
    expect(_ids(c), ['G5', 'G4', 'G3', 'G2', 'G1']);
    c.sortBy('sNo', ascending: true);
    expect(_ids(c), ['G4', 'G5', 'G1', 'G2', 'G3']);
  });

  test('other columns sort inside packages while grouped', () {
    final c = _controller();
    c.sortBy('shot', ascending: false);
    expect(_ids(c), ['G5', 'G4', 'G2', 'G1', 'G3']);
  });

  test('S.No is never renumbered by a filter', () {
    final c = _controller();
    c.setFilter('task', SheetFilter(values: {'PAINT'}));
    expect(_ids(c), ['G5', 'G3']);
    expect([for (final r in c.viewRows) r.values['sNo']], [2, 3]);
  });

  test('collapsing a package hides its rows but keeps its header', () {
    final c = _controller();
    c.toggleGroup('P2');
    expect(_ids(c), ['G1', 'G2', 'G3']);
    expect(c.displayItems.where((l) => l.isHeader).length, 2);
    c.setAllGroupsCollapsed(false);
    expect(_ids(c), ['G4', 'G5', 'G1', 'G2', 'G3']);
  });

  test('an inserted draft sits next to its anchor without renumbering', () {
    final c = _controller();
    final draft = SheetRow(id: 'draft-1', data: {'packageId': 'P1'});
    c.insertDraft(draft, anchorId: 'G1', above: false, focusKey: 'shot');
    expect(_ids(c), ['G4', 'G5', 'G1', 'draft-1', 'G2', 'G3']);
    // Nobody else's S.No moved; the draft has none yet.
    expect(c.rowById('G2')!.values['sNo'], 2);
    expect(draft.values['sNo'], isNull);
    // The new row is selected on its Shot ID cell.
    expect(c.focusCell, CellRef(3, 1));

    final above = SheetRow(id: 'draft-2', data: {'packageId': 'P1'});
    c.insertDraft(above, anchorId: 'G1', above: true);
    expect(_ids(c), ['G4', 'G5', 'draft-2', 'G1', 'draft-1', 'G2', 'G3']);

    // Undo removes the last inserted draft.
    c.undo();
    expect(_ids(c), ['G4', 'G5', 'G1', 'draft-1', 'G2', 'G3']);
  });

  test('a package-end draft goes after the package\'s last row', () {
    final c = _controller();
    c.insertDraft(SheetRow(id: 'draft-9', data: {'packageId': 'P2'}));
    expect(_ids(c), ['G4', 'G5', 'draft-9', 'G1', 'G2', 'G3']);
  });

  test('a reload with an inserted row keeps the selection and editor on '
      'their row', () {
    final c = _controller();
    c.selectCell(const CellRef(3, 1)); // G2 / shot
    expect(c.beginEdit(), isTrue);
    // Another coordinator inserted G9 above G2: S.No 2..3 became 3..4.
    c.setRows([
      _row('G4', 'P2', 1, 'B_010', 'ROTO'),
      _row('G5', 'P2', 2, 'B_020', 'PAINT'),
      _row('G1', 'P1', 1, 'A_010', 'ROTO'),
      _row('G9', 'P1', 2, 'A_015', 'ROTO'),
      _row('G2', 'P1', 3, 'A_020', 'ROTO'),
      _row('G3', 'P1', 4, 'A_010', 'PAINT'),
    ]);
    expect(c.rowAt(c.focusCell!.row)!.id, 'G2');
    expect(c.rowAt(c.editing!.row)!.id, 'G2');
    expect(c.rowAt(c.editing!.row)!.values['sNo'], 3);
  });

  test('Ctrl+D on one row copies the row above', () async {
    final c = _controller();
    c.selectRange(const CellRef(3, 1), const CellRef(3, 2)); // G2 shot+task
    final report = await c.fillDownOrRight(down: true);
    expect(report.written, 2);
    expect(c.rowById('G2')!.values['shot'], 'A_010');
    expect(c.rowById('G2')!.values['task'], 'ROTO');
  });

  test('Ctrl+D on several rows copies the first row down', () async {
    final c = _controller();
    c.selectRange(const CellRef(2, 2), const CellRef(4, 2)); // P1 tasks
    await c.fillDownOrRight(down: true);
    expect([for (final r in c.viewRows.skip(2)) r.values['task']],
        ['ROTO', 'ROTO', 'ROTO']);
  });

  test('copy marks the range and pastes whole cells', () async {
    final c = _controller();
    c.selectRange(const CellRef(0, 1), const CellRef(0, 2));
    final matrix = c.copySelection();
    expect(matrix, [
      ['B_010', 'ROTO'],
    ]);
    expect(c.copyRange, const SheetRange(0, 1, 0, 2));
    SheetClipboard.remember(matrix);
    // The browser handed us our own TSV back: exact cells.
    final cells = SheetClipboard.fromClipboard('B_010\tROTO', null);
    c.selectCell(const CellRef(4, 1));
    await c.pasteMatrix(cells!);
    expect(c.rowById('G3')!.values['shot'], 'B_010');
    expect(c.rowById('G3')!.values['task'], 'ROTO');
  });

  test('dates show and copy as DD-MMM-YYYY and paste back', () {
    final col = _cols[3];
    expect(SheetValues.display(col, '2026-12-13'), '13-Dec-2026');
    expect(SheetValues.parse(col, '13-Dec-2026', SheetRow(id: 'x')).value,
        '2026-12-13');
  });

  test('HTML copy is a table Excel can paste', () {
    final html = SheetClipboard.toHtml([
      ['a<b', 'c'],
    ]);
    expect(html, '<table><tr><td>a&lt;b</td><td>c</td></tr></table>');
    expect(SheetClipboard.parseHtmlTable(html), [
      ['a<b', 'c'],
    ]);
  });
}
