import 'package:flutter/material.dart';

import '../../core/utils/size_config.dart';
import 'sheet_grid/grid_page_chrome.dart';

/// A surface card: raised panel colour, hairline border, rounded corners.
///
/// Historically this was a blurred "glass" panel with a gradient border and
/// square corners; it now matches the panels of the Projects / Production
/// grid pages ([GridPalette]). The constructor is unchanged, so every caller
/// picks up the new look. A [borderRadius] of 0 (the old default) means the
/// standard 12px radius.
class GlassContainer extends StatelessWidget {
  final Widget child;
  final double borderRadius;

  /// Kept for API compatibility; the panel is no longer blurred.
  final double blur;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final double? width;
  final double? height;
  final AlignmentGeometry? alignment;
  final BoxBorder? border;

  const GlassContainer({
    super.key,
    required this.child,
    this.borderRadius = 0,
    this.blur = 12.0,
    this.padding,
    this.margin,
    this.width,
    this.height,
    this.alignment,
    this.border,
  });

  /// Creates a [GlassContainer] with responsive size.
  factory GlassContainer.responsive({
    Key? key,
    required BuildContext context,
    required Widget child,
    double borderRadius = 0,
    double blur = 12,
    EdgeInsetsGeometry? padding,
    EdgeInsetsGeometry? margin,
    double? width,
    double? height,
    AlignmentGeometry? alignment,
    BoxBorder? border,
  }) {
    return GlassContainer(
      key: key,
      borderRadius: borderRadius,
      blur: blur,
      padding: padding,
      margin: margin,
      width: width != null ? SizeConfig.scaleWidth(context, width) : null,
      height: height != null ? SizeConfig.scaleHeight(context, height) : null,
      alignment: alignment,
      border: border,
      child: child,
    );
  }

  static const double defaultRadius = 12;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(
      borderRadius > 0 ? borderRadius : defaultRadius,
    );
    return Container(
      width: width,
      height: height,
      margin: margin,
      alignment: alignment,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: GridPalette.surface,
        borderRadius: radius,
        border: border ?? Border.all(color: GridPalette.border),
        boxShadow: const [
          BoxShadow(
            color: Color(0x33000000),
            blurRadius: 18,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Padding(padding: padding ?? EdgeInsets.zero, child: child),
      ),
    );
  }
}
