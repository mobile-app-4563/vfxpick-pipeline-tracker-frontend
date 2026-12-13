import 'package:flutter/material.dart';

import '../../core/constants/app_colors.dart';
import 'sheet_grid/grid_page_chrome.dart';

/// KPI tile: tinted icon, small label, large tabular value, optional trend.
class StatCard extends StatefulWidget {
  final String title;
  final String value;
  final IconData icon;
  final Color iconColor;
  final String? trend;
  final bool isTrendPositive;
  final VoidCallback? onTap;

  const StatCard({
    super.key,
    required this.title,
    required this.value,
    required this.icon,
    this.iconColor = AppColors.brandGreen,
    this.trend,
    this.isTrendPositive = true,
    this.onTap,
  });

  @override
  State<StatCard> createState() => _StatCardState();
}

class _StatCardState extends State<StatCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final c = widget.iconColor;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        decoration: BoxDecoration(
          color: _hovered ? GridPalette.surfaceRaised : GridPalette.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: _hovered ? c.withValues(alpha: 0.45) : GridPalette.border,
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: widget.onTap,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: c.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(widget.icon, color: c, size: 22),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          widget.title,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                            color: GridPalette.muted,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          widget.value,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w700,
                            color: GridPalette.text,
                            letterSpacing: -0.3,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                        if (widget.trend != null) ...[
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Icon(
                                widget.isTrendPositive
                                    ? Icons.trending_up
                                    : Icons.trending_down,
                                size: 14,
                                color: widget.isTrendPositive
                                    ? AppColors.statusCompleted
                                    : GridPalette.danger,
                              ),
                              const SizedBox(width: 4),
                              Flexible(
                                child: Text(
                                  widget.trend!,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: GridPalette.muted,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
