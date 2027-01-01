import 'package:flutter/material.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/services/collab_service.dart';
import '../../../core/utils/excel_date_utils.dart';
import 'sheet_controller.dart';
import 'sheet_models.dart';
import 'sheet_values.dart';

const _panelBg = Color(0xFF111827);
const _panelBorder = Color(0x33FFFFFF);
const _muted = Color(0xFF94A3B8);

// ─────────────────────────────────────────────────────────────────────────
// Column filter / sort panel (header dropdown)
// ─────────────────────────────────────────────────────────────────────────

/// Opens the Excel-style dropdown for [column] below [anchor] (global rect
/// of the header cell).
Future<void> showSheetColumnMenu({
  required BuildContext context,
  required SheetController controller,
  required SheetColumn column,
  required Rect anchor,
}) {
  final screen = MediaQuery.sizeOf(context);
  const width = 340.0;
  final left = anchor.left.clamp(8.0, screen.width - width - 8);
  final top = anchor.bottom + 2;
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close',
    barrierColor: Colors.transparent,
    transitionDuration: const Duration(milliseconds: 90),
    pageBuilder: (ctx, _, _) => Stack(
      children: [
        Positioned(
          left: left,
          top: top,
          width: width,
          child: _ColumnMenuPanel(
            controller: controller,
            column: column,
            maxHeight: (screen.height - top - 12).clamp(260.0, 620.0),
          ),
        ),
      ],
    ),
  );
}

class _ColumnMenuPanel extends StatefulWidget {
  const _ColumnMenuPanel({
    required this.controller,
    required this.column,
    required this.maxHeight,
  });

  final SheetController controller;
  final SheetColumn column;
  final double maxHeight;

  @override
  State<_ColumnMenuPanel> createState() => _ColumnMenuPanelState();
}

class _ColumnMenuPanelState extends State<_ColumnMenuPanel> {
  late final List<String> _allValues;
  late SheetFilter _draft;
  late Set<String> _checked;
  final _search = TextEditingController();
  late final TextEditingController _text;
  late final TextEditingController _min;
  late final TextEditingController _max;
  bool _addSort = false;

  SheetColumn get col => widget.column;
  SheetController get ctrl => widget.controller;

  @override
  void initState() {
    super.initState();
    _allValues = ctrl.distinctValues(col.key);
    _draft = ctrl.filterFor(col.key)?.copy() ?? SheetFilter();
    _checked = _draft.values == null ? {..._allValues} : {..._draft.values!};
    _text = TextEditingController(text: _draft.text);
    _min = TextEditingController(text: _draft.min?.toString() ?? '');
    _max = TextEditingController(text: _draft.max?.toString() ?? '');
    _addSort = ctrl.sorts.isNotEmpty && ctrl.sorts.every((s) => s.key != col.key);
  }

  @override
  void dispose() {
    _search.dispose();
    _text.dispose();
    _min.dispose();
    _max.dispose();
    super.dispose();
  }

  void _apply() {
    final f = _draft
      ..text = _text.text
      ..min = num.tryParse(_min.text.trim())
      ..max = num.tryParse(_max.text.trim())
      ..values = _checked.length == _allValues.length ? null : {..._checked};
    ctrl.setFilter(col.key, f);
    Navigator.of(context).pop();
  }

  void _clear() {
    ctrl.setFilter(col.key, null);
    Navigator.of(context).pop();
  }

  Future<void> _pickDate(bool from) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: SheetValues.pickerInitialDate(from ? _draft.from : _draft.to),
      firstDate: SheetValues.pickerFirstDate,
      lastDate: SheetValues.pickerLastDate,
    );
    if (picked == null) return;
    setState(() => from ? _draft.from = picked : _draft.to = picked);
  }

  @override
  Widget build(BuildContext context) {
    final query = _search.text.trim().toLowerCase();
    final shown = _allValues
        .where((v) => query.isEmpty || (v.isEmpty ? '(blanks)' : v.toLowerCase()).contains(query))
        .toList();
    final sort = ctrl.sorts.where((s) => s.key == col.key).firstOrNull;
    final pinned = ctrl.isPinned(col.key);
    final small = Theme.of(context).textTheme.bodySmall?.copyWith(color: _muted);

    Widget sortButton(String label, IconData icon, bool asc) => SizedBox(
      width: 150,
      child: OutlinedButton.icon(
        style: OutlinedButton.styleFrom(
          foregroundColor: sort?.ascending == asc ? AppColors.brandGreen : Colors.white,
          side: BorderSide(color: sort?.ascending == asc ? AppColors.brandGreen : _panelBorder),
          padding: const EdgeInsets.symmetric(horizontal: 6),
        ),
        onPressed: () {
          ctrl.sortBy(col.key, ascending: asc, add: _addSort);
          Navigator.of(context).pop();
        },
        icon: Icon(icon, size: 16),
        label: Text(label, style: const TextStyle(fontSize: 12)),
      ),
    );

    return Material(
      color: _panelBg,
      elevation: 12,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        constraints: BoxConstraints(maxHeight: widget.maxHeight),
        decoration: BoxDecoration(
          border: Border.all(color: _panelBorder),
          borderRadius: BorderRadius.circular(6),
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: DefaultTextStyle(
            style: const TextStyle(color: Colors.white, fontSize: 13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(col.label, style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                Wrap(spacing: 6, runSpacing: 6, children: [
                  sortButton('Sort A → Z', Icons.arrow_upward, true),
                  sortButton('Sort Z → A', Icons.arrow_downward, false),
                ]),
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: _addSort,
                  onChanged: (v) => setState(() => _addSort = v ?? false),
                  title: Text('Add as another sort level (multi-sort)', style: small),
                ),
                if (sort != null)
                  TextButton(
                    onPressed: () {
                      ctrl.removeSort(col.key);
                      Navigator.of(context).pop();
                    },
                    child: const Text('Remove this sort'),
                  ),
                Wrap(spacing: 6, children: [
                  TextButton.icon(
                    onPressed: () {
                      ctrl.setPinned(col.key, !pinned);
                      Navigator.of(context).pop();
                    },
                    icon: Icon(pinned ? Icons.push_pin : Icons.push_pin_outlined, size: 16),
                    label: Text(pinned ? 'Unpin column' : 'Pin column left'),
                  ),
                  TextButton.icon(
                    onPressed: () {
                      ctrl.setHidden(col.key, true);
                      Navigator.of(context).pop();
                    },
                    icon: const Icon(Icons.visibility_off_outlined, size: 16),
                    label: const Text('Hide column'),
                  ),
                ]),
                const Divider(color: _panelBorder),
                Text('Filter', style: small),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final (mode, label) in const [
                      (SheetBlankMode.all, 'All'),
                      (SheetBlankMode.nonBlanksOnly, 'Non-blank only'),
                      (SheetBlankMode.blanksOnly, 'Blank only'),
                    ])
                      ChoiceChip(
                        visualDensity: VisualDensity.compact,
                        label: Text(label, style: const TextStyle(fontSize: 12)),
                        selected: _draft.blankMode == mode,
                        selectedColor: AppColors.brandGreen.withValues(alpha: 0.3),
                        onSelected: (_) => setState(() => _draft.blankMode = mode),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                if (col.type == SheetColumnType.date)
                  Row(children: [
                    Expanded(child: _dateButton('From', _draft.from, () => _pickDate(true), () => setState(() => _draft.from = null))),
                    const SizedBox(width: 6),
                    Expanded(child: _dateButton('To', _draft.to, () => _pickDate(false), () => setState(() => _draft.to = null))),
                  ])
                else if (col.isNumeric)
                  Row(children: [
                    Expanded(child: _field(_min, 'Min')),
                    const SizedBox(width: 6),
                    Expanded(child: _field(_max, 'Max')),
                  ])
                else
                  _field(_text, 'Text contains…'),
                const SizedBox(height: 10),
                Text('Values', style: small),
                const SizedBox(height: 4),
                _field(_search, 'Search values', onChanged: (_) => setState(() {})),
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  tristate: true,
                  value: _checked.length == _allValues.length
                      ? true
                      : (_checked.isEmpty ? false : null),
                  onChanged: (_) => setState(() {
                    if (_checked.length == _allValues.length) {
                      _checked.removeAll(shown);
                    } else {
                      _checked.addAll(shown);
                    }
                  }),
                  title: const Text('(Select all)'),
                ),
                SizedBox(
                  height: (shown.length * 34.0).clamp(34.0, 220.0),
                  child: ListView.builder(
                    itemCount: shown.length,
                    itemExtent: 34,
                    itemBuilder: (_, i) {
                      final v = shown[i];
                      return CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        value: _checked.contains(v),
                        onChanged: (on) => setState(
                          () => on == true ? _checked.add(v) : _checked.remove(v),
                        ),
                        title: Text(
                          v.isEmpty ? '(Blanks)' : v,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontStyle: v.isEmpty ? FontStyle.italic : null),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 10),
                OverflowBar(
                  alignment: MainAxisAlignment.end,
                  spacing: 4,
                  overflowAlignment: OverflowBarAlignment.end,
                  children: [
                  TextButton(onPressed: _clear, child: const Text('Clear filter')),
                  TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.brandGreen,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: _apply,
                    child: const Text('Apply'),
                  ),
                ]),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _field(TextEditingController c, String hint, {ValueChanged<String>? onChanged}) =>
      TextField(
        controller: c,
        onChanged: onChanged,
        onSubmitted: (_) => _apply(),
        style: const TextStyle(color: Colors.white, fontSize: 13),
        decoration: InputDecoration(
          isDense: true,
          hintText: hint,
          hintStyle: const TextStyle(color: _muted),
          border: const OutlineInputBorder(),
          contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        ),
      );

  Widget _dateButton(String label, DateTime? value, VoidCallback pick, VoidCallback clear) =>
      OutlinedButton(
        onPressed: pick,
        onLongPress: clear,
        style: OutlinedButton.styleFrom(
          foregroundColor: Colors.white,
          side: const BorderSide(color: _panelBorder),
          padding: const EdgeInsets.fromLTRB(6, 10, 12, 10),
        ),
        child: Row(children: [
          Expanded(
            child: Text(
              value == null ? label : '$label ${displayDate(value)}',
              style: const TextStyle(fontSize: 12),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (value != null)
            InkWell(onTap: clear, child: const Icon(Icons.close, size: 14))
          else
            const Icon(Icons.calendar_today_outlined, size: 14),
        ]),
      );
}

// ─────────────────────────────────────────────────────────────────────────
// Columns dialog: show/hide, reorder, pin
// ─────────────────────────────────────────────────────────────────────────

Future<void> showSheetColumnsDialog(BuildContext context, SheetController controller) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => ListenableBuilder(
      listenable: controller,
      builder: (ctx, _) {
        final cols = controller.allColumns;
        return AlertDialog(
          title: const Text('Columns'),
          content: SizedBox(
            width: 420,
            height: 480,
            child: Column(children: [
              const Text(
                'Drag to reorder. Tick to show. Pin keeps a column on the left '
                'while scrolling.',
                style: TextStyle(fontSize: 12, color: _muted),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: ReorderableListView.builder(
                  buildDefaultDragHandles: false,
                  itemCount: cols.length,
                  onReorder: (from, to) {
                    final keys = cols.map((c) => c.key).toList();
                    final k = keys.removeAt(from);
                    keys.insert(to > from ? to - 1 : to, k);
                    controller.reorderColumns(keys);
                  },
                  itemBuilder: (ctx, i) {
                    final c = cols[i];
                    final pinned = controller.isPinned(c.key);
                    return ListTile(
                      key: ValueKey(c.key),
                      dense: true,
                      leading: Checkbox(
                        value: !controller.isHidden(c.key),
                        onChanged: (v) => controller.setHidden(c.key, v != true),
                      ),
                      title: Text(c.label),
                      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                        IconButton(
                          tooltip: pinned ? 'Unpin' : 'Pin left',
                          icon: Icon(
                            pinned ? Icons.push_pin : Icons.push_pin_outlined,
                            size: 18,
                            color: pinned ? AppColors.brandGreen : null,
                          ),
                          onPressed: () => controller.setPinned(c.key, !pinned),
                        ),
                        ReorderableDragStartListener(
                          index: i,
                          child: const Icon(Icons.drag_indicator, size: 18),
                        ),
                      ]),
                    );
                  },
                ),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: controller.resetLayout, child: const Text('Reset to role default')),
            TextButton(
              onPressed: controller.allColumns.any((c) => controller.isPinned(c.key))
                  ? controller.unpinAll
                  : null,
              child: const Text('Unpin all'),
            ),
            TextButton(onPressed: controller.showAllColumns, child: const Text('Show all')),
            ElevatedButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done')),
          ],
        );
      },
    ),
  );
}

// ─────────────────────────────────────────────────────────────────────────
// Bulk edit dialog
// ─────────────────────────────────────────────────────────────────────────

/// Asks which values to set on [rowCount] checked rows. Returns column key
/// → raw text, or null when cancelled.
Future<Map<String, String>?> showSheetBulkEditDialog({
  required BuildContext context,
  required List<SheetColumn> columns,
  required int rowCount,
  required SheetRow sampleRow,
}) {
  return showDialog<Map<String, String>>(
    context: context,
    builder: (_) => _BulkEditDialog(columns: columns, rowCount: rowCount, sampleRow: sampleRow),
  );
}

class _BulkEditDialog extends StatefulWidget {
  const _BulkEditDialog({required this.columns, required this.rowCount, required this.sampleRow});
  final List<SheetColumn> columns;
  final int rowCount;
  final SheetRow sampleRow;

  @override
  State<_BulkEditDialog> createState() => _BulkEditDialogState();
}

class _BulkEditDialogState extends State<_BulkEditDialog> {
  final Map<String, TextEditingController> _ctrls = {};
  final Set<String> _enabled = {};
  final Map<String, String> _errors = {};

  TextEditingController _c(String key) => _ctrls.putIfAbsent(key, TextEditingController.new);

  @override
  void dispose() {
    for (final c in _ctrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _submit() {
    _errors.clear();
    final out = <String, String>{};
    for (final col in widget.columns) {
      if (!_enabled.contains(col.key)) continue;
      final raw = _c(col.key).text;
      final parsed = SheetValues.parse(col, raw, widget.sampleRow);
      if (!parsed.isOk) {
        _errors[col.key] = parsed.error!;
        continue;
      }
      out[col.key] = raw;
    }
    if (_errors.isNotEmpty) {
      setState(() {});
      return;
    }
    Navigator.pop(context, out);
  }

  Widget _input(SheetColumn col) {
    final ctrl = _c(col.key);
    final enabled = _enabled.contains(col.key);
    void enable() {
      if (!enabled) setState(() => _enabled.add(col.key));
    }

    final decoration = InputDecoration(
      isDense: true,
      border: const OutlineInputBorder(),
      errorText: _errors[col.key],
      hintText: col.type == SheetColumnType.date ? 'YYYY-MM-DD (blank clears)' : 'Blank clears the value',
      suffixIcon: col.type == SheetColumnType.date
          ? Padding(
              padding: const EdgeInsets.only(right: 8),
              child: IconButton(
                icon: const Icon(Icons.calendar_today_outlined, size: 16),
                onPressed: () async {
                  final d = await showDatePicker(
                    context: context,
                    initialDate: SheetValues.pickerInitialDate(ctrl.text),
                    firstDate: SheetValues.pickerFirstDate,
                    lastDate: SheetValues.pickerLastDate,
                  );
                  if (d != null) {
                    ctrl.text = displayDate(d);
                    enable();
                  }
                },
              ),
            )
          : null,
    );
    final options = col.optionsFor(widget.sampleRow);
    if (options.isNotEmpty) {
      // Type-ahead over the column's options.
      return Autocomplete<String>(
        optionsBuilder: (v) {
          final q = v.text.toLowerCase();
          final starts = options.where((o) => o.toLowerCase().startsWith(q));
          final contains = options.where((o) => !o.toLowerCase().startsWith(q) && o.toLowerCase().contains(q));
          return [...starts, ...contains];
        },
        onSelected: (v) {
          ctrl.text = v;
          enable();
        },
        fieldViewBuilder: (ctx, textCtrl, focus, onSubmit) {
          if (textCtrl.text != ctrl.text && ctrl.text.isNotEmpty && textCtrl.text.isEmpty) {
            textCtrl.text = ctrl.text;
          }
          return TextField(
            controller: textCtrl,
            focusNode: focus,
            decoration: decoration,
            onChanged: (v) {
              ctrl.text = v;
              enable();
            },
          );
        },
      );
    }
    return TextField(controller: ctrl, decoration: decoration, onChanged: (_) => enable());
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Bulk edit ${widget.rowCount} row(s)'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Tick a field and enter its new value. It is applied to every '
                'selected row in one step (Ctrl+Z undoes it).',
                style: TextStyle(fontSize: 12, color: _muted),
              ),
              const SizedBox(height: 10),
              for (final col in widget.columns)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Checkbox(
                        value: _enabled.contains(col.key),
                        onChanged: (v) => setState(
                          () => v == true ? _enabled.add(col.key) : _enabled.remove(col.key),
                        ),
                      ),
                      SizedBox(
                        width: 120,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Text(col.label),
                        ),
                      ),
                      Expanded(child: _input(col)),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        ElevatedButton(
          onPressed: _enabled.isEmpty ? null : _submit,
          child: Text('Apply to ${widget.rowCount} row(s)'),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Change history dialog
// ─────────────────────────────────────────────────────────────────────────

Future<void> showSheetHistoryDialog({
  required BuildContext context,
  required String grid,
  required String rowId,
  required String rowLabel,
  required Map<String, String> fieldLabels,
  String? field,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _HistoryDialog(
      grid: grid,
      rowId: rowId,
      rowLabel: rowLabel,
      fieldLabels: fieldLabels,
      initialField: field,
    ),
  );
}

class _HistoryDialog extends StatefulWidget {
  const _HistoryDialog({
    required this.grid,
    required this.rowId,
    required this.rowLabel,
    required this.fieldLabels,
    this.initialField,
  });

  final String grid;
  final String rowId;
  final String rowLabel;
  final Map<String, String> fieldLabels;
  final String? initialField;

  @override
  State<_HistoryDialog> createState() => _HistoryDialogState();
}

class _HistoryDialogState extends State<_HistoryDialog> {
  final _service = CollabService();
  late bool _cellOnly = widget.initialField != null;
  late Future<List<CellHistoryEntry>> _future = _load();

  Future<List<CellHistoryEntry>> _load() => _service.history(
    grid: widget.grid,
    rowId: widget.rowId,
    field: _cellOnly ? widget.initialField : null,
  );

  String _when(DateTime? d) {
    if (d == null) return '';
    final l = d.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${l.year}-${two(l.month)}-${two(l.day)} ${two(l.hour)}:${two(l.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final fieldLabel = widget.fieldLabels[widget.initialField] ?? widget.initialField;
    return AlertDialog(
      title: Text('Change history — ${widget.rowLabel}'),
      content: SizedBox(
        width: 720,
        height: 460,
        child: Column(children: [
          if (widget.initialField != null)
            Align(
              alignment: Alignment.centerLeft,
              child: SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(value: true, label: Text('This cell ($fieldLabel)')),
                  const ButtonSegment(value: false, label: Text('Whole row')),
                ],
                selected: {_cellOnly},
                onSelectionChanged: (s) => setState(() {
                  _cellOnly = s.first;
                  _future = _load();
                }),
              ),
            ),
          const SizedBox(height: 10),
          Expanded(
            child: FutureBuilder<List<CellHistoryEntry>>(
              future: _future,
              builder: (ctx, snap) {
                if (snap.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snap.hasError) {
                  return Center(child: Text('Could not load history: ${snap.error}'));
                }
                final entries = snap.data ?? const [];
                if (entries.isEmpty) {
                  return const Center(child: Text('No recorded changes yet.'));
                }
                return SingleChildScrollView(
                  child: DataTable(
                    columnSpacing: 18,
                    headingRowHeight: 36,
                    dataRowMinHeight: 32,
                    dataRowMaxHeight: 52,
                    columns: const [
                      DataColumn(label: Text('When')),
                      DataColumn(label: Text('Who')),
                      DataColumn(label: Text('Field')),
                      DataColumn(label: Text('From')),
                      DataColumn(label: Text('To')),
                      DataColumn(label: Text('How')),
                    ],
                    rows: [
                      for (final e in entries)
                        DataRow(cells: [
                          DataCell(Text(_when(e.changedAt))),
                          DataCell(Text(e.changedByName)),
                          DataCell(Text(widget.fieldLabels[e.field] ?? e.field)),
                          DataCell(_value(e.oldValue, strike: true)),
                          DataCell(_value(e.newValue)),
                          DataCell(Text(e.source)),
                        ]),
                    ],
                  ),
                );
              },
            ),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
      ],
    );
  }

  Widget _value(String? v, {bool strike = false}) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 180),
    child: Text(
      v ?? '(blank)',
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: v == null ? _muted : null,
        fontStyle: v == null ? FontStyle.italic : null,
        decoration: strike && v != null ? TextDecoration.lineThrough : null,
      ),
    ),
  );
}
