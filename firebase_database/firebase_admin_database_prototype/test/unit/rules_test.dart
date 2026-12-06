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

import 'package:firebase_admin_database_prototype/database.dart';
import 'package:http/http.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  const source = '{\n  // comment\n  "rules": {".read": true}\n}';

  test('getRules returns the source text as served', () async {
    final http = FakeHttp((_) => Response(source, 200));
    expect(await testDatabase(http).getRules(), source);
    expect(http.last.method, 'GET');
    expect(
      http.last.url.toString(),
      'https://my-db.firebaseio.com/.settings/rules.json',
    );
  });

  test('getRulesJSON asks for format=strict', () async {
    final http = FakeHttp(
      (_) => json({
        'rules': {'.read': true},
      }),
    );
    expect(await testDatabase(http).getRulesJSON(), {
      'rules': {'.read': true},
    });
    expect(http.last.url.queryParameters, {'format': 'strict'});
  });

  test('setRules sends the source unchanged', () async {
    final http = FakeHttp((_) => json({'status': 'ok'}));
    await testDatabase(http).setRules(source);
    expect(http.last.method, 'PUT');
    expect(http.last.body, source);
  });

  test('setRulesJSON sends JSON', () async {
    final http = FakeHttp((_) => json({'status': 'ok'}));
    await testDatabase(http).setRulesJSON({
      'rules': {'.write': false},
    });
    expect(http.last.body, '{"rules":{".write":false}}');
  });

  test('an empty source is invalid-argument with Node message', () {
    final http = FakeHttp();
    expect(
      () => testDatabase(http).setRules('  '),
      throwsDatabaseException(
        DatabaseErrorCode.invalidArgument,
        'Source must be a non-empty string',
      ),
    );
    expect(http.requests, isEmpty);
  });

  test('failures are internal-error with Node message', () async {
    final http = FakeHttp(
      (_) => json({'error': 'Permission denied'}, status: 401),
    );
    await expectLater(
      testDatabase(http).getRules(),
      throwsDatabaseException(
        DatabaseErrorCode.internalError,
        'Error while accessing security rules: Permission denied',
      ),
    );
    await expectLater(
      testDatabase(http).setRules(source),
      throwsDatabaseException(DatabaseErrorCode.internalError),
    );
  });

  test('rules requests carry no auth_variable_override', () async {
    final http = FakeHttp((_) => Response('{}', 200));
    await testDatabase(http, authOverride: {'uid': 'u1'}).getRules();
    expect(http.last.url.queryParameters, isEmpty);
  });

  test('a network failure is unavailable', () async {
    final http = FakeHttp((_) => throw ClientException('connection refused'));
    await expectLater(
      testDatabase(http).getRules(),
      throwsDatabaseException(
        DatabaseErrorCode.unavailable,
        'connection refused',
      ),
    );
  });
}
