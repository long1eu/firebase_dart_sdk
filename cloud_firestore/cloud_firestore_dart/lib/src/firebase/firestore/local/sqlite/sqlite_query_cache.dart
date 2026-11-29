// File created by
// Lung Razvan <long1eu>
// on 21/09/2018

part of 'sqlite_persistence.dart';

/// Cached Queries backed by SQLite.
class SQLiteQueryCache implements QueryCache {
  /// Creates the cache over [_db], which holds the `targets` and `target_globals` tables; [_localSerializer] converts
  /// the stored targets.
  SQLiteQueryCache(this._db, this._localSerializer);

  final SQLitePersistence _db;
  final LocalSerializer _localSerializer;

  late int _lastListenSequenceNumber;

  @override
  late int highestTargetId;

  @override
  SnapshotVersion lastRemoteSnapshotVersion = SnapshotVersion.none;

  @override
  late int targetCount;

  /// Loads the global target metadata (highest target id, highest sequence number, last snapshot version, target count)
  /// from the single row of `target_globals`.
  Future<void> start() async {
    // Store exactly one row in the table. If the row exists at all, it's the global metadata.
    final List<Map<String, dynamic>> result = await _db.query(
      // @formatter:off
      '''
          SELECT highest_target_id,
                 highest_listen_sequence_number,
                 last_remote_snapshot_version_seconds,
                 last_remote_snapshot_version_nanos,
                 target_count
          FROM target_globals
          LIMIT 1;
        ''',
      // @formatter:on
    );
    hardAssert(result.isNotEmpty, 'Missing target_globals entry');

    final Map<String, dynamic> row = result.first;

    // Columns may be NULL in databases touched by older SDK versions: default to 0 (Java's getInt does the same).
    highestTargetId = (row['highest_target_id'] as int?) ?? 0;
    _lastListenSequenceNumber =
        (row['highest_listen_sequence_number'] as int?) ?? 0;
    lastRemoteSnapshotVersion = SnapshotVersion(
      Timestamp(
        (row['last_remote_snapshot_version_seconds'] as int?) ?? 0,
        (row['last_remote_snapshot_version_nanos'] as int?) ?? 0,
      ),
    );
    targetCount = (row['target_count'] as int?) ?? 0;
  }

  @override
  int get highestListenSequenceNumber => _lastListenSequenceNumber;

  @override
  Future<void> forEachTarget(Consumer<QueryData> consumer) async {
    final List<Map<String, dynamic>> result = await _db.query(
      // @formatter:off
      '''
          SELECT target_proto
          FROM targets;
        ''',
      // @formatter:on
    );

    for (final Map<String, dynamic> row in result) {
      final Uint8List targetProto = row['target_proto'];
      final QueryData queryData = _decodeQueryData(targetProto);
      consumer(queryData);
    }
  }

  @override
  Future<void> setLastRemoteSnapshotVersion(
    SnapshotVersion snapshotVersion,
  ) async {
    lastRemoteSnapshotVersion = snapshotVersion;
    await _writeMetadata();
  }

  Future<void> _saveQueryData(QueryData queryData) async {
    final int targetId = queryData.targetId;
    final String canonicalId = queryData.target.canonicalId;
    final Timestamp version = queryData.snapshotVersion.timestamp;

    final proto.Target targetProto = _localSerializer.encodeQueryData(
      queryData,
    );

    await _db.execute(
      // @formatter:off
      '''
          INSERT
          OR REPLACE INTO targets (target_id,
                                   canonical_id,
                                   snapshot_version_seconds,
                                   snapshot_version_nanos,
                                   resume_token,
                                   last_listen_sequence_number,
                                   target_proto)
          VALUES (?, ?, ?, ?, ?, ?, ?);        
        ''',
      // @formatter:on
      <dynamic>[
        targetId,
        canonicalId,
        version.seconds,
        version.nanoseconds,
        queryData.resumeToken,
        queryData.sequenceNumber,
        targetProto.writeToBuffer(),
      ],
    );
  }

  bool _updateMetadata(QueryData queryData) {
    bool wasUpdated = false;

    if (queryData.targetId > highestTargetId) {
      highestTargetId = queryData.targetId;
      wasUpdated = true;
    }

    if (queryData.sequenceNumber > _lastListenSequenceNumber) {
      _lastListenSequenceNumber = queryData.sequenceNumber;
      wasUpdated = true;
    }

    return wasUpdated;
  }

  @override
  Future<void> addQueryData(QueryData queryData) async {
    await _saveQueryData(queryData);
    // PORTING NOTE: The query_targets index is maintained by SQLite.
    _updateMetadata(queryData);
    targetCount++;
    await _writeMetadata();
  }

  @override
  Future<void> updateQueryData(QueryData queryData) async {
    await _saveQueryData(queryData);

    if (_updateMetadata(queryData)) {
      await _writeMetadata();
    }
  }

  Future<void> _writeMetadata() async {
    await _db.execute(
      // @formatter:off
      '''
          UPDATE target_globals
          SET highest_target_id                    = ?,
              highest_listen_sequence_number       = ?,
              last_remote_snapshot_version_seconds = ?,
              last_remote_snapshot_version_nanos   = ?,
              target_count                         = ?;                  
        ''',
      // @formatter:on
      <dynamic>[
        highestTargetId,
        _lastListenSequenceNumber,
        lastRemoteSnapshotVersion.timestamp.seconds,
        lastRemoteSnapshotVersion.timestamp.nanoseconds,
        targetCount,
      ],
    );
  }

  Future<void> _removeTarget(int targetId) async {
    await _removeMatchingKeysForTargetId(targetId);
    await _db.execute(
      // @formatter:off
      '''
          DELETE
          FROM targets
          WHERE target_id = ?;
        ''',
      // @formatter:on
      <int>[targetId],
    );
    targetCount--;
  }

  @override
  Future<void> removeQueryData(QueryData queryData) async {
    final int targetId = queryData.targetId;
    await _removeTarget(targetId);
    await _writeMetadata();
  }

  /// Drops any targets with sequence number less than or equal to the upper bound, excepting those present in
  /// [activeTargetIds]. Document associations for the removed targets are also removed. Returns the number of targets
  /// removed.
  Future<int> removeQueries(int upperBound, Set<int> activeTargetIds) async {
    int count = 0;
    // SQLite has a max sql statement size, so there is technically a possibility that including a an IN clause in this
    // query to filter [activeTargetIds] could overflow. Rather than deal with that, we filter out live targets from the
    // result set.

    final List<Map<String, dynamic>> result = await _db.query(
      // @formatter:off
      '''
          SELECT target_id
          FROM targets
          WHERE last_listen_sequence_number <= ?;
        ''',
      // @formatter:on
      <int>[upperBound],
    );

    for (final Map<String, dynamic> row in result) {
      final int targetId = row['target_id'];
      if (!activeTargetIds.contains(targetId)) {
        await _removeTarget(targetId);
        count++;
      }
    }

    await _writeMetadata();
    return count;
  }

  @override
  Future<QueryData?> getQueryData(Target target) async {
    // Querying the targets table by canonical_id may yield more than one result because canonical_id values are not
    // required to be unique per target. This query depends on the query_targets index to be efficient.
    final String canonicalId = target.canonicalId;

    final List<Map<String, dynamic>> result = await _db.query(
      // @formatter:off
      '''
          SELECT target_proto
          FROM targets
          WHERE canonical_id = ?;
        ''',
      // @formatter:on
      <String>[canonicalId],
    );

    QueryData? data;
    for (final Map<String, dynamic> row in result) {
      // TODO(long1eu): break out early if found.
      final QueryData found = _decodeQueryData(row['target_proto']);

      // After finding a potential match, check that the query is actually equal to the requested target.
      if (target == found.target) {
        data = found;
      }
    }

    return data;
  }

  QueryData _decodeQueryData(List<int> bytes) {
    return _localSerializer.decodeQueryData(
      parseStoredProto('TargetData', () => proto.Target.fromBuffer(bytes)),
    );
  }

  // Matching key tracking

  @override
  Future<void> addMatchingKeys(
    ImmutableSortedSet<DocumentKey> keys,
    int targetId,
  ) async {
    // PORTING NOTE: The reverse index (document_targets) is maintained by SQLite.
    //
    // When updates come in we treat those as added keys, which means these inserts won't necessarily be unique between
    // invocations. This INSERT statement uses the IGNORE conflict resolution strategy to avoid failing on any attempts
    // to add duplicate entries. This works because there's no additional information in the row. If we want to track
    // additional data this will probably need to become INSERT OR REPLACE instead.
    const String statement =
        // @formatter:off
        '''
          INSERT
          OR IGNORE INTO target_documents (target_id, path)
          VALUES (?, ?);
        '''
    // @formatter:on
    ;

    final ReferenceDelegate delegate = _db.referenceDelegate;
    for (final DocumentKey key in keys) {
      final String path = EncodedPath.encode(key.path);
      await _db.execute(statement, <dynamic>[targetId, path]);
      await delegate.addReference(key);
    }
  }

  @override
  Future<void> removeMatchingKeys(
    ImmutableSortedSet<DocumentKey> keys,
    int targetId,
  ) async {
    // PORTING NOTE: The reverse index (document_targets) is maintained by SQLite.
    const String statement =
        // @formatter:off
        '''
          DELETE
          FROM target_documents
          WHERE target_id = ?
            AND path = ?;
        ''';
    // @formatter:on

    final ReferenceDelegate delegate = _db.referenceDelegate;
    for (final DocumentKey key in keys) {
      final String path = EncodedPath.encode(key.path);
      await _db.execute(statement, <dynamic>[targetId, path]);
      await delegate.removeReference(key);
    }
  }

  @override
  Future<void> removeMatchingKeysForTargetId(int targetId) {
    return _removeMatchingKeysForTargetId(targetId);
  }

  Future<void> _removeMatchingKeysForTargetId(int targetId) async {
    await _db.execute(
      // @formatter:off
      '''
          DELETE
          FROM target_documents
          WHERE target_id = ?;
        ''',
      // @formatter:on
      <int>[targetId],
    );
  }

  @override
  Future<ImmutableSortedSet<DocumentKey>> getMatchingKeysForTargetId(
    int targetId,
  ) async {
    final List<Map<String, dynamic>> result = await _db.query(
      // @formatter:off
      '''
          SELECT path
          FROM target_documents
          WHERE target_id = ?;
        ''',
      // @formatter:on
      <int>[targetId],
    );

    // Build the set in one go: inserting the keys one by one is several times slower for large targets.
    return ImmutableSortedSet<DocumentKey>(<DocumentKey>[
      for (final Map<String, dynamic> row in result)
        DocumentKey.fromPath(EncodedPath.decodeResourcePath(row['path'])),
    ], DocumentKey.comparator);
  }

  @override
  Future<bool> containsKey(DocumentKey key) async {
    final String path = EncodedPath.encode(key.path);

    final List<Map<String, dynamic>> result = await _db.query(
      // @formatter:off
      '''
          SELECT target_id
          FROM target_documents
          WHERE path = ?
          AND target_id != 0
          LIMIT 1;
        ''',
      // @formatter:on
      <String>[path],
    );

    return result.isNotEmpty;
  }
}
