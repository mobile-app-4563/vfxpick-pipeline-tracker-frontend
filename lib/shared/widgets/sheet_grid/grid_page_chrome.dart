import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/constants/app_colors.dart';

/// Visual building blocks shared by the spreadsheet-grid pages (Projects,
/// Production Management): a page theme, a header with live stats, a grouped
/// toolbar, active-filter chips and loading / empty states.
class GridPalette {
  GridPalette._();

  static const surface = Color(0xFF0F1626);
  static const surfaceRaised = Color(0xFF151F33);
  static const surfaceHigh = Color(0xFF1B2740);
  static const border = Color(0x1FFFFFFF);
  static const borderStrong = Color(0x33FFFFFF);
  static const text = Color(0xFFF1F5F9);
  static const muted = Color(0xFF94A3B8);
  static const faint = Color(0xFF64748B);
  static const accent = AppColors.brandGreen;
  static const warning = Color(0xFFF59E0B);
  static const danger = Color(0xFFEF4444);
  static const info = Color(0xFF38BDF8);
}

/// Theme for a grid page. Dialogs, menus and snack bars opened from the page
/// pick it up too (Flutter captures the caller's theme for routes).
class GridPageTheme extends StatelessWidget {
  const GridPageTheme({super.key, required this.child});

  final Widget child;

  static ThemeData of(ThemeData base) {
    final radius = BorderRadius.circular(8);
    final shape = RoundedRectangleBorder(borderRadius: radius);
    OutlineInputBorder input(Color c, [double w = 1]) => OutlineInputBorder(
      borderRadius: radius,
      borderSide: BorderSide(color: c, width: w),
    );
    return base.copyWith(
      colorScheme: base.colorScheme.copyWith(
        primary: GridPalette.accent,
        surface: GridPalette.surfaceRaised,
        surfaceContainerHigh: GridPalette.surfaceHigh,
        outlineVariant: GridPalette.borderStrong,
      ),
      visualDensity: VisualDensity.compact,
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: GridPalette.accent,
          foregroundColor: Colors.white,
          disabledBackgroundColor: GridPalette.surfaceHigh,
          minimumSize: const Size(0, 38),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          shape: shape,
          textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: GridPalette.accent,
          foregroundColor: Colors.white,
          minimumSize: const Size(0, 38),
          elevation: 0,
          shape: shape,
          textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: GridPalette.text,
          minimumSize: const Size(0, 38),
          side: const BorderSide(color: GridPalette.borderStrong),
          shape: shape,
          textStyle: const TextStyle(fontWeight: FontWeight.w500, fontSize: 13),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: GridPalette.accent,
          shape: shape,
          textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: const Color(0xFF0B1220),
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 11,
        ),
        hintStyle: const TextStyle(color: GridPalette.faint),
        labelStyle: const TextStyle(color: GridPalette.muted),
        border: input(GridPalette.borderStrong),
        enabledBorder: input(GridPalette.borderStrong),
        focusedBorder: input(GridPalette.accent, 1.6),
        errorBorder: input(GridPalette.danger),
        focusedErrorBorder: input(GridPalette.danger, 1.6),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: GridPalette.surfaceRaised,
        surfaceTintColor: Colors.transparent,
        elevation: 16,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: GridPalette.border),
        ),
        titleTextStyle: const TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w700,
          color: GridPalette.text,
        ),
        contentTextStyle: const TextStyle(
          fontSize: 14,
          color: GridPalette.muted,
          height: 1.4,
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: GridPalette.surfaceHigh,
        surfaceTintColor: Colors.transparent,
        elevation: 10,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: const BorderSide(color: GridPalette.border),
        ),
        textStyle: const TextStyle(fontSize: 13, color: GridPalette.text),
      ),
      chipTheme: base.chipTheme.copyWith(
        backgroundColor: GridPalette.surfaceHigh,
        selectedColor: GridPalette.accent.withValues(alpha: 0.25),
        side: const BorderSide(color: GridPalette.border),
        shape: const StadiumBorder(),
        labelStyle: const TextStyle(fontSize: 12, color: GridPalette.text),
        checkmarkColor: GridPalette.accent,
      ),
      checkboxTheme: CheckboxThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
        fillColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? GridPalette.accent : null,
        ),
      ),
      tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 500),
        decoration: BoxDecoration(
          color: const Color(0xF0111827),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: GridPalette.border),
        ),
        textStyle: const TextStyle(fontSize: 12, color: GridPalette.text),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: GridPalette.surfaceHigh,
        contentTextStyle: const TextStyle(
          color: GridPalette.text,
          fontSize: 13,
        ),
        actionTextColor: GridPalette.accent,
        width: 560,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: const BorderSide(color: GridPalette.border),
        ),
      ),
      dividerTheme: const DividerThemeData(color: GridPalette.border, space: 1),
      scrollbarTheme: ScrollbarThemeData(
        thickness: WidgetStateProperty.all(8),
        radius: const Radius.circular(8),
        thumbColor: WidgetStateProperty.resolveWith(
          (s) =>
              s.contains(WidgetState.hovered) || s.contains(WidgetState.dragged)
              ? const Color(0x88FFFFFF)
              : const Color(0x44FFFFFF),
        ),
      ),
      listTileTheme: const ListTileThemeData(dense: true),
    );
  }

  @override
  Widget build(BuildContext context) =>
      Theme(data: of(Theme.of(context)), child: child);
}

/// One number in the page header ("1,240 shots", "12 unsynced").
@immutable
class GridStat {
  const GridStat({
    required this.label,
    required this.value,
    this.icon,
    this.color = GridPalette.text,
    this.tooltip,
    this.highlight = false,
  });

  final String label;
  final String value;
  final IconData? icon;
  final Color color;
  final String? tooltip;

  /// Draw with a tinted background (e.g. unsynced edits).
  final bool highlight;
}

/// Page title, subtitle and a row of live stats.
class GridPageHeader extends StatelessWidget {
  const GridPageHeader({
    super.key,
    required this.title,
    required this.icon,
    this.subtitle,
    this.stats = const [],
    this.trailing = const [],
  });

  final String title;
  final IconData icon;
  final String? subtitle;
  final List<GridStat> stats;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 900;
    final titleBlock = Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            gradient: AppColors.brandGradient,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icon, color: Colors.white, size: 22),
        ),
        const SizedBox(width: 12),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                  color: GridPalette.text,
                  letterSpacing: 0.2,
                ),
              ),
              if (subtitle != null)
                Text(
                  subtitle!,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: GridPalette.muted,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
    final statWidgets = [for (final s in stats) _StatPill(stat: s)];
    if (compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          titleBlock,
          if (statWidgets.isNotEmpty || trailing.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [...statWidgets, ...trailing],
            ),
          ],
        ],
      );
    }
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        // Flexible(child: titleBlock),
        // const SizedBox(width: 24),
        Expanded(
          child: Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [...statWidgets, ...trailing],
          ),
        ),
      ],
    );
  }
}

class _StatPill extends StatelessWidget {
  const _StatPill({required this.stat});
  final GridStat stat;

  @override
  Widget build(BuildContext context) {
    final pill = Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: stat.highlight
            ? stat.color.withValues(alpha: 0.14)
            : GridPalette.surfaceRaised,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: stat.highlight
              ? stat.color.withValues(alpha: 0.5)
              : GridPalette.border,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (stat.icon != null) ...[
            Icon(stat.icon, size: 15, color: stat.color),
            const SizedBox(width: 7),
          ],
          Text(
            stat.value,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: stat.color,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(width: 6),
          Text(
            stat.label,
            style: const TextStyle(fontSize: 12, color: GridPalette.muted),
          ),
        ],
      ),
    );
    return stat.tooltip == null
        ? pill
        : Tooltip(message: stat.tooltip!, child: pill);
  }
}

/// A bar of [GridToolbarGroup]s separated by thin dividers; wraps on narrow
/// screens.
class GridToolbar extends StatelessWidget {
  const GridToolbar({super.key, required this.groups});

  final List<Widget> groups;

  @override
  Widget build(BuildContext context) {
    final children = <Widget>[];
    for (var i = 0; i < groups.length; i++) {
      if (i > 0) {
        children.add(
          const SizedBox(
            height: 26,
            child: VerticalDivider(
              width: 17,
              thickness: 1,
              color: GridPalette.border,
            ),
          ),
        );
      }
      children.add(groups[i]);
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: GridPalette.surfaceRaised.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: GridPalette.border),
      ),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        runSpacing: 8,
        children: children,
      ),
    );
  }
}

class GridToolbarGroup extends StatelessWidget {
  const GridToolbarGroup({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final spaced = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) spaced.add(const SizedBox(width: 6));
      spaced.add(children[i]);
    }
    return Row(mainAxisSize: MainAxisSize.min, children: spaced);
  }
}

enum GridButtonKind { primary, normal, danger, toggle }

/// Toolbar button: icon + label, optional count badge and busy spinner.
class GridButton extends StatelessWidget {
  const GridButton({
    super.key,
    required this.icon,
    required this.label,
    this.onPressed,
    this.kind = GridButtonKind.normal,
    this.badge,
    this.busy = false,
    this.selected = false,
    this.tooltip,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final GridButtonKind kind;

  /// Count shown in a small bubble (hidden when null or 0).
  final int? badge;
  final bool busy;

  /// For [GridButtonKind.toggle]: draw as switched on.
  final bool selected;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null && !busy;
    final (bg, fg, border) = switch (kind) {
      GridButtonKind.primary => (
        enabled ? GridPalette.accent : GridPalette.surfaceHigh,
        enabled ? Colors.white : GridPalette.faint,
        Colors.transparent,
      ),
      GridButtonKind.danger => (
        GridPalette.danger.withValues(alpha: 0.12),
        enabled ? const Color(0xFFFCA5A5) : GridPalette.faint,
        GridPalette.danger.withValues(alpha: 0.45),
      ),
      GridButtonKind.toggle => (
        selected
            ? GridPalette.accent.withValues(alpha: 0.16)
            : Colors.transparent,
        selected
            ? GridPalette.accent
            : (enabled ? GridPalette.text : GridPalette.faint),
        selected
            ? GridPalette.accent.withValues(alpha: 0.6)
            : GridPalette.borderStrong,
      ),
      GridButtonKind.normal => (
        Colors.transparent,
        enabled ? GridPalette.text : GridPalette.faint,
        GridPalette.borderStrong,
      ),
    };
    final count = badge ?? 0;
    final button = Material(
      color: bg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: border),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: enabled ? onPressed : null,
        child: Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (busy)
                SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(strokeWidth: 2, color: fg),
                )
              else
                Icon(icon, size: 17, color: fg),
              const SizedBox(width: 8),
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: fg,
                ),
              ),
              if (count > 0) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: kind == GridButtonKind.primary
                        ? Colors.white.withValues(alpha: 0.25)
                        : GridPalette.accent.withValues(alpha: 0.25),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '$count',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: kind == GridButtonKind.primary
                          ? Colors.white
                          : GridPalette.accent,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
    return tooltip == null ? button : Tooltip(message: tooltip!, child: button);
  }
}

/// One entry in a [GridMenuButton].
@immutable
class GridMenuEntry {
  const GridMenuEntry({
    required this.icon,
    required this.label,
    required this.onSelected,
    this.description,
    this.enabled = true,
  });
  final IconData icon;
  final String label;
  final String? description;
  final VoidCallback onSelected;
  final bool enabled;
}

/// A toolbar button that opens a short menu (e.g. Import ▾).
class GridMenuButton extends StatelessWidget {
  const GridMenuButton({
    super.key,
    required this.icon,
    required this.label,
    required this.entries,
    this.busy = false,
  });

  final IconData icon;
  final String label;
  final List<GridMenuEntry> entries;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<int>(
      tooltip: label,
      enabled: !busy,
      position: PopupMenuPosition.under,
      onSelected: (i) => entries[i].onSelected(),
      itemBuilder: (_) => [
        for (var i = 0; i < entries.length; i++)
          PopupMenuItem<int>(
            value: i,
            enabled: entries[i].enabled,
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(entries[i].icon, size: 20),
              title: Text(entries[i].label),
              subtitle: entries[i].description == null
                  ? null
                  : Text(
                      entries[i].description!,
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: GridPalette.muted,
                      ),
                    ),
            ),
          ),
      ],
      child: IgnorePointer(
        child: GridButton(
          icon: icon,
          label: '$label  ▾',
          busy: busy,
          onPressed: () {},
        ),
      ),
    );
  }
}

/// A removable chip describing one active filter.
@immutable
class ActiveFilter {
  const ActiveFilter({
    required this.label,
    required this.value,
    required this.onRemove,
  });
  final String label;
  final String value;
  final VoidCallback onRemove;
}

/// "Filtered by: Status: WIP ×  Coordinator: Sangeetha ×  Clear all".
class ActiveFilterBar extends StatelessWidget {
  const ActiveFilterBar({
    super.key,
    required this.filters,
    required this.onClearAll,
    this.onEdit,
  });

  final List<ActiveFilter> filters;
  final VoidCallback onClearAll;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    if (filters.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          const Padding(
            padding: EdgeInsets.only(right: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.filter_alt, size: 15, color: GridPalette.accent),
                SizedBox(width: 4),
                Text(
                  'Filtered by',
                  style: TextStyle(fontSize: 12, color: GridPalette.muted),
                ),
              ],
            ),
          ),
          for (final f in filters)
            InputChip(
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              backgroundColor: GridPalette.accent.withValues(alpha: 0.1),
              side: BorderSide(
                color: GridPalette.accent.withValues(alpha: 0.4),
              ),
              label: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: '${f.label}: ',
                      style: const TextStyle(color: GridPalette.muted),
                    ),
                    TextSpan(
                      text: f.value,
                      style: const TextStyle(
                        color: GridPalette.text,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                style: const TextStyle(fontSize: 12),
              ),
              onPressed: onEdit,
              onDeleted: f.onRemove,
              deleteIconColor: GridPalette.muted,
            ),
          TextButton(onPressed: onClearAll, child: const Text('Clear all')),
        ],
      ),
    );
  }
}

/// Placeholder rows while the grid loads.
class GridLoadingState extends StatelessWidget {
  const GridLoadingState({super.key, this.message = 'Loading…'});
  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: GridPalette.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: GridPalette.border),
      ),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 10),
              Text(
                message,
                style: const TextStyle(color: GridPalette.muted, fontSize: 13),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Expanded(
            child: LayoutBuilder(
              builder: (context, c) {
                final rows = (c.maxHeight / 34).floor().clamp(1, 30);
                return Column(
                  children: [
                    for (var i = 0; i < rows; i++)
                      Container(
                        height: 26,
                        margin: const EdgeInsets.only(bottom: 8),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(
                            alpha: i == 0 ? 0.08 : 0.035,
                          ),
                          borderRadius: BorderRadius.circular(6),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Centered icon, title, message and optional action.
class GridEmptyState extends StatelessWidget {
  const GridEmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.action,
    this.color = GridPalette.muted,
  });

  final IconData icon;
  final String title;
  final String message;
  final Widget? action;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: GridPalette.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: GridPalette.border),
      ),
      alignment: Alignment.center,
      padding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 30, color: color),
            ),
            const SizedBox(height: 16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: GridPalette.text,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 13,
                color: GridPalette.muted,
                height: 1.4,
              ),
            ),
            if (action != null) ...[const SizedBox(height: 16), action!],
          ],
        ),
      ),
    );
  }
}

/// Body of a spreadsheet page: [chrome] (header, toolbar, filters) above
/// [grid], which fills the rest of the window so its horizontal scrollbar is
/// always on screen. In a short window the chrome scrolls in the space left
/// over instead of pushing the bottom of the grid below the fold.
class GridPageBody extends StatelessWidget {
  const GridPageBody({super.key, required this.chrome, required this.grid});

  final List<Widget> chrome;
  final Widget grid;

  /// Height kept for the grid (its toolbar, header, a few rows, scrollbar and
  /// status bar).
  static const double _minGridHeight = 340;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final height = constraints.maxHeight;
        final gap = height >= 560 ? 16.0 : 4.0;
        // Too small even for the grid alone: let the page scroll.
        if (height < _minGridHeight) {
          return SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ...chrome,
                SizedBox(height: _minGridHeight, child: grid),
              ],
            ),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: math.max(0, height - gap - _minGridHeight),
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: chrome,
                ),
              ),
            ),
            Expanded(child: grid),
            SizedBox(height: gap),
          ],
        );
      },
    );
  }
}
