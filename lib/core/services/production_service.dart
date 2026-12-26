import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../constants/api_constants.dart';
import '../constants/app_constants.dart';
import '../services/api_controller.dart';
import '../utils/excel_date_utils.dart';

/// Date columns of the production grid, in the template's order. Rows stored
/// before the day/month rule was fixed hold a month-YEAR (the 1st of the month
/// in a meaningless year); [_repairStoredGridDates] re-reads the day from it.
const List<String> _gridDateFields = <String>[
  'shotsReceivedDate',
  'wipEta',
  'eta',
  'deliveredOn',
  'flEta',
];

/// Re-reads the real day of every stored date (`Aug-25` = 25 Aug, saved as
/// 1 Aug 2025) so old rows render exactly like a fresh import would.
List<Map<String, dynamic>> _repairStoredGridDates(dynamic rows) {
  if (rows is! List) return <Map<String, dynamic>>[];
  return rows.whereType<Map>().map((row) {
    final map = Map<String, dynamic>.from(row);
    return repairStoredRowDates(map, _gridDateFields);
  }).toList();
}

class ProductionService {
  final ApiController _api = ApiController.instance;

  /// Fetch production-grid rows whose ETA is today or tomorrow.
  ///
  /// These power the Home page's "Production Pickouts" list — the shots
  /// imported from the Jan-Dec Excel file that are due today/tomorrow.
  Future<Map<String, dynamic>> getGridPickouts({
    required String today,
    required String tomorrow,
  }) async {
    try {
      final response = await _api.get(
        '${ApiConstants.production}/pickouts?today=$today&tomorrow=$tomorrow',
      );

      if (response['success'] == true) {
        return response;
      } else {
        return {
          'success': false,
          'error': response['error'] ?? 'Failed to fetch production pickouts',
        };
      }
    } catch (e) {
      debugPrint('ProductionService.getGridPickouts error: $e');
      return {
        'success': false,
        'error': 'Failed to fetch production pickouts: $e',
      };
    }
  }

  /// Fetch production concerns for a show
  Future<Map<String, dynamic>> getProductionConcerns({
    String showId = '',
    String status = '',
    String priority = '',
  }) async {
    try {
      String queryParams = '?showId=$showId';
      if (status.isNotEmpty) queryParams += '&status=$status';
      if (priority.isNotEmpty) queryParams += '&priority=$priority';

      final response = await _api.get(
        '${ApiConstants.production}/concerns$queryParams',
      );

      if (response['success'] == true) {
        return response;
      } else {
        return {
          'success': false,
          'error': response['error'] ?? 'Failed to fetch production concerns',
        };
      }
    } catch (e) {
      debugPrint('ProductionService.getProductionConcerns error: $e');
      return {
        'success': false,
        'error': 'Failed to fetch production concerns: $e',
      };
    }
  }

  /// Get a single production concern
  Future<Map<String, dynamic>> getProductionConcern(String productionId) async {
    try {
      final response = await _api.get(
        '${ApiConstants.production}/concerns/$productionId',
      );

      if (response['success'] == true) {
        return response;
      } else {
        return {
          'success': false,
          'error': response['error'] ?? 'Failed to fetch concern',
        };
      }
    } catch (e) {
      debugPrint('ProductionService.getProductionConcern error: $e');
      return {'success': false, 'error': 'Failed to fetch concern: $e'};
    }
  }

  /// Create a new production concern
  Future<Map<String, dynamic>> createProductionConcern({
    required String showId,
    String? shotId,
    required String concernType,
    String? concernDescription,
    String status = 'Open',
    String priority = 'Medium',
    String? assignedTo,
    String? dueDate,
    String? plannedResolution,
    String? impactArea,
  }) async {
    try {
      final body = {
        'showId': showId,
        'shotId': shotId,
        'concernType': concernType,
        'concernDescription': concernDescription,
        'status': status,
        'priority': priority,
        'assignedTo': assignedTo,
        'dueDate': dueDate,
        'plannedResolution': plannedResolution,
        'impactArea': impactArea,
      };

      final response = await _api.post(
        '${ApiConstants.production}/concerns',
        body,
      );

      if (response['success'] == true) {
        return response;
      } else {
        return {
          'success': false,
          'error': response['error'] ?? 'Failed to create concern',
        };
      }
    } catch (e) {
      debugPrint('ProductionService.createProductionConcern error: $e');
      return {'success': false, 'error': 'Failed to create concern: $e'};
    }
  }

  /// Update a production concern (editable cells)
  Future<Map<String, dynamic>> updateProductionConcern(
    String productionId,
    Map<String, dynamic> updates,
  ) async {
    try {
      final response = await _api.put(
        '${ApiConstants.production}/concerns/$productionId',
        updates,
      );

      if (response['success'] == true) {
        return response;
      } else {
        return {
          'success': false,
          'error': response['error'] ?? 'Failed to update concern',
        };
      }
    } catch (e) {
      debugPrint('ProductionService.updateProductionConcern error: $e');
      return {'success': false, 'error': 'Failed to update concern: $e'};
    }
  }

  /// Delete a production concern
  Future<Map<String, dynamic>> deleteProductionConcern(
    String productionId,
  ) async {
    try {
      final response = await _api.delete(
        '${ApiConstants.production}/concerns/$productionId',
      );

      if (response['success'] == true) {
        return response;
      } else {
        return {
          'success': false,
          'error': response['error'] ?? 'Failed to delete concern',
        };
      }
    } catch (e) {
      debugPrint('ProductionService.deleteProductionConcern error: $e');
      return {'success': false, 'error': 'Failed to delete concern: $e'};
    }
  }

  /// Bulk create/update production concerns (from Excel)
  Future<Map<String, dynamic>> bulkUpsertConcerns({
    required String showId,
    required List<Map<String, dynamic>> rows,
  }) async {
    try {
      final body = {'showId': showId, 'rows': rows};

      final response = await _api.post(
        '${ApiConstants.production}/concerns/bulk-upsert',
        body,
      );

      if (response['success'] == true) {
        return response;
      } else {
        return {
          'success': false,
          'error': response['error'] ?? 'Failed to bulk upsert concerns',
        };
      }
    } catch (e) {
      debugPrint('ProductionService.bulkUpsertConcerns error: $e');
      return {'success': false, 'error': 'Failed to bulk upsert concerns: $e'};
    }
  }

  /// Fetch the production management grid (20 Excel-template columns).
  ///
  /// With [limit] the backend returns one page of the filtered rows starting
  /// at [offset], plus `total` and `hasMore` (infinite scroll). Without it the
  /// whole (filtered) grid is returned — used by Excel export.
  ///
  /// [filters] is applied on the server; shape:
  /// `{"department": "ROTO", "text": {key: query}, "chips": {key: [values]},
  /// "cost": {"min": 100, "max": 500, "currency": "USD"}}`. A cost range always
  /// names its currency, so amounts in different currencies never mix.
  ///
  /// Stored dates are repaired on the way out (see [_repairStoredGridDates])
  /// because rows written before the day/month rule was fixed carry the day in
  /// the year's last two digits and would otherwise display as month-years.
  Future<Map<String, dynamic>> getProductionGrid({
    int? limit,
    int? offset,
    Map<String, dynamic>? filters,
  }) async {
    try {
      final params = <String, String>{
        if (limit != null) 'limit': '$limit',
        if (offset != null) 'offset': '$offset',
        if (filters != null && filters.isNotEmpty)
          'filters': jsonEncode(filters),
      };
      final response = await _api.get(
        ApiConstants.productionGrid,
        queryParams: params,
      );

      if (response['success'] == true) {
        return {...response, 'rows': _repairStoredGridDates(response['rows'])};
      } else {
        return {
          'success': false,
          'error': response['error'] ?? 'Failed to fetch production grid',
        };
      }
    } catch (e) {
      debugPrint('ProductionService.getProductionGrid error: $e');
      return {'success': false, 'error': 'Failed to fetch production grid: $e'};
    }
  }

  /// Distinct column values for the grid filter dialog's chip lists.
  ///
  /// Returns `values: {coordinator, month, status, workStation, tasks, currency}` (each
  /// a list of strings) and `reviewNotes: [{value, count}]`.
  Future<Map<String, dynamic>> getProductionGridFilterOptions() async {
    try {
      final response = await _api.get(
        ApiConstants.productionGridFilterOptions,
      );
      if (response['success'] == true) return response;
      return {
        'success': false,
        'error': response['error'] ?? 'Failed to fetch filter options',
      };
    } catch (e) {
      debugPrint('ProductionService.getProductionGridFilterOptions error: $e');
      return {'success': false, 'error': 'Failed to fetch filter options: $e'};
    }
  }

  /// Currencies offered in the Currency dropdowns, from the database. Also
  /// refreshes [AppConstants.currencies].
  Future<Map<String, dynamic>> getCurrencies() async {
    try {
      final response = await _api.get(ApiConstants.productionCurrencies);
      if (response['success'] == true) {
        AppConstants.setCurrencies(response['currencies']);
        return response;
      }
      return {
        'success': false,
        'error': response['error'] ?? 'Failed to fetch currencies',
      };
    } catch (e) {
      debugPrint('ProductionService.getCurrencies error: $e');
      return {'success': false, 'error': 'Failed to fetch currencies: $e'};
    }
  }

  /// Adds [currency] for every user. The response has the stored spelling in
  /// `currency` (an existing one is returned as is) and the full `currencies`.
  Future<Map<String, dynamic>> addCurrency(String currency) async {
    try {
      final response = await _api.post(ApiConstants.productionCurrencies, {
        'currency': currency,
      });
      if (response['success'] == true) {
        AppConstants.setCurrencies(response['currencies']);
        return response;
      }
      return {
        'success': false,
        'error': response['error'] ?? 'Failed to add the currency',
      };
    } on ApiException catch (e) {
      return {'success': false, 'error': e.message};
    } catch (e) {
      debugPrint('ProductionService.addCurrency error: $e');
      return {'success': false, 'error': 'Failed to add the currency: $e'};
    }
  }

  /// Bulk-sync edited grid cells back to the server.
  ///
  /// [rows] is a list of `{"shotId": "...", "updates": {fieldKey: value}}`.
  ///
  /// [source] (edit / paste / fill / undo …) and [batchId] are recorded in
  /// the cell change history. The response's `cellErrors` lists cells the
  /// server refused (invalid value, or another user is editing the cell).
  Future<Map<String, dynamic>> syncProductionGrid(
    List<Map<String, dynamic>> rows, {
    String? source,
    String? batchId,
  }) async {
    try {
      final body = {'rows': rows, 'source': ?source, 'batchId': ?batchId};

      final response = await _api.post(ApiConstants.productionGridSync, body);

      if (response['success'] == true) {
        return response;
      } else {
        return {
          'success': false,
          'error': response['error'] ?? 'Failed to sync production grid',
        };
      }
    } catch (e) {
      debugPrint('ProductionService.syncProductionGrid error: $e');
      return {'success': false, 'error': 'Failed to sync production grid: $e'};
    }
  }

  /// Packages (client deliveries) in grid order, newest first, each with
  /// `packageId`, `client`, `packageName`, `receivedDate`, `coordinator`,
  /// `month`, `clientForRef` and `rowCount`.
  Future<Map<String, dynamic>> getProductionGridPackages() async {
    try {
      final response = await _api.get(ApiConstants.productionGridPackages);
      if (response['success'] == true) return response;
      return {
        'success': false,
        'error': response['error'] ?? 'Failed to fetch packages',
      };
    } catch (e) {
      debugPrint('ProductionService.getProductionGridPackages error: $e');
      return {'success': false, 'error': 'Failed to fetch packages: $e'};
    }
  }

  /// Manually create a single production-grid row (a shot).
  ///
  /// [row] contains the 16 editable grid fields plus `client` / `show`
  /// (names) and/or `showId`, `shotCode` and `tasks` (department).
  ///
  /// Position (optional): `packageId` appends to that package;
  /// `anchorId` + `placement` (`above` / `below`) inserts next to that row,
  /// shifting the rows after it in its package down by one S.No. The
  /// response has the new `shotId`, `packageId` and `sNo`.
  Future<Map<String, dynamic>> createProductionGridRow(
    Map<String, dynamic> row,
  ) async {
    try {
      final response = await _api.post(ApiConstants.productionGrid, row);

      if (response['success'] == true) {
        return response;
      } else {
        return {
          'success': false,
          'error': response['error'] ?? 'Failed to create grid row',
        };
      }
    } catch (e) {
      debugPrint('ProductionService.createProductionGridRow error: $e');
      return {'success': false, 'error': 'Failed to create grid row: $e'};
    }
  }

  /// Bulk create/update production-grid rows (from Excel/CSV import).
  ///
  /// [rows] is a list of grid-field maps (see [createProductionGridRow]).
  Future<Map<String, dynamic>> bulkUpsertProductionGrid(
    List<Map<String, dynamic>> rows,
  ) async {
    try {
      final body = {'rows': rows};

      final response = await _api.post(
        ApiConstants.productionGridBulkUpsert,
        body,
      );

      if (response['success'] == true) {
        return response;
      } else {
        return {
          'success': false,
          'error': response['error'] ?? 'Failed to bulk upsert grid rows',
        };
      }
    } catch (e) {
      debugPrint('ProductionService.bulkUpsertProductionGrid error: $e');
      return {'success': false, 'error': 'Failed to bulk upsert grid rows: $e'};
    }
  }

  /// Delete a single production-grid row by its grid_id (shotId).
  Future<Map<String, dynamic>> deleteProductionGridRow(String gridId) async {
    try {
      final response = await _api.delete(
        ApiConstants.productionGridRow(gridId),
      );

      if (response['success'] == true) {
        return response;
      } else {
        return {
          'success': false,
          'error': response['error'] ?? 'Failed to delete grid row',
        };
      }
    } catch (e) {
      debugPrint('ProductionService.deleteProductionGridRow error: $e');
      return {'success': false, 'error': 'Failed to delete grid row: $e'};
    }
  }

  /// Bulk delete production-grid rows.
  ///
  /// [gridIds] is the list of `grid_id` values (the grid's `shotId` keys).
  Future<Map<String, dynamic>> bulkDeleteProductionGrid(
    List<String> gridIds,
  ) async {
    try {
      final body = {'gridIds': gridIds};

      final response = await _api.post(
        ApiConstants.productionGridBulkDelete,
        body,
      );

      if (response['success'] == true) {
        return response;
      } else {
        return {
          'success': false,
          'error': response['error'] ?? 'Failed to bulk delete grid rows',
        };
      }
    } catch (e) {
      debugPrint('ProductionService.bulkDeleteProductionGrid error: $e');
      return {'success': false, 'error': 'Failed to bulk delete grid rows: $e'};
    }
  }
}
