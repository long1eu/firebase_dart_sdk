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
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  late FakeHttp http;
  late Database db;
  setUp(() {
    http = FakeHttp();
    db = testDatabase(http);
  });

  Future<DataSnapshot> snapshotOf(Object? exported, [Query? query]) {
    http.respond = (_) => json(exported);
    return (query ?? db.ref('q')).get();
  }

  List<String?> keysOf(DataSnapshot s) => [for (final c in s.children) c.key];

  group('val()', () {
    test('strips priorities and unwraps .value', () async {
      final s = await snapshotOf({
        'a': {'.value': 1, '.priority': 2},
        'b': {'c': true, '.priority': 'p'},
        '.priority': 9,
      });
      expect(s.val(), {
        'a': 1,
        'b': {'c': true},
      });
      expect(s.getPriority(), 9);
      expect(s.child('a').getPriority(), 2);
      expect(s.exportVal(), {
        'a': {'.value': 1, '.priority': 2},
        'b': {'c': true, '.priority': 'p'},
        '.priority': 9,
      });
      expect(s.toJson(), s.exportVal());
    });

    test('array-like objects become lists, sparse ones stay maps', () async {
      expect((await snapshotOf({'0': 'a', '1': 'b', '3': 'd'})).val(), [
        'a',
        'b',
        null,
        'd',
      ]);
      expect((await snapshotOf({'0': 'a', '5': 'f'})).val(), {
        '0': 'a',
        '5': 'f',
      });
      expect(
        (await snapshotOf({'01': 'a', '1': 'b'})).val(),
        isA<Map<String, Object?>>(),
      );
    });

    test('JSON arrays in the response are read as children', () async {
      final s = await snapshotOf([1, null, 3]);
      expect(s.val(), [1, null, 3]);
      expect(keysOf(s), ['0', '2']);
      expect(s.child('2').val(), 3);
      expect(s.exportVal(), {'0': 1, '2': 3});
    });

    test('null is no data', () async {
      final s = await snapshotOf(null);
      expect(s.exists(), isFalse);
      expect(s.val(), isNull);
      expect(s.hasChildren(), isFalse);
      expect(s.numChildren(), 0);
      expect(s.key, 'q');
    });
  });

  group('child access', () {
    test('child, hasChild, numChildren and forEach', () async {
      final s = await snapshotOf({
        'a': {'b': 1},
        'c': 2,
      });
      expect(s.child('a/b').val(), 1);
      expect(s.child('a/b').key, 'b');
      expect(s.child('a/b').ref.toString(), '$testDatabaseUrl/q/a/b');
      expect(s.hasChild('a/b'), isTrue);
      expect(s.hasChild('x'), isFalse);
      expect(s.child('c').hasChildren(), isFalse);
      expect(s.numChildren(), 2);
      final seen = <String?>[];
      expect(
        s.forEach((child) {
          seen.add(child.key);
          return true;
        }),
        isTrue,
      );
      expect(seen, ['a']);
      expect(s.forEach((_) => null), isFalse);
    });
  });

  group('ordering', () {
    test('keys: integers numerically first, then strings', () async {
      final s = await snapshotOf({
        'b': 1,
        '10': 1,
        '9': 1,
        'a': 1,
        '-1': 1,
        '01': 1,
        '1': 1,
        'A': 1,
      }, db.ref('q').orderByKey());
      expect(keysOf(s), ['-1', '1', '01', '9', '10', 'A', 'a', 'b']);
    });

    test(
      'by value: null < false < true < numbers < strings < objects',
      () async {
        final s = await snapshotOf({
          'obj': {'x': 1},
          's2': 'b',
          's1': 'a',
          'n2': 10,
          'n1': -1.5,
          't': true,
          'f': false,
        }, db.ref('q').orderByValue());
        expect(keysOf(s), ['f', 't', 'n1', 'n2', 's1', 's2', 'obj']);
      },
    );

    test('by child: missing first, ties by key', () async {
      final s = await snapshotOf({
        'd': {'age': 30},
        'c': {'age': 20},
        'b': {'name': 'x'},
        'a': {'age': 20},
        'e': {
          'age': {'nested': true},
        },
      }, db.ref('q').orderByChild('age'));
      expect(keysOf(s), ['b', 'a', 'c', 'd', 'e']);
    });

    test('by nested child path', () async {
      final s = await snapshotOf({
        'x': {
          'm': {'n': 2},
        },
        'y': {
          'm': {'n': 1},
        },
      }, db.ref('q').orderByChild('m/n'));
      expect(keysOf(s), ['y', 'x']);
    });

    test('by priority (and the default order): none < numbers < strings', () {
      final data = {
        'a': {'.value': 1, '.priority': 'z'},
        'b': {'.value': 1, '.priority': 5},
        'c': 1,
        'd': {'x': 1, '.priority': 1},
        'e': {'.value': 1, '.priority': 'a'},
      };
      const expected = ['c', 'd', 'b', 'e', 'a'];
      return Future.wait([
        snapshotOf(data).then((s) => expect(keysOf(s), expected)),
        snapshotOf(
          data,
          db.ref('q').orderByPriority(),
        ).then((s) => expect(keysOf(s), expected)),
      ]);
    });

    test('val() of a query keeps all children, child snapshots use '
        'priority order', () async {
      final s = await snapshotOf({
        'b': {
          'z': {'.value': 1, '.priority': 1},
          'y': 2,
        },
        'a': 1,
      }, db.ref('q').orderByValue());
      expect(keysOf(s), ['a', 'b']);
      expect(keysOf(s.child('b')), ['y', 'z']);
    });
  });
}
