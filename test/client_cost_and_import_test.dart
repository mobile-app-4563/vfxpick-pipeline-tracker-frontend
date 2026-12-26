import 'package:flutter_test/flutter_test.dart';
import 'package:vfxpick_pipeline/core/constants/app_constants.dart';
import 'package:vfxpick_pipeline/core/models/shot_model.dart';
import 'package:vfxpick_pipeline/core/providers/access_provider.dart';
import 'package:vfxpick_pipeline/core/utils/cost_range.dart';
import 'package:vfxpick_pipeline/modules/production_management/view/production_management_screen.dart';
import 'package:vfxpick_pipeline/modules/projects/view/projects_screen.dart';

void main() {
  group('cost range', () {
    test('needs numbers, min <= max and a currency', () {
      expect(costRangeError('', '', null), isNull);
      expect(costRangeError('100', '', 'USD'), isNull);
      expect(costRangeError('', '1,200.50', 'USD'), isNull);
      expect(costRangeError('100', '100', 'USD'), isNull);
      expect(costRangeError('abc', '', 'USD'), contains('Minimum'));
      expect(costRangeError('', 'x', 'USD'), contains('Maximum'));
      expect(costRangeError('500', '100', 'USD'), contains('greater'));
      expect(costRangeError('100', '', null), contains('currency'));
    });

    test('payload is left out without a bound', () {
      expect(costFilterPayload(' ', '', 'USD'), isNull);
      expect(costFilterPayload('100', '', 'USD'), {
        'min': '100',
        'currency': 'USD',
      });
    });

    test('chip label', () {
      expect(
        costRangeLabel({'min': '1', 'max': '5', 'currency': 'INR'}),
        'INR 1 – 5',
      );
      expect(
        costRangeLabel({'max': '5', 'currency': blankCurrency}),
        'No currency ≤ 5',
      );
    });
  });

  test('currencies come from the server payload', () {
    AppConstants.applyDynamicOptions({
      'currencies': ['USD', 'Euro', 'AED'],
    });
    expect(AppConstants.currencies, ['USD', 'Euro', 'AED']);
    // An older backend without the field keeps the loaded list.
    AppConstants.applyDynamicOptions(const {});
    expect(AppConstants.currencies, ['USD', 'Euro', 'AED']);
  });

  test('Active Shows page is guarded by the stored /bidding permission', () {
    expect(AccessProvider.pathForMenu('/bidding'), '/active-shows');
    expect(AccessProvider.pathForMenu('/projects'), '/projects');
    final access = AccessProvider();
    expect(access.canAccessPath('Admin', '/active-shows'), isTrue);
    expect(access.canAccessPath('Artist', '/active-shows'), isFalse);
    expect(access.canAccessPath('Artist', '/bidding'), isFalse);
    expect(access.labelForRoute('/bidding', role: 'Admin'), 'Active Shows');
  });

  test('uploadedOn on the 1st of a month is kept as is', () {
    final shot = ShotModel.fromJson({
      'uploadedOn': '2026-08-01',
      'internalStatus': 'Hold',
      'status': 'WIP',
    });
    expect(shot.uploadedOn, DateTime(2026, 8, 1));
    expect(shot.internalStatus, 'Hold');
    expect(shot.status, 'WIP');
  });

  group('Production import', () {
    test('reads the new headers and the old Status header', () {
      final row = gridImportRowForTest({
        'shot_id': 'SH1',
        'client': 'Acme',
        'client_status': 'WIP',
        'client_approved_cost': '1,200',
        'currency': 'USD',
      });
      expect(row['client'], 'Acme');
      expect(row['status'], 'WIP');
      expect(row['clientApprovedCost'], '1,200');
      expect(row['currency'], 'USD');
      expect(gridImportRowForTest({'status': 'Hold'})['status'], 'Hold');
    });

    test('extra columns of an old file are not read as cost', () {
      final row = gridImportRowForTest({
        'shot_id': 'SH1',
        'remarks': 'call client',
        'col_20': 'call client',
        'col_21': 'x',
      });
      expect(row['clientApprovedCost'], '');
      expect(row['currency'], '');
      // Header-less paste: positions 21 and 22 are cost and currency.
      final paste = gridImportRowForTest({'col_20': '50', 'col_21': 'INR'});
      expect(paste['clientApprovedCost'], '50');
      expect(paste['currency'], 'INR');
    });
  });

  group('Projects import', () {
    final statuses = AppConstants.shotStatuses;

    test('Client Status, Internal Status and Client are not mixed up', () {
      final row = projectImportRowForTest({
        'shot_id': 'SH1',
        'client_status': statuses.first,
        'internal_status': 'Approved',
        'uploaded_on': '01-Aug-2025',
      });
      expect(row['showId'], 'show-1', reason: 'no Client column to be empty');
      expect(row['status'], statuses.first);
      expect(row['internalStatus'], 'Approved');
      expect(row['uploadedOn'], '2025-08-01');
    });

    test('an internal status alone never becomes the client status', () {
      final row = projectImportRowForTest({
        'shot_id': 'SH1',
        'internal_status': 'Approved',
      });
      expect(row['status'], 'Awaiting Approval');
    });

    test('older files do not send the new fields', () {
      final row = projectImportRowForTest({
        'shot_id': 'SH1',
        'status': statuses.first,
      });
      expect(row['status'], statuses.first);
      expect(row.containsKey('internalStatus'), isFalse);
      expect(row.containsKey('uploadedOn'), isFalse);
    });
  });
}
