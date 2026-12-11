import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vfxpick_pipeline/shared/widgets/dynamic_data_table.dart';
import 'package:vfxpick_pipeline/shared/widgets/grid_editable_cell.dart';

void main() {
  testWidgets('double-tapping a text cell opens and commits its editor', (
    tester,
  ) async {
    var isEditing = false;
    String? committedValue;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => GridEditableCell(
              fieldKey: 'concern',
              shotId: 'shot-1',
              displayValue: 'Initial concern',
              isEditing: isEditing,
              isDirty: false,
              numeric: false,
              onStartEdit: () => setState(() => isEditing = true),
              onCommit: (value) {
                committedValue = value;
                setState(() => isEditing = false);
              },
              onCancel: () => setState(() => isEditing = false),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final cell = find.text('Initial concern');
    await tester.tap(cell);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(cell);
    await tester.pumpAndSettle();

    final editor = find.byType(TextField);
    expect(editor, findsOneWidget);
    await tester.enterText(editor, 'Updated concern');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(committedValue, 'Updated concern');
  });

  testWidgets('coordinator autocomplete filters and commits a suggestion', (
    tester,
  ) async {
    var isEditing = false;
    String? committedValue;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => GridEditableCell(
              fieldKey: 'coordinator',
              shotId: 'shot-1',
              displayValue: 'Existing Coordinator',
              isEditing: isEditing,
              isDirty: false,
              numeric: false,
              suggestions: const ['Alice Johnson', 'Sam Lee'],
              onStartEdit: () => setState(() => isEditing = true),
              onCommit: (value) {
                committedValue = value;
                setState(() => isEditing = false);
              },
              onCancel: () => setState(() => isEditing = false),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final cell = find.text('Existing Coordinator');
    await tester.tap(cell);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(cell);
    await tester.pumpAndSettle();

    final editor = find.byType(TextField);
    expect(find.text('Alice Johnson'), findsOneWidget);
    await tester.enterText(editor, 'alice');
    await tester.pumpAndSettle();

    final suggestion = find.text('Alice Johnson');
    expect(suggestion, findsOneWidget);
    await tester.tap(suggestion);
    await tester.pumpAndSettle();

    expect(committedValue, 'Alice Johnson');
  });

  testWidgets('autocomplete exposes every user in white and black styling', (
    tester,
  ) async {
    final users = List.generate(25, (index) => 'Coordinator $index');

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: GridEditableCell(
            fieldKey: 'coordinator',
            shotId: 'shot-1',
            displayValue: '',
            isEditing: true,
            isDirty: false,
            numeric: false,
            suggestions: users,
            onStartEdit: () {},
            onCommit: (_) {},
            onCancel: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final finalUser = find.text('Coordinator 24');
    await tester.scrollUntilVisible(
      finalUser,
      80,
      scrollable: find.byType(Scrollable).last,
    );

    expect(finalUser, findsOneWidget);
    final menuMaterial = tester.widget<Material>(
      find.ancestor(of: finalUser, matching: find.byType(Material)).first,
    );
    expect(menuMaterial.color, Colors.white);
    expect(tester.widget<Text>(finalUser).style?.color, Colors.black);
  });

  for (final useDataTable2 in [false, true]) {
    testWidgets(
      'single-tap coordinator edit works in table mode $useDataTable2',
      (tester) async {
        var isEditing = false;
        var currentValue = 'Existing Coordinator';
        String? committedValue;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                height: 240,
                child: StatefulBuilder(
                  builder: (context, setState) => DynamicDataTable(
                    fields: [
                      DynamicTableField(
                        key: 'coordinator',
                        label: 'Coordinator',
                        width: 220,
                        builder: (context, value, row, rowIndex) =>
                            GridEditableCell(
                              fieldKey: 'coordinator',
                              shotId: 'shot-1',
                              displayValue: value,
                              isEditing: isEditing,
                              isDirty: false,
                              numeric: false,
                              suggestions: const [
                                'Alice Coordinator',
                                'Sam Coordinator',
                              ],
                              editOnTap: true,
                              onStartEdit: () =>
                                  setState(() => isEditing = true),
                              onCommit: (value) {
                                currentValue = value;
                                committedValue = value;
                                setState(() => isEditing = false);
                              },
                              onCancel: () => setState(() => isEditing = false),
                            ),
                      ),
                    ],
                    rows: [
                      {'coordinator': currentValue},
                    ],
                    rowsPerPage: 0,
                    useDataTable2: useDataTable2,
                    dataRowMinHeight: 48,
                    dataRowMaxHeight: 72,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Existing Coordinator'));
        await tester.pumpAndSettle();
        expect(isEditing, isTrue);
        final editor = find.byType(TextField);
        expect(editor, findsOneWidget);

        await tester.enterText(editor, 'alice');
        await tester.pumpAndSettle();
        await tester.tap(find.text('Alice Coordinator'));
        await tester.pumpAndSettle();

        expect(committedValue, 'Alice Coordinator');
      },
    );
  }
}
