import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Saves a grid page's working session (filters, unsynced edits, new rows,
/// toggles) to browser storage, so a page reload doesn't lose it.
///
/// Writes are debounced per key; [flush] forces a pending write.
class GridSessionStore {
  GridSessionStore._();

  static const _prefix = 'grid_session.';
  static final Map<String, Timer> _timers = {};
  static final Map<String, Map<String, dynamic>> _pending = {};

  static Future<Map<String, dynamic>?> load(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('$_prefix$key');
      if (raw == null) return null;
      final decoded = jsonDecode(raw);
      return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
    } catch (e) {
      debugPrint('GridSessionStore.load($key) failed: $e');
      return null;
    }
  }

  static void save(String key, Map<String, dynamic> data) {
    _pending[key] = data;
    _timers[key]?.cancel();
    _timers[key] = Timer(const Duration(milliseconds: 500), () => flush(key));
  }

  static Future<void> flush(String key) async {
    _timers.remove(key)?.cancel();
    final data = _pending.remove(key);
    if (data == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('$_prefix$key', jsonEncode(data));
    } catch (e) {
      debugPrint('GridSessionStore.save($key) failed: $e');
    }
  }
}
