import 'package:flutter_test/flutter_test.dart';
import 'package:vfxpick_pipeline/modules/user_management/utils/user_import_parser.dart';

void main() {
  test('finds headers after title rows and maps values by header name', () {
    final parsed = parseUserImportRows([
      ['Existing staff accounts'],
      ['Email Address', 'Full Name', 'Department', 'Employee ID', 'Extra'],
      ['sam@example.com', 'Sam Example', 'Lighting', 'E-17', 'kept in preview'],
    ]);

    expect(parsed.headerRowNumber, 2);
    expect(parsed.headers.first, 'Email Address');
    expect(parsed.valuesForRow(parsed.rows.single), {
      'email': 'sam@example.com',
      'name': 'Sam Example',
      'department': 'Lighting',
      'employeeId': 'E-17',
    });
  });

  test('rejects sheets without both required identity columns', () {
    expect(
      () => parseUserImportRows([
        ['Name', 'Department'],
        ['Sam Example', 'Lighting'],
      ]),
      throwsA(isA<FormatException>()),
    );
  });
}
