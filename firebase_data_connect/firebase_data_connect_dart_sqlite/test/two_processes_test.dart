// Two isolates, and two real processes, on one cache directory: SQLite's own locks are the only
// thing between them (there is no lease), and a file may be deleted while the other side has it
// open.
@Timeout(Duration(minutes: 3))
library;

import 'dart:io';
import 'dart:isolate';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart_sqlite/firebase_data_connect_dart_sqlite.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:test/test.dart';

import '../../firebase_data_connect_dart/test/cache/support/cache_harness.dart';
import 'support/sqlite_harness.dart';

const int _mib = 1024 * 1024;

/// A key of 64 hexadecimal digits that ends with [number].
String _key(String prefix, int number) =>
    '$prefix${number.toRadixString(16).padLeft(64 - prefix.length, '0')}';

/// Opens the partition of [user] in [directory] and writes [count] entries under keys that start
/// with [prefix]. Returns what failed, as text.
List<String> _writeMany(
  String directory,
  String? user,
  String prefix,
  int count,
) {
  final List<String> failures = <String>[];
  try {
    final CachePartition partition = sqliteCacheStore(
      directory,
    ).open(scopeKey: keyOf('1'), userKey: user, maxSizeBytes: _mib);
    for (int i = 0; i < count; i++) {
      try {
        partition.write(
          _key(prefix, i),
          CacheEntry(
            dataJson: '{"by":"$prefix","i":$i}',
            fetchedAtMs: i,
            writeId: prefix,
          ),
        );
      } on Object catch (error) {
        failures.add('write $i: $error');
      }
    }
    partition.close();
  } on Object catch (error) {
    failures.add('open: $error');
  }
  return failures;
}

/// Holds the write lock of the file at [path] for [ms] milliseconds, and says so to [held] first.
void _holdLock(String path, int ms, SendPort held) {
  final sqlite.Database db = sqlite.sqlite3.open(path);
  db.execute('BEGIN IMMEDIATE');
  held.send(null);
  sleep(Duration(milliseconds: ms));
  db.execute('ROLLBACK');
  // ignore: deprecated_member_use
  db.dispose();
}

/// Holds the lock of the file at [path] in another isolate. Completes once it is held, with the
/// end of the hold.
Future<({Future<void> released})> _hold(String path, int ms) async {
  final ReceivePort held = ReceivePort();
  final Future<void> released = _holdInIsolate(path, ms, held.sendPort);
  await Future.any(<Future<void>>[held.first, released]);
  return (released: released);
}

// A function of its own: the closure sent to the isolate captures these arguments only.
Future<void> _holdInIsolate(String path, int ms, SendPort held) =>
    Isolate.run(() => _holdLock(path, ms, held));

Future<void> _otherProcess(List<String> arguments) async {
  final ProcessResult result = await Process.run(
    Platform.resolvedExecutable,
    <String>['run', 'test/support/other_process.dart', ...arguments],
  );
  expect(
    result.exitCode,
    0,
    reason: 'stdout: ${result.stdout}\nstderr: ${result.stderr}',
  );
  expect(result.stdout as String, contains('done'));
}

void main() {
  late SqliteHarness harness;

  setUp(() => harness = SqliteHarness());
  tearDown(() => harness.dispose());

  /// The 64 digits the other side can name the scope of the only file with: a file name holds
  /// the first 32.
  String scopeOfTheFiles() =>
      '${harness.names().first.substring(4, 36)}${'0' * 32}';

  group('two isolates', () {
    test('that write into one file at the same time lose nothing', () async {
      final String directory = harness.directory;
      final String user = keyOf('a');
      final List<List<String>> failures =
          await Future.wait(<Future<List<String>>>[
            Isolate.run(() => _writeMany(directory, user, 'aa', 200)),
            Isolate.run(() => _writeMany(directory, user, 'bb', 200)),
            Isolate.run(() => _writeMany(directory, user, 'cc', 200)),
          ]);
      expect(failures.expand((List<String> list) => list), isEmpty);
      expect(harness.dump().values.single, hasLength(600));
    });

    test('that open one new file at the same time both get a cache: neither '
        'takes the half-made file of the other for a foreign one', () async {
      for (int round = 0; round < 15; round++) {
        final SqliteHarness fresh = SqliteHarness();
        try {
          final String directory = fresh.directory;
          // The directory exists, so that both start at the file.
          sqliteCacheStore(directory)
              .open(scopeKey: keyOf('2'), userKey: null, maxSizeBytes: _mib)
              .close();
          final List<List<String>> failures =
              await Future.wait(<Future<List<String>>>[
                Isolate.run(() => _writeMany(directory, null, 'aa', 1)),
                Isolate.run(() => _writeMany(directory, null, 'bb', 1)),
                Isolate.run(() => _writeMany(directory, null, 'cc', 1)),
              ]);
          expect(failures.expand((List<String> list) => list), isEmpty);
          expect(
            fresh.dump()['${'1' * 32}-none'],
            hasLength(3),
            reason: 'round $round',
          );
        } finally {
          fresh.dispose();
        }
      }
    });
  });

  group('a file whose lock another isolate holds', () {
    late String path;

    CachePartition open() => sqliteCacheStore(
      harness.directory,
    ).open(scopeKey: keyOf('1'), userKey: null, maxSizeBytes: _mib);

    setUp(() {
      expect(_writeMany(harness.directory, null, 'aa', 1), isEmpty);
      path = harness.pathOf(
        harness.names().firstWhere((String name) => name.endsWith('.sqlite')),
      );
    });

    test(
      'for longer than a statement waits is opened, with its rows',
      () async {
        final Future<void> released = (await _hold(path, 700)).released;
        final CachePartition partition = open();
        addTearDown(partition.close);
        expect(partition.read(_key('aa', 0))!.dataJson, '{"by":"aa","i":0}');
        await released;
      },
    );

    test('is not waited for that long by a write', () async {
      final CachePartition partition = open();
      addTearDown(partition.close);
      final Future<void> released = (await _hold(path, 1500)).released;
      final Stopwatch waited = Stopwatch()..start();
      expect(
        () => partition.write(
          _key('bb', 0),
          const CacheEntry(dataJson: '{}', fetchedAtMs: 1, writeId: 'bb'),
        ),
        throwsA(isA<CacheStoreException>()),
      );
      expect(waited.elapsedMilliseconds, lessThan(1200));
      await released;
    });
  });

  group('two processes', () {
    test('a result another process stored is read here, and is never fresh '
        'here: also when it replaced a result this instance wrote', () async {
      final OwnerTransport transport = OwnerTransport();
      final DataConnect dc = cachedClient(
        appWith(IdentityAuth('A')),
        transport,
        harness.store(),
      );
      addTearDown(dc.close);
      await ownerQuery(dc).execute();
      expect((await ownerQuery(dc).execute()).source, DataSource.cache);
      expect(transport.count, 1);

      // The key of the stored result, read from the file.
      final String file = harness.names().firstWhere(
        (String name) => name.endsWith('.sqlite'),
      );
      final sqlite.Database db = sqlite.sqlite3.open(harness.pathOf(file));
      final Object? key = db
          .select('SELECT lower(hex(op_hash)) FROM results')
          .single
          .columnAt(0);
      // ignore: deprecated_member_use
      db.dispose();

      await _otherProcess(<String>[
        harness.directory,
        'write',
        scopeOfTheFiles(),
        '${partitionNameOf('A')}${'0' * 32}',
        key! as String,
        '{"owner":"A","n":"from the other process"}',
      ]);

      final QueryResult<Map<String, Object?>, Map<String, Object?>> cached =
          (await cachedOrNull(dc))!;
      expect(cached.data['n'], 'from the other process');
      // preferCache: this instance did not write that row, so it asks the server.
      final QueryResult<Map<String, Object?>, Map<String, Object?>> preferred =
          await ownerQuery(dc).execute();
      expect(preferred.source, DataSource.server);
      expect(transport.count, 2);
    });

    test('a file deleted by the sign-in of another user in another process, '
        'while this instance has it open: nothing crosses identities, and the '
        'file is gone after the close', () async {
      final OwnerTransport transport = OwnerTransport();
      final FirebaseApp app = appWith(IdentityAuth('A'));
      final DataConnect dc = cachedClient(app, transport, harness.store());
      await ownerQuery(dc).execute();
      final String ofA = harness.names().firstWhere(
        (String name) => name.endsWith('.sqlite'),
      );
      expect(ofA, endsWith('-${partitionNameOf('A')}.sqlite'));

      // B signs in in the other process: the file of A is unlinked under this instance.
      await _otherProcess(<String>[
        harness.directory,
        'sign-in',
        scopeOfTheFiles(),
        '${partitionNameOf('B')}${'0' * 32}',
        keyOf('0'),
        '{"owner":"B","n":"other process"}',
      ]);
      final String ofB = ofA.replaceFirst(
        partitionNameOf('A'),
        partitionNameOf('B'),
      );
      expect(
        harness.names().where((String name) => name.startsWith(ofA)),
        isEmpty,
        reason: 'the file of A, its log and its index are unlinked',
      );
      expect(harness.names(), contains(ofB));

      // This instance goes on, on a file nobody else can open: A still reads A's results
      // and stores new ones, with no error.
      expect((await cachedOrNull(dc))!.data['owner'], 'A');
      final QueryResult<Map<String, Object?>, Map<String, Object?>> again =
          await ownerQuery(
            dc,
            name: 'Second',
          ).execute(fetchPolicy: FetchPolicy.serverOnly);
      expect(again.data['owner'], 'A');
      expect((await cachedOrNull(dc, name: 'Second'))!.data['owner'], 'A');
      // Nothing of A is in a file, and the file of B holds only what B stored.
      expect(ownersStoredFor(harness, 'A'), isNull);
      expect(ownersStoredFor(harness, 'B'), <Object?>['B']);
      expect(
        harness.names().where((String name) => name.startsWith(ofA)),
        isEmpty,
      );

      await dc.close();
      expect(
        harness.names().where((String name) => name.startsWith(ofA)),
        isEmpty,
        reason: 'nothing of A survives the close',
      );
      expect(ownersStoredFor(harness, 'B'), <Object?>['B']);

      // A new instance of A finds nothing, and deletes what B left.
      final DataConnect next = cachedClient(app, transport, harness.store());
      addTearDown(next.close);
      expect(await cachedOrNull(next), isNull);
    }, testOn: 'mac-os || linux');
  });
}
