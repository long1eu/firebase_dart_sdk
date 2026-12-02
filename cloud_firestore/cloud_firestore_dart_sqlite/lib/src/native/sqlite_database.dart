// The `OpenDatabase` of cloud_firestore_dart on the Dart VM and in Flutter, on
// top of package:sqlite3. Moved from example/sqlite_database.dart of
// cloud_firestore_dart 0.1.1; the differences are listed in the CHANGELOG.

import 'dart:io';

import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

/// Returns an [OpenDatabase] that keeps the database files in [directory].
///
/// [pageCacheKib] sets SQLite's page cache of the connection, in KiB
/// (`PRAGMA cache_size`); SQLite's default is 2 MB. The cache is filled as
/// pages are read, up to that size, once per open cache. It mostly matters
/// when the operating system can't keep the database file in its own file
/// cache (a large cache on a device short of memory).
///
/// Which SQLite library is loaded is up to package:sqlite3: with 3.x the one
/// its build hook bundles, with 2.x its default lookup (see the README).
OpenDatabase nativeSqliteOpener(String directory, {int? pageCacheKib}) {
  return (
    String name, {
    int? version,
    OnConfigure? onConfigure,
    OnCreate? onCreate,
    OnVersionChange? onUpgrade,
    OnVersionChange? onDowngrade,
    OnOpen? onOpen,
  }) {
    // FirebaseFirestore passes a name that is unique per app and database, not a full
    // path. Where the file lives is up to the opener.
    final File file = File('$directory/$name.db');
    final bool isNew = !file.existsSync();
    file.parent.createSync(recursive: true);
    return _prepare(
      SqliteDatabase._(sqlite.sqlite3.open(file.path), file.path),
      isNew: isNew,
      pageCacheKib: pageCacheKib,
      version: version,
      onConfigure: onConfigure,
      onCreate: onCreate,
      onUpgrade: onUpgrade,
      onDowngrade: onDowngrade,
      onOpen: onOpen,
    );
  };
}

/// Returns an [OpenDatabase] that keeps each database in memory, gone when
/// the instance that opened it terminates. Its path is `:memory:<name>`.
OpenDatabase nativeSqliteMemoryOpener() {
  return (
    String name, {
    int? version,
    OnConfigure? onConfigure,
    OnCreate? onCreate,
    OnVersionChange? onUpgrade,
    OnVersionChange? onDowngrade,
    OnOpen? onOpen,
  }) => _prepare(
    _MemorySqliteDatabase(sqlite.sqlite3.openInMemory(), ':memory:$name'),
    isNew: true,
    pageCacheKib: null,
    version: version,
    onConfigure: onConfigure,
    onCreate: onCreate,
    onUpgrade: onUpgrade,
    onDowngrade: onDowngrade,
    onOpen: onOpen,
  );
}

/// Runs Firestore's setup on the new connection [db], and closes it when
/// that fails.
Future<Database> _prepare(
  SqliteDatabase db, {
  required bool isNew,
  required int? pageCacheKib,
  required int? version,
  required OnConfigure? onConfigure,
  required OnCreate? onCreate,
  required OnVersionChange? onUpgrade,
  required OnVersionChange? onDowngrade,
  required OnOpen? onOpen,
}) async {
  try {
    if (pageCacheKib != null) {
      // A negative value is a size in KiB, a positive one a number of pages.
      db._database.execute('PRAGMA cache_size = -$pageCacheKib');
    }
    // The callbacks run Firestore's schema setup and migrations. They must
    // be called in this order and awaited before the database is returned.
    await onConfigure?.call(db);

    final int wanted = version ?? 1;
    if (isNew) {
      await onCreate?.call(db, wanted);
    } else {
      final int current = db._database.userVersion;
      if (current < wanted) {
        await onUpgrade?.call(db, current, wanted);
      } else if (current > wanted) {
        await onDowngrade?.call(db, current, wanted);
      }
    }
    // The schema version is kept in `PRAGMA user_version`.
    db._database.userVersion = wanted;

    await onOpen?.call(db);
    return db;
  } catch (_) {
    db.close();
    rethrow;
  }
}

/// A database in memory: no other connection can open it, and there is no
/// file to delete when the persistence is cleared.
class _MemorySqliteDatabase extends SqliteDatabase
    implements ClearableDatabase, ExclusiveDatabase {
  _MemorySqliteDatabase(super.database, super.path) : super._();

  @override
  Future<void> clearStorage() async {}
}

/// One open SQLite connection on the Dart VM. FirebaseFirestore runs its own SQL
/// through it.
class SqliteDatabase implements Database {
  SqliteDatabase._(this._database, this.path);

  final sqlite.Database _database;

  /// The prepared statements of the last [_statementCacheSize] distinct queries, least recently used first. Preparing
  /// a statement is about 40 % of the SQLite time of a read of one document by key; Firestore runs the same few
  /// statements again and again. Finalized on [close].
  final Map<String, sqlite.PreparedStatement> _statements =
      <String, sqlite.PreparedStatement>{};
  static const int _statementCacheSize = 64;

  /// The path of the database file. `FirebaseFirestore.clearPersistence` deletes this
  /// file (and its `-journal`, `-wal` and `-shm` side files).
  @override
  final String path;

  @override
  Future<void> execute(String statement, [List<Object?>? arguments]) async {
    _run(() => _write(statement, arguments ?? const <Object?>[]));
  }

  /// Runs a statement that returns no rows. Only statements with arguments go through the
  /// cache: they are single INSERT, UPDATE and DELETE statements run again and again, and
  /// `Database.execute` prepares those with `checkNoTail` as well. Without arguments it
  /// runs `sqlite3_exec` as before, which takes several statements at once and serves the
  /// one-off DDL, PRAGMA and transaction control statements that are not worth keeping.
  void _write(String sql, List<Object?> arguments) {
    if (arguments.isEmpty) {
      _database.execute(sql);
    } else {
      _cached(sql, (sqlite.PreparedStatement s) => s.execute(arguments));
    }
  }

  @override
  Future<List<Map<String, dynamic>>> query(
    String statement, [
    List<Object?>? arguments,
  ]) async {
    final sqlite.ResultSet rows = _run(
      () => _select(statement, arguments ?? const <Object?>[]),
    );
    return <Map<String, dynamic>>[
      for (final sqlite.Row row in rows) Map<String, dynamic>.of(row),
    ];
  }

  sqlite.ResultSet _select(String sql, List<Object?> arguments) {
    return _cached(sql, (sqlite.PreparedStatement s) => s.select(arguments));
  }

  /// Runs [run] on the cached prepared statement of [sql], preparing it first if needed.
  T _cached<T>(String sql, T Function(sqlite.PreparedStatement) run) {
    sqlite.PreparedStatement? statement = _statements.remove(sql);
    // `checkNoTail` as `Database.select` of sqlite3 3.x.
    statement ??= _database.prepare(sql, persistent: true, checkNoTail: true);
    try {
      final T result = run(statement);
      // Most recently used last.
      _statements[sql] = statement;
      if (_statements.length > _statementCacheSize) {
        final String oldest = _statements.keys.first;
        // ignore: deprecated_member_use
        _statements.remove(oldest)!.dispose();
      }
      return result;
    } catch (_) {
      // Not kept after an error, so that a statement is never reused in an unknown state.
      // ignore: deprecated_member_use
      statement.dispose();
      rethrow;
    }
  }

  /// Runs a DELETE and returns the number of rows it removed.
  @override
  Future<int> delete(String statement, [List<Object?>? arguments]) async {
    _run(() => _write(statement, arguments ?? const <Object?>[]));
    // `sqlite3_changes`: the rows changed by the last statement that finished on the
    // connection, whether it ran prepared or through `sqlite3_exec`.
    return _database.updatedRows;
  }

  /// Reports the errors that may go away on their own as a
  /// [TransientDatabaseException]: another connection holds the lock (also
  /// after Firestore's busy timeout), an I/O error, a full disk. SQLite does
  /// not keep a statement or a transaction that failed with one of these
  /// (FirebaseFirestore rolls the transaction back), so FirebaseFirestore can go offline and
  /// try again later. Every other error is fatal for the operation.
  static T _run<T>(T Function() statement) {
    try {
      return statement();
    } on sqlite.SqliteException catch (e) {
      switch (e.resultCode) {
        case sqlite.SqlError.SQLITE_BUSY:
        case sqlite.SqlError.SQLITE_LOCKED:
        case sqlite.SqlError.SQLITE_IOERR:
        case sqlite.SqlError.SQLITE_FULL:
          throw TransientDatabaseException(e.message, e);
        default:
          rethrow;
      }
    }
  }

  // `dispose()` is the only way to close a database or a statement in sqlite3
  // 2.x; 3.x adds `close()` and deprecates `dispose()`, which still works
  // there.
  @override
  void close() {
    for (final sqlite.PreparedStatement statement in _statements.values) {
      // ignore: deprecated_member_use
      statement.dispose();
    }
    _statements.clear();
    // ignore: deprecated_member_use
    _database.dispose();
  }
}
