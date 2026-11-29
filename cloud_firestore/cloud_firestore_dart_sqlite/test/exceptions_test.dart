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
