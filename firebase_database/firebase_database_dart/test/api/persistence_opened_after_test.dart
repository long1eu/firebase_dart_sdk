// DatabasePersistence.openedAfter: the store opens only after the previous close, or after the
// timeout, and a failed previous close does not stop it.

import 'dart:async';

import 'package:firebase_database_dart/src/core/persistence/database_persistence.dart';
import 'package:firebase_database_dart/src/core/persistence/persistence_storage_engine.dart';
import 'package:firebase_database_dart/src/core/persistence/persistence_storage_engine_opener.dart';
import 'package:firebase_database_dart/src/core/util/logger.dart';
import 'package:firebase_database_dart/src/testing/in_memory_persistence_storage_engine.dart';
import 'package:test/test.dart';

import 'support/fake_time.dart';

final PersistenceKey _key = PersistenceKey(
  appName: 'app',
  databaseUrl: Uri.parse('https://ns.firebaseio.com'),
);

/// A persistence whose opener records each key it is called with in [calls].
DatabasePersistence _recording(List<PersistenceKey> calls) =>
    databasePersistence(
      opener: (PersistenceKey key, {DatabaseLogger? logger}) async {
        calls.add(key);
        return InMemoryPersistenceStorageEngine();
      },
      cacheSizeBytes: 2 * 1024 * 1024,
      cacheServerData: false,
    );

void main() {
  test('the opener runs only after the previous close completes', () {
    fakeTime((FakeTime time) {
      final List<PersistenceKey> calls = <PersistenceKey>[];
      final Completer<void> previous = Completer<void>();
      final DatabasePersistence after = _recording(
        calls,
      ).openedAfter(previous.future);
      PersistenceStorageEngine? engine;
      unawaited(
        after.opener(_key).then((PersistenceStorageEngine e) => engine = e),
      );
      time.elapse(const Duration(seconds: 4));
      expect(calls, isEmpty);
      expect(engine, isNull);

      previous.complete();
      time.elapse(Duration.zero);
      expect(calls, <PersistenceKey>[_key]);
      expect(engine, isNotNull);
    });
  });

  test(
    'a previous close that never completes delays the open by the timeout only',
    () {
      fakeTime((FakeTime time) {
        final List<PersistenceKey> calls = <PersistenceKey>[];
        final DatabasePersistence after = _recording(
          calls,
        ).openedAfter(Completer<void>().future);
        unawaited(after.opener(_key));
        time.elapse(const Duration(milliseconds: 4999));
        expect(calls, isEmpty);
        time.elapse(const Duration(milliseconds: 1));
        expect(calls, <PersistenceKey>[_key]);
      });
    },
  );

  test('a shorter timeout is honoured', () {
    fakeTime((FakeTime time) {
      final List<PersistenceKey> calls = <PersistenceKey>[];
      final DatabasePersistence after = _recording(calls).openedAfter(
        Completer<void>().future,
        timeout: const Duration(milliseconds: 100),
      );
      unawaited(after.opener(_key));
      time.elapse(const Duration(milliseconds: 100));
      expect(calls, <PersistenceKey>[_key]);
    });
  });

  test('a previous close that fails does not stop the open', () {
    fakeTime((FakeTime time) {
      final List<PersistenceKey> calls = <PersistenceKey>[];
      final DatabasePersistence after = _recording(
        calls,
      ).openedAfter(Future<void>.error(StateError('close failed')));
      unawaited(after.opener(_key));
      time.elapse(Duration.zero);
      expect(calls, <PersistenceKey>[_key]);
    });
  });

  test('the cache size and what is cached are kept', () {
    final DatabasePersistence after = _recording(
      <PersistenceKey>[],
    ).openedAfter(Future<void>.value());
    expect(after.cacheSizeBytes, 2 * 1024 * 1024);
    expect(after.cacheServerData, isFalse);
  });
}
