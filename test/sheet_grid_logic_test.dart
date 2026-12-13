import 'package:flutter/painting.dart' show Color;
import 'package:flutter_test/flutter_test.dart';
import 'package:vfxpick_pipeline/shared/widgets/sheet_grid/sheet_clipboard.dart';
import 'package:vfxpick_pipeline/shared/widgets/sheet_grid/sheet_controller.dart';
import 'package:vfxpick_pipeline/shared/widgets/sheet_grid/sheet_models.dart';
import 'package:vfxpick_pipeline/shared/widgets/sheet_grid/sheet_values.dart';

const _cols = [
  SheetColumn(key: 'shot', label: 'Shot ID', pinnedByDefault: true),
  SheetColumn(key: 'frames', label: 'Frames', type: SheetColumnType.integer),
  SheetColumn(key: 'md', label: 'Man-days', type: SheetColumnType.decimal),
  SheetColumn(key: 'eta', label: 'ETA', type: SheetColumnType.date),
  SheetColumn(
    key: 'status',
    label: 'Status',
    type: SheetColumnType.select,
    options: ['WIP', 'Hold', 'Delivered'],
    strictOptions: true,
  ),
  SheetColumn(key: 'sno', label: 'S No', editable: false),
];

SheetController _controller({List<SheetCommitFailure> fail = const []}) {
  final committed = <SheetChangeBatch>[];
  final c = SheetController(
    columns: _cols,
    onCommit: (b) async {
      committed.add(b);
      return SheetCommitResult(
        fail.where((f) => b.changes.any((x) => x.rowId == f.rowId && x.key == f.key)).toList(),
      );
    },
    createDraftRow: () => null,
  );
  c.setRows([
    for (var i = 1; i <= 3; i++)
      SheetRow(id: 'R$i', values: {
        'shot': 'SH_00$i',
        'frames': i * 10,
        'md': i * 0.5,
        'eta': '2026-08-0$i',
        'status': i == 2 ? 'Hold' : 'WIP',
        'sno': i,
      }),
  ]);
  return c;
}

void main() {
  group('SheetValues', () {
    test('parses and validates by type', () {
      final row = SheetRow(id: 'x');
      expect(SheetValues.parse(_cols[1], '1,200', row).value, 1200);
      expect(SheetValues.parse(_cols[1], '12.5', row).isOk, isFalse);
      expect(SheetValues.parse(_cols[1], '-3', row).isOk, isFalse);
      expect(SheetValues.parse(_cols[2], '2.345', row).value, 2.35);
      expect(SheetValues.parse(_cols[2], 'abc', row).isOk, isFalse);
      expect(SheetValues.parse(_cols[3], '20/08/2026', row).value, '2026-08-20');
      expect(SheetValues.parse(_cols[3], '2026-08-20', row).value, '2026-08-20');
      expect(SheetValues.parse(_cols[3], '20 Aug 2026', row).value, '2026-08-20');
      expect(SheetValues.parse(_cols[3], '31/02/2026', row).isOk, isFalse);
      expect(SheetValues.parse(_cols[4], 'wip', row).value, 'WIP');
      expect(SheetValues.parse(_cols[4], 'Nope', row).isOk, isFalse);
      expect(SheetValues.parse(_cols[1], '', row).value, isNull);
    });

    test('fill series: copy, numbers, versions, dates', () {
      expect(SheetValues.fillSeries(_cols[1], [5], 2), [5, 5]);
      expect(SheetValues.fillSeries(_cols[1], [5], 2, alternate: true), [6, 7]);
      expect(SheetValues.fillSeries(_cols[1], [1, 3], 2), [5, 7]);
      expect(SheetValues.fillSeries(_cols[0], ['v003'], 2), ['v004', 'v005']);
      expect(SheetValues.fillSeries(_cols[0], ['Batch A'], 2), ['Batch A', 'Batch A']);
      expect(SheetValues.fillSeries(_cols[3], ['2026-08-31'], 2), ['2026-09-01', '2026-09-02']);
      expect(SheetValues.fillSeries(_cols[3], ['2026-08-10'], 1, backward: true), ['2026-08-09']);
    });

    test('natural sort', () {
      final list = ['SH_10', 'SH_9', 'SH_100']..sort(SheetValues.naturalCompare);
      expect(list, ['SH_9', 'SH_10', 'SH_100']);
    });
  });

  group('SheetClipboard', () {
    test('TSV with Excel quoting round-trips', () {
      final m = [
        ['a', 'b\tc'],
        ['line1\nline2', 'say "hi"'],
      ];
      expect(SheetClipboard.parseTsv(SheetClipboard.toTsv(m)), m);
      expect(SheetClipboard.parseTsv('1\t2\n3\t4\n'), [
        ['1', '2'],
        ['3', '4'],
      ]);
    });

    test('HTML table with colspan and entities', () {
      const html =
          '<p>x</p><table><tr><th>Shot</th><th>Status</th></tr>'
          '<tr><td colspan="2">A &amp; B</td></tr>'
          '<tr><td>SH_1</td><td>W<b>I</b>P</td></tr></table>';
      expect(SheetClipboard.parseHtmlTable(html), [
        ['Shot', 'Status'],
        ['A & B', ''],
        ['SH_1', 'WIP'],
      ]);
    });
  });

  group('SheetController', () {
    test('pinned columns come first', () {
      final c = _controller();
      expect(c.visibleColumns.first.key, 'shot');
      c.setPinned('status', true);
      expect(c.visibleColumns.take(2).map((x) => x.key), ['shot', 'status']);
      expect(c.pinnedCount, 2);
    });

    test('edit, undo, redo', () async {
      final c = _controller();
      c.selectCell(const CellRef(0, 1));
      expect(c.beginEdit(), isTrue);
      expect(c.commitEdit('abc'), isFalse); // invalid frames
      expect(c.editError, isNotNull);
      expect(c.commitEdit('99'), isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(c.rowById('R1')!.values['frames'], 99);
      await c.undo();
      expect(c.rowById('R1')!.values['frames'], 10);
      await c.redo();
      expect(c.rowById('R1')!.values['frames'], 99);
    });

    test('read-only column cannot be edited', () {
      final c = _controller();
      c.selectCell(const CellRef(0, 5));
      expect(c.beginEdit(), isFalse);
    });

    test('paste block grows rows with drafts and skips invalid cells', () async {
      final c = _controller();
      c.createDraftRow = () => SheetRow(id: 'new-${c.rows.length}');
      c.selectCell(const CellRef(2, 1)); // last row, Frames
      final report = await c.pasteMatrix([
        ['5', '1.5'],
        ['x', '2'],
        ['7', '3'],
      ]);
      expect(report.added, 2);
      expect(report.invalid, 1);
      expect(report.written, 5);
      expect(c.rows.length, 5);
      expect(c.rows.last.isDraft, isTrue);
      expect(c.rows.last.values['frames'], 7);
      await c.undo();
      expect(c.rows.length, 3);
      expect(c.rowById('R3')!.values['frames'], 30);
    });

    test('single value fills the whole selection', () async {
      final c = _controller();
      c.selectRange(const CellRef(0, 4), const CellRef(2, 4));
      await c.pasteMatrix([
        ['Delivered'],
      ]);
      expect(c.rows.map((r) => r.values['status']), everyElement('Delivered'));
    });

    test('fill handle continues a series downward', () async {
      final c = _controller();
      c.createDraftRow = () => SheetRow(id: 'd${c.rows.length}');
      c.selectRange(const CellRef(0, 1), const CellRef(1, 1)); // 10, 20
      final range = c.fillRangeFor(const CellRef(3, 1))!;
      await c.fill(range);
      expect(c.viewRows.map((r) => r.values['frames']), [10, 20, 30, 40]);
    });

    test('filters, multi-sort and distinct values', () {
      final c = _controller();
      c.setFilter('status', SheetFilter(values: {'WIP'}));
      expect(c.viewRows.map((r) => r.id), ['R1', 'R3']);
      expect(c.distinctValues('status'), ['Hold', 'WIP']);
      c.sortBy('frames', ascending: false);
      expect(c.viewRows.map((r) => r.id), ['R3', 'R1']);
      c.clearFilters();
      c.sortBy('status');
      c.sortBy('frames', ascending: false, add: true);
      expect(c.viewRows.map((r) => r.id), ['R2', 'R3', 'R1']);
      c.setFilter('eta', SheetFilter(from: DateTime(2026, 8, 2)));
      expect(c.viewRows.length, 2);
      c.setFilter('eta', null);
      c.setFilter('md', SheetFilter(blankMode: SheetBlankMode.blanksOnly));
      expect(c.viewRows, isEmpty);
    });

    test('commit failure reverts the cell', () async {
      final c = _controller(fail: const [SheetCommitFailure('R1', 'frames', 'locked')]);
      c.selectCell(const CellRef(0, 1));
      c.beginEdit();
      c.commitEdit('77');
      await Future<void>.delayed(Duration.zero);
      expect(c.rowById('R1')!.values['frames'], 10);
      expect(c.cellError('R1', 'frames'), 'locked');
    });

    test('bulk update, stats, find & replace', () async {
      final c = _controller();
      await c.bulkUpdate(['R1', 'R2'], {'status': 'Delivered', 'eta': '2026-09-01'});
      expect(c.rowById('R2')!.values['status'], 'Delivered');
      expect(c.rowById('R1')!.values['eta'], '2026-09-01');

      c.selectRange(const CellRef(0, 1), const CellRef(2, 2));
      final s = c.selectionStats;
      expect(s.count, 6);
      expect(s.sum, closeTo(60 + 3.0, 1e-9));

      c.setFind('SH_00');
      expect(c.findMatches.length, 3);
      final r = await c.replaceAll('BATCH2_');
      expect(r.written, 3);
      expect(c.rowById('R3')!.values['shot'], 'BATCH2_3');
    });

    test('row checkboxes support shift ranges', () {
      final c = _controller();
      c.toggleChecked(0);
      c.toggleChecked(2, range: true);
      expect(c.checkedRowIds, {'R1', 'R2', 'R3'});
    });

    test('remote lock blocks editing', () {
      final c = _controller();
      c.setRemoteCursors(const [
        RemoteCursor(connId: 'x', userId: 'U2', name: 'Ravi', color: Color(0xFF000000), rowId: 'R1', field: 'frames', editing: true),
      ]);
      c.selectCell(const CellRef(0, 1));
      expect(c.beginEdit(), isFalse);
      expect(c.lockedBy('R1', 'frames'), 'Ravi');
    });
  });
}
