// The store itself: entries, the size bound, what a file is called and holds, and files that
// are not a cache of this version.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/src/cache/query_cache.dart';
import 'package:firebase_data_connect_dart_sqlite/firebase_data_connect_dart_sqlite.dart';
import 'package:firebase_data_connect_dart_sqlite/src/sqlite_cache_store.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:test/test.dart';

import '../../firebase_data_connect_dart/test/cache/support/cache_harness.dart';
import 'support/sqlite_harness.dart';

const int _mib = 1024 * 1024;

CacheEntry _entry(String text, {int at = 0, String writeId = 'w'}) =>
    CacheEntry(dataJson: text, fetchedAtMs: at, writeId: writeId);

/// A key of 64 hexadecimal digits for [number].
String _hex(int number) => number.toRadixString(16).padLeft(64, '0');

Matcher _refused(String reason) => throwsA(
  isA<CacheStoreException>().having(
    (CacheStoreException e) => e.reason,
    'reason',
    contains(reason),
  ),
);

void main() {
  late SqliteHarness harness;
  final String scope = keyOf('1');
  final String userA = keyOf('a');
  final String userB = keyOf('b');
  final String nameOfA = 'fdc-${'1' * 32}-${'a' * 32}.sqlite';

  setUp(() => harness = SqliteHarness());
  tearDown(() => harness.dispose());

  CachePartition open({
    String? user = 'a',
    int maxSizeBytes = _mib,
    CacheStore? store,
  }) {
    final CachePartition partition = (store ?? harness.store()).open(
      scopeKey: scope,
      userKey: user == null ? null : keyOf(user),
      maxSizeBytes: maxSizeBytes,
    );
    addTearDown(partition.close);
    return partition;
  }

  group('entries', () {
    test('an entry is read back as it was written, and replaced by the next '
        'one of its key', () {
      final CachePartition partition = open();
      expect(partition.read(keyOf('0')), isNull);
      expect(
        partition
            .write(keyOf('0'), _entry('{"a":"é中"}', at: 7, writeId: 'one'))
            .removed,
        isEmpty,
      );
      final CacheEntry read = partition.read(keyOf('0'))!;
      expect(read.dataJson, '{"a":"é中"}');
      expect(read.fetchedAtMs, 7);
      expect(read.writeId, 'one');
      partition.write(keyOf('0'), _entry('{}', at: 9, writeId: 'two'));
      expect(partition.read(keyOf('0'))!.writeId, 'two');
      expect(harness.dump().values.single, <String>['{}']);
    });

    test('delete removes one entry and clear all of them', () {
      final CachePartition partition = open();
      partition
        ..write(keyOf('0'), _entry('{"n":0}'))
        ..write(keyOf('1'), _entry('{"n":1}'))
        ..write(keyOf('2'), _entry('{"n":2}'))
        ..delete(keyOf('1'))
        ..delete(keyOf('9'));
      expect(partition.read(keyOf('1')), isNull);
      expect(partition.read(keyOf('0')), isNotNull);
      partition.clear();
      expect(partition.read(keyOf('0')), isNull);
      expect(partition.read(keyOf('2')), isNull);
    });

    test('close keeps the file and the next open reads it; destroy deletes '
        'the file and its side files', () {
      final CacheStore store = harness.store();
      final CachePartition first = store.open(
        scopeKey: scope,
        userKey: userA,
        maxSizeBytes: _mib,
      );
      first.write(keyOf('0'), _entry('{"kept":true}'));
      // The log exists while the file is open.
      expect(harness.names(), containsAll(<String>[nameOfA, '$nameOfA-wal']));
      first.close();
      expect(harness.names(), contains(nameOfA));

      final CachePartition second = store.open(
        scopeKey: scope,
        userKey: userA,
        maxSizeBytes: _mib,
      );
      expect(second.read(keyOf('0'))!.dataJson, '{"kept":true}');
      second.destroy();
      expect(harness.names(), isEmpty);
    });

    test('a partition that was closed refuses to be used', () {
      final CachePartition partition = open()..close();
      expect(() => partition.read(keyOf('0')), _refused('closed'));
      expect(
        () => partition.write(keyOf('0'), _entry('{}')),
        _refused('closed'),
      );
      // Closing twice is nothing.
      partition.close();
    });

    test('a key that is not a SHA-256 in hexadecimal is refused', () {
      final CachePartition partition = open();
      expect(() => partition.read('abc'), throwsA(isA<CacheStoreException>()));
      expect(
        () => partition.write('z' * 64, _entry('{}')),
        throwsA(isA<CacheStoreException>()),
      );
      expect(
        () => harness.store().open(
          scopeKey: '../../etc',
          userKey: null,
          maxSizeBytes: _mib,
        ),
        throwsArgumentError,
      );
      expect(
        () => harness.store().open(
          scopeKey: scope,
          userKey: 'A' * 64,
          maxSizeBytes: _mib,
        ),
        throwsArgumentError,
      );
      expect(harness.names(), everyElement(startsWith(nameOfA)));
    });

    test('the users of a scope, nobody and another scope have files of their '
        'own', () {
      final CachePartition a = open();
      final CachePartition b = open(user: 'b');
      final CachePartition nobody = open(user: null);
      final CachePartition other = harness.store().open(
        scopeKey: keyOf('2'),
        userKey: userA,
        maxSizeBytes: _mib,
      );
      addTearDown(other.close);
      a.write(keyOf('0'), _entry('{"of":"a"}'));
      b.write(keyOf('0'), _entry('{"of":"b"}'));
      nobody.write(keyOf('0'), _entry('{"of":"nobody"}'));
      expect(other.read(keyOf('0')), isNull);
      expect(a.read(keyOf('0'))!.dataJson, '{"of":"a"}');
      expect(b.read(keyOf('0'))!.dataJson, '{"of":"b"}');
      expect(nobody.read(keyOf('0'))!.dataJson, '{"of":"nobody"}');
      expect(harness.dump().keys, <String>{
        '${'1' * 32}-${'a' * 32}',
        '${'1' * 32}-${'b' * 32}',
        '${'1' * 32}-none',
        '${'2' * 32}-${'a' * 32}',
      });
    });
  });

  group('the size bound', () {
    test('the default is 64 MiB', () {
      expect(harness.store().defaultMaxSizeBytes, 64 * _mib);
    });

    test('a write that passes the bound removes the results fetched longest '
        'ago, in the order they were fetched, and names them', () {
      final CachePartition partition = open(maxSizeBytes: 100);
      final String text = jsonEncode('x' * 38);
      expect(text.length, 40);
      expect(
        partition.write(keyOf('3'), _entry(text, at: 30)).removed,
        isEmpty,
      );
      expect(
        partition.write(keyOf('1'), _entry(text, at: 10)).removed,
        isEmpty,
      );
      // 120 > 100: the one of time 10 goes, though it was stored after the one of time 30.
      expect(
        partition.write(keyOf('2'), _entry(text, at: 20)).removed,
        <String>[keyOf('1')],
      );
      // A larger one removes two.
      expect(
        partition
            .write(keyOf('4'), _entry(jsonEncode('y' * 78), at: 40))
            .removed,
        <String>[keyOf('2'), keyOf('3')],
      );
      expect(partition.read(keyOf('4')), isNotNull);
      expect(harness.dump().values.single, hasLength(1));
    });

    test('among results of one time the one stored first goes first, and a '
        'replaced result counts once', () {
      final CachePartition partition = open(maxSizeBytes: 100);
      final String text = jsonEncode('x' * 38);
      partition
        ..write(keyOf('1'), _entry(text))
        ..write(keyOf('2'), _entry(text))
        // Stored again: now the newest of the three, and still 80 in all.
        ..write(keyOf('1'), _entry(text));
      expect(partition.write(keyOf('3'), _entry(text)).removed, <String>[
        keyOf('2'),
      ]);
      expect(partition.write(keyOf('4'), _entry(text)).removed, <String>[
        keyOf('1'),
      ]);
    });

    test('the entry being written is never the one removed', () {
      final CachePartition partition = open(maxSizeBytes: 10);
      expect(
        partition.write(keyOf('1'), _entry(jsonEncode('x' * 50))).removed,
        isEmpty,
      );
      expect(partition.read(keyOf('1')), isNotNull);
    });

    test('through the client: the bound of CacheSettings removes the oldest '
        'results of a file', () async {
      final OwnerTransport transport = OwnerTransport()
        ..extra = <String, Object?>{'pad': 'x' * (200 * 1024)};
      DateTime wall = DateTime.utc(2026);
      final DataConnect dc = cachedClient(
        appWith(IdentityAuth('A')),
        transport,
        harness.store(),
        maxSizeBytes: _mib,
        now: () => wall = wall.add(const Duration(seconds: 1)),
      );
      addTearDown(dc.close);
      for (int i = 0; i < 6; i++) {
        await ownerQuery(dc, name: 'Q$i').execute();
      }
      expect(await cachedOrNull(dc, name: 'Q0'), isNull);
      for (int i = 1; i < 6; i++) {
        expect(await cachedOrNull(dc, name: 'Q$i'), isNotNull, reason: 'Q$i');
      }
      expect(harness.dump().values.single, hasLength(5));
    });
  });

  group('what a file is called and holds', () {
    test('no app name, project, connector, operation name, variable or user '
        'id is in a file name or in the bytes of a file, the result '
        'excepted', () async {
      final FirebaseApp app = appWith(IdentityAuth('user-id-of-alice'));
      final OwnerTransport transport = OwnerTransport()
        ..extra = <String, Object?>{'result': 'RESULT-TEXT'};
      final DataConnect dc = cachedClient(
        app,
        transport,
        harness.store(),
        connector: const ConnectorConfig(
          location: 'location-of-the-test',
          serviceId: 'service-of-the-test',
          connector: 'connector-of-the-test',
        ),
      );
      await ownerQuery(
        dc,
        name: 'OperationOfTheTest',
        variables: <String, Object?>{'secret': 'VARIABLE-OF-THE-TEST'},
      ).execute();
      await dc.close();

      final List<String> names = harness.names();
      expect(names, hasLength(1));
      expect(
        names.single,
        matches(RegExp(r'^fdc-[0-9a-f]{32}-[0-9a-f]{32}\.sqlite$')),
      );
      expect(
        names.single,
        endsWith('-${partitionNameOf('user-id-of-alice')}.sqlite'),
      );
      final String bytes = latin1.decode(
        File(harness.pathOf(names.single)).readAsBytesSync(),
      );
      expect(bytes, contains('RESULT-TEXT'), reason: 'the result is in clear');
      for (final String text in <String>[
        app.name,
        app.options.projectId!,
        'location-of-the-test',
        'service-of-the-test',
        'connector-of-the-test',
        'OperationOfTheTest',
        'VARIABLE-OF-THE-TEST',
      ]) {
        expect(bytes, isNot(contains(text)), reason: text);
        expect(names.single, isNot(contains(text)), reason: text);
      }
      expect(names.single, isNot(contains('alice')));
    });

    test('two lists of scope values that join to the same text have files of '
        'their own', () {
      // The function the client makes its scope keys with.
      // ignore: invalid_use_of_internal_member
      String key(String appName, String projectId) => cacheScopeKey(
        appName: appName,
        projectId: projectId,
        location: 'l',
        serviceId: 's',
        connector: 'c',
        hostAndPort: 'h:1',
        secure: true,
      );
      final CacheStore store = harness.store();
      for (final String scopeKey in <String>[key('a', 'bc'), key('ab', 'c')]) {
        store
            .open(scopeKey: scopeKey, userKey: null, maxSizeBytes: _mib)
            .close();
      }
      expect(harness.names(), hasLength(2));
    });

    test('a file is a SQLite database with the application id and version of '
        'the cache, with a write-ahead log', () {
      open().write(keyOf('0'), _entry('{}'));
      final sqlite.Database db = sqlite.sqlite3.open(harness.pathOf(nameOfA));
      // ignore: deprecated_member_use
      addTearDown(db.dispose);
      expect(
        db.select('PRAGMA application_id').first.columnAt(0),
        cacheApplicationId,
      );
      expect(
        db.select('PRAGMA user_version').first.columnAt(0),
        cacheSchemaVersion,
      );
      expect(db.select('PRAGMA journal_mode').first.columnAt(0), 'wal');
      final sqlite.Row row = db.select('SELECT * FROM results').single;
      expect(row['op_hash'], Uint8List(32));
      expect(row['size_bytes'], 2);
    });
  });

  group('a file that is not a cache of this version', () {
    void expectStartsEmpty() {
      final CachePartition partition = open();
      expect(partition.read(keyOf('0')), isNull);
      partition.write(keyOf('0'), _entry('{"new":true}'));
      expect(partition.read(keyOf('0'))!.dataJson, '{"new":true}');
      expect(
        harness.names().where((String name) => name.contains('.bad')),
        isEmpty,
        reason: 'nothing is kept aside',
      );
    }

    void makeFile(void Function(sqlite.Database db) fill) {
      open().close();
      File(harness.pathOf(nameOfA)).deleteSync();
      final sqlite.Database db = sqlite.sqlite3.open(harness.pathOf(nameOfA));
      try {
        fill(db);
      } finally {
        // ignore: deprecated_member_use
        db.dispose();
      }
    }

    test('bytes that are no database are deleted, and the cache starts '
        'empty', () {
      open().close();
      File(
        harness.pathOf(nameOfA),
      ).writeAsStringSync('SECRET-OF-AN-EARLIER-FILE ' * 400);
      expectStartsEmpty();
      expect(
        latin1.decode(File(harness.pathOf(nameOfA)).readAsBytesSync()),
        isNot(contains('SECRET-OF-AN-EARLIER-FILE')),
      );
    });

    test('a database of another application is deleted', () {
      makeFile(
        (sqlite.Database db) => db
          ..execute('PRAGMA application_id = 77')
          ..execute('CREATE TABLE theirs (x)')
          ..execute("INSERT INTO theirs VALUES ('THEIR-ROW')"),
      );
      expectStartsEmpty();
      final sqlite.Database db = sqlite.sqlite3.open(harness.pathOf(nameOfA));
      // ignore: deprecated_member_use
      addTearDown(db.dispose);
      expect(
        db.select("SELECT name FROM sqlite_master WHERE name = 'theirs'"),
        isEmpty,
      );
    });

    test('a database without an application id that has tables is '
        'deleted', () {
      makeFile(
        (sqlite.Database db) => db.execute(
          'CREATE TABLE results (op_hash BLOB PRIMARY KEY, data TEXT)',
        ),
      );
      expectStartsEmpty();
    });

    for (final int version in <int>[0, cacheSchemaVersion + 1]) {
      test('a cache file of version $version is deleted, with its '
          'results', () {
        final CachePartition partition = open()
          ..write(keyOf('0'), _entry('{"old":true}'));
        partition.close();
        final sqlite.Database db = sqlite.sqlite3.open(harness.pathOf(nameOfA));
        db.execute('PRAGMA user_version = $version');
        // ignore: deprecated_member_use
        db.dispose();
        expectStartsEmpty();
      });
    }

    test('a file of schema 1 (results only, before the entities) is deleted, '
        'not converted', () {
      makeFile(
        (sqlite.Database db) => db
          ..execute('PRAGMA application_id = $cacheApplicationId')
          ..execute(
            'CREATE TABLE meta (key TEXT PRIMARY KEY NOT NULL, value) '
            'WITHOUT ROWID',
          )
          ..execute(
            'CREATE TABLE results (op_hash BLOB PRIMARY KEY NOT NULL, '
            'data TEXT NOT NULL, fetched_at_ms INTEGER NOT NULL, '
            'size_bytes INTEGER NOT NULL, write_id TEXT NOT NULL)',
          )
          ..execute(
            'INSERT INTO results VALUES '
            "(zeroblob(32), '{\"OLD-SCHEMA-ROW\":1}', 0, 22, 'w')",
          )
          ..execute("INSERT INTO meta (key, value) VALUES ('shape', 'results')")
          ..execute('PRAGMA user_version = 1'),
      );
      expect(cacheSchemaVersion, 2);
      expectStartsEmpty();
      expect(harness.dump().values.single, <String>['{"new":true}']);
      final sqlite.Database db = sqlite.sqlite3.open(harness.pathOf(nameOfA));
      // ignore: deprecated_member_use
      addTearDown(db.dispose);
      expect(db.select('PRAGMA user_version').first.columnAt(0), 2);
      expect(
        db.select(
          "SELECT name FROM sqlite_master WHERE name = 'result_entities'",
        ),
        hasLength(1),
      );
    });

    // F6 of the review of 2026-12-08: the version alone does not make a file a cache.
    for (final String change in <String>[
      'DROP TABLE result_entities',
      'DROP TABLE entities',
      "UPDATE meta SET value = 'results' WHERE key = 'shape'",
      // The unpublished shape before this one: its entities could hold another query's lists.
      "UPDATE meta SET value = 'entities' WHERE key = 'shape'",
      'DROP TABLE meta',
      // T2 and T3 of the final re-check: every column is checked.
      'ALTER TABLE entities DROP COLUMN write_id',
      'ALTER TABLE results DROP COLUMN refs',
      'ALTER TABLE result_entities ADD COLUMN extra',
      'DROP TABLE meta; CREATE TABLE meta (value)',
      // A table check that fails with SQLITE_ERROR: a view over a table that is gone.
      'DROP TABLE meta; CREATE TABLE gone (x); '
          'CREATE VIEW meta AS SELECT x AS key, x AS value FROM gone; '
          'DROP TABLE gone',
    ]) {
      test('a file of this version whose tables or shape differ is deleted '
          'and started empty ($change)', () {
        open()
          ..write(keyOf('0'), _entry('{"old":true}'))
          ..close();
        final sqlite.Database db = sqlite.sqlite3.open(harness.pathOf(nameOfA));
        db.execute(change);
        // ignore: deprecated_member_use
        db.dispose();
        expectStartsEmpty();
        expect(harness.dump().values.single, <String>['{"new":true}']);
      });
    }

    test('a file locked by another connection is refused, and kept with its '
        'rows', () {
      open()
        ..write(keyOf('0'), _entry('{"kept":true}'))
        ..close();
      final sqlite.Database holder = sqlite.sqlite3.open(
        harness.pathOf(nameOfA),
      );
      try {
        holder.execute('BEGIN IMMEDIATE');
        expect(
          () => harness.store().open(
            scopeKey: scope,
            userKey: userA,
            maxSizeBytes: _mib,
          ),
          throwsA(isA<CacheStoreException>()),
        );
        holder.execute('ROLLBACK');
      } finally {
        // ignore: deprecated_member_use
        holder.dispose();
      }
      expect(open().read(keyOf('0'))!.dataJson, '{"kept":true}');
    });

    test('when it cannot be deleted the open is refused', () {
      open().close();
      File(harness.pathOf(nameOfA)).writeAsStringSync('no database ' * 400);
      final SqliteCacheStore store = SqliteCacheStore.forTesting(
        harness.directory,
        deleteFiles: (String path) => false,
      );
      expect(
        () => store.open(scopeKey: scope, userKey: userA, maxSizeBytes: _mib),
        _refused('could not be replaced'),
      );
    });

    test('a SQLite older than 3.24.0 is refused before anything is '
        'created', () {
      final SqliteCacheStore store = SqliteCacheStore.forTesting(
        harness.directory,
        sqliteVersionNumber: 3023001,
      );
      expect(
        () => store.open(scopeKey: scope, userKey: userA, maxSizeBytes: _mib),
        _refused('older than 3.24.0'),
      );
      expect(Directory(harness.directory).existsSync(), isFalse);
    });
  });

  group('destroy', () {
    test('when the file cannot be deleted its rows are, the log is cut, and '
        'the failure is reported', () {
      final List<String> asked = <String>[];
      final SqliteCacheStore store = SqliteCacheStore.forTesting(
        harness.directory,
        deleteFiles: (String path) {
          asked.add(path);
          return false;
        },
      );
      final CachePartition partition = store.open(
        scopeKey: scope,
        userKey: userA,
        maxSizeBytes: _mib,
      )..write(keyOf('0'), _entry('{"secret":"ROW-OF-THE-USER-WHO-LEFT"}'));
      expect(partition.destroy, _refused('it was emptied'));
      expect(asked, hasLength(2), reason: 'tried again after the rows');
      expect(harness.dump().values.single, isEmpty);
      final File log = File('${harness.pathOf(nameOfA)}-wal');
      expect(!log.existsSync() || log.lengthSync() == 0, isTrue);
    });

    test('the client only warns; the delete through the store that follows '
        'the sign-out removes the emptied file', () async {
      // Only the delete of the partition fails here: the one through the store goes on.
      final SqliteCacheStore store = SqliteCacheStore.forTesting(
        harness.directory,
        deleteFiles: (String path) => false,
      );
      final List<String> logs = <String>[];
      final IdentityAuth auth = IdentityAuth('A');
      final DataConnect dc = cachedClient(
        appWith(auth),
        OwnerTransport(),
        store,
        logs: logs,
      );
      addTearDown(dc.close);
      await ownerQuery(dc).execute();
      auth.become(null);
      expect(logs.where((String line) => line.contains('cache')), hasLength(1));
      expect(logs.join(), isNot(contains(harness.directory)));
      expect(ownersStoredFor(harness, 'A'), isNull, reason: 'deleted');
      auth.become('B');
      await ownerQuery(dc).execute();
      expect(ownersStoredFor(harness, 'A'), isNull);
      expect(ownersStoredFor(harness, 'B'), <Object?>['B']);
    });
  });

  group('a file damaged past what an open reads', () {
    const String big = '{"filler":"0123456789abcdef"}';

    /// Stores enough for many pages, closes, and overwrites the file from its third page on.
    void storeAndDamage(CacheStore store) {
      final CachePartition partition = store.open(
        scopeKey: scope,
        userKey: userA,
        maxSizeBytes: 64 * _mib,
      );
      for (int i = 0; i < 400; i++) {
        partition.write(
          _hex(i),
          _entry('{"i":$i,"rows":[${List<String>.filled(40, big).join(',')}]}'),
        );
      }
      partition.close();
      final File file = File(harness.pathOf(nameOfA));
      final int length = file.lengthSync();
      expect(length, greaterThan(64 * 4096));
      final RandomAccessFile raw = file.openSync(mode: FileMode.append)
        ..setPositionSync(2 * 4096)
        ..writeFromSync(List<int>.filled(length - 2 * 4096, 0xA5));
      raw.closeSync();
    }

    test('is deleted and started empty by the read or write that finds the '
        'damage, and the partition goes on', () {
      final CacheStore store = harness.store();
      storeAndDamage(store);
      final CachePartition partition = store.open(
        scopeKey: scope,
        userKey: userA,
        maxSizeBytes: 64 * _mib,
      );
      addTearDown(partition.close);
      expect(partition.read(_hex(7)), isNull);
      expect(partition.write(_hex(7), _entry('{"new":true}')).removed, isEmpty);
      expect(partition.read(_hex(7))!.dataJson, '{"new":true}');
      expect(harness.dump().values.single, <String>['{"new":true}']);
      final sqlite.Database check = sqlite.sqlite3.open(
        harness.pathOf(nameOfA),
      );
      // close() only in sqlite3 3.x; pub picks 2.x on Dart 3.8 and 3.9.
      // ignore: deprecated_member_use
      addTearDown(check.dispose);
      expect(check.select('PRAGMA integrity_check').single.columnAt(0), 'ok');
      expect(
        check.select('SELECT count(*) FROM results').single.columnAt(0),
        1,
      );
    });

    test('a write that finds the damage stores its entry in the new '
        'file', () {
      final CacheStore store = harness.store();
      storeAndDamage(store);
      final CachePartition partition = store.open(
        scopeKey: scope,
        userKey: userA,
        maxSizeBytes: 64 * _mib,
      );
      addTearDown(partition.close);
      partition.write(_hex(1000), _entry('{"new":true}'));
      expect(harness.dump().values.single, <String>['{"new":true}']);
    });

    test('through the client: the cache stays on, with one miss', () async {
      final CacheStore store = harness.store();
      storeAndDamage(store);
      final List<String> logs = <String>[];
      final DataConnect dc = cachedClient(
        appWith(IdentityAuth('A')),
        OwnerTransport(),
        // The user id of the harness' file: the key of 'A' is not `userA`.
        _OneFileStore(store, scope, userA),
        logs: logs,
      );
      addTearDown(dc.close);
      expect(await cachedOrNull(dc), isNull);
      await ownerQuery(dc).execute(fetchPolicy: FetchPolicy.serverOnly);
      expect((await cachedOrNull(dc))!.data['owner'], 'A');
      expect(logs.where((String line) => line.contains('cache')), isEmpty);
    });

    test('when the damaged file cannot be deleted the read fails, and the '
        'partition is closed', () {
      storeAndDamage(harness.store());
      final CachePartition partition = SqliteCacheStore.forTesting(
        harness.directory,
        deleteFiles: (String path) => false,
      ).open(scopeKey: scope, userKey: userA, maxSizeBytes: 64 * _mib);
      expect(
        () => partition.read(_hex(7)),
        _refused('a damaged cache file could not be replaced'),
      );
      expect(
        () => partition.read(_hex(7)),
        _refused('the partition is closed'),
      );
      partition.close();
    });
  });

  group('deleteOthers and deleteAll', () {
    test('deleteOthers deletes the files of the other users of the scope and '
        'keeps the user, nobody and other scopes', () {
      final CacheStore store = harness.store();
      for (final (String scopeKey, String? userKey) in <(String, String?)>[
        (scope, userA),
        (scope, userB),
        (scope, keyOf('c')),
        (scope, null),
        (keyOf('2'), userB),
      ]) {
        store.open(scopeKey: scopeKey, userKey: userKey, maxSizeBytes: _mib)
          ..write(keyOf('0'), _entry('{}'))
          ..close();
      }
      store.deleteOthers(scopeKey: scope, keepUserKey: userA);
      expect(harness.names(), <String>[
        nameOfA,
        'fdc-${'1' * 32}-none.sqlite',
        'fdc-${'2' * 32}-${'b' * 32}.sqlite',
      ]);
      store.deleteAll(scope);
      expect(harness.names(), <String>['fdc-${'2' * 32}-${'b' * 32}.sqlite']);
    });

    test('deleteOthers without a user to keep deletes the files of every '
        'user of the scope and keeps nobody and other scopes', () {
      final CacheStore store = harness.store();
      for (final (String scopeKey, String? userKey) in <(String, String?)>[
        (scope, userA),
        (scope, userB),
        (scope, null),
        (keyOf('2'), userB),
      ]) {
        store.open(scopeKey: scopeKey, userKey: userKey, maxSizeBytes: _mib)
          ..write(keyOf('0'), _entry('{}'))
          ..close();
      }
      store.deleteOthers(scopeKey: scope, keepUserKey: null);
      expect(harness.names(), <String>[
        'fdc-${'1' * 32}-none.sqlite',
        'fdc-${'2' * 32}-${'b' * 32}.sqlite',
      ]);
    });

    test('they do nothing when the directory does not exist', () {
      harness.store()
        ..deleteOthers(scopeKey: scope, keepUserKey: userA)
        ..deleteAll(scope);
      expect(Directory(harness.directory).existsSync(), isFalse);
    });
  });

  test('sqliteCacheStore refuses an empty directory name', () {
    expect(() => sqliteCacheStore(''), throwsArgumentError);
  });
}

/// A store that opens the one file of ([_scopeKey], [_userKey]) for every user partition, so a
/// test can hand the client a file it prepared under keys of its own.
final class _OneFileStore implements CacheStore {
  _OneFileStore(this._inner, this._scopeKey, this._userKey);

  final CacheStore _inner;
  final String _scopeKey;
  final String _userKey;

  @override
  int get defaultMaxSizeBytes => _inner.defaultMaxSizeBytes;

  @override
  CachePartition open({
    required String scopeKey,
    required String? userKey,
    required int maxSizeBytes,
  }) => _inner.open(
    scopeKey: _scopeKey,
    userKey: userKey == null ? null : _userKey,
    maxSizeBytes: maxSizeBytes,
  );

  @override
  void deleteOthers({required String scopeKey, required String? keepUserKey}) {}

  @override
  void deleteAll(String scopeKey) => _inner.deleteAll(_scopeKey);
}
