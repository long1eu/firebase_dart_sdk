import 'package:firebase_database_dart/firebase_database_dart.dart';
import 'package:firebase_database_dart_sqlite/firebase_database_dart_sqlite.dart';

/// The SQLite cache of a Realtime Database client in [directory].
DatabasePersistence databasePersistence(String directory) =>
    sqlitePersistence(directory);
