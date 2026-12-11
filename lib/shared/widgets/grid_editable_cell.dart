import 'package:flutter/material.dart';

import '../../core/utils/excel_date_utils.dart';
import '../../core/utils/size_config.dart';
import 'custom_dropdown.dart';

/// A single editable grid cell (shared by Production Management and Projects).
///
/// Displays the value normally; on double-click (or single-click when
/// [editOnTap] is enabled) it swaps to an editor:
///  - [options] != null     → a compact dropdown (used by Status / Complexity)
///  - [suggestions] != null → a searchable autocomplete field
///  - [isDate]              → opens a date picker dialog directly
///  - otherwise             → a compact [TextField]
/// Commits on Enter/focus-loss (text), selection (dropdown) or pick (date),
/// and highlights while dirty (pending sync).
///
/// The tooltip ("Double-click to edit" / "Double-click to pick date") is
/// intentionally excluded from the semantics tree so a cell always reads as
/// its value only.
class GridEditableCell extends StatefulWidget {
  final String fieldKey;
  final String shotId;
  final dynamic displayValue;
  final bool isEditing;
  final bool isDirty;
  final bool numeric;
  final bool isDate;
  final int? maxLines;
  final List<String>? options;
  final List<String>? suggestions;
  final bool editOnTap;
  final VoidCallback onStartEdit;
  final ValueChanged<String> onCommit;
  final VoidCallback onCancel;

  const GridEditableCell({
    super.key,
    required this.fieldKey,
    required this.shotId,
    required this.displayValue,
    required this.isEditing,
    required this.isDirty,
    required this.numeric,
    this.isDate = false,
    this.maxLines,
    this.options,
    this.suggestions,
    this.editOnTap = false,
    required this.onStartEdit,
    required this.onCommit,
    required this.onCancel,
  });

  @override
  State<GridEditableCell> createState() => _GridEditableCellState();
}

class _GridEditableCellState extends State<GridEditableCell> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: _initialText);
    _focusNode = FocusNode()..addListener(_onFocusChange);
    if (widget.isEditing &&
        widget.options == null &&
        widget.suggestions == null &&
        !widget.isDate) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusNode.requestFocus();
      });
    }
  }

  String get _initialText {
    final value = widget.displayValue;
    if (value == null) return '';
    return value.toString();
  }

  /// Text shown in the cell when not editing: month + day ("Aug-20") with a
  /// '-' between them, exactly like the read-only grids show. The years are
  /// always skipped, so a date is NEVER rendered as a month-year label — the
  /// old "May-25" month-year form was indistinguishable from the 25th of May
  /// and read as "the year 2025". A date that landed on the 1st (an artefact of
  /// reading an Excel `mmm-yy` / `M/YY` cell) shows as "May-01". The raw ISO
  /// value is kept in [_initialText] so double-click editing (date picker)
  /// still works from the full date.
  String get _displayText {
    final value = widget.displayValue;
    if (value == null) return '-';
    final text = value.toString().trim();
    if (text.isEmpty) return '-';
    if (widget.isDate) {
      final d = DateTime.tryParse(text);
      if (d != null) return monthDayLabel(d); // "Aug-20" — never a year
    }
    return text;
  }

  /// Parses the cell's value into a [DateTime], or null when empty/invalid.
  DateTime? _parseDate(String? value) {
    if (value == null || value.trim().isEmpty) return null;
    return DateTime.tryParse(value);
  }

  /// Formats [date] as an ISO `yyyy-MM-dd` string (matches the backend's
  /// `to_iso` output so unchanged dates are no-ops on sync).
  String _formatIsoDate(DateTime date) {
    final y = date.year.toString().padLeft(4, '0');
    final m = date.month.toString().padLeft(2, '0');
    final d = date.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  /// Opens a calendar dialog; commits the picked ISO date, or an empty
  /// string when the user clears the value (backend stores NULL).
  Future<void> _pickDate() async {
    final initial = _parseDate(_initialText) ?? DateTime.now();
    String? result;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Select date'),
        contentPadding: EdgeInsets.zero,
        // CalendarDatePicker uses a lazy Viewport for its month grid, which
        // cannot report intrinsic dimensions; a fixed box is required so
        // AlertDialog's internal IntrinsicWidth doesn't try to measure it.
        content: SizedBox(
          width: 320,
          height: 400,
          child: CalendarDatePicker(
            initialDate: initial,
            firstDate: DateTime(2000),
            lastDate: DateTime(2100),
            onDateChanged: (d) => result = _formatIsoDate(d),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              result = null;
              Navigator.pop(dialogContext);
            },
            child: const Text('Cancel'),
          ),
          if (_initialText.isNotEmpty)
            TextButton(
              onPressed: () {
                result = '';
                Navigator.pop(dialogContext);
              },
              child: const Text('Clear'),
            ),
          TextButton(
            onPressed: () {
              result ??= _formatIsoDate(initial);
              Navigator.pop(dialogContext);
            },
            child: const Text('OK'),
          ),
        ],
      ),
    );
    if (!mounted || result == null) return;
    // Date cells skip the normal onStartEdit path (double-tap opens the
    // picker directly), so mark the cell as editing now.  Hosts like Projects
    // guard commits on the editing key; without this the guard fails and the
    // picked date is silently dropped.  onCommit clears the key afterwards.
    widget.onStartEdit();
    widget.onCommit(result!);
  }

  /// Compact dropdown editor for option-based columns (e.g. Status).
  Widget _buildOptionEditor(BuildContext context, ColorScheme scheme) {
    final current = widget.displayValue?.toString() ?? '';
    return CustomDropdown<String>(
      compact: true,
      labelText: widget.fieldKey,
      value: widget.options!.contains(current) ? current : null,
      items: widget.options!,
      itemToString: (v) => v,
      onChanged: (v) {
        if (v != null) widget.onCommit(v);
      },
    );
  }

  Widget _buildAutocompleteEditor(BuildContext context, ColorScheme scheme) {
    final suggestions = widget.suggestions!
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toSet()
        .toList();
    final current = _initialText.trim();
    final currentQuery = current.toLowerCase();
    if (current.isNotEmpty && !suggestions.contains(current)) {
      suggestions.add(current);
    }
    suggestions.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

    return Autocomplete<String>(
      initialValue: TextEditingValue(text: _initialText),
      optionsBuilder: (value) {
        final query = value.text.trim().toLowerCase();
        return suggestions
            .where(
              (option) =>
                  query.isEmpty ||
                  query == currentQuery ||
                  option.toLowerCase().contains(query),
            )
            .take(20);
      },
      onSelected: widget.onCommit,
      optionsViewBuilder: (context, onSelected, options) => Align(
        alignment: Alignment.topLeft,
        child: Material(
          elevation: 4,
          color: scheme.surface,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 220),
            child: ListView(
              padding: EdgeInsets.zero,
              shrinkWrap: true,
              children: [
                for (final option in options)
                  ListTile(
                    dense: true,
                    title: Text(
                      option,
                      style: TextStyle(color: scheme.onSurface),
                    ),
                    onTap: () => onSelected(option),
                  ),
              ],
            ),
          ),
        ),
      ),
      fieldViewBuilder: (context, controller, focusNode, onFieldSubmitted) =>
          TextField(
            controller: controller,
            focusNode: focusNode,
            autofocus: true,
            keyboardType: TextInputType.text,
            maxLines: widget.maxLines,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: SizeConfig.fontSize(context, 12),
              color: scheme.onSurface,
            ),
            decoration: _editorDecoration(context, scheme),
            onSubmitted: (value) {
              final query = value.trim().toLowerCase();
              final hasSuggestions =
                  query != currentQuery &&
                  suggestions.any(
                    (option) => option.toLowerCase().contains(query),
                  );
              if (hasSuggestions) {
                onFieldSubmitted();
              } else {
                widget.onCommit(value);
              }
            },
            onTapOutside: (_) => widget.onCommit(controller.text),
          ),
    );
  }

  InputDecoration _editorDecoration(
    BuildContext context,
    ColorScheme scheme,
  ) => InputDecoration(
    isDense: true,
    contentPadding: EdgeInsets.symmetric(
      horizontal: SizeConfig.scaleWidth(context, 6),
      vertical: SizeConfig.scaleHeight(context, 6),
    ),
    filled: true,
    fillColor: scheme.primaryContainer.withValues(alpha: 0.45),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(SizeConfig.scaleWidth(context, 0)),
      borderSide: BorderSide(color: scheme.primary, width: 1.5),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(SizeConfig.scaleWidth(context, 0)),
      borderSide: BorderSide(color: scheme.primary, width: 1.5),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(SizeConfig.scaleWidth(context, 0)),
      borderSide: BorderSide(color: scheme.primary, width: 2),
    ),
  );

  void _onFocusChange() {
    if (!_focusNode.hasFocus &&
        widget.isEditing &&
        widget.suggestions == null) {
      widget.onCommit(_controller.text);
    }
  }

  @override
  void didUpdateWidget(covariant GridEditableCell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isEditing &&
        !oldWidget.isEditing &&
        widget.options == null &&
        widget.suggestions == null &&
        !widget.isDate) {
      _controller.text = _initialText;
      _controller.selection = TextSelection.collapsed(
        offset: _controller.text.length,
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusNode.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChange);
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    if (widget.isEditing) {
      // Status (and any future option column): inline dropdown instead of
      // a free-text field so only valid values can be entered.
      if (widget.options != null) {
        return _buildOptionEditor(context, scheme);
      }
      if (widget.suggestions != null) {
        return _buildAutocompleteEditor(context, scheme);
      }
      return TextField(
        controller: _controller,
        focusNode: _focusNode,
        keyboardType: widget.numeric
            ? const TextInputType.numberWithOptions(decimal: true)
            : TextInputType.text,
        maxLines: widget.maxLines,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: SizeConfig.fontSize(context, 12),
          color: scheme.onSurface,
        ),
        decoration: _editorDecoration(context, scheme),
        onSubmitted: (value) => widget.onCommit(value),
        onTapOutside: (_) => widget.onCommit(_controller.text),
      );
    }

    return Tooltip(
      message: widget.isDate
          ? _tooltipMessage('Double-click to pick date')
          : widget.editOnTap
          ? _tooltipMessage('Click to edit')
          : _tooltipMessage('Double-click to edit'),
      waitDuration: const Duration(milliseconds: 600),
      // Keep the hint out of the semantics tree so it never merges into the
      // cell's label (cells must read as their value only).
      excludeFromSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.editOnTap ? widget.onStartEdit : null,
        onDoubleTap: widget.editOnTap
            ? null
            : widget.isDate
            ? _pickDate
            : widget.onStartEdit,
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: SizeConfig.scaleWidth(context, 4),
            vertical: SizeConfig.scaleHeight(context, 4),
          ),
          decoration: widget.isDirty
              ? BoxDecoration(
                  color: Colors.amber.withValues(alpha: 0.25),
                  borderRadius: BorderRadius.circular(
                    SizeConfig.scaleWidth(context, 4),
                  ),
                )
              : null,
          child: Text(
            _displayText,
            textAlign: TextAlign.center,
            // Wrap instead of overflowing: long values stay inside their
            // column and the table row grows in height to fit them, so cell
            // text never overlaps the neighboring cells. No maxLines — the
            // full value always stays visible.
            softWrap: true,
            maxLines: widget.maxLines,
            overflow: widget.maxLines == null
                ? TextOverflow.clip
                : TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: SizeConfig.fontSize(context, 12),
              color: widget.isDirty ? Colors.amber.shade900 : scheme.onSurface,
              fontWeight: widget.isDirty ? FontWeight.w600 : FontWeight.normal,
            ),
          ),
        ),
      ),
    );
  }

  String _tooltipMessage(String hint) =>
      widget.maxLines == null ? hint : '$_displayText\n$hint';
}
