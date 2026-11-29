// File created by
// Lung Razvan <long1eu>
// on 21/09/2018

part of 'sqlite_persistence.dart';

/// A mutation queue for a specific user, backed by SQLite.
class SQLiteMutationQueue implements MutationQueue {
  /// Creates a mutation queue for the given user, in the SQLite database wrapped by the persistence interface.
  SQLiteMutationQueue(this.db, this.serializer, this._statsCollector, User user)
    : uid = user.uid ?? '',
      _lastStreamToken = Uint8List(0);

  /// The persistence whose database holds the queue of one user, in the `mutation_queues` and `mutations` tables.
  final SQLitePersistence db;

  /// Decodes and encodes the stored protobuf of each batch; the same serializer as the other SQLite caches.
  final LocalSerializer serializer;
  final StatsCollector _statsCollector;

  /// The normalized uid (e.g. null => '') used in the uid column.
  final String uid;

  /// Next value to use when assigning sequential IDs to each mutation batch.
  ///
  /// NOTE: Another connection may add batches as well, so this is only valid inside a transaction: the persistence
  /// calls [_refresh] at the start of a transaction when another connection has committed since.
  late int _nextBatchId;

  /// A stream token that was previously sent by the server.
  ///
  /// See `StreamingWriteRequest` in datastore.proto for more details about usage.
  ///
  /// After sending this token, earlier tokens may not be used anymore so only a single stream token is retained.
  Uint8List _lastStreamToken;

  // MutationQueue implementation

  bool _started = false;

  /// The number of rows of this user in `mutations`, or null when it must be counted again. Counted once with
  /// [getMutationBatchCount] and then kept up to date by [addMutationBatch] and [removeMutationBatch]; forgotten when
  /// another connection committed (see [_refresh]) and when a transaction of this client rolled back (see
  /// [_forgetBatchCount]), since this client then does not know the rows.
  int? _batchCount;

  /// Forgets [_batchCount], after a transaction that may have changed it rolled back.
  void _forgetBatchCount() {
    _batchCount = null;
  }

  /// Reads the next batch id and the stream token again, after another connection changed the database.
  Future<void> _refresh() async {
    _batchCount = null;
    if (_started) {
      await start();
    }
  }

  @override
  Future<void> start() async {
    _started = true;
    await _loadNextBatchIdAcrossAllUsers();
    final List<Map<String, dynamic>> result = await db.query(
      // @formatter:off
      '''
          SELECT last_stream_token
          FROM mutation_queues
          WHERE uid = ?;
        ''',
      // @formatter:on
      <String>[uid],
    );

    if (result.isNotEmpty) {
      final Map<String, dynamic> row = result.first;
      final Uint8List lastStreamToken =
          (row['last_stream_token'] as Uint8List?) ?? Uint8List(0);
      _lastStreamToken = lastStreamToken;
    }

    if (result.isEmpty) {
      // Ensure we write a default entry in mutation_queues since [loadNextBatchIdAcrossAllUsers] depends upon every
      // queue having an entry.
      await _writeMutationQueueMetadata();
    }
  }

  /// Returns one larger than the largest batch ID that has been stored. If there are no mutations returns 0. Note that
  /// batch IDs are global.
  Future<void> _loadNextBatchIdAcrossAllUsers() async {
    // The dependent query below turned out to be ~500x faster than any other technique, given just the primary key
    // index on (uid, batch_id).
    //
    // naive: SELECT MAX(batch_id) FROM mutations
    // group: SELECT uid, MAX(batch_id) FROM mutations GROUP BY uid
    // join:  SELECT q.uid, MAX(b.batch_id) FROM mutation_queues q, mutations b WHERE q.uid = b.uid
    //
    // Given 1E9 mutations divvied up among 10 queues, timings looked like this:
    //
    // method       seconds
    // join:        0.3187
    // group_max:   0.1985
    // naive_scan:  0.1041
    // dependent:   0.0002

    final List<String> uids = <String>[];
    final List<Map<String, dynamic>> uidsRows = await db.query(
      // @formatter:off
      '''
          SELECT uid
          FROM mutation_queues;
        ''',
      // @formatter:on
    );

    for (final Map<String, dynamic> row in uidsRows) {
      uids.add(row['uid']);
    }

    _nextBatchId = 0;
    for (final String uid in uids) {
      final List<Map<String, dynamic>> result = await db.query(
        // @formatter:off
        '''
            SELECT MAX(batch_id)
            FROM mutations
            WHERE uid = ?;
          ''',
        // @formatter:on
        <String>[uid],
      );

      for (final Map<String, dynamic> row in result) {
        final int? batchId = row['MAX(batch_id)'];
        _nextBatchId = batchId == null
            ? _nextBatchId
            : max(_nextBatchId, batchId);
      }
    }

    _nextBatchId += 1;
  }

  @override
  Future<bool> isEmpty() async {
    return (await db.query(
      // @formatter:off
      '''
          SELECT batch_id
          FROM mutations
          WHERE uid = ?
          LIMIT 1;
        ''',
      // @formatter:on
      <String>[uid],
    )).isEmpty;
  }

  /// One query on the primary key `(uid, batch_id)` the first time (it reads the keys of the index, not the batches),
  /// and no query after that while only this client changes the queue.
  @override
  Future<int> getMutationBatchCount() async {
    return _batchCount ??=
        (await db.query(
              'SELECT COUNT(*) AS count FROM mutations WHERE uid = ?',
              <String>[uid],
            )).first['count']
            as int;
  }

  @override
  Future<int> getHighestUnacknowledgedBatchId({
    bool skipOtherClients = false,
  }) async {
    final List<Map<String, dynamic>> result = await db.query(
      'SELECT IFNULL(MAX(batch_id), ?) AS highest FROM mutations WHERE uid = ?'
      '${_skips(skipOtherClients) ? ' AND $_sendableByThisClient' : ''}',
      <Object?>[
        MutationBatch.unknown,
        uid,
        if (_skips(skipOtherClients)) ..._sendableByThisClientArguments(),
      ],
    );
    return result.first['highest'] as int;
  }

  /// Whether batches of other clients are left out: not when this client has the database to itself (see
  /// [ExclusiveDatabase]). The clients that wrote them are gone then, whenever they last refreshed their metadata: a
  /// page that was reloaded did so a moment ago.
  bool _skips(bool skipOtherClients) =>
      skipOtherClients && !db.hasExclusiveAccess;

  /// The condition on a row of `mutations` that this client sends the batch: the batch has no owner (written before
  /// schema 18), this client wrote it, or its owner is gone (it has no row in `clients` that it refreshed within
  /// [SQLiteClientMetadata.maxBatchOwnerAgeMs]; a client that terminates removes its row at once).
  ///
  /// PORTING NOTE: the JS SDK sends the batches of all clients from the primary and tells the client that wrote one its
  /// result through the shared client state. The clients of a SQLite cache do not share that state yet, so the client
  /// that wrote a batch would never learn its result: it keeps its batches until it is primary itself.
  static const String _sendableByThisClient =
      '(client_id IS NULL OR client_id = ? OR NOT EXISTS ('
      'SELECT 1 FROM clients WHERE clients.client_id = mutations.client_id '
      'AND clients.update_time_ms >= ? AND clients.update_time_ms <= ?))';

  List<Object?> _sendableByThisClientArguments() {
    final SQLiteClientMetadata metadata = db.clientMetadata;
    final int now = metadata._clock();
    return <Object?>[
      metadata.clientId,
      now - SQLiteClientMetadata.batchOwnerAgeMs,
      now,
    ];
  }

  @override
  Future<void> acknowledgeBatch(
    MutationBatch batch,
    Uint8List streamToken,
  ) async {
    _lastStreamToken = checkNotNull(streamToken);
    await _writeMutationQueueMetadata();
  }

  @override
  Uint8List get lastStreamToken => _lastStreamToken;

  @override
  Future<void> setLastStreamToken(Uint8List streamToken) async {
    _lastStreamToken = checkNotNull(streamToken);
    await _writeMutationQueueMetadata();
  }

  Future<void> _writeMutationQueueMetadata() async {
    await db.execute(
      // @formatter:off
      '''
        INSERT
        OR REPLACE INTO mutation_queues (uid, last_acknowledged_batch_id, last_stream_token)
        VALUES (?, ?, ?);
        ''',
      // @formatter:on
      <dynamic>[uid, -1, _lastStreamToken],
    );
  }

  @override
  Future<MutationBatch> addMutationBatch(
    Timestamp localWriteTime,
    List<Mutation> baseMutations,
    List<Mutation> mutations,
  ) async {
    final int batchId = _nextBatchId;
    _nextBatchId += 1;

    final MutationBatch batch = MutationBatch(
      batchId: batchId,
      localWriteTime: localWriteTime,
      baseMutations: baseMutations,
      mutations: mutations,
    );
    final GeneratedMessage proto = serializer.encodeMutationBatch(batch);

    await db.execute(
      // @formatter:off
      '''
          INSERT INTO mutations (uid, batch_id, mutations, client_id)
          VALUES (?, ?, ?, ?);
        ''',
      // @formatter:on
      <dynamic>[
        uid,
        batchId,
        proto.writeToBuffer(),
        db.clientMetadata.clientId,
      ],
    );
    final int? batchCount = _batchCount;
    if (batchCount != null) {
      _batchCount = batchCount + 1;
    }

    // PORTING NOTE: Unlike LevelDB, these entries must be unique. Since [user]
    // and [batchId] are fixed within this function body, it's enough to track
    // unique keys added in this batch.
    final Set<DocumentKey> inserted = <DocumentKey>{};

    const String statement =
        // @formatter:off
        '''
        INSERT INTO document_mutations (uid, path, batch_id) 
        VALUES (?, ?, ?);
        ''';
    // @formatter:on

    for (final Mutation mutation in mutations) {
      final DocumentKey key = mutation.key;
      if (!inserted.add(key)) {
        continue;
      }

      final String path = EncodedPath.encode(key.path);
      await db.execute(statement, <dynamic>[uid, path, batchId]);
      await db.indexManager.addToCollectionParentIndex(key.path.popLast());
    }

    _statsCollector.recordRowsWritten(MutationQueue.statsTag, mutations.length);
    return batch;
  }

  @override
  Future<MutationBatch?> lookupMutationBatch(int batchId) async {
    _statsCollector.recordRowsRead(MutationQueue.statsTag, 1);
    final List<Map<String, dynamic>> result = await db.query(
      // @formatter:off
      '''
          SELECT mutations
          FROM mutations
          WHERE uid = ?
            AND batch_id = ?;
        ''',
      // @formatter:on
      <dynamic>[uid, batchId],
    );

    if (result.isNotEmpty) {
      return decodeMutationBatch(result.first['mutations']);
    } else {
      return null;
    }
  }

  @override
  Future<MutationBatch?> getNextMutationBatchAfterBatchId(
    int batchId, {
    bool skipOtherClients = false,
  }) async {
    _statsCollector.recordRowsRead(MutationQueue.statsTag, 1);
    final int nextBatchId = batchId + 1;

    final List<Map<String, dynamic>> result = await db.query(
      'SELECT mutations FROM mutations WHERE uid = ? AND batch_id >= ?'
      '${_skips(skipOtherClients) ? ' AND $_sendableByThisClient' : ''} '
      'ORDER BY batch_id ASC LIMIT 1',
      <Object?>[
        uid,
        nextBatchId,
        if (_skips(skipOtherClients)) ..._sendableByThisClientArguments(),
      ],
    );

    if (result.isNotEmpty) {
      return decodeMutationBatch(result.first['mutations']);
    } else {
      return null;
    }
  }

  @override
  Future<List<MutationBatch>> getAllMutationBatches() async {
    final List<MutationBatch> result = <MutationBatch>[];
    final List<Map<String, dynamic>> rows = await db.query(
      // @formatter:off
      '''
          SELECT mutations
          FROM mutations
          WHERE uid = ?
          ORDER BY batch_id ASC;
        ''',
      // @formatter:on
      <dynamic>[uid],
    );

    for (final Map<String, dynamic> row in rows) {
      result.add(decodeMutationBatch(row['mutations']));
    }

    _statsCollector.recordRowsRead(MutationQueue.statsTag, rows.length);
    return result;
  }

  @override
  Future<List<MutationBatch>> getAllMutationBatchesAffectingDocumentKey(
    DocumentKey documentKey,
  ) async {
    final String path = EncodedPath.encode(documentKey.path);

    final List<MutationBatch> result = <MutationBatch>[];
    final List<Map<String, dynamic>> rows = await db.query(
      // @formatter:off
      '''
          SELECT m.mutations
          FROM document_mutations dm,
               mutations m
          WHERE dm.uid = ?
            AND dm.path = ?
            AND dm.uid = m.uid
            AND dm.batch_id = m.batch_id
          ORDER BY dm.batch_id;
        ''',
      // @formatter:on
      <String>[uid, path],
    );

    for (final Map<String, dynamic> row in rows) {
      result.add(decodeMutationBatch(row['mutations']));
    }

    _statsCollector.recordRowsRead(MutationQueue.statsTag, rows.length);
    return result;
  }

  @override
  Future<MutationBatch?> getNewestMutationBatchAffectingDocumentKey(
    DocumentKey documentKey, {
    int? beforeBatchId,
  }) async {
    _statsCollector.recordRowsRead(MutationQueue.statsTag, 1);
    // A seek on the primary key (uid, path, batch_id) of document_mutations.
    final List<Map<String, dynamic>> rows = await db.query(
      'SELECT m.mutations FROM document_mutations dm, mutations m '
      'WHERE dm.uid = ? AND dm.path = ? '
      '${beforeBatchId == null ? '' : 'AND dm.batch_id < ? '}'
      'AND dm.uid = m.uid AND dm.batch_id = m.batch_id '
      'ORDER BY dm.batch_id DESC LIMIT 1',
      <Object>[uid, EncodedPath.encode(documentKey.path), ?beforeBatchId],
    );
    return rows.isEmpty ? null : decodeMutationBatch(rows.first['mutations']);
  }

  @override
  Future<List<MutationBatch>> getAllMutationBatchesAffectingDocumentKeys(
    Iterable<DocumentKey> documentKeys,
  ) async {
    final List<Object> args = <Object>[];
    for (final DocumentKey key in documentKeys) {
      args.add(EncodedPath.encode(key.path));
    }

    final LongQuery longQuery = LongQuery(
      db,
      'SELECT DISTINCT dm.batch_id, m.mutations FROM document_mutations dm, mutations m WHERE dm.uid = ? AND dm.path IN (',
      <String>[uid],
      args,
      ') AND dm.uid = m.uid AND dm.batch_id = m.batch_id ORDER BY dm.batch_id',
    );

    int rowsProcessed = 0;
    final List<MutationBatch> result = <MutationBatch>[];
    final Set<int> uniqueBatchIds = <int>{};
    while (longQuery.hasMoreSubqueries) {
      final List<Map<String, dynamic>> rows = await longQuery
          .performNextSubquery();
      for (final Map<String, dynamic> row in rows) {
        final int batchId = row['batch_id'];
        if (!uniqueBatchIds.contains(batchId)) {
          uniqueBatchIds.add(batchId);
          result.add(decodeMutationBatch(row['mutations']));
        }
      }
      rowsProcessed += rows.length;
    }

    _statsCollector.recordRowsRead(MutationQueue.statsTag, rowsProcessed);

    // If more than one query was issued, batches might be in an unsorted order (batches are ordered within one query's
    // results, but not across queries). It's likely to be rare, so don't impose performance penalty on the normal case.
    if (longQuery.subqueriesPerformed > 1) {
      result.sort(
        (MutationBatch lhs, MutationBatch rhs) =>
            lhs.batchId.compareTo(rhs.batchId),
      );
    }
    return result;
  }

  @override
  Future<List<MutationBatch>> getAllMutationBatchesAffectingQuery(
    Query query,
  ) async {
    hardAssert(
      !query.isCollectionGroupQuery,
      'CollectionGroup queries should be handled in LocalDocumentsView',
    );
    // Use the query path as a prefix for testing if a document matches the query.
    final ResourcePath prefix = query.path;
    final int immediateChildrenPathLength = prefix.length + 1;

    // Scan the document_mutations table looking for documents whose path has a prefix that matches the query path.
    //
    // The most obvious way to do this would be with a LIKE query with a trailing wildcard (e.g. path LIKE 'foo/%').
    // Unfortunately SQLite does not convert a trailing wildcard like that into the equivalent range scan so a LIKE
    // query ends up being a table scan. The query below is equivalent but hits the index on both uid and path, so it's
    // much faster.

    // TODO(long1eu): Actually implement a single-collection query
    //
    // This is actually executing an ancestor query, traversing the whole subtree below the collection which can be
    // horrifically inefficient for some structures. The right way to solve this is to implement the full value index,
    // but that's not in the cards in the near future so this is the best we can do for the moment.
    final String prefixPath = EncodedPath.encode(prefix);
    final String prefixSuccessorPath = EncodedPath.prefixSuccessor(prefixPath);

    final List<MutationBatch> result = <MutationBatch>[];
    final List<Map<String, dynamic>> rows = await db.query(
      // @formatter:off
      '''
          SELECT dm.batch_id, dm.path, m.mutations
          FROM document_mutations dm,
               mutations m
          WHERE dm.uid = ?
            AND dm.path >= ?
            AND dm.path < ?
            AND dm.uid = m.uid
            AND dm.batch_id = m.batch_id
          ORDER BY dm.batch_id;
        ''',
      // @formatter:on
      <dynamic>[uid, prefixPath, prefixSuccessorPath],
    );

    for (final Map<String, dynamic> row in rows) {
      // Ensure unique batches only. This works because the batches come out in order so we only need to ensure that the
      // batchId of this row is different from the preceding one.
      final int batchId = row['batch_id'];
      final int size = result.length;
      if (size > 0 && batchId == result[size - 1].batchId) {
        continue;
      }

      // The query is actually returning any path that starts with the query path prefix which may include documents in
      // subcollections. For example, a query on 'rooms' will return rooms/abc/messages/xyx but we shouldn't match it.
      // Fix this by discarding rows with document keys more than one segment longer than the query path.
      final ResourcePath path = EncodedPath.decodeResourcePath(row['path']);
      if (path.length != immediateChildrenPathLength) {
        continue;
      }

      result.add(decodeMutationBatch(row['mutations']));
    }

    _statsCollector.recordRowsRead(MutationQueue.statsTag, rows.length);
    return result;
  }

  @override
  Future<void> replaceMutationBatch(MutationBatch batch) async {
    // The owner (client_id) and the rows of document_mutations stay: the batch changes the same documents.
    final GeneratedMessage proto = serializer.encodeMutationBatch(batch);
    await db.execute(
      'UPDATE mutations SET mutations = ? WHERE uid = ? AND batch_id = ?',
      <Object>[proto.writeToBuffer(), uid, batch.batchId],
    );
    _statsCollector.recordRowsWritten(
      MutationQueue.statsTag,
      batch.mutations.length,
    );
  }

  @override
  Future<void> removeMutationBatch(MutationBatch batch) async {
    const String mutationDeleter =
        // @formatter:off
        '''
          DELETE
          FROM mutations
          WHERE uid = ?
            AND batch_id = ?;
        ''';
    // @formatter:on

    const String indexDeleter =
        // @formatter:off
        '''
          DELETE
          FROM document_mutations
          WHERE uid = ?
            AND path = ?
            AND batch_id = ?;
        ''';
    // @formatter:on

    final int batchId = batch.batchId;
    final int deleted = await db.delete(mutationDeleter, <dynamic>[
      uid,
      batchId,
    ]);

    hardAssertLazy(
      deleted != 0,
      () => 'Mutation batch ($uid, ${batch.batchId}) did not exist',
    );
    final int? batchCount = _batchCount;
    if (batchCount != null) {
      _batchCount = batchCount - 1;
    }

    for (final Mutation mutation in batch.mutations) {
      final DocumentKey key = mutation.key;
      final String path = EncodedPath.encode(key.path);
      await db.execute(indexDeleter, <dynamic>[uid, path, batchId]);
      await db.referenceDelegate.removeMutationReference(key);
    }

    _statsCollector.recordRowsDeleted(
      MutationQueue.statsTag,
      batch.mutations.length,
    );
  }

  @override
  Future<void> performConsistencyCheck() async {
    final bool empty = await isEmpty();
    if (empty) {
      // Verify that there are no entries in the document_mutations index if the queue is empty.
      final List<ResourcePath> danglingMutationReferences = <ResourcePath>[];
      final List<Map<String, dynamic>> rows = await db.query(
        // @formatter:off
        '''
            SELECT path
            FROM document_mutations
            WHERE uid = ?;
          ''',
        // @formatter:on
        <String>[uid],
      );

      for (final Map<String, dynamic> row in rows) {
        final ResourcePath path = EncodedPath.decodeResourcePath(row['path']);
        danglingMutationReferences.add(path);
      }

      hardAssertLazy(
        danglingMutationReferences.isEmpty,
        () =>
            'Document leak -- detected dangling mutation references when queue '
            'is empty. Dangling keys: $danglingMutationReferences',
      );
    }
  }

  /// Decodes a mutation batch from its stored protobuf [bytes].
  MutationBatch decodeMutationBatch(List<int> bytes) {
    return serializer.decodeMutationBatch(
      parseStoredProto(
        'MutationBatch',
        () => proto.WriteBatch.fromBuffer(bytes),
      ),
    );
  }
}
