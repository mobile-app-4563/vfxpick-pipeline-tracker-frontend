import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vfxpick_pipeline/modules/projects/controller/projects_controller.dart';

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

Map<String, dynamic> _row(
  String shot, {
  String? assignment,
  String? artist,
  num? mandays,
}) => {
  'rowId': assignment ?? 'first-$shot',
  'assignmentId': assignment,
  'pmRowId': shot,
  'shotCode': shot,
  'artistName': artist,
  'mandays': mandays,
};

void main() {
  late List<http.Request> requests;

  Future<void> run(
    Future<void> Function(ProjectController controller) body,
    FutureOr<http.Response> Function(http.Request request) answer,
  ) {
    requests = [];
    return http.runWithClient(() => body(ProjectController()), () {
      return MockClient((request) async {
        requests.add(request);
        if (request.method == 'GET') {
          return _json({
            'success': true,
            'shots': [_row('A'), _row('B')],
          });
        }
        return answer(request);
      });
    });
  }

  test(
    'asks for the active shots, or all of them',
    () => run((c) async {
      await c.loadRows();
      expect(requests.single.url.queryParameters, {'scope': 'active'});
      await c.setScope(ProjectScope.all);
      expect(requests.last.url.queryParameters, {'scope': 'all'});
      expect(c.rows, hasLength(2));
    }, (_) => _json({})),
  );

  test(
    'one request per action; refused cells are reported',
    () => run(
      (c) async {
        await c.loadRows();
        final refused = await c.saveCells(
          [
            (rowId: 'first-A', field: 'artistName', value: 'Ann'),
            (rowId: 'first-A', field: 'mandays', value: 2.5),
            (rowId: 'first-B', field: 'mandays', value: -1),
          ],
          source: 'paste',
          batchId: 'b1',
        );
        expect(refused, {'first-B|mandays': 'must be between 0 and 99999'});
        final body = jsonDecode(requests.last.body) as Map;
        expect(requests, hasLength(2));
        expect(requests.last.method, 'PATCH');
        expect(body['batchId'], 'b1');
        expect(body['rows'], [
          {
            'pmRowId': 'A',
            'assignmentId': null,
            'updates': {'artistName': 'Ann', 'mandays': '2.5'},
          },
          {
            'pmRowId': 'B',
            'assignmentId': null,
            'updates': {'mandays': '-1'},
          },
        ]);
        expect(c.rowById('first-A')!['artistName'], 'Ann');
        expect(c.rowById('first-B')!['mandays'], isNull);
      },
      (_) => _json({
        'success': true,
        'rows': [
          {
            ..._row('A', artist: 'Ann', mandays: 2.5),
            'assignmentId': 'first-A',
          },
        ],
        'cellErrors': [
          {
            'rowId': 'first-B',
            'field': 'mandays',
            'error': 'must be between 0 and 99999',
          },
        ],
      }),
    ),
  );

  test(
    'a failed request refuses every cell',
    () => run((c) async {
      await c.loadRows();
      final refused = await c.saveCells([
        (rowId: 'first-A', field: 'status', value: 'WIP'),
      ]);
      expect(refused.keys, ['first-A|status']);
      expect(c.rowById('first-A')!['status'], isNull);
    }, (_) => _json({'success': false, 'error': 'No'}, 500)),
  );

  test(
    'an added artist row lands below its shot',
    () => run(
      (c) async {
        await c.loadRows();
        final result = await c.duplicateRow('first-A');
        expect(result.rowId, 'new');
        expect(c.rows.map((r) => r['rowId']), ['first-A', 'new', 'first-B']);

        // Another user removes it again: back to one row, same place.
        final deleted = await c.deleteRows(['new']);
        expect(deleted.errors, isEmpty);
        expect(c.rows.map((r) => r['rowId']), ['first-A', 'first-B']);
      },
      (request) => request.url.path.endsWith('/duplicate')
          ? _json({
              'success': true,
              'assignmentId': 'new',
              'rows': [_row('A'), _row('A', assignment: 'new')],
            }, 201)
          : _json({
              'success': true,
              'deleted': 1,
              'errors': <Object>[],
              'rows': [_row('A')],
            }),
    ),
  );

  test('server rows never undo a cell that is still being saved', () async {
    final gate = Completer<void>();
    await run(
      (c) async {
        await c.loadRows();
        final save = c.saveCells([
          (rowId: 'first-A', field: 'artistName', value: 'Ann'),
        ]);
        c.applyRemoteRow(_row('A', mandays: 3));
        expect(c.rowById('first-A')!['artistName'], 'Ann');
        expect(c.rowById('first-A')!['mandays'], 3);
        gate.complete();
        await save;
        expect(c.rowById('first-A')!['artistName'], 'Ann');
      },
      (_) async {
        await gate.future;
        return _json({
          'success': true,
          'rows': [_row('A', artist: 'Ann', mandays: 3)],
        });
      },
    );
  });
}
