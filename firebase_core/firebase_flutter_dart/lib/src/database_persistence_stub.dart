import 'package:firebase_database_dart/firebase_database_dart.dart';

/// Not reached: a browser has no cache directory, so its caches are in memory.
DatabasePersistence databasePersistence(String directory) =>
    throw UnsupportedError('The SQLite cache needs dart:io.');
