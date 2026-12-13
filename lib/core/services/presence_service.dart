import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../constants/api_constants.dart';
import 'api_controller.dart';

/// A user connected to the same grid (one entry per browser tab).
@immutable
class PresenceUser {
  const PresenceUser({
    required this.connId,
    required this.userId,
    required this.name,
    required this.color,
    this.rowId,
    this.field,
    this.editing = false,
  });

  factory PresenceUser.fromJson(Map<String, dynamic> json) => PresenceUser(
    connId: (json['connId'] ?? '').toString(),
    userId: (json['userId'] ?? '').toString(),
    name: (json['name'] ?? 'Someone').toString(),
    color: _parseColor(json['color']?.toString()),
    rowId: json['rowId']?.toString(),
    field: json['field']?.toString(),
    editing: json['editing'] == true,
  );

  final String connId;
  final String userId;
  final String name;
  final Color color;
  final String? rowId;
  final String? field;
  final bool editing;

  static Color _parseColor(String? hex) {
    final h = (hex ?? '').replaceFirst('#', '');
    final v = int.tryParse(h.length == 6 ? 'FF$h' : h, radix: 16);
    return v == null ? const Color(0xFFF97316) : Color(v);
  }
}

/// A row another user saved, pushed by the server.
@immutable
class PresenceRowUpdate {
  const PresenceRowUpdate({
    required this.rowId,
    required this.row,
    required this.byName,
  });
  final String rowId;
  final Map<String, dynamic> row;
  final String byName;
}

@immutable
class PresenceLockResult {
  const PresenceLockResult({required this.granted, this.holderName});
  final bool granted;
  final String? holderName;
}

/// Live presence + cell locking for one grid over `WS /collab/presence`.
///
/// Reconnects with backoff, pings every 15 s (which also keeps this user's
/// cell lock alive), and degrades gracefully: when the socket is down every
/// lock request is granted, so editing never blocks on the network.
class GridPresenceClient extends ChangeNotifier {
  GridPresenceClient({required this.grid});

  final String grid;

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _subscription;
  Timer? _pingTimer;
  Timer? _reconnectTimer;
  int _attempt = 0;
  bool _disposed = false;
  bool _connected = false;
  String? _selfConnId;
  List<PresenceUser> _users = const [];
  int _requestCounter = 0;
  final Map<String, Completer<PresenceLockResult>> _pendingLocks = {};
  ({String? rowId, String? field})? _lastFocus;

  final StreamController<PresenceRowUpdate> _rowUpdates =
      StreamController<PresenceRowUpdate>.broadcast();
  final StreamController<String> _rowsChanged =
      StreamController<String>.broadcast();

  bool get connected => _connected;

  /// Everyone on this grid except this tab.
  List<PresenceUser> get others =>
      _users.where((u) => u.connId != _selfConnId).toList(growable: false);

  /// A row saved by someone else (apply it in place).
  Stream<PresenceRowUpdate> get rowUpdates => _rowUpdates.stream;

  /// Rows were added/removed by someone else (name of who did it).
  Stream<String> get rowsChanged => _rowsChanged.stream;

  void connect() {
    if (_disposed || _channel != null) return;
    final token = ApiController.instance.getToken();
    if (token == null) {
      _scheduleReconnect();
      return;
    }
    final base = Uri.parse(ApiConstants.baseUrl);
    final uri = base.replace(
      scheme: base.scheme == 'https' ? 'wss' : 'ws',
      path: '${base.path}${ApiConstants.collabPresenceSocket}',
      queryParameters: {'token': token, 'grid': grid},
    );
    try {
      final channel = WebSocketChannel.connect(uri);
      _channel = channel;
      channel.ready.then((_) {
        if (_disposed || _channel != channel) return;
        _attempt = 0;
        _connected = true;
        final focus = _lastFocus;
        if (focus != null) _send({'type': 'focus', ...?_focusJson(focus)});
        notifyListeners();
      }, onError: (_) => _onClosed(channel));
      _subscription = channel.stream.listen(
        _onMessage,
        onDone: () => _onClosed(channel),
        onError: (_) => _onClosed(channel),
        cancelOnError: true,
      );
      _pingTimer?.cancel();
      _pingTimer = Timer.periodic(
        const Duration(seconds: 15),
        (_) => _send({'type': 'ping'}),
      );
    } catch (_) {
      _onClosed(_channel);
    }
  }

  Map<String, dynamic>? _focusJson(({String? rowId, String? field}) f) => {
    'rowId': f.rowId,
    'field': f.field,
  };

  void _onClosed(WebSocketChannel? channel) {
    if (channel != null && channel != _channel) return;
    _pingTimer?.cancel();
    _subscription?.cancel();
    _subscription = null;
    _channel = null;
    final wasConnected = _connected;
    _connected = false;
    _users = const [];
    for (final c in _pendingLocks.values) {
      if (!c.isCompleted) c.complete(const PresenceLockResult(granted: true));
    }
    _pendingLocks.clear();
    if (wasConnected && !_disposed) notifyListeners();
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (_disposed) return;
    _reconnectTimer?.cancel();
    final seconds = [1, 2, 5, 10, 20, 30][_attempt.clamp(0, 5)];
    _attempt++;
    _reconnectTimer = Timer(Duration(seconds: seconds), connect);
  }

  void _onMessage(dynamic raw) {
    Map<String, dynamic> message;
    try {
      final decoded = jsonDecode(raw as String);
      if (decoded is! Map) return;
      message = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return;
    }
    switch (message['type']) {
      case 'welcome':
        final self = message['self'];
        if (self is Map) _selfConnId = self['connId']?.toString();
      case 'presence':
        if (message['grid'] != grid) return;
        final users = message['users'];
        _users = users is List
            ? users
                  .whereType<Map>()
                  .map(
                    (u) => PresenceUser.fromJson(Map<String, dynamic>.from(u)),
                  )
                  .toList()
            : const [];
        notifyListeners();
      case 'lock_result':
        final completer = _pendingLocks.remove(
          message['requestId']?.toString(),
        );
        if (completer != null && !completer.isCompleted) {
          final holder = message['holder'];
          completer.complete(
            PresenceLockResult(
              granted: message['granted'] == true,
              holderName: holder is Map ? holder['name']?.toString() : null,
            ),
          );
        }
      case 'row_updated':
        if (message['grid'] != grid) return;
        final row = message['row'];
        final by = message['by'];
        if (row is Map) {
          _rowUpdates.add(
            PresenceRowUpdate(
              rowId: (message['rowId'] ?? '').toString(),
              row: Map<String, dynamic>.from(row),
              byName: by is Map ? (by['name'] ?? 'Someone').toString() : '',
            ),
          );
        }
      case 'rows_changed':
        if (message['grid'] != grid) return;
        final by = message['by'];
        _rowsChanged.add(
          by is Map ? (by['name'] ?? 'Someone').toString() : 'Someone',
        );
    }
  }

  void _send(Map<String, dynamic> message) {
    final channel = _channel;
    if (channel == null || !_connected) return;
    try {
      channel.sink.add(jsonEncode(message));
    } catch (_) {}
  }

  /// Show this user's cursor on [rowId]/[field] (null clears it).
  void focus(String? rowId, String? field) {
    final next = (rowId: rowId, field: field);
    if (_lastFocus == next) return;
    _lastFocus = next;
    _send({'type': 'focus', 'rowId': rowId, 'field': field});
  }

  /// Ask to edit a cell. Denied when another user is editing it.
  Future<PresenceLockResult> lock(String rowId, String field) {
    if (!_connected) {
      return Future.value(const PresenceLockResult(granted: true));
    }
    final id = '${++_requestCounter}';
    final completer = Completer<PresenceLockResult>();
    _pendingLocks[id] = completer;
    _send({'type': 'lock', 'rowId': rowId, 'field': field, 'requestId': id});
    return completer.future.timeout(
      const Duration(seconds: 2),
      onTimeout: () {
        _pendingLocks.remove(id);
        return const PresenceLockResult(granted: true);
      },
    );
  }

  void unlock() => _send({'type': 'unlock'});

  @override
  void dispose() {
    _disposed = true;
    _reconnectTimer?.cancel();
    _pingTimer?.cancel();
    _subscription?.cancel();
    try {
      _channel?.sink.close();
    } catch (_) {}
    _channel = null;
    _rowUpdates.close();
    _rowsChanged.close();
    super.dispose();
  }
}
