import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';

import 'native/sqlite_database.dart';
import 'web_options.dart';

/// The Dart VM and Flutter: SQLite files in [directory].
OpenDatabase platformSqliteOpener({
  required String? directory,
  required int? pageCacheKib,
  required SqliteWebOptions web,
}) {
  if (directory == null) {
    throw ArgumentError.value(
      directory,
      'directory',
      'is required on the Dart VM and Flutter: pass a directory of the app, '
          'for example the application support directory',
    );
  }
  return nativeSqliteOpener(directory, pageCacheKib: pageCacheKib);
}

/// The Dart VM and Flutter: each database in memory.
OpenDatabase platformSqliteMemoryOpener() => nativeSqliteMemoryOpener();
