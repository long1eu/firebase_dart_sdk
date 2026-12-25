// `terminate()` then `clearPersistence()` on an instance whose IndexedDB cache failed to open: afterwards the
// database is gone, or the caller got an error. A database that another tab uses is not deleted under it, and a
// deletion that another connection blocks is reported instead of awaited forever. No emulator is needed.
//
//   dart test -p chrome test/browser/web_indexeddb_clear_after_failed_start_test.dart

@TestOn('browser')
library;

import 'dart:js_interop';

import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:cloud_firestore_dart/indexeddb_cache.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/indexeddb/indexeddb_persistence_platform.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/indexeddb/indexeddb_schema.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/indexeddb/web/idb.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/indexeddb/web/indexeddb_persistence_web.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local_cache_settings.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import 'indexeddb_test_persistence.dart';

/// Points at a port nothing listens on: nothing reaches a backend.
Settings offline(LocalCacheSettings cache) =>
    Settings(cacheSettings: cache).withEmulator('127.0.0.1', 1);

TypeMatcher<FirestoreException> firestoreError(FirestoreErrorCode code) =>
    isA<FirestoreException>().having(
      (FirestoreException e) => e.errorCode,
      'code',
      code,
    );

/// Whether the browser has a database called [name].
Future<bool> databaseExists(String name) async {
  final List<web.IDBDatabaseInfo> all =
      (await web.window.indexedDB.databases().toDart).toDart;
  return all.any((web.IDBDatabaseInfo info) => info.name == name);
}

/// Creates the database [name] at [version] with one row, as a JS SDK of that version would have left it.
Future<void> createDatabase(String name, int version) async {
  final web.IDBOpenDBRequest open = web.window.indexedDB.open(name, version);
  open.onupgradeneeded = ((web.Event _) {
    (open.result! as web.IDBDatabase)
        .createObjectStore(DbStores.owner)
        .put(
          idbToJs(<String, Object?>{'ownerId': 'js-client'}),
          DbStores.ownerKey.toJS,
        );
  }).toJS;
  ((await idbRequest(open))! as web.IDBDatabase).close();
}

void main() {
  final List<FirebaseApp> apps = <FirebaseApp>[];
  final List<String> databases = <String>[];

  tearDown(() async {
    for (final FirebaseApp app in apps) {
      await app.delete();
    }
    apps.clear();
    for (final String name in databases) {
      await deleteIndexedDbDatabase(name);
    }
    databases.clear();
  });

  /// A new app name and the name of the database of its cache.
  (String, String) newCache() {
    final String key = newIndexedDbPersistenceKey('clear-failed-start');
    final String name = 'firestore/$key/projectId/main';
    databases.add(name);
    return (key, name);
  }

  FirebaseFirestore instance(String appName, {LocalCacheSettings? cache}) {
    final FirebaseApp app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'key',
        appId: 'appId',
        projectId: 'projectId',
      ),
      name: appName,
    );
    apps.add(app);
    return FirebaseFirestore.instanceFor(
      app: app,
      settings: offline(cache ?? indexedDbCacheSettings()),
    );
  }

  /// The error of the first operation of [firestore], or null.
  Future<Object?> startError(FirebaseFirestore firestore) async {
    try {
      await firestore.getPendingWriteCount();
      return null;
    } catch (e) {
      return e;
    }
  }

  test('control: a cache that opened is deleted', () async {
    final (String key, String name) = newCache();
    final FirebaseFirestore firestore = instance(key);
    expect(await startError(firestore), isNull);
    await firestore.terminate();
    expect(await databaseExists(name), isTrue);
    await firestore.clearPersistence();
    expect(await databaseExists(name), isFalse);
  });

  for (final int version in <int>[17, 19]) {
    test(
      'a database of schema version $version, which the error says to clear, is deleted by its name',
      () async {
        final (String key, String name) = newCache();
        await createDatabase(name, version);

        final FirebaseFirestore firestore = instance(key);
        expect('${await startError(firestore)}', contains('clearPersistence'));
        await firestore.terminate();
        await firestore.clearPersistence();
        expect(await databaseExists(name), isFalse);
      },
    );
  }

  test(
    'a database that another tab holds the lease of is left alone, and clearing fails',
    () async {
      final (String key, String name) = newCache();
      await (await newIndexedDbTestPersistence(persistenceKey: key)).shutdown();
      await putLease(name, 'the-other-tab');

      final FirebaseFirestore firestore = instance(key);
      expect(
        await startError(firestore),
        firestoreError(FirestoreErrorCode.failedPrecondition),
      );
      await firestore.terminate();
      await expectLater(
        firestore.clearPersistence(),
        throwsA(firestoreError(FirestoreErrorCode.failedPrecondition)),
      );
      expect(await databaseExists(name), isTrue);
      expect(await countIndexedDbRows(name, DbStores.owner), 1);
    },
  );

  test(
    'a deletion that another connection blocks fails instead of waiting for it',
    () async {
      final Duration timeout = WebIndexedDbPersistence.blockedDeletionTimeout;
      WebIndexedDbPersistence.blockedDeletionTimeout = const Duration(
        milliseconds: 200,
      );
      addTearDown(() {
        WebIndexedDbPersistence.blockedDeletionTimeout = timeout;
      });
      final (String key, String name) = newCache();
      final WebIndexedDbPersistence persistence =
          await newIndexedDbTestPersistence(persistenceKey: key);
      await persistence.shutdown();
      // A connection that does not close when it is asked to.
      final web.IDBDatabase other =
          (await idbRequest(web.window.indexedDB.open(name)))!
              as web.IDBDatabase;
      addTearDown(() => other.close());

      await expectLater(
        persistence.clearPersistence().timeout(const Duration(seconds: 10)),
        throwsA(firestoreError(FirestoreErrorCode.failedPrecondition)),
      );
      // Not deleted yet: the connection still reads it.
      expect(other.objectStoreNames.length, greaterThan(0));
    },
  );

  test(
    'an instance that failed before it came to its cache: clearing fails, the cache was not deleted',
    () async {
      final (String key, String name) = newCache();
      await (await newIndexedDbTestPersistence(persistenceKey: key)).shutdown();

      // A cache shared by the tabs where there is no LocalStorage: the initialization fails before the persistence
      // is created.
      final FirebaseFirestore firestore = instance(
        key,
        cache: IndexedDbCacheSettingsInternal.create(
          createIndexedDbPersistence,
          sizeBytes: Settings.defaultCacheSizeBytes,
          indexAutoCreation: false,
          indexBackfill: null,
          mergeUnsentWrites: false,
          multiTab: true,
          createSharedClientStateStorage: () => null,
        ),
      );
      expect(
        await startError(firestore),
        firestoreError(FirestoreErrorCode.unimplemented),
      );
      await firestore.terminate();
      await expectLater(
        firestore.clearPersistence(),
        throwsA(firestoreError(FirestoreErrorCode.unknown)),
      );
      expect(await databaseExists(name), isTrue);
    },
  );
}
