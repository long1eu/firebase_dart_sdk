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

import 'dart:async';
import 'dart:convert';

import 'package:firebase_admin_database_prototype/database.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// Records the events of several types on one query, in arrival order.
class Recorder {
  Recorder(Query query, List<EventType> types) {
    for (final type in types) {
      _subscriptions.add(query.on(type).listen(_add, onError: errors.add));
    }
  }

  final events = <String>[];
  final errors = <Object>[];
  final _subscriptions = <StreamSubscription<DatabaseEvent>>[];
  final _changed = StreamController<void>.broadcast();

  void _add(DatabaseEvent e) {
    final key = e.snapshot.key;
    events.add(switch (e.type) {
      EventType.value => 'value ${jsonEncode(e.snapshot.val())}',
      EventType.childRemoved => 'child_removed $key',
      _ => '${e.type.wireName} $key after:${e.previousChildKey}',
    });
    _changed.add(null);
  }

  /// Waits until [count] events arrived, then returns and clears them.
  Future<List<String>> take(int count) async {
    while (events.length < count) {
      await _changed.stream.first.timeout(const Duration(seconds: 10));
    }
    final taken = events.sublist(0, count);
    events.removeRange(0, count);
    return taken;
  }

  Future<void> cancel() => Future.wait(_subscriptions.map((s) => s.cancel()));
}

void main() {
  late Database db;
  setUp(() => db = createDatabaseForTest());

  test('initial data, then live changes as they happen', () async {
    await db.ref('room').set({'a': 1});
    final recorder = Recorder(db.ref('room'), EventType.values);
    expect(await recorder.take(2), [
      'child_added a after:null',
      'value {"a":1}',
    ]);

    // Each write arrives on the open HTTP response: the body is delivered
    // incrementally by package:http's streamed response.
    await db.ref('room/b').set(2);
    expect(await recorder.take(2), [
      'child_added b after:a',
      'value {"a":1,"b":2}',
    ]);
    await db.ref('room').update({'a': 5, 'c': 3});
    expect(await recorder.take(3), [
      'child_added c after:b',
      'child_changed a after:null',
      'value {"a":5,"b":2,"c":3}',
    ]);
    await db.ref('room/b').remove();
    expect(await recorder.take(2), ['child_removed b', 'value {"a":5,"c":3}']);
    await recorder.cancel();
    expect(recorder.errors, isEmpty);
  });

  test(
    'a limited query keeps its window as children enter and leave',
    () async {
      await db.setRulesJSON({
        'rules': {
          '.read': true,
          '.write': true,
          'scores': {'.indexOn': 'n'},
        },
      });
      await db.ref('scores').set({
        'a': {'n': 3},
        'b': {'n': 1},
        'c': {'n': 2},
        'd': {'n': 5},
      });
      final query = db.ref('scores').orderByChild('n').limitToFirst(2);
      final recorder = Recorder(query, [
        EventType.childAdded,
        EventType.childRemoved,
        EventType.value,
      ]);
      expect(await recorder.take(3), [
        'child_added b after:null',
        'child_added c after:b',
        'value {"b":{"n":1},"c":{"n":2}}',
      ]);

      // b leaves the window (the server sends a's entry, not b's exit).
      await db.ref('scores/b/n').set(9);
      expect(await recorder.take(3), [
        'child_removed b',
        'child_added a after:c',
        'value {"a":{"n":3},"c":{"n":2}}',
      ]);
      // e enters first; a leaves.
      await db.ref('scores/e').set({'n': 0});
      expect(await recorder.take(3), [
        'child_removed a',
        'child_added e after:null',
        'value {"c":{"n":2},"e":{"n":0}}',
      ]);
      expect((await query.get()).val(), {
        'c': {'n': 2},
        'e': {'n': 0},
      });
      await recorder.cancel();
    },
  );

  test('a priority change moves a child', () async {
    await db.ref('list').set({'a': 1, 'b': 2});
    await db.ref('list/a').setPriority(1);
    final recorder = Recorder(db.ref('list'), [
      EventType.childMoved,
      EventType.value,
    ]);
    expect(await recorder.take(1), ['value {"a":1,"b":2}']);
    await db.ref('list/b').setPriority(0);
    expect(await recorder.take(2), [
      'child_moved b after:null',
      'value {"a":1,"b":2}',
    ]);
    await recorder.cancel();
  });

  test(
    'rules revoking read mid-stream end it with permission-denied',
    () async {
      // Admin access ignores rules, so the listener acts as a user.
      final namespace = 'proto-revoke-${DateTime.now().microsecondsSinceEpoch}';
      final admin = adminDatabase(namespace);
      await admin.ref('secret').set('x');
      final user = createDatabaseForTest(
        namespace: namespace,
        authOverride: {'uid': 'u1'},
      );
      final recorder = Recorder(user.ref('secret'), [EventType.value]);
      expect(await recorder.take(1), ['value "x"']);
      await admin.setRulesJSON({
        'rules': {'.read': false, '.write': false},
      });
      for (var i = 0; i < 100 && recorder.errors.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(
        recorder.errors.single,
        isA<FirebaseDatabaseException>()
            .having((e) => e.code, 'code', 'database/permission-denied')
            .having((e) => e.message, 'message', 'Permission denied'),
      );
    },
  );

  test('a listener without read access fails at once', () async {
    final namespace = 'proto-listen-${DateTime.now().microsecondsSinceEpoch}';
    await adminDatabase(namespace).setRulesJSON({
      'rules': {
        'users': {
          r'$uid': {'.read': r'auth != null && auth.uid == $uid'},
        },
      },
    });
    await adminDatabase(namespace).ref('users/u1').set({'name': 'one'});

    final anonymous = createDatabaseForTest(
      namespace: namespace,
      authOverride: null,
    );
    await expectLater(
      anonymous.ref('users/u1').onValue,
      emitsError(
        isA<FirebaseDatabaseException>().having(
          (e) => e.code,
          'code',
          'database/permission-denied',
        ),
      ),
    );

    final user = createDatabaseForTest(
      namespace: namespace,
      authOverride: {'uid': 'u1'},
    );
    final event = await user.ref('users/u1').onValue.first;
    expect(event.snapshot.val(), {'name': 'one'});
  });

  test('once(childAdded) and a late listener share the stream', () async {
    await db.ref('q').set({'z': 26, 'y': 25});
    final first = await db.ref('q').orderByValue().once(EventType.childAdded);
    expect(first.key, 'y');
  });
}
