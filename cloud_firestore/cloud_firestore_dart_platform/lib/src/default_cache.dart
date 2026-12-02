import 'package:cloud_firestore_dart/cloud_firestore_dart.dart' as fs;

import 'default_cache_stub.dart'
    if (dart.library.io) 'default_cache_io.dart'
    as platform;

/// The opener of the disk cache when `CloudFirestoreDart.use` got none:
/// SQLite files in `firestore` under the application support directory on
/// Android, iOS, macOS, Windows and Linux, found at the first open. Null (a
/// cache in memory) on the web, where SQLite needs the files that
/// `dart run cloud_firestore_dart_sqlite:setup_web` adds, and under
/// `flutter test` (`FLUTTER_TEST` is set), where `path_provider` has no
/// implementation.
fs.OpenDatabase? defaultOpenDatabase() => platform.defaultOpenDatabase();
