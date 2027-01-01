import 'package:flutter/material.dart';

import 'sheet_models.dart';
import 'sheet_values.dart';

/// Conditional formatting shared by the Production and Projects grids.
class SheetStatusStyles {
  SheetStatusStyles._();

  static const green = Color(0xFF22C55E);
  static const red = Color(0xFFEF4444);
  static const amber = Color(0xFFF59E0B);
  static const blue = Color(0xFF3B82F6);
  static const purple = Color(0xFFA855F7);
  static const slate = Color(0xFF64748B);

  static String _norm(Object? v) => (v ?? '').toString().trim().toLowerCase();

  /// Delivered/Completed/Approved = green, HOLD = red, WIP = blue,
  /// waiting/bidding states = amber, anything else slate.
  static Color? statusColor(Object? status) {
    final s = _norm(status);
    if (s.isEmpty) return null;
    if (s.contains('hold')) return red;
    if (s.contains('deliver') ||
        s.startsWith('complete') ||
        s.startsWith('uploaded') ||
        s == 'rtu' ||
        s.startsWith('approved')) {
      return green;
    }
    if (s == 'wip' || s.contains('progress')) return blue;
    if (s.startsWith('await') ||
        s.contains('bid') ||
        s.contains('rough cost') ||
        s.contains('pending')) {
      return amber;
    }
    if (s.contains('review') || s.contains('qc') || s.contains('feedback')) {
      return purple;
    }
    return slate;
  }

  static SheetCellStyle? statusPill(SheetRow row, Object? value) {
    final color = statusColor(value);
    return color == null ? null : SheetCellStyle(background: color, pill: true);
  }

  /// True when a row's work is finished, so its ETAs can no longer be late.
  static bool isClosed(Object? status) {
    final s = _norm(status);
    return s.contains('deliver') ||
        s.startsWith('complete') ||
        s == 'rtu' ||
        s.startsWith('approved');
  }

  /// Styler for ETA-type dates: red when the date has passed and the row's
  /// [statusKey] is not closed; amber when it is due today.
  static SheetCellStyler overdue(String statusKey) {
    return (SheetRow row, Object? value) {
      final d = SheetValues.asDate(value);
      if (d == null || isClosed(row.values[statusKey])) return null;
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final day = DateTime(d.year, d.month, d.day);
      if (day.isBefore(today)) {
        return const SheetCellStyle(
          background: Color(0x47EF4444),
          foreground: Color(0xFFFECACA),
          bold: true,
          tooltip: 'Overdue — date has passed and the shot is not delivered',
        );
      }
      if (day == today) {
        return const SheetCellStyle(
          background: Color(0x33F59E0B),
          foreground: Color(0xFFFDE68A),
          tooltip: 'Due today',
        );
      }
      return null;
    };
  }
}
