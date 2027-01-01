import 'package:flutter/material.dart';

import '../../../core/models/shot_model.dart';
import '../../../core/services/api_controller.dart';
import '../../../core/services/bidding_service.dart';

/// Bidding controller for managing pending bids workflow.
class BiddingController extends ChangeNotifier {
  final BiddingService _biddingService = BiddingService();

  List<ShotModel> _pendingBids = [];
  bool _isLoading = true;
  String? _errorMessage;
  String? _successMessage;
  String? _selectedDepartment;
  String? _selectedStatus;

  // Production-grid shots with status = 'Bidding' (JAN-DEC column).
  List<Map<String, dynamic>> _gridBids = [];
  bool _gridBidsLoading = true;
  String? _gridBidsError;

  List<ShotModel> get pendingBids => _pendingBids;
  bool get isLoading => _isLoading;
  String? get errorMessage => _errorMessage;
  String? get successMessage => _successMessage;
  String? get selectedDepartment => _selectedDepartment;
  String? get selectedStatus => _selectedStatus;
  List<Map<String, dynamic>> get gridBids => _gridBids;
  bool get gridBidsLoading => _gridBidsLoading;
  String? get gridBidsError => _gridBidsError;

  // Active Shows page.
  List<Map<String, dynamic>> _activeShows = [];
  Map<String, int> _activeSummary = const {};
  List<Map<String, dynamic>> _activeDepartments = const [];
  List<String> _activeClientOptions = const [];
  List<String> _activeTaskOptions = const [];
  bool _activeShowsLoading = true;
  String? _activeShowsError;
  String _activeSearch = '';
  String? _activeClient;
  String? _activeTask;
  int _activeRequest = 0;

  List<Map<String, dynamic>> get activeShows => _activeShows;
  bool get activeShowsLoading => _activeShowsLoading;
  String? get activeShowsError => _activeShowsError;
  int get activeClientCount => _activeSummary['activeClients'] ?? 0;
  int get activeShowCount => _activeSummary['activeShows'] ?? 0;
  int get activeShotCount => _activeSummary['activeShots'] ?? 0;

  /// Per department (`ROTO`, `PAINT`, …): `totalShows`, `mandays`, `eta`.
  List<Map<String, dynamic>> get activeDepartments => _activeDepartments;
  List<String> get activeClientOptions => _activeClientOptions;
  List<String> get activeTaskOptions => _activeTaskOptions;
  String get activeSearch => _activeSearch;
  String? get activeClient => _activeClient;
  String? get activeTask => _activeTask;
  bool get hasActiveShowFilters =>
      _activeSearch.trim().isNotEmpty ||
      _activeClient != null ||
      _activeTask != null;

  void setActiveSearch(String value) {
    _activeSearch = value;
    fetchActiveShows();
  }

  void setActiveClient(String? value) {
    _activeClient = value;
    fetchActiveShows();
  }

  void setActiveTask(String? value) {
    _activeTask = value;
    fetchActiveShows();
  }

  void clearActiveShowFilters() {
    _activeSearch = '';
    _activeClient = null;
    _activeTask = null;
    fetchActiveShows();
  }

  /// Loads the WIP shows for the current filters. Only the latest request is
  /// applied, so a slow earlier answer can't overwrite newer filters.
  Future<void> fetchActiveShows() async {
    final request = ++_activeRequest;
    _activeShowsLoading = true;
    _activeShowsError = null;
    notifyListeners();
    try {
      final response = await _biddingService.getActiveShows(
        search: _activeSearch,
        client: _activeClient,
        task: _activeTask,
      );
      if (request != _activeRequest) return;
      _activeShows = ((response['rows'] as List<dynamic>?) ?? const [])
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
      final summary = (response['summary'] as Map?) ?? const {};
      _activeSummary = {
        for (final e in summary.entries)
          e.key.toString(): (e.value as num?)?.toInt() ?? 0,
      };
      _activeDepartments = [
        for (final e in (response['departments'] as List?) ?? const [])
          if (e is Map) Map<String, dynamic>.from(e),
      ];
      final options = (response['options'] as Map?) ?? const {};
      List<String> strings(dynamic raw) =>
          ((raw as List<dynamic>?) ?? const []).map((e) => '$e').toList();
      _activeClientOptions = strings(options['clients']);
      _activeTaskOptions = strings(options['tasks']);
    } catch (e) {
      if (request != _activeRequest) return;
      _activeShowsError = e is ApiException ? e.message : '$e';
      _activeShows = [];
      _activeSummary = const {};
      _activeDepartments = const [];
    }
    _activeShowsLoading = false;
    notifyListeners();
  }

  /// Fetch production-grid shots flagged as 'Bidding'.
  Future<void> fetchGridBids() async {
    _gridBidsLoading = true;
    _gridBidsError = null;
    notifyListeners();
    try {
      final response = await _biddingService.getGridBids();
      _gridBids = ((response['gridBids'] as List<dynamic>?) ?? [])
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
      _gridBidsError = null;
    } catch (e) {
      _gridBidsError = 'Failed to load grid bids: $e';
      _gridBids = [];
    } finally {
      _gridBidsLoading = false;
      notifyListeners();
    }
  }

  /// Fetch pending bids with optional filters
  Future<void> fetchPendingBids({String? department, String? status}) async {
    _isLoading = true;
    _errorMessage = null;
    _successMessage = null;
    _pendingBids = [];
    notifyListeners();

    try {
      final response = await _biddingService.getPendingBids(
        department: department,
        status: status,
      );

      final bidsData = (response['pendingBids'] as List<dynamic>?) ?? [];
      _pendingBids = bidsData
          .map((item) => ShotModel.fromJson(item as Map<String, dynamic>))
          .toList();

      _selectedDepartment = department;
      _selectedStatus = status;
      _errorMessage = null;
    } catch (e) {
      _errorMessage = 'Failed to load pending bids: $e';
      _pendingBids = [];
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Update bids for a specific shot
  Future<void> updateBids(
    String shotId, {
    required double supervisorBid,
    required double clientBid,
    required double artistBid,
  }) async {
    _isLoading = true;
    _errorMessage = null;
    _successMessage = null;
    notifyListeners();

    try {
      final response = await _biddingService.updateShotBids(
        shotId,
        supervisorBid: supervisorBid,
        clientBid: clientBid,
        artistBid: artistBid,
      );

      // Update the shot in the list
      final shotData = response['shot'] as Map<String, dynamic>?;
      if (shotData != null) {
        final updatedShot = ShotModel.fromJson(shotData);
        final index = _pendingBids.indexWhere((s) => s.shotId == shotId);
        if (index != -1) {
          _pendingBids[index] = updatedShot;
        }
      }

      _successMessage = 'Bid updated successfully';
      _errorMessage = null;
    } catch (e) {
      _errorMessage = 'Failed to update bid: $e';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Approve a bid
  Future<void> approveBid(String shotId) async {
    _isLoading = true;
    _errorMessage = null;
    _successMessage = null;
    notifyListeners();

    try {
      final response = await _biddingService.approveBid(shotId);

      final shotData = response['shot'] as Map<String, dynamic>?;
      if (shotData != null) {
        final updatedShot = ShotModel.fromJson(shotData);
        final index = _pendingBids.indexWhere((s) => s.shotId == shotId);
        if (index != -1) {
          _pendingBids[index] = updatedShot;
        }
      }

      _successMessage = 'Bid approved successfully';
      _errorMessage = null;
    } catch (e) {
      _errorMessage = 'Failed to approve bid: $e';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Reject a bid
  Future<void> rejectBid(String shotId) async {
    _isLoading = true;
    _errorMessage = null;
    _successMessage = null;
    notifyListeners();

    try {
      final response = await _biddingService.rejectBid(shotId);

      final shotData = response['shot'] as Map<String, dynamic>?;
      if (shotData != null) {
        final updatedShot = ShotModel.fromJson(shotData);
        final index = _pendingBids.indexWhere((s) => s.shotId == shotId);
        if (index != -1) {
          _pendingBids[index] = updatedShot;
        }
      }

      _successMessage = 'Bid rejected - shot reverted to Hold status';
      _errorMessage = null;
    } catch (e) {
      _errorMessage = 'Failed to reject bid: $e';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Clear all cached data
  void clear() {
    _pendingBids = [];
    _errorMessage = null;
    _successMessage = null;
    _selectedDepartment = null;
    _selectedStatus = null;
    _isLoading = false;
    notifyListeners();
  }
}
