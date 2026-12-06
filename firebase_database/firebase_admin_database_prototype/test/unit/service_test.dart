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
  group('URL resolution', () {
    late FakeHttp http;
    setUp(() => http = FakeHttp((_) => Response('{}', 200)));

    DatabaseService service({String? url, String? emulatorHost, Client? emu}) {
      final s = DatabaseService(
        client: http.client,
        databaseURL: url,
        emulatorHost: emulatorHost,
        emulatorHttpClient: emu,
      );
      addTearDown(s.delete);
      return s;
    }

    test('no URL anywhere is invalid-argument with Node message', () {
      expect(
        () => service().database(),
        throwsDatabaseException(
          DatabaseErrorCode.invalidArgument,
          "Can't determine Firebase Database URL.",
        ),
      );
    });

    test('a URL with a child path is rejected', () {
      expect(
        () => service(url: 'https://my-db.firebaseio.com/users').database(),
        throwsDatabaseException(
          DatabaseErrorCode.invalidArgument,
          'must point to root',
        ),
      );
    });

    test('a non-http URL is rejected', () {
      expect(
        () => service(url: 'ftp://my-db.firebaseio.com').database(),
        throwsDatabaseException(DatabaseErrorCode.invalidArgument),
      );
    });

    test('an http URL without ns is rejected', () {
      expect(
        () => service(url: 'http://localhost:9000').database(),
        throwsDatabaseException(DatabaseErrorCode.invalidArgument, '"ns"'),
      );
    });

    test('the url argument wins over databaseURL', () async {
      final s = service(url: 'https://a.firebaseio.com');
      await s.database(url: 'https://b.firebaseio.com').getRules();
      expect(http.last.url.host, 'b.firebaseio.com');
    });

    test('a regional URL keeps its host', () async {
      final s = service(
        url: 'https://my-db.europe-west1.firebasedatabase.app/',
      );
      await s.database().getRules();
      expect(
        http.last.url.toString(),
        'https://my-db.europe-west1.firebasedatabase.app/.settings/rules.json',
      );
    });

    test('one Database per normalised URL', () {
      final s = service(url: 'https://my-db.firebaseio.com');
      expect(
        s.database(),
        same(s.database(url: 'https://my-db.firebaseio.com/')),
      );
      expect(
        s.database(),
        isNot(same(s.database(url: 'https://other.firebaseio.com'))),
      );
    });

    test('an emulator host sends Bearer owner and ns, never the real '
        'client', () async {
      final emu = FakeHttp((_) => Response('{}', 200));
      final s = service(
        url: 'https://my-db.firebaseio.com',
        emulatorHost: '127.0.0.1:9100',
        emu: emu.client,
      );
      await s.database().getRules();
      expect(http.requests, isEmpty);
      expect(
        emu.last.url.toString(),
        'http://127.0.0.1:9100/.settings/rules.json?ns=my-db',
      );
      expect(emu.last.headers['Authorization'], 'Bearer owner');
    });

    test('an emulator URL with ns is an emulator target', () async {
      final emu = FakeHttp((_) => Response('{}', 200));
      final s = service(url: 'http://localhost:9000?ns=foo', emu: emu.client);
      await s.database().getRules();
      expect(http.requests, isEmpty);
      expect(
        emu.last.url.toString(),
        'http://localhost:9000/.settings/rules.json?ns=foo',
      );
      expect(emu.last.headers['Authorization'], 'Bearer owner');
    });

    test('an emulator host with a scheme is rejected', () {
      expect(
        () => service(
          url: testDatabaseUrl,
          emulatorHost: 'http://127.0.0.1:9000',
        ).database(),
        throwsDatabaseException(
          DatabaseErrorCode.invalidArgument,
          'must follow format "host:port"',
        ),
      );
    });

    test('databaseAuthVariableOverride must be a map or null', () {
      expect(
        () => DatabaseService(
          client: http.client,
          databaseAuthVariableOverride: 'uid',
        ),
        throwsDatabaseException(DatabaseErrorCode.invalidArgument),
      );
    });
  });

  group('redirects', () {
    test('a 307 is followed through the same client', () async {
      final http = FakeHttp((r) {
        if (r.url.host == 'my-db.firebaseio.com') {
          return Response(
            '',
            307,
            headers: {
              'location': 'https://s-usc1.firebaseio.com/.settings/rules.json',
            },
          );
        }
        return Response('{"rules": {}}', 200);
      });
      final rules = await testDatabase(http).getRules();
      expect(rules, '{"rules": {}}');
      expect(http.requests.map((r) => r.url.host), [
        'my-db.firebaseio.com',
        's-usc1.firebaseio.com',
      ]);
    });

    test('a redirect off Realtime Database hosts is refused', () async {
      final http = FakeHttp(
        (_) =>
            Response('', 307, headers: {'location': 'https://evil.example/x'}),
      );
      await expectLater(
        testDatabase(http).getRules(),
        throwsDatabaseException(DatabaseErrorCode.unavailable, 'Refusing'),
      );
      expect(http.requests, hasLength(1));
    });

    test('more than five redirects fail', () async {
      final http = FakeHttp(
        (r) => Response(
          '',
          307,
          headers: {'location': 'https://my-db.firebaseio.com/loop.json'},
        ),
      );
      await expectLater(
        testDatabase(http).getRules(),
        throwsDatabaseException(DatabaseErrorCode.unavailable, 'redirects'),
      );
      expect(http.requests, hasLength(6));
    });
  });

  group('error mapping of data requests', () {
    final cases = <(int, String, DatabaseErrorCode)>[
      (400, 'Index not defined', DatabaseErrorCode.invalidArgument),
      (400, 'Data to write exceeds the maximum size', DatabaseErrorCode.tooBig),
      (401, 'Permission denied', DatabaseErrorCode.permissionDenied),
      (401, 'Unauthorized request.', DatabaseErrorCode.unauthenticated),
      (403, 'Permission denied', DatabaseErrorCode.permissionDenied),
      (404, 'Firebase error.', DatabaseErrorCode.notFound),
      (413, 'too large', DatabaseErrorCode.tooBig),
      (503, 'down', DatabaseErrorCode.unavailable),
      (418, 'teapot', DatabaseErrorCode.unknownError),
    ];
    for (final (status, message, code) in cases) {
      test('$status "$message" is ${code.code}', () {
        final error = FirebaseDatabaseException.fromResponse(
          status,
          '{"error": "$message"}',
        );
        expect(error, isDatabaseException(code, message));
      });
    }

    test('a body that is not JSON is the message', () {
      final error = FirebaseDatabaseException.fromResponse(502, 'Bad Gateway');
      expect(
        error,
        isDatabaseException(DatabaseErrorCode.unavailable, 'Bad Gateway'),
      );
      expect(error.toJson(), {
        'code': 'database/unavailable',
        'message': 'Bad Gateway',
      });
    });
  });
}
