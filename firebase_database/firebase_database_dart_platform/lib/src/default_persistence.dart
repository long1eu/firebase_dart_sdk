import 'package:firebase_database_dart_platform/src/default_persistence_stub.dart'
    if (dart.library.io) 'package:firebase_database_dart_platform/src/default_persistence_io.dart'
    as platform;
import 'package:firebase_database_dart_platform/src/firebase_database.dart';

/// The persistence when `FirebaseDatabaseDart.use` got no `persistenceFor`:
/// SQLite files (`firebase_database_dart_sqlite`) in `firebase_database`
/// under the application support directory on Android, iOS, macOS, Windows
/// and Linux, found when a client opens its store. Null (memory) on the web,
/// which `firebase_database_dart_sqlite` does not support, and under
/// `flutter test` (`FLUTTER_TEST` is set), where `path_provider` has no
/// implementation.
DatabasePersistenceFactory? defaultPersistenceFor() =>
    platform.defaultPersistenceFor();
