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

@Tags(['firebase-emulator'])
library;

import 'package:firebase_admin_database_prototype/database.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  late Database db;
  setUp(() => db = createDatabaseForTest());

  List<String?> keysOf(DataSnapshot s) => [for (final c in s.children) c.key];

  test('set, get, update, remove', () async {
    final ref = db.ref('users/ada');
    await ref.set({
      'name': 'Ada',
      'born': 1815,
      'tags': ['math', 'code'],
    });
    expect((await ref.get()).val(), {
      'born': 1815,
      'name': 'Ada',
      'tags': ['math', 'code'],
    });

    await db.ref('users').update({'ada/born': 1816, 'grace/name': 'Grace'});
    final users = await db.ref('users').get();
    expect(users.child('ada/born').val(), 1816);
    expect(users.child('ada/name').val(), 'Ada');
    expect(users.child('grace').val(), {'name': 'Grace'});

    await ref.remove();
    expect((await ref.get()).exists(), isFalse);
    expect(await db.ref('users').once(), isA<DataSnapshot>());
  });

  test('push keys sort in creation order', () async {
    final list = db.ref('list');
    final keys = <String>[];
    for (var i = 0; i < 5; i++) {
      final pushed = list.push({'i': i});
      keys.add(pushed.key!);
      await pushed.future;
    }
    final snapshot = await list.get();
    expect(keysOf(snapshot), keys);
    expect(
      [for (final c in snapshot.children) c.child('i').val()],
      [0, 1, 2, 3, 4],
    );
  });

  test('priorities round trip and order children', () async {
    final ref = db.ref('p');
    await ref.child('a').setWithPriority('first', 2);
    await ref.child('b').setWithPriority({'x': 1}, 1);
    await ref.child('c').set('none');
    await ref.child('c').setPriority('s');
    final snapshot = await ref.get();
    expect(keysOf(snapshot), ['b', 'a', 'c']);
    expect(snapshot.child('a').getPriority(), 2);
    expect(snapshot.child('c').getPriority(), 's');
    expect(snapshot.val(), {
      'a': 'first',
      'b': {'x': 1},
      'c': 'none',
    });
    expect(snapshot.exportVal(), {
      'a': {'.value': 'first', '.priority': 2},
      'b': {'x': 1, '.priority': 1},
      'c': {'.value': 'none', '.priority': 's'},
    });
  });

  test('update sets priorities through .priority paths', () async {
    final ref = db.ref('u');
    await ref.set({
      'a': 'first',
      'b': {'x': 1},
      'c': 'third',
    });
    await ref.update({'a/.priority': 2, 'b/.priority': 1, 'c': 'changed'});
    await ref.child('b').update({'.priority': 3, 'y': 2});
    final snapshot = await ref.get();
    expect(keysOf(snapshot), ['c', 'a', 'b']);
    expect(snapshot.exportVal(), {
      'a': {'.value': 'first', '.priority': 2},
      'b': {'x': 1, 'y': 2, '.priority': 3},
      'c': 'changed',
    });
  });

  test('ServerValue.timestamp and increment', () async {
    final ref = db.ref('sv');
    final before = DateTime.now().millisecondsSinceEpoch;
    await ref.set({'at': ServerValue.timestamp, 'n': 5});
    await ref.update({'n': ServerValue.increment(3)});
    await ref.child('m').set(ServerValue.increment(2));
    final value = (await ref.get()).val()! as Map<String, Object?>;
    expect(
      value['at'],
      isA<int>().having((t) => t, 'ms', greaterThanOrEqualTo(before - 60000)),
    );
    expect(value['n'], 8);
    expect(value['m'], 2);
  });

  group('queries ordered on the client', () {
    setUp(() async {
      await db.setRulesJSON({
        'rules': {
          '.read': true,
          '.write': true,
          'scores': {
            '.indexOn': ['score'],
          },
          'values': {'.indexOn': '.value'},
        },
      });
      // Written in an order unrelated to the score.
      await db.ref('scores').set({
        'd': {'score': 40},
        'a': {'score': 10},
        'e': {'score': 50},
        'c': {'score': 30},
        'b': {'score': 20},
        'f': {'name': 'no score'},
      });
    });

    test('orderByChild with limitToLast', () async {
      final s = await db
          .ref('scores')
          .orderByChild('score')
          .limitToLast(3)
          .get();
      expect(keysOf(s), ['c', 'd', 'e']);
    });

    test('orderByChild with startAt / endBefore', () async {
      final s = await db
          .ref('scores')
          .orderByChild('score')
          .startAt(20)
          .endBefore(50)
          .get();
      expect(keysOf(s), ['b', 'c', 'd']);
    });

    test('startAfter with a key tie-breaker', () async {
      await db.ref('scores/c2').set({'score': 30});
      final s = await db
          .ref('scores')
          .orderByChild('score')
          .startAfter(30, key: 'c')
          .limitToFirst(2)
          .get();
      expect(keysOf(s), ['c2', 'd']);
    });

    test('orderByKey and equalTo', () async {
      final s = await db
          .ref('scores')
          .orderByKey()
          .startAt('b')
          .endAt('d')
          .get();
      expect(keysOf(s), ['b', 'c', 'd']);
      final one = await db
          .ref('scores')
          .orderByChild('score')
          .equalTo(30)
          .get();
      expect(one.val(), {
        'c': {'score': 30},
      });
    });

    test('orderByValue', () async {
      await db.ref('values').set({'x': 3, 'y': 'a', 'z': 1, 'w': true});
      final s = await db.ref('values').orderByValue().get();
      expect(keysOf(s), ['w', 'z', 'x', 'y']);
    });

    test('a query without an index is invalid-argument', () async {
      await expectLater(
        db.ref('scores').orderByChild('name').get(),
        throwsA(
          isA<FirebaseDatabaseException>()
              .having((e) => e.code, 'code', 'database/invalid-argument')
              .having(
                (e) => e.message,
                'message',
                contains('Index not defined'),
              ),
        ),
      );
    });
  });

  group('databaseAuthVariableOverride and rule denials', () {
    late String namespace;
    setUp(() async {
      namespace = 'proto-auth-${DateTime.now().microsecondsSinceEpoch}';
      final admin = adminDatabase(namespace);
      await admin.setRulesJSON({
        'rules': {
          'private': {
            r'$uid': {
              '.read': r'auth != null && auth.uid == $uid',
              '.write': r'auth != null && auth.uid == $uid',
            },
          },
        },
      });
      await admin.ref('private/u1').set({'secret': 1});
    });

    test('a map acts as that user', () async {
      final db = createDatabaseForTest(
        namespace: namespace,
        authOverride: {'uid': 'u1'},
      );
      expect((await db.ref('private/u1').get()).val(), {'secret': 1});
      await db.ref('private/u1/secret').set(2);
      await expectLater(
        db.ref('private/u2').get(),
        throwsA(
          isA<FirebaseDatabaseException>().having(
            (e) => e.code,
            'code',
            'database/permission-denied',
          ),
        ),
      );
    });

    test('null acts as an unauthenticated client', () async {
      final db = createDatabaseForTest(
        namespace: namespace,
        authOverride: null,
      );
      await expectLater(
        db.ref('private/u1').get(),
        throwsA(
          isA<FirebaseDatabaseException>()
              .having((e) => e.code, 'code', 'database/permission-denied')
              .having((e) => e.message, 'message', 'Permission denied'),
        ),
      );
      await expectLater(
        db.ref('private/u1').set(3),
        throwsA(
          isA<FirebaseDatabaseException>().having(
            (e) => e.code,
            'code',
            'database/permission-denied',
          ),
        ),
      );
    });

    test('unset is admin', () async {
      final db = createDatabaseForTest(namespace: namespace);
      expect((await db.ref('private/u1').get()).val(), {'secret': 1});
    });
  });
}
