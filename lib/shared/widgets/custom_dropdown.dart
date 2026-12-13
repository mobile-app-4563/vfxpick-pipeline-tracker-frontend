import 'package:flutter/material.dart';
import '../../core/constants/app_colors.dart';
import '../../core/utils/size_config.dart';
import 'sheet_grid/grid_page_chrome.dart';

class CustomDropdown<T> extends StatefulWidget {
  final T? value;
  final List<T> items;
  final String labelText;
  final String? hintText;
  final IconData? prefixIcon;
  final String? Function(T?)? validator;
  final void Function(T?)? onChanged;
  final String Function(T) itemToString;
  final bool compact;

  const CustomDropdown({
    super.key,
    required this.labelText,
    required this.items,
    required this.onChanged,
    required this.itemToString,
    this.value,
    this.hintText,
    this.prefixIcon,
    this.validator,
    this.compact = false,
  });

  @override
  State<CustomDropdown<T>> createState() => _CustomDropdownState<T>();
}

class _CustomDropdownState<T> extends State<CustomDropdown<T>> {
  T? _selectedValue;

  /// Returns the value that is guaranteed to be in [items], or null.
  T? get _safeValue {
    if (_selectedValue == null) return null;
    if (widget.items.contains(_selectedValue)) return _selectedValue;
    return null;
  }

  @override
  void initState() {
    super.initState();
    _selectedValue = widget.value;
  }

  @override
  void didUpdateWidget(covariant CustomDropdown<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != oldWidget.value) {
      _selectedValue = widget.value;
    }
  }

  InputDecoration _decoration(BuildContext context, bool isDark, bool compact) {
    return InputDecoration(
      hintText: widget.hintText,
      hintStyle: TextStyle(
        color: isDark
            ? AppColors.darkTextSecondary.withOpacity(0.5)
            : AppColors.lightTextSecondary.withOpacity(0.5),
        fontSize: SizeConfig.fontSize(context, compact ? 12 : 14),
      ),
      contentPadding: SizeConfig.paddingSymmetric(
        context,
        horizontal: compact ? 8 : 12,
        vertical: compact ? 10 : 12,
      ),
      prefixIcon: widget.prefixIcon != null
          ? Icon(
              widget.prefixIcon,
              color: isDark
                  ? AppColors.darkTextSecondary
                  : AppColors.lightTextSecondary,
              size: SizeConfig.iconSize(context, 20),
            )
          : null,
      // Fill, borders and radius come from the page's input theme.
    );
  }

  List<DropdownMenuItem<T>> _buildItems(
    BuildContext context,
    bool isDark,
    bool compact,
  ) {
    return widget.items.map((T item) {
      return DropdownMenuItem<T>(
        value: item,
        child: Text(
          widget.itemToString(item),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: isDark
                ? AppColors.darkTextPrimary
                : AppColors.lightTextPrimary,
            fontSize: SizeConfig.fontSize(context, compact ? 12 : 14),
          ),
        ),
      );
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final dropdown = DropdownButtonFormField<T>(
      value: _safeValue,
      isExpanded: true,
      items: _buildItems(context, isDark, widget.compact),
      onChanged: (T? newValue) {
        setState(() => _selectedValue = newValue);
        widget.onChanged?.call(newValue);
      },
      validator: widget.validator,
      style: TextStyle(
        color: isDark ? AppColors.darkTextPrimary : AppColors.lightTextPrimary,
        fontSize: SizeConfig.fontSize(context, widget.compact ? 12 : 14),
      ),
      dropdownColor: isDark ? GridPalette.surfaceHigh : Colors.white,
      borderRadius: BorderRadius.circular(10),
      decoration: _decoration(context, isDark, widget.compact),
    );

    if (widget.compact) return dropdown;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          widget.labelText,
          style: TextStyle(
            fontSize: SizeConfig.fontSize(context, 12.5),
            fontWeight: FontWeight.w600,
            color: isDark
                ? AppColors.darkTextSecondary
                : AppColors.lightTextSecondary,
          ),
        ),
        SizedBox(height: SizeConfig.scaleHeight(context, 6)),
        dropdown,
      ],
    );
  }
}
