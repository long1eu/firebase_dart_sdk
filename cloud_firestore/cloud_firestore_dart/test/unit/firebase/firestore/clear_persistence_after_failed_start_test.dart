// `terminate()` then `clearPersistence()` on an instance whose cache failed to open: afterwards the cache of this app
// and database is gone, or the caller got an error. It never completes normally with the cache left in place, and it
// never deletes what may belong to someone else (data the cache did not write, the cache of another database, a file
// another client has open, the target of a symbolic link that is no database).
@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:cloud_firestore_dart/cache_store.dart';
import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/keyvalue/kv_codec.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/local_serializer.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/lru_garbage_collector.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/sqlite/sqlite_persistence.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/database_id.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/remote_serializer.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import '../../../../example/cache_store/memory_log/memory_log_store.dart';
import '../../../util/sqlite3_library.dart';
import 'local/mock/database_mock.dart';

int _names = 0;

FirebaseApp newApp() => FirebaseApp.withOptions(
  const FirebaseOptions(apiKey: 'key', appId: 'appId', projectId: 'projectId'),
  name: 'clear-after-failed-start-${_names++}',
);

/// Points at a port nothing listens on: writes stay pending, nothing reaches a backend.
final Settings offline = Settings().withEmulator('127.0.0.1', 1);

TypeMatcher<FirestoreException> firestoreError(FirestoreErrorCode code) =>
    isA<FirestoreException>().having(
      (FirestoreException e) => e.errorCode,
      'code',
      code,
    );

/// The error of the first operation of [firestore], or null.
Future<Object?> startError(FirebaseFirestore firestore) async {
  try {
    await firestore.getPendingWriteCount();
    return null;
  } catch (e) {
    return e;
  }
}

/// An [OpenDatabase] on the file at [path], whatever name Firestore asks for. With [afterConfigure] the open fails
/// with that error once `onConfigure` was called (the database is closed first).
OpenDatabase openAt(String path, {Object? Function()? afterConfigure}) {
  return (
    String name, {
    int? version,
    OnConfigure? onConfigure,
    OnCreate? onCreate,
    OnVersionChange? onUpgrade,
    OnVersionChange? onDowngrade,
    OnOpen? onOpen,
  }) async {
    final DatabaseMock db = await DatabaseMock.create(
      path,
      version: version,
      onConfigure: onConfigure,
      onCreate: onCreate,
      onUpgrade: onUpgrade,
      onDowngrade: onDowngrade,
      onOpen: onOpen,
    );
    db.renamePath = false;
    final Object? error = afterConfigure?.call();
    if (error != null) {
      db.close();
      // ignore: only_throw_errors
      throw error;
    }
    return db;
  };
}

/// Overwrites the header of the SQLite file at [path], so that SQLite refuses it (`SQLITE_NOTADB`); the rest of the
/// file, with the documents, stays on disk.
void damage(String path) {
  final RandomAccessFile file = File(path).openSync(mode: FileMode.append)
    ..setPositionSync(0);
  file.writeFromSync(List<int>.filled(16, 0x41));
  file.closeSync();
  for (final String suffix in <String>['-wal', '-shm']) {
    final File side = File('$path$suffix');
    if (side.existsSync()) {
      side.deleteSync();
    }
  }
}

void main() {
  late Directory directory;
  setUp(() {
    directory = Directory.systemTemp.createTempSync('clear_failed_start_');
  });
  tearDown(() => directory.deleteSync(recursive: true));

  /// Creates the cache file at [path] with one pending write in it, through an instance that is terminated.
  Future<void> writeCache(FirebaseApp app, String path) async {
    final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
      app: app,
      settings: offline,
      openDatabase: openAt(path),
    );
    // ignore: unawaited_futures
    firestore.doc('notes/a').set(<String, Object?>{'of': 'the earlier user'});
    expect(await firestore.getPendingWriteCount(), 1);
    await firestore.terminate();
    expect(File(path).existsSync(), isTrue);
  }

  group('a SQLite cache', () {
    test('control: a cache that opened is deleted', () async {
      final FirebaseApp app = newApp();
      addTearDown(app.delete);
      final String path = '${directory.path}/cache.db';
      await writeCache(app, path);

      final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
        app: app,
        settings: offline,
        openDatabase: openAt(path),
      );
      expect(await startError(firestore), isNull);
      await firestore.terminate();
      await firestore.clearPersistence();
      expect(directory.listSync(), isEmpty);
    });

    test(
      'a damaged file that failed to open is deleted with its side files',
      () async {
        final FirebaseApp app = newApp();
        addTearDown(app.delete);
        final String path = '${directory.path}/cache.db';
        await writeCache(app, path);
        damage(path);
        File('$path-journal').writeAsStringSync('left over');

        final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
          app: app,
          settings: offline,
          openDatabase: openAt(path),
        );
        expect(await startError(firestore), isNotNull);
        await firestore.terminate();
        await firestore.clearPersistence();
        expect(directory.listSync(), isEmpty);
      },
    );

    test(
      'an instance that was terminated before its first use still deletes a damaged file',
      () async {
        final FirebaseApp app = newApp();
        addTearDown(app.delete);
        final String path = '${directory.path}/cache.db';
        await writeCache(app, path);
        damage(path);

        final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
          app: app,
          settings: offline,
          openDatabase: openAt(path),
        );
        await firestore.terminate();
        await firestore.clearPersistence();
        expect(directory.listSync(), isEmpty);
      },
    );

    test(
      'an instance that was terminated before its first use fails to clear when the opener hands out no database',
      () async {
        final FirebaseApp app = newApp();
        addTearDown(app.delete);
        final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
          app: app,
          settings: offline,
          openDatabase:
              (
                String name, {
                int? version,
                OnConfigure? onConfigure,
                OnCreate? onCreate,
                OnVersionChange? onUpgrade,
                OnVersionChange? onDowngrade,
                OnOpen? onOpen,
              }) async => throw StateError('no database'),
        );
        await firestore.terminate();
        await expectLater(
          firestore.clearPersistence(),
          throwsA(firestoreError(FirestoreErrorCode.unknown)),
        );
      },
    );

    for (final (String what, Object error) in <(String, Object)>[
      ('is busy', 'SqliteException(5): database is locked'),
      (
        'can not be read',
        const FileSystemException('Permission denied', 'cache.db'),
      ),
      ('fails otherwise', StateError('the opener failed')),
    ]) {
      test(
        'a file that $what when it is opened is left alone, and clearing fails with that error',
        () async {
          final FirebaseApp app = newApp();
          addTearDown(app.delete);
          final String path = '${directory.path}/cache.db';
          await writeCache(app, path);
          final List<int> before = File(path).readAsBytesSync();

          final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
            app: app,
            settings: offline,
            openDatabase: openAt(path, afterConfigure: () => error),
          );
          expect(await startError(firestore), isNotNull);
          await firestore.terminate();
          await expectLater(firestore.clearPersistence(), throwsA(error));
          expect(File(path).readAsBytesSync(), before);
        },
      );
    }

    test(
      'an opener that fails before it hands out a database: clearing fails, since the file is not known',
      () async {
        final DatabaseId databaseId = DatabaseId.forProject('projectId');
        final SQLitePersistence persistence = await SQLitePersistence.create(
          'key',
          databaseId,
          LocalSerializer(RemoteSerializer(databaseId)),
          (
            String name, {
            int? version,
            OnConfigure? onConfigure,
            OnCreate? onCreate,
            OnVersionChange? onUpgrade,
            OnVersionChange? onDowngrade,
            OnOpen? onOpen,
          }) async => throw StateError('no database'),
          const LruGarbageCollectorParams(),
        );
        await expectLater(persistence.start(), throwsStateError);
        await expectLater(
          persistence.clearPersistence(),
          throwsA(firestoreError(FirestoreErrorCode.unknown)),
        );
      },
    );

    Future<SQLitePersistence> persistenceAt(
      String path, {
      Object? Function()? afterConfigure,
    }) {
      final DatabaseId databaseId = DatabaseId.forProject('projectId');
      return SQLitePersistence.create(
        'key',
        databaseId,
        LocalSerializer(RemoteSerializer(databaseId)),
        openAt(path, afterConfigure: afterConfigure),
        const LruGarbageCollectorParams(),
      );
    }

    test(
      'a damaged file that another client of this isolate has open is left alone',
      () async {
        final String path = '${directory.path}/cache.db';
        final SQLitePersistence running = await persistenceAt(path);
        await running.start();
        addTearDown(running.shutdown);

        // SQLite refuses the file to a client that opens it now (the error of the binding, simulated: a connection
        // that is open keeps the file readable for the others).
        const String refused = 'SqliteException(26): file is not a database';
        final SQLitePersistence late = await persistenceAt(
          path,
          afterConfigure: () => refused,
        );
        await expectLater(late.start(), throwsA(refused));
        await expectLater(late.clearPersistence(), throwsA(refused));
        expect(File(path).existsSync(), isTrue);
        // The running client still works on it.
        expect(await running.getPageCount(), greaterThan(0));
      },
    );

    // The same file under another spelling of its path: the client that runs on it must still be seen.
    for (final (String what, String Function(String dir) spell, String? skip)
        in <(String, String Function(String), String?)>[
          ('a path with ./ in it', (String dir) => '$dir/./cache.db', null),
          (
            'a directory reached through a symbolic link',
            (String dir) {
              Link('$dir/link').createSync(dir);
              return '$dir/link/cache.db';
            },
            Platform.isWindows ? 'needs symbolic links' : null,
          ),
          (
            'another letter case on a file system that ignores it',
            (String dir) => '$dir/CACHE.DB',
            Platform.isMacOS ? null : 'macOS only',
          ),
        ]) {
      test(
        'a damaged file that another client of this isolate has open under $what is left alone',
        () async {
          final String path = '${directory.path}/cache.db';
          final SQLitePersistence running = await persistenceAt(path);
          await running.start();
          addTearDown(() async {
            if (running.started) {
              await running.shutdown();
            }
          });
          final String other = spell(directory.path);
          if (!File(other).existsSync()) {
            markTestSkipped('this file system does not ignore letter case');
            return;
          }

          const String refused = 'SqliteException(26): file is not a database';
          final SQLitePersistence late = await persistenceAt(
            other,
            afterConfigure: () => refused,
          );
          await expectLater(late.start(), throwsA(refused));
          await expectLater(late.clearPersistence(), throwsA(refused));
          expect(File(path).existsSync(), isTrue);
          expect(await running.getPageCount(), greaterThan(0));

          // Control: the running client was released under the key it registered, so once it is gone the file is
          // nobody's and is deleted.
          await running.shutdown();
          damage(path);
          await late.clearPersistence();
          expect(File(path).existsSync(), isFalse);
        },
        skip: skip,
      );
    }

    test(
      'two clients that opened one file under two spellings: clearing tells the other one',
      () async {
        final String path = '${directory.path}/cache.db';
        final SQLitePersistence running = await persistenceAt(path);
        await running.start();
        addTearDown(running.shutdown);
        bool told = false;
        running.databaseClearedListener = () => told = true;

        final SQLitePersistence second = await persistenceAt(
          '${directory.path}/./cache.db',
        );
        await second.start();
        await second.shutdown();
        await second.clearPersistence();
        expect(told, isTrue);
        expect(File(path).existsSync(), isTrue);
      },
    );

    test(
      'control: a file whose directory was moved away is not deleted, and clearing fails',
      () async {
        final Directory inner = Directory('${directory.path}/inner')
          ..createSync();
        final String path = '${inner.path}/cache.db';
        const String refused = 'SqliteException(26): file is not a database';
        final SQLitePersistence late = await persistenceAt(
          path,
          afterConfigure: () {
            inner.renameSync('${directory.path}/moved');
            return refused;
          },
        );
        await expectLater(late.start(), throwsA(refused));
        await expectLater(late.clearPersistence(), throwsA(anything));
        expect(File('${directory.path}/moved/cache.db').existsSync(), isTrue);
      },
    );

    test(
      'a client that failed to start does not count as a client that has the file open',
      () async {
        final String path = '${directory.path}/cache.db';
        final SQLitePersistence first = await persistenceAt(path);
        await first.start();
        await first.shutdown();
        // A file that opens, and fails when the caches are read.
        nativeSqlite3.open(path)
          ..execute('DROP TABLE target_globals')
          // ignore: deprecated_member_use
          ..dispose();

        final SQLitePersistence failed = await persistenceAt(path);
        await expectLater(failed.start(), throwsA(anything));

        damage(path);
        final SQLitePersistence late = await persistenceAt(path);
        await expectLater(late.start(), throwsA(anything));
        await late.clearPersistence();
        expect(directory.listSync(), isEmpty);
      },
    );

    test(
      'a symbolic link to a file that is no database is not followed: clearing fails and both stay',
      () async {
        final FirebaseApp app = newApp();
        addTearDown(app.delete);
        final File other = File('${directory.path}/somebody_elses.txt')
          ..writeAsStringSync('not a database, and not ours' * 100);
        final String path = '${directory.path}/cache.db';
        Link(path).createSync(other.path);

        final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
          app: app,
          settings: offline,
          openDatabase: openAt(path),
        );
        expect(await startError(firestore), isNotNull);
        await firestore.terminate();
        await expectLater(
          firestore.clearPersistence(),
          throwsA(firestoreError(FirestoreErrorCode.unknown)),
        );
        expect(other.readAsStringSync(), 'not a database, and not ours' * 100);
        expect(Link(path).existsSync(), isTrue);
      },
      testOn: '!windows',
    );

    test(
      'a symbolic link to the cache: the cache it points to is deleted, not only the link',
      () async {
        final FirebaseApp app = newApp();
        addTearDown(app.delete);
        final String target = '${directory.path}/real.db';
        final String path = '${directory.path}/cache.db';
        await writeCache(app, target);
        Link(path).createSync(target);

        final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
          app: app,
          settings: offline,
          openDatabase: openAt(path),
        );
        expect(await firestore.getPendingWriteCount(), 1);
        await firestore.terminate();
        await firestore.clearPersistence();
        expect(directory.listSync(), isEmpty);
      },
      testOn: '!windows',
    );
  });

  group('a key-value cache', () {
    final Uint8List end = Uint8List.fromList(<int>[0xff, 0xff, 0xff, 0xff]);

    Future<List<CacheStoreEntry>> everything(CacheStore store) async {
      await store.open();
      try {
        return await store.scan(Uint8List(0), end);
      } finally {
        await store.close();
      }
    }

    Future<void> put(CacheStore store, Uint8List key, Uint8List value) async {
      await store.open();
      await store.write(<CacheStoreEntry>[
        CacheStoreEntry(key, value),
      ], <Uint8List>[]);
      await store.close();
    }

    FirebaseFirestore instance(FirebaseApp app, CacheStore store) =>
        FirebaseFirestore.instanceFor(
          app: app,
          settings: offline.copyWith(
            cacheSettings: keyValueCacheSettings(store: store),
          ),
        );

    /// Fills [store] with a cache that holds one pending write.
    Future<void> writeCache(FirebaseApp app, CacheStore store) async {
      final FirebaseFirestore firestore = instance(app, store);
      // ignore: unawaited_futures
      firestore.doc('notes/a').set(<String, Object?>{'of': 'the earlier user'});
      expect(await firestore.getPendingWriteCount(), 1);
      await firestore.terminate();
    }

    test('control: a cache that opened is emptied', () async {
      final FirebaseApp app = newApp();
      addTearDown(app.delete);
      final MemoryLogStore store = MemoryLogStore();
      await writeCache(app, store);

      final FirebaseFirestore firestore = instance(app, store);
      expect(await startError(firestore), isNull);
      await firestore.terminate();
      expect(await everything(store), isNotEmpty);
      await firestore.clearPersistence();
      expect(await everything(store), isEmpty);
    });

    test(
      'a cache of a newer schema version, which the error says to clear, is emptied',
      () async {
        final FirebaseApp app = newApp();
        addTearDown(app.delete);
        final MemoryLogStore store = MemoryLogStore();
        await writeCache(app, store);
        await put(
          store,
          (KvKeyWriter()
                ..string('meta')
                ..string('version'))
              .bytes,
          KvKeyWriter().integer(99).bytes,
        );

        final FirebaseFirestore firestore = instance(app, store);
        expect('${await startError(firestore)}', contains('clearPersistence'));
        await firestore.terminate();
        await firestore.clearPersistence();
        expect(await everything(store), isEmpty);
      },
    );

    test(
      'a store with data the cache did not write is left alone, and clearing fails',
      () async {
        final FirebaseApp app = newApp();
        addTearDown(app.delete);
        final MemoryLogStore store = MemoryLogStore();
        await put(
          store,
          Uint8List.fromList(<int>[1, 2, 3]),
          Uint8List.fromList(<int>[4, 5, 6]),
        );

        final FirebaseFirestore firestore = instance(app, store);
        expect(await startError(firestore), isNotNull);
        await firestore.terminate();
        await expectLater(
          firestore.clearPersistence(),
          throwsA(firestoreError(FirestoreErrorCode.failedPrecondition)),
        );
        final List<CacheStoreEntry> left = await everything(store);
        expect(left.single.key, <int>[1, 2, 3]);
        expect(left.single.value, <int>[4, 5, 6]);
      },
    );

    test(
      'a store with the cache of another database is left alone, and clearing fails',
      () async {
        final FirebaseApp app = newApp();
        addTearDown(app.delete);
        final MemoryLogStore store = MemoryLogStore();
        await writeCache(app, store);
        final int entries = (await everything(store)).length;

        final FirebaseFirestore other = FirebaseFirestore.instanceFor(
          app: app,
          databaseId: 'other',
          settings: offline.copyWith(
            cacheSettings: keyValueCacheSettings(store: store),
          ),
        );
        expect(await startError(other), isNotNull);
        await other.terminate();
        await expectLater(
          other.clearPersistence(),
          throwsA(firestoreError(FirestoreErrorCode.failedPrecondition)),
        );
        expect(await everything(store), hasLength(entries));
      },
    );

    test(
      'a store that a running instance uses is left alone, and clearing fails',
      () async {
        final FirebaseApp app = newApp();
        addTearDown(app.delete);
        final FirebaseApp second = newApp();
        addTearDown(second.delete);
        final MemoryLogStore store = MemoryLogStore();

        final FirebaseFirestore running = instance(app, store);
        // ignore: unawaited_futures
        running.doc('notes/a').set(<String, Object?>{'of': 'the other one'});
        expect(await running.getPendingWriteCount(), 1);

        final FirebaseFirestore late = instance(second, store);
        expect(await startError(late), isNotNull);
        await late.terminate();
        await expectLater(
          late.clearPersistence(),
          throwsA(firestoreError(FirestoreErrorCode.failedPrecondition)),
        );
        expect(await running.getPendingWriteCount(), 1);
        await running.terminate();
        expect(await everything(store), isNotEmpty);
      },
    );
  });

  group('an instance without a persistent cache', () {
    test('control: with a memory cache there is nothing to clear', () async {
      final FirebaseApp app = newApp();
      addTearDown(app.delete);
      final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
        app: app,
        settings: offline.copyWith(cacheSettings: MemoryCacheSettings()),
      );
      expect(await startError(firestore), isNull);
      await firestore.terminate();
      await firestore.clearPersistence();
    });
  });
}
