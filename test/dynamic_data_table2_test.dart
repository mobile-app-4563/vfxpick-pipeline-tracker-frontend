import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vfxpick_pipeline/shared/widgets/dynamic_data_table.dart';

void main() {
  for (final useDataTable2 in [false, true]) {
    testWidgets('double-tap in blank cell area edits the whole cell '
        '(DataTable2: $useDataTable2)', (tester) async {
      var editCount = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 180,
              child: DynamicDataTable(
                fields: [
                  DynamicTableField(
                    key: 'name',
                    label: 'Name',
                    width: 200,
                    builder: (_, _, _, _) =>
                        const SizedBox(width: 200, child: Text('Editable')),
                    onCellDoubleTap: (_, _) => editCount++,
                  ),
                ],
                rows: [
                  <String, dynamic>{'name': 'Editable'},
                ],
                rowsPerPage: 0,
                dataRowMinHeight: 48,
                dataRowMaxHeight: 64,
                useDataTable2: useDataTable2,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final cell = find.byWidgetPredicate(
        (widget) =>
            widget is GestureDetector &&
            widget.onDoubleTap != null &&
            widget.behavior == HitTestBehavior.opaque,
      );
      expect(cell, findsOneWidget);
      final rect = tester.getRect(cell);
      final blankArea = Offset(rect.right - 2, rect.center.dy);
      await tester.tapAt(blankArea);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tapAt(blankArea);
      await tester.pumpAndSettle();

      expect(editCount, 1);
    });
  }

  testWidgets('DataTable2 renders long cell content in the bounded grid', (
    tester,
  ) async {
    const content = 'A long production value that should stay within its cell';

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: 140,
            child: DynamicDataTable(
              fields: [
                DynamicTableField(key: 'show', label: 'Show', width: 180),
              ],
              rows: [
                <String, dynamic>{'show': content},
              ],
              rowsPerPage: 0,
              useDataTable2: true,
            ),
          ),
        ),
      ),
    );

    await tester.pumpAndSettle();

    expect(find.text('Show'), findsOneWidget);
    expect(find.text(content), findsOneWidget);
    expect(tester.widget<Text>(find.text(content)).maxLines, 2);
  });
}
