// The other process of test/two_processes_test.dart: a program of its own on the same cache
// directory.
//
//     dart run test/support/other_process.dart <directory> write <scope> <user|none> <key> <json>
//     dart run test/support/other_process.dart <directory> sign-in <scope> <user> <key> <json>
//
// `write` stores one entry. `sign-in` does what an instance does when <user> signs in (deletes
// the files of the other users of the scope) and then stores one entry for that user.

import 'dart:io';

import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart_sqlite/firebase_data_connect_dart_sqlite.dart';

void main(List<String> arguments) {
  final CacheStore store = sqliteCacheStore(arguments[0]);
  final String scope = arguments[2];
  final String? user = arguments[3] == 'none' ? null : arguments[3];
  if (arguments[1] == 'sign-in') {
    store.deleteOthers(scopeKey: scope, keepUserKey: user!);
  }
  store.open(scopeKey: scope, userKey: user, maxSizeBytes: 1024 * 1024)
    ..write(
      arguments[4],
      CacheEntry(
        dataJson: arguments[5],
        fetchedAtMs: DateTime.now().millisecondsSinceEpoch,
        writeId: 'other-process-$pid',
      ),
    )
    ..close();
  stdout.writeln('done');
}
