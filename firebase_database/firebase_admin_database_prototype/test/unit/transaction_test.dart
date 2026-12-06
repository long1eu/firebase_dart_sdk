// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import 'dart:convert';

import 'package:firebase_admin_database_prototype/database.dart';
import 'package:http/http.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  late FakeHttp http;
  late Database db;
  setUp(() {
    http = FakeHttp();
    db = testDatabase(http);
  });

  /// Serves [responses] in order.
  void serve(List<Response> responses) {
    var i = 0;
    http.respond = (_) => responses[i++];
  }

  Response withEtag(Object? body, String etag, {int status = 200}) =>
      json(body, status: status, headers: {'etag': etag});

  test('commits on the first try', () async {
    serve([withEtag(1, 'e1'), json(2)]);
    final seen = <Object?>[];
    final result = await db.ref('n').transaction((current) {
      seen.add(current);
      return TransactionUpdate.set((current! as int) + 1);
    });
    expect(seen, [1]);
    expect(result.committed, isTrue);
    expect(result.snapshot.val(), 2);
    expect(result.snapshot.key, 'n');
    expect(result.toJson(), {'committed': true, 'snapshot': 2});

    final [get, put] = http.requests;
    expect(get.method, 'GET');
    expect(get.headers['X-Firebase-ETag'], 'true');
    expect(get.url.queryParameters, {'format': 'export'});
    expect(put.method, 'PUT');
    expect(put.headers['if-match'], 'e1');
    expect(put.body, '2');
    expect(put.url.queryParameters.containsKey('print'), isFalse);
  });

  test('a 412 reruns the handler with its data, without another GET', () async {
    serve([withEtag(1, 'e1'), withEtag(5, 'e2', status: 412), json(6)]);
    final seen = <Object?>[];
    final result = await db.ref('n').transaction((current) {
      seen.add(current);
      return TransactionUpdate.set((current! as int) + 1);
    });
    expect(seen, [1, 5]);
    expect(result.snapshot.val(), 6);
    expect(http.requests.map((r) => r.method), ['GET', 'PUT', 'PUT']);
    expect(http.requests.last.headers['if-match'], 'e2');
  });

  test('abort resolves with committed false and the current data', () async {
    serve([
      withEtag({'a': 1}, 'e1'),
    ]);
    final result = await db
        .ref('x')
        .transaction((_) => const TransactionUpdate.abort());
    expect(result.committed, isFalse);
    expect(result.snapshot.val(), {'a': 1});
    expect(http.requests, hasLength(1));
  });

  test('a handler exception propagates and nothing is written', () async {
    serve([withEtag(1, 'e1')]);
    await expectLater(
      db.ref('x').transaction((_) => throw const FormatException('boom')),
      throwsFormatException,
    );
    expect(http.requests, hasLength(1));
  });

  test('25 conflicts in a row fail with max-retries', () async {
    var n = 0;
    http.respond = (r) => r.method == 'GET'
        ? withEtag(0, 'e0')
        : withEtag(++n, 'e$n', status: 412);
    await expectLater(
      db.ref('n').transaction((c) => TransactionUpdate.set((c! as int) + 100)),
      throwsDatabaseException(DatabaseErrorCode.maxRetries),
    );
    expect(http.requests.where((r) => r.method == 'GET'), hasLength(1));
    expect(http.requests.where((r) => r.method == 'PUT'), hasLength(25));
  });

  test('null deletes, still conditionally', () async {
    serve([withEtag('x', 'e1'), json(null)]);
    final result = await db
        .ref('x')
        .transaction((_) => const TransactionUpdate.set(null));
    expect(result.committed, isTrue);
    expect(result.snapshot.exists(), isFalse);
    expect(http.last.body, 'null');
    expect(http.last.headers['if-match'], 'e1');
  });

  test('the existing priority is kept', () async {
    serve([
      withEtag({'.value': 1, '.priority': 7}, 'e1'),
      json({'.value': 2, '.priority': 7}),
    ]);
    final result = await db
        .ref('x')
        .transaction((c) => TransactionUpdate.set((c! as int) + 1));
    expect(jsonDecode(http.last.body), {'.value': 2, '.priority': 7});
    expect(result.snapshot.getPriority(), 7);
    expect(result.snapshot.val(), 2);
  });

  test('a server value keeps the priority wrapper valid', () async {
    serve([
      withEtag({'.value': 1, '.priority': 7}, 'e1'),
      json({'.value': 3, '.priority': 7}),
    ]);
    await db
        .ref('x')
        .transaction((_) => TransactionUpdate.set(ServerValue.increment(2)));
    expect(jsonDecode(http.last.body), {
      '.value': {
        '.sv': {'increment': 2},
      },
      '.priority': 7,
    });
  });

  test('an invalid new value is an ArgumentError, nothing written', () async {
    serve([withEtag(1, 'e1')]);
    await expectLater(
      db.ref('x').transaction((_) => const TransactionUpdate.set(double.nan)),
      throwsArgumentError,
    );
    expect(http.requests, hasLength(1));
  });

  test('other failures map the status', () async {
    serve([
      withEtag(1, 'e1'),
      json({'error': 'Permission denied'}, status: 401),
    ]);
    await expectLater(
      db.ref('x').transaction((_) => const TransactionUpdate.set(2)),
      throwsDatabaseException(DatabaseErrorCode.permissionDenied),
    );
  });
}
