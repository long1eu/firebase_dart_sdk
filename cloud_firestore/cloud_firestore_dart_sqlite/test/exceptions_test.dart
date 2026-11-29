@TestOn('vm')
library;

import 'package:cloud_firestore_dart_sqlite/cloud_firestore_dart_sqlite.dart';
import 'package:test/test.dart';

void main() {
  group('SqliteWebSetupException', () {
    test('toString names the problem and the message', () {
      final SqliteWebSetupException e = SqliteWebSetupException(
        SqliteWebSetupProblem.wasmMissing,
        'sqlite3.wasm is not at the URL.',
      );
      expect(
        e.toString(),
        'SqliteWebSetupException (wasmMissing): sqlite3.wasm is not at the URL.',
      );
    });

    test('toString includes the cause', () {
      final SqliteWebSetupException e = SqliteWebSetupException(
        SqliteWebSetupProblem.wasmVersionMismatch,
        'Another version.',
        StateError('link failed'),
      );
      expect(e.toString(), contains('(cause: Bad state: link failed)'));
    });
  });

  group('SqliteOpfsException', () {
    test('toString shows the result code when there is one', () {
      expect(
        SqliteOpfsException('disk I/O error', 10).toString(),
        'SqliteOpfsException: disk I/O error (result code 10)',
      );
      expect(
        SqliteOpfsException('disk I/O error').toString(),
        'SqliteOpfsException: disk I/O error',
      );
    });
  });

  group('SqliteCacheLockedException', () {
    test('names the cache and the wait', () {
      const SqliteCacheLockedException e = SqliteCacheLockedException(
        name: 'firestore.app.db',
        lockTimeout: Duration(milliseconds: 1500),
      );
      expect(e.message, contains('"firestore.app.db" is already open'));
      expect(
        e.toString(),
        allOf(
          startsWith('SqliteCacheLockedException: The offline cache'),
          endsWith('(waited 1500 ms)'),
        ),
      );
    });

    test('is one of the sealed family', () {
      String kind(SqliteCacheException e) => switch (e) {
        SqliteCacheLockedException() => 'locked',
        SqliteWebSetupException() => 'setup',
        SqliteOpfsException() => 'opfs',
      };
      expect(
        kind(
          const SqliteCacheLockedException(
            name: 'n',
            lockTimeout: Duration.zero,
          ),
        ),
        'locked',
      );
      expect(kind(SqliteOpfsException('m')), 'opfs');
      expect(
        kind(SqliteWebSetupException(SqliteWebSetupProblem.wasmMissing, 'm')),
        'setup',
      );
    });
  });

  group('SqliteWebOptions', () {
    test('has the defaults of the flat sqliteOpener', () {
      const SqliteWebOptions options = SqliteWebOptions();
      expect(options.sqlite3Wasm, isNull);
      expect(options.opfsWorker, isNull);
      expect(options.storagePrefix, defaultStoragePrefix);
      expect(options.lockTimeout, const Duration(seconds: 2));
      expect(options.acceptIndexedDbWriteLoss, isFalse);
    });

    test('is a value', () {
      final SqliteWebOptions a = SqliteWebOptions(
        opfsWorker: Uri.parse(setupWebOpfsWorker),
        lockTimeout: const Duration(seconds: 1),
      );
      final SqliteWebOptions b = SqliteWebOptions(
        opfsWorker: Uri.parse(setupWebOpfsWorker),
        lockTimeout: const Duration(seconds: 1),
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(const SqliteWebOptions()));
      expect(a.toString(), contains('opfsWorker: sqlite_opfs_worker.js'));
    });
  });

  group('sqliteOpener arguments', () {
    test('web together with a flat web argument is an ArgumentError', () {
      expect(
        () => sqliteOpener(
          directory: '/tmp/unused',
          web: const SqliteWebOptions(),
          storagePrefix: 'x',
        ),
        throwsA(
          isA<ArgumentError>().having(
            (ArgumentError e) => e.name,
            'name',
            'web',
          ),
        ),
      );
    });

    test('pageCacheBytes together with pageCacheMb is an ArgumentError', () {
      expect(
        () => sqliteOpener(
          directory: '/tmp/unused',
          pageCacheBytes: 1024,
          pageCacheMb: 1,
        ),
        throwsA(
          isA<ArgumentError>().having(
            (ArgumentError e) => e.name,
            'name',
            'pageCacheMb',
          ),
        ),
      );
    });

    test('pageCacheBytes must be positive', () {
      expect(
        () => sqliteOpener(directory: '/tmp/unused', pageCacheBytes: 0),
        throwsA(
          isA<ArgumentError>().having(
            (ArgumentError e) => e.name,
            'name',
            'pageCacheBytes',
          ),
        ),
      );
    });

    test('web alone and pageCacheBytes alone are accepted', () {
      expect(
        sqliteOpener(
          directory: '/tmp/unused',
          pageCacheBytes: 1024,
          web: const SqliteWebOptions(),
        ),
        isNotNull,
      );
    });
  });

  test('the default constants name the files of setup_web', () {
    expect(defaultStoragePrefix, 'cloud_firestore_dart');
    expect(setupWebOpfsWorker, 'sqlite_opfs_worker.js');
    expect(defaultSqlite3Wasm, 'sqlite3.wasm');
  });

  test('a missing directory is an ArgumentError that names it', () {
    expect(
      () => sqliteOpener(),
      throwsA(
        isA<ArgumentError>().having(
          (ArgumentError e) => e.name,
          'name',
          'directory',
        ),
      ),
    );
  });
}
