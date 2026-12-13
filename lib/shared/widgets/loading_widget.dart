import 'package:flutter/material.dart';

import 'sheet_grid/grid_page_chrome.dart';

/// Centered spinner with a short shimmering skeleton and optional message.
/// Works in bounded and unbounded parents.
class LoadingWidget extends StatefulWidget {
  final String? message;

  const LoadingWidget({super.key, this.message});

  @override
  State<LoadingWidget> createState() => _LoadingWidgetState();
}

class _LoadingWidgetState extends State<LoadingWidget>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1300),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const base = Color(0x0FFFFFFF);
    const highlight = Color(0x24FFFFFF);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: GridPalette.accent,
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  widget.message ?? 'Loading…',
                  style: const TextStyle(
                    color: GridPalette.muted,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            AnimatedBuilder(
              animation: _controller,
              builder: (context, child) => ShaderMask(
                blendMode: BlendMode.srcATop,
                shaderCallback: (bounds) {
                  final dx = (bounds.width * 2) * _controller.value - bounds.width;
                  return LinearGradient(
                    colors: const [base, highlight, base],
                    stops: const [0.1, 0.5, 0.9],
                    transform: _SlideGradientTransform(translateX: dx),
                  ).createShader(bounds);
                },
                child: child,
              ),
              child: Column(
                children: [
                  for (final w in const [260.0, 200.0, 240.0])
                    Container(
                      width: w,
                      height: 12,
                      margin: const EdgeInsets.only(bottom: 9),
                      decoration: BoxDecoration(
                        color: base,
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SlideGradientTransform extends GradientTransform {
  final double translateX;

  const _SlideGradientTransform({required this.translateX});

  @override
  Matrix4 transform(Rect bounds, {TextDirection? textDirection}) {
    return Matrix4.translationValues(translateX, 0, 0);
  }
}
