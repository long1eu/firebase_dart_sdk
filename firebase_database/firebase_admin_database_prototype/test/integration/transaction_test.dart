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

  test('increments a missing counter', () async {
    final result = await db
        .ref('counter')
        .transaction((c) => TransactionUpdate.set(((c as int?) ?? 0) + 1));
    expect(result.committed, isTrue);
    expect(result.snapshot.val(), 1);
    expect((await db.ref('counter').get()).val(), 1);
  });

  test('concurrent transactions all land', () async {
    await db.ref('counter').set(0);
    var calls = 0;
    final results = await Future.wait([
      for (var i = 0; i < 10; i++)
        db.ref('counter').transaction((c) {
          calls++;
          return TransactionUpdate.set((c! as int) + 1);
        }),
    ]);
    expect(results.every((r) => r.committed), isTrue);
    expect((await db.ref('counter').get()).val(), 10);
    // Some of them conflicted and ran their handler again.
    expect(calls, greaterThan(10));
  });

  test('abort leaves the data alone', () async {
    await db.ref('v').set({'x': 1});
    final result = await db
        .ref('v')
        .transaction((_) => const TransactionUpdate.abort());
    expect(result.committed, isFalse);
    expect(result.snapshot.val(), {'x': 1});
  });

  test('keeps the priority and resolves server values', () async {
    await db.ref('p').setWithPriority(5, 'prio');
    final result = await db
        .ref('p')
        .transaction((_) => TransactionUpdate.set(ServerValue.increment(1)));
    expect(result.snapshot.val(), 6);
    expect(result.snapshot.getPriority(), 'prio');
    expect((await db.ref('p').get()).getPriority(), 'prio');
  });

  test('null deletes', () async {
    await db.ref('gone').set(1);
    final result = await db
        .ref('gone')
        .transaction((_) => const TransactionUpdate.set(null));
    expect(result.committed, isTrue);
    expect((await db.ref('gone').get()).exists(), isFalse);
  });
}
