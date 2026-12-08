// The rules of a cache directory and file on macOS and Linux: modes that fail closed, links
// that are never followed, and deletion by exact name. Windows has no POSIX modes and is not
// covered by a test (see the README).
@TestOn('mac-os || linux')
library;

import 'dart:io';

import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart_sqlite/firebase_data_connect_dart_sqlite.dart';
import 'package:firebase_data_connect_dart_sqlite/src/posix_file_mode.dart';
import 'package:firebase_data_connect_dart_sqlite/src/sqlite_cache_store.dart';
import 'package:test/test.dart';

import '../../firebase_data_connect_dart/test/cache/support/cache_harness.dart';
import 'support/sqlite_harness.dart';

const int _mib = 1024 * 1024;

Matcher _refused(String reason) => throwsA(
  isA<CacheStoreException>().having(
    (CacheStoreException e) => e.reason,
    'reason',
    contains(reason),
  ),
);

void main() {
  late SqliteHarness harness;
  final PosixFileMode chmod = PosixFileMode.forCurrentPlatform()!;
  final String scope = keyOf('1');
  final String userA = keyOf('a');
  final String nameOfA = 'fdc-${'1' * 32}-${'a' * 32}.sqlite';

  setUp(() => harness = SqliteHarness());
  tearDown(() => harness.dispose());

  CachePartition open(CacheStore store) {
    final CachePartition partition = store.open(
      scopeKey: scope,
      userKey: userA,
      maxSizeBytes: _mib,
    );
    addTearDown(partition.close);
    return partition;
  }

  CacheEntry entry(String text) =>
      CacheEntry(dataJson: text, fetchedAtMs: 0, writeId: 'w');

  /// Every name under the root of the harness, links not followed.
  List<String> everything() => <String>[
    for (final FileSystemEntity entity in Directory(
      harness.root,
    ).listSync(recursive: true, followLinks: false))
      entity.path.substring(harness.root.length + 1),
  ]..sort();

  group('modes', () {
    test('a new directory is 0700, a new file 0600, and its log and index '
        'are private too', () {
      open(harness.store()).write(keyOf('0'), entry('{}'));
      expect(PosixFileMode.permissionBits(harness.directory), 0x1C0);
      expect(PosixFileMode.permissionBits(harness.pathOf(nameOfA)), 0x180);
      for (final String suffix in <String>['-wal', '-shm']) {
        final String side = '${harness.pathOf(nameOfA)}$suffix';
        expect(File(side).existsSync(), isTrue, reason: suffix);
        expect(
          PosixFileMode.permissionBits(side) & PosixFileMode.groupAndOtherBits,
          0,
          reason: suffix,
        );
      }
    });

    for (final (String who, int mode) in <(String, int)>[
      ('its group', 0x1D0), // 0720
      ('others', 0x1C2), // 0702
      ('everybody, with the sticky rule of a shared directory', 0x1FF), // 0777
    ]) {
      test('a directory that exists and can be written by $who is refused, '
          'and nothing is written into it', () {
        Directory(harness.directory).createSync();
        expect(chmod.setMode(harness.directory, mode), isTrue);
        expect(
          () => open(harness.store()),
          _refused('can be written by other users'),
        );
        expect(harness.names(), isEmpty);
        expect(PosixFileMode.permissionBits(harness.directory), mode);
      });
    }

    test('a directory that exists and only others can read is used as it '
        'is', () {
      Directory(harness.directory).createSync();
      expect(chmod.setMode(harness.directory, 0x1ED), isTrue); // 0755
      open(harness.store()).write(keyOf('0'), entry('{}'));
      expect(PosixFileMode.permissionBits(harness.directory), 0x1ED);
      expect(PosixFileMode.permissionBits(harness.pathOf(nameOfA)), 0x180);
    });

    test('a file that exists loses its group and other bits', () {
      open(harness.store())
        ..write(keyOf('0'), entry('{"kept":1}'))
        ..close();
      expect(chmod.setMode(harness.pathOf(nameOfA), 0x1B6), isTrue); // 0666
      final CachePartition partition = open(harness.store());
      expect(PosixFileMode.permissionBits(harness.pathOf(nameOfA)), 0x180);
      expect(partition.read(keyOf('0'))!.dataJson, '{"kept":1}');
    });

    test('a file deleted between its checks and the open is not created by '
        'SQLite, which would give it the mode of the umask: no cache', () {
      final SqliteCacheStore store = SqliteCacheStore.forTesting(
        harness.directory,
        // Another process signs another user in, or clears the directory.
        beforeSqliteOpens: (String path) => File(path).deleteSync(),
      );
      expect(() => open(store), _refused('SQLite result code 14'));
      expect(harness.names(), isEmpty);
    });

    test('a new file whose mode cannot be set is refused and not left '
        'behind', () {
      final SqliteCacheStore store = SqliteCacheStore.forTesting(
        harness.directory,
        fileMode: PosixFileMode.fake(
          (String path, int mode) => !path.endsWith('.sqlite'),
        ),
      );
      expect(() => open(store), _refused('mode of the cache file'));
      expect(harness.names(), isEmpty);
    });

    test('a file that exists and whose mode cannot be set (the file of another '
        'account) is refused, and it is not opened or changed', () {
      Directory(harness.directory).createSync();
      expect(chmod.setMode(harness.directory, 0x1C0), isTrue);
      final File planted = File(harness.pathOf(nameOfA))
        ..writeAsStringSync('planted by another account');
      // Already 0600: the mode is set all the same, which is what fails for a foreign file.
      expect(chmod.setMode(planted.path, 0x180), isTrue);
      final List<String> asked = <String>[];
      final SqliteCacheStore store = SqliteCacheStore.forTesting(
        harness.directory,
        fileMode: PosixFileMode.fake((String path, int mode) {
          asked.add(path);
          return false;
        }),
      );
      expect(() => open(store), _refused('mode of the cache file'));
      expect(asked, <String>[planted.path]);
      expect(planted.readAsStringSync(), 'planted by another account');
      expect(harness.names(), <String>[nameOfA]);
    });

    test('a new directory whose mode cannot be set is refused, with no file '
        'in it', () {
      final SqliteCacheStore store = SqliteCacheStore.forTesting(
        harness.directory,
        fileMode: PosixFileMode.fake((String path, int mode) => false),
      );
      expect(() => open(store), _refused('mode of the cache directory'));
      expect(harness.names(), isEmpty);
    });

    test('without a way to set modes nothing is created', () {
      final SqliteCacheStore store = SqliteCacheStore.forTesting(
        harness.directory,
        noFileMode: true,
      );
      expect(() => open(store), _refused('file modes cannot be set'));
      expect(Directory(harness.directory).existsSync(), isFalse);
    });
  });

  group('links', () {
    test('a directory that is a link is refused, and nothing is written '
        'behind it', () {
      final Directory target = Directory('${harness.root}/target')
        ..createSync();
      expect(chmod.setMode(target.path, 0x1C0), isTrue);
      Link(harness.directory).createSync(target.path);
      expect(() => open(harness.store()), _refused('directory is a link'));
      // Also with a separator at the end, which would name the target.
      expect(
        () => open(sqliteCacheStore('${harness.directory}/')),
        _refused('directory is a link'),
      );
      expect(target.listSync(), isEmpty);
    });

    test('a link to nothing in the place of the directory is refused', () {
      Link(harness.directory).createSync('${harness.root}/missing');
      expect(() => open(harness.store()), _refused('directory is a link'));
      expect(Directory('${harness.root}/missing').existsSync(), isFalse);
    });

    test('a file that is a link is refused; its target is not opened, '
        'changed or made private', () {
      Directory(harness.directory).createSync();
      expect(chmod.setMode(harness.directory, 0x1C0), isTrue);
      final File target = File('${harness.root}/target.sqlite')
        ..writeAsStringSync('the file of something else');
      expect(chmod.setMode(target.path, 0x1A4), isTrue); // 0644
      Link(harness.pathOf(nameOfA)).createSync(target.path);
      expect(() => open(harness.store()), _refused('file is a link'));
      expect(target.readAsStringSync(), 'the file of something else');
      expect(PosixFileMode.permissionBits(target.path), 0x1A4);
      expect(everything(), <String>[
        'cache',
        'cache/$nameOfA',
        'target.sqlite',
      ]);
    });

    test('a link to nothing in the place of the file is refused, and its '
        'target is not created', () {
      Directory(harness.directory).createSync();
      expect(chmod.setMode(harness.directory, 0x1C0), isTrue);
      Link(harness.pathOf(nameOfA)).createSync('${harness.root}/missing');
      expect(() => open(harness.store()), _refused('file is a link'));
      expect(File('${harness.root}/missing').existsSync(), isFalse);
    });

    test('a directory in the place of the file is refused', () {
      Directory(harness.pathOf(nameOfA)).createSync(recursive: true);
      expect(chmod.setMode(harness.directory, 0x1C0), isTrue);
      expect(() => open(harness.store()), _refused('is no file'));
    });

    test('a file in the place of the directory is refused', () {
      File(harness.directory).writeAsStringSync('a file');
      expect(() => open(harness.store()), _refused('is no directory'));
      expect(File(harness.directory).readAsStringSync(), 'a file');
    });
  });

  group('deletion by exact name', () {
    /// A directory with cache files of two scopes and everything that only looks like one.
    /// Returns the names that must survive every deletion.
    List<String> fill() {
      final CacheStore store = harness.store();
      for (final (String scopeKey, String? userKey) in <(String, String?)>[
        (scope, userA),
        (scope, keyOf('b')),
        (scope, null),
        (keyOf('2'), keyOf('b')),
      ]) {
        store.open(scopeKey: scopeKey, userKey: userKey, maxSizeBytes: _mib)
          ..write(keyOf('0'), entry('{}'))
          ..close();
      }
      final String scope32 = '1' * 32;
      final String other32 = 'c' * 32;
      final File outside = File('${harness.root}/outside.sqlite')
        ..writeAsStringSync('outside');
      final Directory outsideDir = Directory('${harness.root}/outside')
        ..createSync();
      File('${outsideDir.path}/kept').writeAsStringSync('kept');
      final List<String> regular = <String>[
        'fdc-x.sqlite',
        'fdc-$scope32.sqlite',
        'fdc-$scope32-$other32.sqlite.bak',
        'fdc-$scope32-$other32.sqlite-wal2',
        'fdc-$scope32-${'C' * 32}.sqlite',
        'fdc-$scope32-${'c' * 31}.sqlite',
        'fdc-$scope32-${'c' * 33}.sqlite',
        'fdc-$scope32-nobody.sqlite',
        'xfdc-$scope32-$other32.sqlite',
        'fdc-$scope32-$other32.sqlite\n',
        'notes.txt',
      ];
      for (final String name in regular) {
        File(harness.pathOf(name)).writeAsStringSync('not a cache file');
      }
      // Exact names that are links or directories.
      final String linkedFile = 'fdc-$scope32-${'d' * 32}.sqlite';
      final String linkedLog = 'fdc-$scope32-${'d' * 32}.sqlite-wal';
      final String linkedDir = 'fdc-$scope32-${'e' * 32}.sqlite';
      final String directory = 'fdc-$scope32-${'f' * 32}.sqlite';
      Link(harness.pathOf(linkedFile)).createSync(outside.path);
      Link(harness.pathOf(linkedLog)).createSync(outside.path);
      Link(harness.pathOf(linkedDir)).createSync(outsideDir.path);
      Directory(harness.pathOf(directory)).createSync();
      File('${harness.pathOf(directory)}/inside').writeAsStringSync('inside');
      return <String>[...regular, linkedFile, linkedLog, linkedDir, directory]
        ..sort();
    }

    void expectOutsideUntouched() {
      expect(
        File('${harness.root}/outside.sqlite').readAsStringSync(),
        'outside',
      );
      expect(File('${harness.root}/outside/kept').readAsStringSync(), 'kept');
    }

    test('clearSqliteCache deletes the cache files of every scope and leaves '
        'other names, links and directories alone', () async {
      final List<String> survivors = fill();
      expect(harness.names().length, survivors.length + 4);
      await clearSqliteCache(harness.directory);
      expect(harness.names(), survivors);
      expectOutsideUntouched();
    });

    test('clearSqliteCache deletes the log, index and journal of a cache '
        'file, also when the file itself is gone', () async {
      Directory(harness.directory).createSync();
      final String name = 'fdc-${'1' * 32}-none.sqlite';
      for (final String suffix in <String>['', '-wal', '-shm', '-journal']) {
        File(harness.pathOf('$name$suffix')).writeAsStringSync('x');
      }
      File(harness.pathOf('$nameOfA-wal')).writeAsStringSync('x');
      await clearSqliteCache(harness.directory);
      expect(harness.names(), isEmpty);
    });

    test('clearSqliteCache of a directory that does not exist, or is a link, '
        'does nothing', () async {
      await clearSqliteCache(harness.directory);
      expect(Directory(harness.directory).existsSync(), isFalse);

      final Directory target = Directory('${harness.root}/target')
        ..createSync();
      File('${target.path}/$nameOfA').writeAsStringSync('behind a link');
      Link(harness.directory).createSync(target.path);
      await clearSqliteCache(harness.directory);
      await clearSqliteCache('${harness.directory}/');
      expect(File('${target.path}/$nameOfA').existsSync(), isTrue);
    });

    test('the deletion at a sign-in (deleteOthers) leaves the same names '
        'alone, and the files of nobody and of other scopes', () {
      final List<String> survivors = fill();
      harness.store().deleteOthers(scopeKey: scope, keepUserKey: userA);
      expect(
        harness.names(),
        <String>[
          ...survivors,
          nameOfA,
          'fdc-${'1' * 32}-none.sqlite',
          'fdc-${'2' * 32}-${'b' * 32}.sqlite',
        ]..sort(),
      );
      expectOutsideUntouched();
    });

    test('clearCache of an instance (deleteAll) leaves them alone too, and '
        'the files of other scopes', () {
      final List<String> survivors = fill();
      harness.store().deleteAll(scope);
      expect(
        harness.names(),
        <String>[...survivors, 'fdc-${'2' * 32}-${'b' * 32}.sqlite']..sort(),
      );
      expectOutsideUntouched();
    });
  });

  group('through the client', () {
    test('a directory that is refused: the instance runs without a cache and '
        'warns once, without the path', () async {
      Directory(harness.directory).createSync();
      expect(chmod.setMode(harness.directory, 0x1FF), isTrue);
      final List<String> logs = <String>[];
      final OwnerTransport transport = OwnerTransport();
      final DataConnect dc = cachedClient(
        appWith(IdentityAuth('A')),
        transport,
        harness.store(),
        logs: logs,
      );
      addTearDown(dc.close);
      expect((await ownerQuery(dc).execute()).source, DataSource.server);
      expect((await ownerQuery(dc).execute()).source, DataSource.server);
      expect(await cachedOrNull(dc), isNull);
      expect(harness.names(), isEmpty);
      final List<String> warnings = logs
          .where((String line) => line.contains('cache'))
          .toList();
      expect(warnings, hasLength(1));
      expect(warnings.single, contains('can be written by other users'));
      expect(warnings.single, isNot(contains(harness.root)));
    });

    test('a sign-out deletes the file of the user with its log and index, and '
        'keeps the file of nobody', () async {
      final IdentityAuth auth = IdentityAuth(null);
      final DataConnect dc = cachedClient(
        appWith(auth),
        OwnerTransport(),
        harness.store(),
      );
      addTearDown(dc.close);
      await ownerQuery(dc).execute();
      auth.become('A');
      await ownerQuery(dc).execute();
      final String ofA =
          'fdc-${harness.names().first.substring(4, 36)}-'
          '${partitionNameOf('A')}.sqlite';
      expect(harness.names(), containsAll(<String>[ofA, '$ofA-wal']));
      auth.become(null);
      expect(
        harness.names().where((String name) => name.startsWith(ofA)),
        isEmpty,
      );
      expect(
        harness.names().where((String name) => name.endsWith('-none.sqlite')),
        hasLength(1),
      );
      expect((await cachedOrNull(dc))!.data['owner'], 'nobody');
    });
  });
}
