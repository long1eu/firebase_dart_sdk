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
    http = FakeHttp((_) => Response('', 204));
    db = testDatabase(http);
  });

  group('references', () {
    test('key, parent, root, child and toString', () {
      final ref = db.ref('users/ada/name');
      expect(ref.key, 'name');
      expect(ref.parent!.key, 'ada');
      expect(ref.root.key, isNull);
      expect(ref.root.parent, isNull);
      expect(db.ref().child('a//b/').toString(), '$testDatabaseUrl/a/b');
      expect(db.ref('a b').toString(), '$testDatabaseUrl/a%20b');
      expect(db.ref('x').toJson(), '$testDatabaseUrl/x');
    });

    test('equality by database, path and query', () {
      expect(db.ref('a/b'), db.ref('a').child('b'));
      expect(db.ref('a').orderByKey(), db.ref('a').orderByKey());
      expect(db.ref('a').orderByKey(), isNot(db.ref('a').orderByValue()));
      expect(db.ref('a').orderByKey().ref, db.ref('a'));
    });

    test('invalid path characters are rejected', () {
      for (final bad in ['a.b', 'a#', r'a$', 'a[0]', 'a]']) {
        expect(() => db.ref(bad), throwsArgumentError, reason: bad);
      }
    });

    test('refFromURL takes the path of a URL on this database', () {
      expect(
        db.refFromURL('$testDatabaseUrl/a/b').toString(),
        '$testDatabaseUrl/a/b',
      );
      expect(
        () => db.refFromURL('https://other.firebaseio.com/a'),
        throwsDatabaseException(DatabaseErrorCode.invalidArgument),
      );
    });
  });

  group('writes', () {
    test('set is PUT with print=silent', () async {
      await db.ref('a/b').set({'x': 1, 'y': true});
      expect(http.last.method, 'PUT');
      expect(http.last.url.path, '/a/b.json');
      expect(http.last.url.queryParameters, {'print': 'silent'});
      expect(jsonDecode(http.last.body), {'x': 1, 'y': true});
    });

    test('update is PATCH with paths as keys', () async {
      await db.ref('a').update({'b/c': 1, 'd': null});
      expect(http.last.method, 'PATCH');
      expect(jsonDecode(http.last.body), {'b/c': 1, 'd': null});
    });

    test('update with an empty map sends nothing', () async {
      await db.ref('a').update({});
      expect(http.requests, isEmpty);
    });

    test('update with overlapping paths is rejected', () {
      expect(() => db.ref().update({'a': 1, 'a/b': 2}), throwsArgumentError);
      expect(
        () => db.ref().update({'a-b': 1, 'a': 1, 'a/c': 2}),
        throwsArgumentError,
      );
    });

    test('remove is DELETE', () async {
      await db.ref('a').remove();
      expect(http.last.method, 'DELETE');
      expect(http.last.url.path, '/a.json');
    });

    test('setWithPriority wraps leaves and tags objects', () async {
      await db.ref('a').setWithPriority(5, 'p');
      expect(jsonDecode(http.last.body), {'.value': 5, '.priority': 'p'});
      await db.ref('a').setWithPriority({'x': 1}, 2);
      expect(jsonDecode(http.last.body), {'x': 1, '.priority': 2});
    });

    test('setPriority writes .priority', () async {
      await db.ref('a/b').setPriority(3);
      expect(http.last.url.path, '/a/b/.priority.json');
      expect(http.last.body, '3');
    });

    test('ServerValue placeholders are sent as they are', () async {
      await db.ref('a').set({
        't': ServerValue.timestamp,
        'n': ServerValue.increment(2),
      });
      expect(jsonDecode(http.last.body), {
        't': {'.sv': 'timestamp'},
        'n': {
          '.sv': {'increment': 2},
        },
      });
    });

    test('invalid values are rejected before any request', () {
      final bad = <Object?>[
        double.nan,
        double.infinity,
        {'a.b': 1},
        {'a/b': 1},
        {'': 1},
        {
          '.sv': {'increment': 'x'},
        },
        {'.value': 1, 'x': 2},
        DateTime(2026),
        {'.priority': true},
      ];
      for (final value in bad) {
        expect(
          () => db.ref('a').set(value),
          throwsArgumentError,
          reason: '$value',
        );
      }
      expect(() => db.ref('a').setPriority(true), throwsArgumentError);
      expect(http.requests, isEmpty);
    });

    test('push makes ordered, unique 20-character keys', () async {
      final keys = [for (var i = 0; i < 500; i++) db.ref('list').push().key!];
      expect(keys.toSet(), hasLength(500));
      expect(keys.every((k) => k.length == 20), isTrue);
      expect([...keys]..sort(), keys);
      expect(http.requests, isEmpty);
    });

    test('push with a value writes it and completes with the ref', () async {
      final pushed = db.ref('list').push({'n': 1});
      final ref = await pushed.future;
      expect(ref, db.ref('list/${pushed.key}'));
      expect(http.last.method, 'PUT');
      expect(http.last.url.path, '/list/${pushed.key}.json');
    });

    test('a failed write maps the status', () async {
      http.respond = (_) => json({'error': 'Permission denied'}, status: 401);
      await expectLater(
        db.ref('a').set(1),
        throwsDatabaseException(
          DatabaseErrorCode.permissionDenied,
          'Permission denied',
        ),
      );
    });
  });

  group('auth_variable_override', () {
    Future<Map<String, String>> paramsWith(Object? override) async {
      final http = FakeHttp((_) => Response('null', 200));
      final db = override == #unset
          ? testDatabase(http)
          : testDatabase(http, authOverride: override);
      await db.ref('a').get();
      await db.ref('a').set(1);
      await db.ref('a').update({'b': 1});
      await db.ref('a').remove();
      final all = http.requests.map((r) => r.url.queryParameters).toList();
      expect(all.map((p) => p['auth_variable_override']).toSet(), hasLength(1));
      return all.first;
    }

    test('unset sends nothing (admin)', () async {
      expect(
        (await paramsWith(#unset)).containsKey('auth_variable_override'),
        isFalse,
      );
    });

    test('null sends null (unauthenticated)', () async {
      expect((await paramsWith(null))['auth_variable_override'], 'null');
    });

    test('a map sends compact JSON', () async {
      expect(
        (await paramsWith({
          'uid': 'u1',
          'admin': false,
        }))['auth_variable_override'],
        '{"uid":"u1","admin":false}',
      );
    });
  });

  group('query parameters', () {
    Future<Map<String, String>> paramsOf(Query query) async {
      http.respond = (_) => Response('null', 200);
      await query.get();
      return http.last.url.queryParameters;
    }

    test('a plain location reads with format=export only', () async {
      expect(await paramsOf(db.ref('a')), {'format': 'export'});
    });

    test('orderByChild with range and limit', () async {
      expect(
        await paramsOf(
          db.ref('a').orderByChild('b/c').startAt(1).endAt(9).limitToFirst(3),
        ),
        {
          'orderBy': '"b/c"',
          'startAt': '1',
          'endAt': '9',
          'limitToFirst': '3',
          'format': 'export',
        },
      );
    });

    test('key tie-breakers, startAfter and endBefore', () async {
      expect(
        await paramsOf(
          db
              .ref('a')
              .orderByValue()
              .startAfter('x', key: 'k1')
              .endBefore(null, key: 'k2')
              .limitToLast(2),
        ),
        {
          'orderBy': r'"$value"',
          'startAfter': '"x","k1"',
          'endBefore': 'null,"k2"',
          'limitToLast': '2',
          'format': 'export',
        },
      );
    });

    test('equalTo is startAt and endAt', () async {
      expect(await paramsOf(db.ref('a').orderByKey().equalTo('k')), {
        'orderBy': r'"$key"',
        'startAt': '"k"',
        'endAt': '"k"',
        'format': 'export',
      });
    });

    test('a limit without orderBy orders by priority', () async {
      expect(await paramsOf(db.ref('a').limitToFirst(1)), {
        'orderBy': r'"$priority"',
        'limitToFirst': '1',
        'format': 'export',
      });
    });

    test('the encoded URL uses %20, not +, for spaces', () async {
      await paramsOf(db.ref('a').orderByChild('b').equalTo('x y'));
      expect(http.last.url.query, contains('startAt=%22x%20y%22'));
    });

    test('invalid combinations throw', () {
      final ref = db.ref('a');
      expect(() => ref.orderByKey().orderByValue(), throwsStateError);
      expect(() => ref.startAt(1).startAfter(2), throwsStateError);
      expect(() => ref.endAt(1).equalTo(2), throwsStateError);
      expect(() => ref.limitToFirst(1).limitToLast(1), throwsStateError);
      expect(() => ref.limitToFirst(0), throwsArgumentError);
      expect(() => ref.orderByKey().startAt(1), throwsArgumentError);
      expect(
        () => ref.orderByKey().startAt('a', key: 'b'),
        throwsArgumentError,
      );
      expect(() => ref.startAt('a').orderByKey().toString(), returnsNormally);
      expect(() => ref.orderByPriority().startAt(true), throwsArgumentError);
      expect(() => ref.orderByChild(r'$key'), throwsArgumentError);
      expect(() => ref.startAt({'a': 1}), throwsArgumentError);
    });
  });
}
