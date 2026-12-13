import 'package:flutter/material.dart';

import 'sheet_grid/grid_page_chrome.dart';

export 'sheet_grid/grid_page_chrome.dart';

/// Building blocks for the non-grid module pages (Home, Tasks, Teams, …) so
/// they share the Projects / Production look. Pair with [GridPageHeader],
/// [GridToolbar], [GridButton], [GridEmptyState] and [GridLoadingState].

/// Standard page body: header, optional toolbar, then content.
///
/// With [scrollable] (default) the whole page scrolls — use for dashboards,
/// forms and card lists. Pass `scrollable: false` when [child] manages its own
/// scrolling (a table or list that should fill the remaining height); the
/// child is then placed in an [Expanded].
class ModulePage extends StatelessWidget {
  const ModulePage({
    super.key,
    required this.header,
    required this.child,
    this.toolbar,
    this.scrollable = true,
    this.maxWidth,
  });

  final Widget header;
  final Widget? toolbar;
  final Widget child;
  final bool scrollable;

  /// Centre the content and cap its width (e.g. 1100 for forms / profile).
  final double? maxWidth;

  @override
  Widget build(BuildContext context) {
    Widget constrain(Widget w) => maxWidth == null
        ? w
        : Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth!),
              child: w,
            ),
          );
    final top = <Widget>[
      const SizedBox(height: 4),
      header,
      const SizedBox(height: 14),
      if (toolbar != null) ...[toolbar!, const SizedBox(height: 12)],
    ];
    if (scrollable) {
      return SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 24),
        child: constrain(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [...top, child],
          ),
        ),
      );
    }
    final content = constrain(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [...top, Expanded(child: child)],
      ),
    );
    // Content fills the page; on very short windows the page scrolls and
    // the content keeps a usable height (same rule as Projects).
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxHeight >= 560) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: content,
          );
        }
        return SingleChildScrollView(
          child: SizedBox(height: 700, child: content),
        );
      },
    );
  }
}

/// A titled panel: icon + title (+ subtitle) on the left, [actions] on the
/// right, then [child]. The standard container for a block of content.
class SectionCard extends StatelessWidget {
  const SectionCard({
    super.key,
    required this.child,
    this.title,
    this.subtitle,
    this.icon,
    this.iconColor = GridPalette.accent,
    this.actions = const [],
    this.padding = const EdgeInsets.all(16),
    this.expandChild = false,
  });

  final Widget child;
  final String? title;
  final String? subtitle;
  final IconData? icon;
  final Color iconColor;
  final List<Widget> actions;
  final EdgeInsetsGeometry padding;

  /// Put [child] in an [Expanded] (when the card itself has a bounded height).
  final bool expandChild;

  @override
  Widget build(BuildContext context) {
    final hasHeader = title != null || actions.isNotEmpty;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: GridPalette.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: GridPalette.border),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: padding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: expandChild ? MainAxisSize.max : MainAxisSize.min,
            children: [
              if (hasHeader) ...[
                Row(
                  children: [
                    if (icon != null) ...[
                      Container(
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(
                          color: iconColor.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(icon, size: 17, color: iconColor),
                      ),
                      const SizedBox(width: 10),
                    ],
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (title != null)
                            Text(
                              title!,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w700,
                                color: GridPalette.text,
                              ),
                            ),
                          if (subtitle != null)
                            Text(
                              subtitle!,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12,
                                color: GridPalette.muted,
                              ),
                            ),
                        ],
                      ),
                    ),
                    ...actions,
                  ],
                ),
                const SizedBox(height: 14),
              ],
              if (expandChild) Expanded(child: child) else child,
            ],
          ),
        ),
      ),
    );
  }
}

/// Small rounded label tinted with [color] (status, priority, role, …).
class StatusBadge extends StatelessWidget {
  const StatusBadge({
    super.key,
    required this.label,
    required this.color,
    this.icon,
    this.dot = false,
  });

  final String label;
  final Color color;
  final IconData? icon;

  /// Show a leading colour dot instead of an icon.
  final bool dot;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (dot) ...[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 6),
          ] else if (icon != null) ...[
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 5),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: Color.lerp(color, Colors.white, 0.35),
            ),
          ),
        ],
      ),
    );
  }
}

/// Search box styled for a [GridToolbar].
class ToolbarSearchField extends StatelessWidget {
  const ToolbarSearchField({
    super.key,
    this.controller,
    this.onChanged,
    this.hint = 'Search…',
    this.width = 260,
  });

  final TextEditingController? controller;
  final ValueChanged<String>? onChanged;
  final String hint;
  final double width;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      height: 36,
      child: TextField(
        controller: controller,
        onChanged: onChanged,
        style: const TextStyle(fontSize: 13, color: GridPalette.text),
        decoration: InputDecoration(
          hintText: hint,
          prefixIcon: const Icon(Icons.search, size: 18, color: GridPalette.muted),
          prefixIconConstraints: const BoxConstraints(minWidth: 36),
          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        ),
      ),
    );
  }
}

/// Segmented selector (e.g. department tabs, Pending / Approved filters).
class SegmentTabs extends StatelessWidget {
  const SegmentTabs({
    super.key,
    required this.labels,
    required this.selected,
    required this.onSelected,
    this.counts,
  });

  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelected;

  /// Optional count per label, shown as a small bubble.
  final List<int>? counts;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: GridPalette.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: GridPalette.border),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < labels.length; i++)
              Padding(
                padding: EdgeInsets.only(left: i == 0 ? 0 : 2),
                child: Material(
                  color: i == selected
                      ? GridPalette.accent.withValues(alpha: 0.18)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(8),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => onSelected(i),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 7,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            labels[i],
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: i == selected
                                  ? GridPalette.accent
                                  : GridPalette.muted,
                            ),
                          ),
                          if (counts != null && i < counts!.length) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: i == selected
                                    ? GridPalette.accent.withValues(alpha: 0.25)
                                    : GridPalette.surfaceHigh,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                '${counts![i]}',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: i == selected
                                      ? GridPalette.accent
                                      : GridPalette.muted,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
