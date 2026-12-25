import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart_sqlite/src/cache_files.dart';
import 'package:firebase_data_connect_dart_sqlite/src/posix_file_mode.dart';
import 'package:meta/meta.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

/// The oldest SQLite this store runs on: 3.24.0.
const int minimumSqliteVersionNumber = 3024000;

/// How long a statement waits for the lock of another connection before it fails.
const int busyTimeoutMs = 250;

/// How long an open waits for the lock of another connection before it fails.
///
/// Longer than [busyTimeoutMs]: a client whose cache could not be opened has none until it is
/// made again, while a read or write that fails is only lost. Another process holds the lock
/// for longer than a statement when it creates the file on a slow disk.
const int openBusyTimeoutMs = 2000;

/// `PRAGMA application_id` of a cache file: "FDCQ".
const int cacheApplicationId = 0x46444351;

/// `PRAGMA user_version` of a cache file. A file with another number, older or newer, is
/// deleted: a cache has nothing worth converting. Version 2 added the entities
/// (docs/data_connect_entity_cache.md, section 6).
const int cacheSchemaVersion = 2;

/// `meta.shape`: what the texts of a file hold. The entities hold plain scalars only. A file of
/// the unpublished shape before it, `entities`, also held lists and objects in them, which could
/// be those of another query; it is deleted and started empty.
const String _shape = 'shared-scalars';

/// A [CacheStore] in SQLite files of one directory, one file per scope and user.
///
/// The rules of a file, all checked at every [open]:
///
/// - the directory is created with mode 0700 when it is missing; one that exists and can be
///   written by its group or by others is refused (macOS and Linux);
/// - the directory and the file are never links;
/// - the file is created empty with mode 0600 before SQLite opens it (SQLite itself never
///   creates it), and the mode is set again on a file that exists; when that fails, as it does for a file of another account, the file
///   is refused (macOS and Linux);
/// - a file that is not a cache of this version, or is damaged, is deleted and started empty:
///   at [open], and at a later read or write that finds the damage.
///
/// A refusal is a [CacheStoreException]; the client then runs without a cache. Nothing is
/// logged here, and no exception text holds a path.
final class SqliteCacheStore implements CacheStore {
  /// A store in [directory].
  SqliteCacheStore(this.directory)
    : _enforceModes = PosixFileMode.platformHasModes,
      _fileMode = PosixFileMode.forCurrentPlatform(),
      _sqliteVersionNumber = null,
      _beforeSqliteOpens = null,
      _deleteFiles = CacheFiles.deleteWithSideFiles {
    if (directory.isEmpty) {
      throw ArgumentError.value(directory, 'directory', 'must not be empty');
    }
  }

  /// A store whose environment the tests choose: whether modes are enforced, what sets them,
  /// the SQLite version to assume, what deletes the file of a partition, and what runs between
  /// the checks of a file and SQLite opening it.
  @visibleForTesting
  SqliteCacheStore.forTesting(
    this.directory, {
    bool? enforceModes,
    PosixFileMode? fileMode,
    bool noFileMode = false,
    int? sqliteVersionNumber,
    bool Function(String path)? deleteFiles,
    void Function(String path)? beforeSqliteOpens,
  }) : _beforeSqliteOpens = beforeSqliteOpens,
       _enforceModes = enforceModes ?? PosixFileMode.platformHasModes,
       _fileMode = noFileMode
           ? null
           : fileMode ?? PosixFileMode.forCurrentPlatform(),
       _sqliteVersionNumber = sqliteVersionNumber,
       _deleteFiles = deleteFiles ?? CacheFiles.deleteWithSideFiles;

  /// The directory of the files.
  final String directory;
  final bool _enforceModes;
  final PosixFileMode? _fileMode;
  final int? _sqliteVersionNumber;
  final bool Function(String path) _deleteFiles;
  final void Function(String path)? _beforeSqliteOpens;

  @override
  int get defaultMaxSizeBytes => 64 * 1024 * 1024;

  @override
  CachePartition open({
    required String scopeKey,
    required String? userKey,
    required int maxSizeBytes,
  }) {
    final String name = CacheFiles.fileName(scopeKey, userKey);
    final int version =
        _sqliteVersionNumber ?? sqlite.sqlite3.version.versionNumber;
    if (version < minimumSqliteVersionNumber) {
      throw const CacheStoreException('SQLite is older than 3.24.0');
    }
    if (_enforceModes && _fileMode == null) {
      throw const CacheStoreException('file modes cannot be set');
    }
    final String path = CacheFiles.join(directory, name);
    return _SqlitePartition(
      _openChecked(path),
      path,
      maxSizeBytes,
      _deleteFiles,
      () => _openChecked(path),
    );
  }

  /// A connection to the cache file at [path], after every rule of the directory and the file
  /// was checked; any failure is a [CacheStoreException].
  sqlite.Database _openChecked(String path) {
    try {
      _prepareDirectory();
      for (int attempt = 0; ; attempt++) {
        _prepareFile(path);
        _beforeSqliteOpens?.call(path);
        // Never created by SQLite, which would give it the mode of the umask: when another
        // process deleted the file since the checks, this fails and there is no cache.
        final sqlite.Database db = sqlite.sqlite3.open(
          path,
          mode: sqlite.OpenMode.readWrite,
        );
        bool usable = false;
        try {
          usable = _setUp(db);
        } on sqlite.SqliteException catch (e) {
          if (!_isDamage(e)) {
            rethrow;
          }
        } finally {
          if (!usable) {
            _dispose(db);
          }
        }
        if (usable) {
          return db;
        }
        // Not a cache of this version, or damaged: deleted, never kept aside. A copy would hold
        // a user's data outside every rule of the cache.
        if (attempt > 0 || !_deleteFiles(path)) {
          throw const CacheStoreException(
            'a cache file that cannot be used could not be replaced',
          );
        }
      }
    } on sqlite.SqliteException catch (e) {
      throw _wrapped(e);
    } on FileSystemException catch (e) {
      throw CacheStoreException(
        'a file operation failed (OS error ${e.osError?.errorCode})',
      );
    }
  }

  @override
  void deleteOthers({required String scopeKey, required String? keepUserKey}) {
    _delete(CacheFiles.otherUsersOf(scopeKey, keepUserKey));
  }

  @override
  void deleteAll(String scopeKey) {
    _delete(CacheFiles.allOf(scopeKey));
  }

  void _delete(bool Function(String name) matches) {
    final int failures;
    try {
      failures = CacheFiles.deleteMatching(directory, matches);
    } on FileSystemException catch (e) {
      throw CacheStoreException(
        'the cache directory could not be listed '
        '(OS error ${e.osError?.errorCode})',
      );
    }
    if (failures > 0) {
      throw CacheStoreException('$failures cache files could not be deleted');
    }
  }

  void _prepareDirectory() {
    final String path = CacheFiles.trimmed(directory);
    FileSystemEntityType type = CacheFiles.typeOf(path);
    if (type == FileSystemEntityType.notFound) {
      Directory(path).createSync(recursive: true);
      type = CacheFiles.typeOf(path);
      if (type == FileSystemEntityType.directory &&
          _enforceModes &&
          !_fileMode!.setMode(path, PosixFileMode.privateDirectory)) {
        throw const CacheStoreException(
          'the mode of the cache directory could not be set',
        );
      }
    }
    if (type == FileSystemEntityType.link) {
      throw const CacheStoreException('the cache directory is a link');
    }
    if (type != FileSystemEntityType.directory) {
      throw const CacheStoreException('the cache directory is no directory');
    }
    if (_enforceModes &&
        PosixFileMode.permissionBits(path) &
                PosixFileMode.groupAndOtherWriteBits !=
            0) {
      throw const CacheStoreException(
        'the cache directory can be written by other users',
      );
    }
  }

  void _prepareFile(String path) {
    FileSystemEntityType type = CacheFiles.typeOf(path);
    bool created = false;
    if (type == FileSystemEntityType.notFound) {
      try {
        File(path).createSync(exclusive: true);
        created = true;
      } on FileSystemException {
        // Created by another process or isolate in the meantime; checked below like any file.
      }
      type = CacheFiles.typeOf(path);
    }
    if (type == FileSystemEntityType.link) {
      throw const CacheStoreException('the cache file is a link');
    }
    if (type != FileSystemEntityType.file) {
      throw const CacheStoreException('the cache file is no file');
    }
    // Always set, also when the bits are right: it fails for a file of another account.
    if (_enforceModes && !_fileMode!.setMode(path, PosixFileMode.privateFile)) {
      if (created) {
        CacheFiles.deleteFile(path);
      }
      throw const CacheStoreException(
        'the mode of the cache file could not be set',
      );
    }
  }

  /// Turns the write-ahead log on when the file does not have it yet.
  ///
  /// The change needs the file alone for a moment, and SQLite does not wait for that lock with
  /// the busy timeout: a second connection that opens the same new file gets "busy" at once. So
  /// the change is tried again for as long as the busy timeout. The mode belongs to the file:
  /// when another connection made the change in between, there is nothing left to do, and when
  /// the file stays busy it keeps its rollback journal, on which the cache works too (as it
  /// does on a file system without shared memory).
  static void _useWriteAheadLog(sqlite.Database db) {
    final Stopwatch waited = Stopwatch()..start();
    while (true) {
      try {
        final Object? mode = db.select('PRAGMA journal_mode').first.columnAt(0);
        if ('$mode'.toLowerCase() == 'wal') {
          return;
        }
        db.select('PRAGMA journal_mode = WAL');
        return;
      } on sqlite.SqliteException catch (e) {
        if (e.resultCode != sqlite.SqlError.SQLITE_BUSY &&
            e.resultCode != sqlite.SqlError.SQLITE_LOCKED) {
          rethrow;
        }
        if (waited.elapsedMilliseconds >= busyTimeoutMs) {
          return;
        }
        sleep(const Duration(milliseconds: 5));
      }
    }
  }

  /// Makes [db] a cache file when it is new. Returns false when it is the file of something
  /// else or of another version.
  ///
  /// The check and the first tables are one write transaction: a second process that opens the
  /// same new file waits and then finds a complete one.
  static bool _setUp(sqlite.Database db) {
    db.execute('PRAGMA busy_timeout = $openBusyTimeoutMs');
    db.execute('BEGIN IMMEDIATE');
    try {
      final int applicationId =
          db.select('PRAGMA application_id').first.columnAt(0) as int;
      final int userVersion =
          db.select('PRAGMA user_version').first.columnAt(0) as int;
      final int tables =
          db.select('SELECT count(*) FROM sqlite_master').first.columnAt(0)
              as int;
      if (applicationId == 0 && userVersion == 0 && tables == 0) {
        db
          ..execute('PRAGMA application_id = $cacheApplicationId')
          ..execute(
            'CREATE TABLE meta (key TEXT PRIMARY KEY NOT NULL, value) '
            'WITHOUT ROWID',
          )
          ..execute(
            'CREATE TABLE results ('
            'op_hash BLOB PRIMARY KEY NOT NULL, '
            'data TEXT NOT NULL, '
            'refs TEXT, '
            'fetched_at_ms INTEGER NOT NULL, '
            'size_bytes INTEGER NOT NULL, '
            'write_id TEXT NOT NULL)',
          )
          // The removal of old results and the total size read this index, not the data.
          ..execute(
            'CREATE INDEX results_by_age '
            'ON results (fetched_at_ms, size_bytes)',
          )
          ..execute(
            'CREATE TABLE entities ('
            'entity_hash BLOB PRIMARY KEY NOT NULL, '
            'data TEXT NOT NULL, '
            'size_bytes INTEGER NOT NULL, '
            'write_id TEXT NOT NULL)',
          )
          // Which results refer to which entities; kept by the partition, without foreign keys.
          ..execute(
            'CREATE TABLE result_entities ('
            'op_hash BLOB NOT NULL, '
            'entity_hash BLOB NOT NULL, '
            'PRIMARY KEY (op_hash, entity_hash)) WITHOUT ROWID',
          )
          ..execute(
            'CREATE INDEX result_entities_by_entity '
            'ON result_entities (entity_hash)',
          )
          ..execute("INSERT INTO meta (key, value) VALUES ('shape', '$_shape')")
          ..execute('PRAGMA user_version = $cacheSchemaVersion');
      } else if (applicationId != cacheApplicationId ||
          userVersion != cacheSchemaVersion ||
          !_hasShape(db)) {
        db.execute('ROLLBACK');
        return false;
      }
      db.execute('COMMIT');
    } on Object {
      _rollBack(db);
      rethrow;
    }
    _useWriteAheadLog(db);
    // A cache may lose its last writes in a power failure.
    db
      ..execute('PRAGMA synchronous = NORMAL')
      // Open: from here a statement blocks the isolate for a short time only.
      ..execute('PRAGMA busy_timeout = $busyTimeoutMs');
    return true;
  }
}

/// The tables of a cache file of this version and their columns.
const Map<String, Set<String>> _columns = <String, Set<String>>{
  'meta': <String>{'key', 'value'},
  'results': <String>{
    'op_hash',
    'data',
    'refs',
    'fetched_at_ms',
    'size_bytes',
    'write_id',
  },
  'entities': <String>{'entity_hash', 'data', 'size_bytes', 'write_id'},
  'result_entities': <String>{'op_hash', 'entity_hash'},
};

/// Whether [db], which says it is a cache of this version, has exactly the columns of its four
/// tables and `meta.shape` is [_shape]. A file without them is deleted like one of another
/// version; so is one whose tables cannot be read as these (SQLITE_ERROR).
bool _hasShape(sqlite.Database db) {
  try {
    for (final MapEntry<String, Set<String>> table in _columns.entries) {
      final Set<String> columns = <String>{
        for (final sqlite.Row column in db.select(
          'PRAGMA table_info(${table.key})',
        ))
          column['name'] as String,
      };
      if (columns.length != table.value.length ||
          !columns.containsAll(table.value)) {
        return false;
      }
    }
    final sqlite.ResultSet shape = db.select(
      "SELECT value FROM meta WHERE key = 'shape'",
    );
    return shape.length == 1 && shape.first.columnAt(0) == _shape;
  } on sqlite.SqliteException catch (e) {
    if (e.resultCode == sqlite.SqlError.SQLITE_ERROR) {
      return false;
    }
    rethrow;
  }
}

/// The partition in one file.
final class _SqlitePartition implements CachePartition {
  _SqlitePartition(
    this._db,
    this._path,
    this._maxSizeBytes,
    this._deleteFiles,
    this._openAgain,
  );

  /// Replaced when a damaged file is started again ([_startEmpty]).
  sqlite.Database _db;
  final String _path;
  final int _maxSizeBytes;
  final bool Function(String path) _deleteFiles;

  /// Opens the file of this partition as the store does, with every check of an open.
  final sqlite.Database Function() _openAgain;
  bool _closed = false;

  @override
  CacheEntry? read(String key) => _guarded(() {
    final sqlite.ResultSet rows = _db.select(
      'SELECT data, refs, fetched_at_ms, write_id FROM results '
      'WHERE op_hash = ?',
      <Object?>[_blobOf(key)],
    );
    if (rows.isEmpty) {
      return null;
    }
    final sqlite.Row row = rows.first;
    return CacheEntry(
      dataJson: row.columnAt(0) as String,
      refsJson: row.columnAt(1) as String?,
      fetchedAtMs: row.columnAt(2) as int,
      writeId: row.columnAt(3) as String,
    );
  });

  @override
  Map<String, StoredEntity> readEntities(List<String> keys) => _guarded(() {
    final Map<String, StoredEntity> entities = <String, StoredEntity>{};
    for (final String key in keys) {
      final sqlite.ResultSet rows = _db.select(
        'SELECT data, write_id FROM entities WHERE entity_hash = ?',
        <Object?>[_blobOf(key)],
      );
      if (rows.isNotEmpty) {
        entities[key] = (
          json: rows.first.columnAt(0) as String,
          writeId: rows.first.columnAt(1) as String,
        );
      }
    }
    return entities;
  });

  @override
  CacheWriteResult write(
    String key,
    CacheEntry entry, {
    Map<String, Map<String, Object?>> entities =
        const <String, Map<String, Object?>>{},
    Map<String, String> ownWriteIds = const <String, String>{},
  }) => _guarded(() {
    final Uint8List hash = _blobOf(key);
    final List<Uint8List> entityHashes = <Uint8List>[
      for (final String entityKey in entities.keys) _blobOf(entityKey),
    ];
    final List<String> removed = <String>[];
    final List<String> removedEntities = <String>[];
    final Set<String> changed = <String>{};
    _db.execute('BEGIN IMMEDIATE');
    try {
      final List<Uint8List> replaced = _unlink(hash);
      _db.execute(
        'INSERT OR REPLACE INTO results '
        '(op_hash, data, refs, fetched_at_ms, size_bytes, write_id) '
        'VALUES (?, ?, ?, ?, ?, ?)',
        <Object?>[
          hash,
          entry.dataJson,
          entry.refsJson,
          entry.fetchedAtMs,
          entry.sizeBytes,
          entry.writeId,
        ],
      );
      int i = 0;
      for (final MapEntry<String, Map<String, Object?>> entity
          in entities.entries) {
        final Uint8List entityHash = entityHashes[i++];
        _mergeEntity(
          entityHash,
          entity.value,
          entry.writeId,
          ownWriteIds[entity.key],
        );
        for (final sqlite.Row row in _db.select(
          'SELECT op_hash FROM result_entities WHERE entity_hash = ?',
          <Object?>[entityHash],
        )) {
          changed.add(_hexOf(row.columnAt(0) as Uint8List));
        }
        _db.execute(
          'INSERT OR IGNORE INTO result_entities (op_hash, entity_hash) '
          'VALUES (?, ?)',
          <Object?>[hash, entityHash],
        );
      }
      removedEntities.addAll(_dropUnreferenced(replaced));
      int size = _size();
      while (size > _maxSizeBytes) {
        // The result fetched longest ago, the new one excepted; among equals, the one stored
        // first.
        final sqlite.ResultSet oldest = _db.select(
          'SELECT op_hash FROM results WHERE op_hash != ? '
          'ORDER BY fetched_at_ms, rowid LIMIT 1',
          <Object?>[hash],
        );
        if (oldest.isEmpty) {
          break;
        }
        final Uint8List oldestHash = oldest.first.columnAt(0) as Uint8List;
        removedEntities.addAll(_deleteResult(oldestHash));
        removed.add(_hexOf(oldestHash));
        size = _size();
      }
      if (size > _maxSizeBytes) {
        // Only this result is left, and its entities still carry fields of the results removed:
        // they keep what this write brought, which no other result needs any more.
        int j = 0;
        for (final Map<String, Object?> fields in entities.values) {
          final String text = jsonEncode(fields);
          _db.execute(
            'UPDATE entities SET data = ?, size_bytes = ?, write_id = ? '
            'WHERE entity_hash = ?',
            <Object?>[text, text.length, entry.writeId, entityHashes[j++]],
          );
        }
      }
      _db.execute('COMMIT');
    } on Object {
      _rollBack(_db);
      rethrow;
    }
    changed
      ..remove(key)
      ..removeAll(removed);
    return (
      removed: removed,
      removedEntities: removedEntities,
      changed: changed.toList(),
    );
  });

  /// The size of the results and entities together.
  int _size() =>
      _db
              .select(
                'SELECT (SELECT coalesce(sum(size_bytes), 0) FROM results) + '
                '(SELECT coalesce(sum(size_bytes), 0) FROM entities)',
              )
              .first
              .columnAt(0)
          as int;

  /// Merges [fields] into the entity [entityHash], the new values over the old, as the write
  /// [writeId]; replaces it when its stored write id is not [own], the caller's last write of it.
  void _mergeEntity(
    Uint8List entityHash,
    Map<String, Object?> fields,
    String writeId,
    String? own,
  ) {
    final sqlite.ResultSet rows = _db.select(
      'SELECT data, write_id FROM entities WHERE entity_hash = ?',
      <Object?>[entityHash],
    );
    Map<String, Object?> merged = fields;
    if (rows.isNotEmpty && (own == null || rows.first.columnAt(1) == own)) {
      Object? old;
      try {
        old = jsonDecode(rows.first.columnAt(0) as String);
      } on FormatException {
        old = null;
      }
      if (old is Map<String, Object?>) {
        merged = <String, Object?>{...old, ...fields};
      }
    }
    final String text = jsonEncode(merged);
    _db.execute(
      'INSERT OR REPLACE INTO entities '
      '(entity_hash, data, size_bytes, write_id) VALUES (?, ?, ?, ?)',
      <Object?>[entityHash, text, text.length, writeId],
    );
  }

  /// Removes the links of the result [hash]; returns the entities it referred to.
  List<Uint8List> _unlink(Uint8List hash) {
    final List<Uint8List> entities = <Uint8List>[
      for (final sqlite.Row row in _db.select(
        'SELECT entity_hash FROM result_entities WHERE op_hash = ?',
        <Object?>[hash],
      ))
        row.columnAt(0) as Uint8List,
    ];
    _db.execute('DELETE FROM result_entities WHERE op_hash = ?', <Object?>[
      hash,
    ]);
    return entities;
  }

  /// Removes those of [entities] that no result refers to; returns their keys.
  List<String> _dropUnreferenced(List<Uint8List> entities) {
    final List<String> dropped = <String>[];
    for (final Uint8List entityHash in entities) {
      _db.execute(
        'DELETE FROM entities WHERE entity_hash = ? AND NOT EXISTS '
        '(SELECT 1 FROM result_entities WHERE entity_hash = ?)',
        <Object?>[entityHash, entityHash],
      );
      if (_db.updatedRows > 0) {
        dropped.add(_hexOf(entityHash));
      }
    }
    return dropped;
  }

  /// Removes the result [hash] and the entities only it referred to; returns their keys.
  List<String> _deleteResult(Uint8List hash) {
    final List<Uint8List> entities = _unlink(hash);
    _db.execute('DELETE FROM results WHERE op_hash = ?', <Object?>[hash]);
    return _dropUnreferenced(entities);
  }

  @override
  List<String> delete(String key) => _guarded(() {
    final Uint8List hash = _blobOf(key);
    _db.execute('BEGIN IMMEDIATE');
    try {
      final List<String> dropped = _deleteResult(hash);
      _db.execute('COMMIT');
      return dropped;
    } on Object {
      _rollBack(_db);
      rethrow;
    }
  });

  @override
  void clear() => _guarded(() {
    _db.execute('BEGIN IMMEDIATE');
    try {
      _db
        ..execute('DELETE FROM result_entities')
        ..execute('DELETE FROM entities')
        ..execute('DELETE FROM results');
      _db.execute('COMMIT');
    } on Object {
      _rollBack(_db);
      rethrow;
    }
  });

  @override
  void close() {
    if (!_closed) {
      _closed = true;
      _dispose(_db);
    }
  }

  @override
  void destroy() {
    close();
    if (_deleteFiles(_path)) {
      return;
    }
    // The file cannot be deleted (on Windows, while another handle has it open): its rows are
    // removed instead, and the log is cut so that they are not in it either.
    bool emptied = false;
    if (CacheFiles.typeOf(_path) == FileSystemEntityType.file) {
      try {
        final sqlite.Database db = sqlite.sqlite3.open(
          _path,
          mode: sqlite.OpenMode.readWrite,
        );
        try {
          db
            ..execute('PRAGMA busy_timeout = $busyTimeoutMs')
            ..execute('DELETE FROM result_entities')
            ..execute('DELETE FROM entities')
            ..execute('DELETE FROM results')
            ..select('PRAGMA wal_checkpoint(TRUNCATE)');
          emptied = true;
        } finally {
          _dispose(db);
        }
      } on sqlite.SqliteException {
        // Reported below.
      }
    }
    if (!_deleteFiles(_path)) {
      throw CacheStoreException(
        emptied
            ? 'a cache file could not be deleted; it was emptied'
            : 'a cache file could not be deleted or emptied',
      );
    }
  }

  T _guarded<T>(T Function() body) {
    if (_closed) {
      throw const CacheStoreException('the partition is closed');
    }
    try {
      return body();
    } on sqlite.SqliteException catch (e) {
      if (!_isDamage(e)) {
        throw _wrapped(e);
      }
    }
    // The file is damaged beyond what an open reads (its header and its list of tables), or
    // its log and index were deleted under it. It is the file of this identity alone, and a
    // cache has nothing worth repairing: it is started empty, and the operation runs once more.
    _startEmpty();
    try {
      return body();
    } on sqlite.SqliteException catch (e) {
      throw _wrapped(e);
    }
  }

  /// Deletes the file of this partition and opens it empty. When that fails the partition is
  /// closed, and the [CacheStoreException] says why.
  void _startEmpty() {
    _closed = true;
    _dispose(_db);
    if (!_deleteFiles(_path)) {
      throw const CacheStoreException(
        'a damaged cache file could not be replaced',
      );
    }
    _db = _openAgain();
    _closed = false;
  }
}

/// The 32 bytes of [key], 64 hexadecimal digits.
Uint8List _blobOf(String key) {
  if (key.length != 64) {
    throw const CacheStoreException('a key is not a SHA-256');
  }
  final Uint8List bytes = Uint8List(32);
  for (int i = 0; i < 32; i++) {
    final int? byte = int.tryParse(key.substring(2 * i, 2 * i + 2), radix: 16);
    if (byte == null) {
      throw const CacheStoreException('a key is not a SHA-256');
    }
    bytes[i] = byte;
  }
  return bytes;
}

String _hexOf(Uint8List bytes) => <String>[
  for (final int byte in bytes) byte.toRadixString(16).padLeft(2, '0'),
].join();

CacheStoreException _wrapped(sqlite.SqliteException e) =>
    CacheStoreException('SQLite result code ${e.resultCode}');

bool _isDamage(sqlite.SqliteException e) =>
    e.resultCode == sqlite.SqlError.SQLITE_CORRUPT ||
    e.resultCode == sqlite.SqlError.SQLITE_NOTADB;

void _rollBack(sqlite.Database db) {
  try {
    db.execute('ROLLBACK');
  } on sqlite.SqliteException {
    // No transaction is open any more.
  }
}

void _dispose(sqlite.Database db) {
  try {
    // ignore: deprecated_member_use
    db.dispose();
  } on sqlite.SqliteException {
    // Closing a file that is being given up.
  }
}
