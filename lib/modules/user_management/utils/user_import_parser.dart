class ParsedUserImport {
  final List<String> headers;
  final Map<String, int> fieldColumns;
  final List<List<String>> rows;
  final int headerRowNumber;

  const ParsedUserImport({
    required this.headers,
    required this.fieldColumns,
    required this.rows,
    required this.headerRowNumber,
  });

  Map<String, String> valuesForRow(List<String> row) => {
    for (final entry in fieldColumns.entries)
      entry.key: entry.value < row.length ? row[entry.value] : '',
  };
}

const Map<String, Set<String>> _headerAliases = {
  'name': {'name', 'full_name', 'user_name', 'username', 'staff_name'},
  'email': {'email', 'email_address', 'mail', 'e_mail'},
  'role': {'role', 'role_name', 'user_role'},
  'roleId': {'role_id', 'roleid'},
  'department': {'department', 'department_name', 'dept'},
  'departmentId': {'department_id', 'departmentid', 'dept_id'},
  'level': {'level', 'artist_level'},
  'phone': {'phone', 'phone_number', 'mobile', 'mobile_number'},
  'employeeId': {
    'employee_id',
    'employeeid',
    'employee_no',
    'employee_number',
    'emp_id',
    'staff_id',
    'employee_code',
  },
  'status': {'status', 'account_status'},
  'password': {'password', 'temporary_password'},
};

ParsedUserImport parseUserImportRows(Iterable<List<String>> sourceRows) {
  final rows = sourceRows.toList(growable: false);
  for (var headerIndex = 0; headerIndex < rows.length; headerIndex++) {
    final headers = rows[headerIndex]
        .map((value) => value.trim())
        .toList(growable: false);
    final fieldColumns = <String, int>{};
    for (var column = 0; column < headers.length; column++) {
      final normalized = headers[column]
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
          .replaceAll(RegExp(r'^_+|_+$'), '');
      for (final entry in _headerAliases.entries) {
        if (entry.value.contains(normalized)) {
          fieldColumns.putIfAbsent(entry.key, () => column);
          break;
        }
      }
    }
    if (!fieldColumns.containsKey('name') ||
        !fieldColumns.containsKey('email')) {
      continue;
    }

    final dataRows = <List<String>>[];
    for (final sourceRow in rows.skip(headerIndex + 1)) {
      final values = List<String>.generate(
        headers.length,
        (column) => column < sourceRow.length ? sourceRow[column].trim() : '',
        growable: false,
      );
      if (values.any((value) => value.isNotEmpty)) dataRows.add(values);
    }
    if (dataRows.isEmpty) {
      throw const FormatException('The Excel sheet contains no user rows.');
    }
    return ParsedUserImport(
      headers: headers,
      fieldColumns: fieldColumns,
      rows: dataRows,
      headerRowNumber: headerIndex + 1,
    );
  }
  throw const FormatException(
    'The Excel sheet must have Name and Email columns.',
  );
}
