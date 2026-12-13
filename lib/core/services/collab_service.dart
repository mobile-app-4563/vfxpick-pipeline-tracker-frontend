import '../constants/api_constants.dart';
import 'api_controller.dart';

/// One recorded cell change from `GET /collab/history`.
class CellHistoryEntry {
  CellHistoryEntry({
    required this.rowId,
    required this.field,
    required this.oldValue,
    required this.newValue,
    required this.changedByName,
    required this.changedAt,
    required this.source,
  });

  factory CellHistoryEntry.fromJson(Map<String, dynamic> json) =>
      CellHistoryEntry(
        rowId: (json['rowId'] ?? '').toString(),
        field: (json['field'] ?? '').toString(),
        oldValue: json['oldValue']?.toString(),
        newValue: json['newValue']?.toString(),
        changedByName:
            (json['changedByName'] ?? json['changedByUserId'] ?? 'Unknown')
                .toString(),
        changedAt: DateTime.tryParse((json['changedAt'] ?? '').toString()),
        source: (json['source'] ?? 'edit').toString(),
      );

  final String rowId;
  final String field;
  final String? oldValue;
  final String? newValue;
  final String changedByName;
  final DateTime? changedAt;
  final String source;
}

/// Cell-level change history (audit trail) for the spreadsheet grids.
class CollabService {
  final ApiController _api = ApiController.instance;

  /// Newest first. [grid] is `production` or `projects`; narrow with
  /// [rowId] (one row) and [field] (one cell).
  Future<List<CellHistoryEntry>> history({
    required String grid,
    String? rowId,
    String? field,
    int limit = 200,
  }) async {
    final response = await _api.get(
      ApiConstants.collabHistory,
      queryParams: {
        'grid': grid,
        'rowId': ?rowId,
        'field': ?field,
        'limit': '$limit',
      },
    );
    final raw = response['history'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((e) => CellHistoryEntry.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }
}
