import 'dart:io' show Directory, Platform;

import 'package:firebase_database_dart/firebase_database_dart.dart' as fs;
import 'package:firebase_database_dart/storage_engine.dart';
import 'package:firebase_database_dart_platform/src/firebase_database.dart';
import 'package:firebase_database_dart_sqlite/firebase_database_dart_sqlite.dart';
import 'package:path_provider/path_provider.dart';

/// The Dart VM: SQLite files in `firebase_database` under the application
/// support directory, null under `flutter test` (see
/// `defaultPersistenceFor`).
DatabasePersistenceFactory? defaultPersistenceFor() =>
    Platform.environment.containsKey('FLUTTER_TEST') ? null : _persistence;

/// What `sqlitePersistence(directory, cacheSizeBytes:)` makes, with the
/// directory found when the client opens its store, and one
/// [SqlitePersistence] per open.
fs.DatabasePersistence _persistence(int cacheSizeBytes) =>
    databasePersistence(
      opener: (PersistenceKey key, {fs.DatabaseLogger? logger}) async =>
          SqlitePersistence(await _directory()).open(key, logger: logger),
      cacheSizeBytes: cacheSizeBytes,
    );

/// The directory, once it was found. A failure to find it fails that open,
/// and the next client tries again.
Future<String>? _found;

Future<String> _directory() {
  final Future<String> finding = _found ??= _find();
  finding.then<void>(
    (String _) {},
    onError: (Object _) {
      if (identical(_found, finding)) {
        _found = null;
      }
    },
  );
  return finding;
}

Future<String> _find() async {
  final Directory support = await getApplicationSupportDirectory();
  return '${support.path}${Platform.pathSeparator}firebase_database';
}
