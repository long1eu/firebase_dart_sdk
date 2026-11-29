// The exceptions of the SQLite cache, in one library so that the root can be
// sealed. Each subtype has its own part file.

part 'sqlite_cache_locked_exception.dart';
part 'sqlite_opfs_exception.dart';
part 'sqlite_web_setup_exception.dart';

/// An error of the SQLite cache that this package reports: switch over it to
/// handle each kind.
///
/// ```dart
/// switch (error) {
///   case SqliteCacheLockedException():   // another tab has the cache
///   case SqliteWebSetupException():      // a mistake of the build
///   case SqliteOpfsException():          // SQLite failed in the OPFS worker
/// }
/// ```
///
/// A [SqliteCacheLockedException] reaches the app as the `cause` of a
/// `FirestoreException` with the code `failed-precondition`; the other two are
/// thrown as they are.
///
/// Adding a subtype is a breaking change and ships only in a major release.
sealed class SqliteCacheException implements Exception {
  const SqliteCacheException();

  /// What went wrong, for logs.
  String get message;
}
