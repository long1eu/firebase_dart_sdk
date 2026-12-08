/// The query cache of `firebase_data_connect_dart` in SQLite files, on the Dart VM and in
/// Flutter (not on the web).
///
/// ```dart
/// final DataConnect dataConnect = DataConnect(
///   app,
///   connector: connector,
///   cache: CacheSettings(
///     maxAge: const Duration(minutes: 5),
///     store: sqliteCacheStore('/path/of/the/app/cache/data_connect'),
///   ),
/// );
/// ```
///
/// The files hold query results in clear text. See the README for what protects them and what
/// does not.
library;

export 'package:firebase_data_connect_dart_sqlite/src/sqlite_cache.dart'
    show clearSqliteCache, sqliteCacheStore;
