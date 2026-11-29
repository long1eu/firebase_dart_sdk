// The Web Lock of the browser opener: a cache that is open elsewhere. Needs
// sqlite3.wasm next to this file (see README.md), no emulator.
//
//   dart test -p chrome test/browser/lock_test.dart

@TestOn('browser')
library;

import 'dart:js_interop';

import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:cloud_firestore_dart_sqlite/cloud_firestore_dart_sqlite.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

Future<String?> missingWasm() async {
  try {
    final web.Response response = await web.window
        .fetch(Uri.base.resolve('sqlite3.wasm').toString().toJS)
        .toDart;
    return response.ok ? null : 'test/browser/sqlite3.wasm is missing';
  } catch (e) {
    return 'test/browser/sqlite3.wasm cannot be fetched: $e';
  }
}

void main() {
  test(
    'a cache open elsewhere fails with a SqliteCacheLockedException cause',
    () async {
      final String? skip = await missingWasm();
      if (skip != null) {
        markTestSkipped(skip);
        return;
      }
      final OpenDatabase open = sqliteOpener(
        web: SqliteWebOptions(
          storagePrefix: 'lock-test-${DateTime.now().microsecondsSinceEpoch}',
          lockTimeout: const Duration(milliseconds: 200),
        ),
      );
      final Database first = await open('cache', version: 1);
      addTearDown(first.close);

      await expectLater(
        open('cache', version: 1),
        throwsA(
          isA<FirestoreException>()
              .having(
                (FirestoreException e) => e.errorCode,
                'errorCode',
                FirestoreErrorCode.failedPrecondition,
              )
              .having(
                (FirestoreException e) => e.cause,
                'cause',
                isA<SqliteCacheLockedException>()
                    .having(
                      (SqliteCacheLockedException e) => e.name,
                      'name',
                      'cache',
                    )
                    .having(
                      (SqliteCacheLockedException e) => e.lockTimeout,
                      'lockTimeout',
                      const Duration(milliseconds: 200),
                    ),
              ),
        ),
      );
    },
  );
}
