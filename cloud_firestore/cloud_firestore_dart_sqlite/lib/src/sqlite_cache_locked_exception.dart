part of 'sqlite_cache_exception.dart';

/// The cache is open elsewhere: in a browser, in another tab (or in this one),
/// and it was not freed within the `lockTimeout` of `SqliteWebOptions`.
///
/// It is the `cause` of the `FirestoreException` with the code
/// `failed-precondition` that the first operation of the instance fails with.
/// `openWithMemoryFallback` falls back to a memory cache on it:
///
/// ```dart
/// on FirestoreException catch (e) {
///   if (e.cause is SqliteCacheLockedException) {
///     // Use a memory cache in this tab.
///   }
/// }
/// ```
///
/// Only reported in a browser, by `sqliteOpener`.
class SqliteCacheLockedException extends SqliteCacheException {
  /// The cache [name] (the database name Firestore passed to the opener) was
  /// still open elsewhere after [lockTimeout].
  const SqliteCacheLockedException({
    required this.name,
    required this.lockTimeout,
  });

  /// The name of the database, unique per app and Firestore database.
  final String name;

  /// How long the open waited for the cache to be freed.
  final Duration lockTimeout;

  @override
  String get message =>
      'The offline cache "$name" is already open in another tab (or in this '
      'one). It can only be used by one tab at a time: use a memory cache in '
      'this tab.';

  @override
  String toString() =>
      'SqliteCacheLockedException: $message (waited '
      '${lockTimeout.inMilliseconds} ms)';
}
