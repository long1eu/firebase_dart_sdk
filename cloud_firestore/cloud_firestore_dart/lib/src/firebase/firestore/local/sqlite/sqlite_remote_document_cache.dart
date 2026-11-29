// File created by
// Lung Razvan <long1eu>
// on 21/09/2018

part of 'sqlite_persistence.dart';

/// The remote document cache of the SQLite persistence: the documents the backend last sent, one row each, with their
/// read time.
class SQLiteRemoteDocumentCache implements RemoteDocumentCache {
  /// The number of rows a collection scan reads per statement.
  static const int _scanPageSize = 1000;

  /// Up to this many documents read after an offset (in the whole cache), they are read through the `read_time`
  /// index rather than by a scan of the collection.
  @visibleForTesting
  static int readTimeIndexMaxRows = 5000;

  /// Whether the `read_time` index exists (it comes with the field index tables of schema 13).
  bool? _hasReadTimeIndex;

  /// Creates the cache over the database of [db]; [serializer] converts documents to and from the stored protobufs.
  SQLiteRemoteDocumentCache(this.db, this.serializer, this._statsCollector);

  /// The persistence whose database holds the documents in the `remote_documents` table.
  final SQLitePersistence db;

  /// Decodes and encodes the stored protobuf of each document; the same serializer as the other SQLite caches.
  final LocalSerializer serializer;
  final StatsCollector _statsCollector;

  /// The index manager of the current user, once the local store set it.
  IndexManager? _indexManager;

  final _DocumentTypeBackfiller _documentTypeBackfiller =
      _DocumentTypeBackfiller();

  @override
  set indexManager(IndexManager indexManager) => _indexManager = indexManager;

  @override
  Future<void> add(
    MaybeDocument maybeDocument,
    SnapshotVersion readTime,
  ) async {
    hardAssert(
      readTime != SnapshotVersion.none,
      'Cannot add document to the RemoteDocumentCache with a read time of zero',
    );

    final String path = _pathForKey(maybeDocument.key);
    final Timestamp timestamp = readTime.timestamp;
    final GeneratedMessage message = serializer.encodeMaybeDocument(
      maybeDocument,
    );

    _statsCollector.recordRowsWritten(RemoteDocumentCache.statsTag, 1);
    await db.execute(
      // @formatter:off
      '''
          INSERT
          OR REPLACE INTO remote_documents (path, path_length, read_time_seconds, read_time_nanos, document_type, contents)
          VALUES (?, ?, ?, ?, ?, ?);
        ''',
      // @formatter:on
      <dynamic>[
        path,
        maybeDocument.key.path.length,
        timestamp.seconds,
        timestamp.nanoseconds,
        _DocumentType.forMaybeDocument(maybeDocument).dbValue,
        message.writeToBuffer(),
      ],
    );

    await (_indexManager ?? db.indexManager).addToCollectionParentIndex(
      maybeDocument.key.path.popLast(),
    );
  }

  @override
  Future<void> remove(DocumentKey documentKey) async {
    final String path = _pathForKey(documentKey);
    _statsCollector.recordRowsDeleted(RemoteDocumentCache.statsTag, 1);

    await db.execute(
      // @formatter:off
      '''
          DELETE
          FROM remote_documents
          WHERE path = ?;
        ''',
      // @formatter:on
      <String>[path],
    );

    // A removed document has no index entries (upstream does this in `removeAll`).
    await _indexManager?.updateIndexEntries(<DocumentKey, MaybeDocument?>{
      documentKey: null,
    });
  }

  @override
  Future<void> removeAll(Iterable<DocumentKey> documentKeys) async {
    final List<Object?> paths = <Object?>[];
    final Map<DocumentKey, MaybeDocument?> deletedDocs =
        <DocumentKey, MaybeDocument?>{};
    for (final DocumentKey key in documentKeys) {
      paths.add(_pathForKey(key));
      deletedDocs[key] = null;
    }
    if (paths.isEmpty) {
      return;
    }

    _statsCollector.recordRowsDeleted(
      RemoteDocumentCache.statsTag,
      paths.length,
    );
    final LongQuery longQuery = LongQuery(
      db,
      'DELETE FROM remote_documents WHERE path IN (',
      null,
      paths,
      ')',
    );
    while (longQuery.hasMoreSubqueries) {
      await longQuery.performNextSubquery();
    }

    // A removed document has no index entries.
    await _indexManager?.updateIndexEntries(deletedDocs);
  }

  @override
  Future<MaybeDocument?> get(DocumentKey documentKey) async {
    final String path = _pathForKey(documentKey);

    _statsCollector.recordRowsRead(RemoteDocumentCache.statsTag, 1);
    final List<Map<String, dynamic>> result = await db.query(
      // @formatter:off
      '''
          SELECT contents, read_time_seconds, read_time_nanos, document_type, path
          FROM remote_documents
          WHERE path = ?;
        ''',
      // @formatter:on
      <String>[path],
    );

    if (result.isEmpty) {
      return null;
    }
    final MaybeDocument document = _processRow(result.first, documentKey);

    // Backfill the "document_type" column if _processRow() found it null.
    await _documentTypeBackfiller.backfill(db);
    return document;
  }

  @override
  Future<Map<DocumentKey, MaybeDocument?>> getAll(
    Iterable<DocumentKey> documentKeys,
  ) async {
    final List<Object?> args = <Object?>[];
    // The requested keys by their stored path, so that the rows need not parse the name of their document.
    final Map<String, DocumentKey> keysByPath = <String, DocumentKey>{};
    for (final DocumentKey key in documentKeys) {
      final String path = EncodedPath.encode(key.path);
      args.add(path);
      keysByPath[path] = key;
    }

    final Map<DocumentKey, MaybeDocument?> results =
        <DocumentKey, MaybeDocument?>{};
    for (final DocumentKey key in documentKeys) {
      // Make sure each key has a corresponding entry, which is null in case the document is not found.
      results[key] = null;
    }

    final LongQuery longQuery = LongQuery(
      db,
      'SELECT contents, read_time_seconds, read_time_nanos, document_type, path '
          'FROM remote_documents WHERE path IN (',
      null,
      args,
      ') ORDER BY path',
    );

    int rowsProcessed = 0;
    while (longQuery.hasMoreSubqueries) {
      final List<Map<String, dynamic>> rows = await longQuery
          .performNextSubquery();
      for (final Map<String, dynamic> row in rows) {
        final MaybeDocument decoded = _processRow(row, keysByPath[row['path']]);
        results[decoded.key] = decoded;
      }
      rowsProcessed += rows.length;
    }

    // Backfill any rows with null "document_type" discovered by _processRow().
    await _documentTypeBackfiller.backfill(db);

    _statsCollector.recordRowsRead(RemoteDocumentCache.statsTag, rowsProcessed);
    return results;
  }

  /// The number of bind arguments of the statement for one collection in [_getAllForCollections].
  @visibleForTesting
  static const int bindsPerStatement = 9;

  /// The number of bind arguments a statement may have (SQLite supports 999).
  static const int _maxArgs = 900;

  @override
  Future<Map<DocumentKey, ReadDocument>> getAllForCollectionGroup(
    String collectionGroup,
    IndexOffset offset,
    int limit,
  ) async {
    // NOT IN THE OFFICIAL SDKS: upstream reads the group with one `UNION` arm per collection of the group, in
    // statements of 100 collections, whatever few documents there are. With the documents spread over many small
    // collections that is the whole cost of an index backfill run, linear in the number of collections (150 ms for
    // 1,000 collections, 1.1 s for 10,000, with an empty remote document cache). When few documents of the whole cache
    // were read after the offset, they are read through the `read_time` index and those of the group kept instead.
    final Timestamp readTime = offset.readTime.timestamp;
    if (await _fewReadSince(readTime)) {
      return _getAllForCollectionGroupByReadTime(
        collectionGroup,
        offset,
        limit,
      );
    }

    final List<ResourcePath> collectionParents = await db.indexManager
        .getCollectionParents(collectionGroup);
    final List<ResourcePath> collections = <ResourcePath>[
      for (final ResourcePath collectionParent in collectionParents)
        collectionParent.appendSegment(collectionGroup),
    ];

    if (collections.isEmpty) {
      return <DocumentKey, ReadDocument>{};
    } else if (bindsPerStatement * collections.length < _maxArgs) {
      return _getAllForCollections(collections, offset, limit);
    } else {
      // We need to fan out our collection scan since SQLite only supports 999 binds per statement.
      final Map<DocumentKey, ReadDocument> results =
          <DocumentKey, ReadDocument>{};
      const int pageSize = _maxArgs ~/ bindsPerStatement;
      for (int i = 0; i < collections.length; i += pageSize) {
        results.addAll(
          await _getAllForCollections(
            collections.sublist(i, min(collections.length, i + pageSize)),
            offset,
            limit,
          ),
        );
      }
      // The first [limit] entries, by read time and key.
      final List<MapEntry<DocumentKey, ReadDocument>> entries =
          results.entries.toList()..sort((
            MapEntry<DocumentKey, ReadDocument> l,
            MapEntry<DocumentKey, ReadDocument> r,
          ) {
            final int cmp = l.value.readTime.compareTo(r.value.readTime);
            return cmp != 0 ? cmp : l.key.compareTo(r.key);
          });
      return Map<DocumentKey, ReadDocument>.fromEntries(entries.take(limit));
    }
  }

  /// Whether fewer than [readTimeIndexMaxRows] documents of the whole cache were read at or after [readTime] (counted
  /// on the `read_time` index), so that reading them through that index is cheaper than reading by path.
  Future<bool> _fewReadSince(Timestamp readTime) async {
    if (!(_hasReadTimeIndex ??= (await db.query(
      "SELECT 1 FROM sqlite_master WHERE type = 'index' AND name = 'read_time'",
    )).isNotEmpty)) {
      return false;
    }
    final List<Map<String, dynamic>> newer = await db.query(
      'SELECT COUNT(*) AS count FROM (SELECT 1 FROM remote_documents INDEXED BY read_time '
      'WHERE (read_time_seconds, read_time_nanos) >= (?, ?) LIMIT ?)',
      <Object>[readTime.seconds, readTime.nanoseconds, readTimeIndexMaxRows],
    );
    return (newer.single['count'] as int) < readTimeIndexMaxRows;
  }

  /// [getAllForCollectionGroup] through the `read_time` index: the paths of the documents read after [offset], in the
  /// order of the statement of [_getAllForCollections], of which the first [count] in [collectionGroup] are read.
  /// Every document of the cache has its parent in `collection_parents` ([add]), so these are the documents that the
  /// collections of the group give.
  Future<Map<DocumentKey, ReadDocument>> _getAllForCollectionGroupByReadTime(
    String collectionGroup,
    IndexOffset offset,
    int count,
  ) async {
    final Timestamp readTime = offset.readTime.timestamp;
    final List<Map<String, dynamic>> newer = await db.query(
      '''
          SELECT path
          FROM remote_documents INDEXED BY read_time
          WHERE (read_time_seconds, read_time_nanos) >= (?, ?)
            AND (read_time_seconds > ?
              OR (read_time_seconds = ? AND read_time_nanos > ?)
              OR (read_time_seconds = ? AND read_time_nanos = ? AND path > ?))
          ORDER BY read_time_seconds, read_time_nanos, path
        ''',
      <Object>[
        readTime.seconds,
        readTime.nanoseconds,
        readTime.seconds,
        readTime.seconds,
        readTime.nanoseconds,
        readTime.seconds,
        readTime.nanoseconds,
        EncodedPath.encode(offset.documentKey.path),
      ],
    );
    final List<String> paths = <String>[];
    for (final Map<String, dynamic> row in newer) {
      if (paths.length >= count) {
        break;
      }
      final String path = row['path'];
      final ResourcePath resourcePath = EncodedPath.decodeResourcePath(path);
      if (resourcePath.length >= 2 &&
          resourcePath.segments[resourcePath.length - 2] == collectionGroup) {
        paths.add(path);
      }
    }
    if (paths.isEmpty) {
      return <DocumentKey, ReadDocument>{};
    }

    final Map<String, Map<String, dynamic>> rowsByPath =
        <String, Map<String, dynamic>>{};
    final LongQuery longQuery = LongQuery(
      db,
      'SELECT contents, read_time_seconds, read_time_nanos, document_type, path '
          'FROM remote_documents WHERE path IN (',
      null,
      paths,
      ')',
    );
    while (longQuery.hasMoreSubqueries) {
      for (final Map<String, dynamic> row
          in await longQuery.performNextSubquery()) {
        rowsByPath[row['path']] = row;
      }
    }

    final Map<DocumentKey, ReadDocument> results =
        <DocumentKey, ReadDocument>{};
    for (final String path in paths) {
      final Map<String, dynamic> row = rowsByPath[path]!;
      final MaybeDocument document = _processRow(row);
      results[document.key] = (
        document: document,
        readTime: SnapshotVersion(
          Timestamp(row['read_time_seconds'], row['read_time_nanos']),
        ),
      );
    }
    _statsCollector.recordRowsRead(RemoteDocumentCache.statsTag, paths.length);

    // Backfill any null "document_type" columns discovered by _processRow().
    await _documentTypeBackfiller.backfill(db);
    return results;
  }

  /// Returns the next [count] documents from the provided collections, ordered by read time.
  Future<Map<DocumentKey, ReadDocument>> _getAllForCollections(
    List<ResourcePath> collections,
    IndexOffset offset,
    int count,
  ) async {
    final Timestamp readTime = offset.readTime.timestamp;
    final DocumentKey documentKey = offset.documentKey;

    final String sql =
        '${List<String>.filled(collections.length, '''
          SELECT contents, read_time_seconds, read_time_nanos, document_type, path
          FROM remote_documents
          WHERE path >= ? AND path < ? AND path_length = ?
            AND (read_time_seconds > ?
              OR (read_time_seconds = ? AND read_time_nanos > ?)
              OR (read_time_seconds = ? AND read_time_nanos = ? AND path > ?))
        ''').join(' UNION ')}'
        'ORDER BY read_time_seconds, read_time_nanos, path LIMIT ?';

    final List<Object> bindVars = <Object>[];
    for (final ResourcePath collection in collections) {
      final String prefixPath = EncodedPath.encode(collection);
      bindVars
        ..add(prefixPath)
        ..add(EncodedPath.prefixSuccessor(prefixPath))
        ..add(collection.length + 1)
        ..add(readTime.seconds)
        ..add(readTime.seconds)
        ..add(readTime.nanoseconds)
        ..add(readTime.seconds)
        ..add(readTime.nanoseconds)
        ..add(EncodedPath.encode(documentKey.path));
    }
    bindVars.add(count);

    final List<Map<String, dynamic>> rows = await db.query(sql, bindVars);

    final Map<DocumentKey, ReadDocument> results =
        <DocumentKey, ReadDocument>{};
    for (final Map<String, dynamic> row in rows) {
      final MaybeDocument document = _processRow(row);
      results[document.key] = (
        document: document,
        readTime: SnapshotVersion(
          Timestamp(row['read_time_seconds'], row['read_time_nanos']),
        ),
      );
    }

    _statsCollector.recordRowsRead(RemoteDocumentCache.statsTag, rows.length);

    // Backfill any null "document_type" columns discovered by _processRow().
    await _documentTypeBackfiller.backfill(db);
    return results;
  }

  @override
  Future<ImmutableSortedMap<DocumentKey, Document>>
  getAllDocumentsMatchingQuery(
    Query query,
    IndexOffset offset, {
    Set<DocumentKey> mutatedKeys = const <DocumentKey>{},
    QueryContext? context,
  }) async {
    hardAssert(
      !query.isCollectionGroupQuery,
      'CollectionGroup queries should be handled in LocalDocumentsView',
    );

    // Use the query path as a prefix for testing if a document matches the query.
    final ResourcePath prefix = query.path;
    final int immediateChildrenPathLength = prefix.length + 1;

    final String prefixPath = EncodedPath.encode(prefix);
    final String prefixSuccessorPath = EncodedPath.prefixSuccessor(prefixPath);

    final Map<DocumentKey, Document> results = <DocumentKey, Document>{};

    // The read time condition of a query with an offset: the documents read after the offset's read time, and those
    // read at that read time with a larger key. This is safe since all document changes to queries that have a
    // lastLimboFreeSnapshotVersion have a read time set.
    final bool sinceOffset = offset != IndexOffset.none;
    final Timestamp readTime = offset.readTime.timestamp;
    final List<Object> readTimeBindings = sinceOffset
        ? <Object>[
            readTime.seconds,
            readTime.seconds,
            readTime.nanoseconds,
            readTime.seconds,
            readTime.nanoseconds,
            EncodedPath.encode(offset.documentKey.path),
          ]
        : const <Object>[];

    int rowsRead = 0;
    void addRows(List<Map<String, dynamic>> rows) {
      rowsRead += rows.length;
      for (final Map<String, dynamic> row in rows) {
        // `path_length` keeps the documents of subcollections out (as upstream does), so that they are neither copied
        // out of the database nor their paths decoded.
        final MaybeDocument maybeDoc = _processRow(
          row,
          _keyInCollection(row['path'] as String, prefix, prefixPath),
        );
        if (maybeDoc is Document &&
            (mutatedKeys.contains(maybeDoc.key) || query.matches(maybeDoc))) {
          results[maybeDoc.key] = maybeDoc;
        }
      }
    }

    // Only found documents are read: query.matches() is false for every other document type anyway. Rows written
    // before the "document_type" column existed have it null and are read too (see
    // https://github.com/firebase/firebase-android-sdk/issues/7295).
    const String documentTypeCondition =
        'AND (document_type IS NULL OR document_type = ?)';
    final int foundDocument = _DocumentType.foundDocument.dbValue;

    const String rowColumns =
        'contents, read_time_seconds, read_time_nanos, document_type, path';

    const String readTimeCondition = '''
        AND (read_time_seconds > ?
          OR (read_time_seconds = ? AND read_time_nanos > ?)
          OR (read_time_seconds = ? AND read_time_nanos = ? AND path > ?))''';

    // DEVIATION FROM UPSTREAM: upstream reads the documents changed after an offset (those not yet in a field index,
    // or changed since a query was last in sync) by walking the whole collection by path and comparing read times,
    // so an indexed query costs a scan of the collection however few documents changed (170 ms for 1M documents).
    // When few documents of the whole cache were read after the offset (counted on the `read_time` index, stopping at
    // [readTimeIndexMaxRows]), they are read through that index instead.
    if (sinceOffset && await _fewReadSince(readTime)) {
      addRows(
        await db.query(
          'SELECT $rowColumns FROM remote_documents INDEXED BY read_time '
          'WHERE (read_time_seconds, read_time_nanos) >= (?, ?) '
          'AND path >= ? AND path < ? AND path_length = ? '
          '$documentTypeCondition $readTimeCondition',
          <Object>[
            readTime.seconds,
            readTime.nanoseconds,
            prefixPath,
            prefixSuccessorPath,
            immediateChildrenPathLength,
            foundDocument,
            ...readTimeBindings,
          ],
        ),
      );
      _statsCollector.recordRowsRead(RemoteDocumentCache.statsTag, rowsRead);
      context?.incrementDocumentReadCount(rowsRead);

      // Backfill any null "document_type" columns discovered by _processRow().
      await _documentTypeBackfiller.backfill(db);
      return ImmutableSortedMap<DocumentKey, Document>.fromMap(
        results,
        DocumentKey.comparator,
      );
    }

    // PORTING NOTE: upstream walks a cursor over the rows. The `Database` adapter returns all the rows of a statement
    // at once, so a scan of a large collection would hold the contents of every document in memory (about 570 MB for
    // a collection of 1M documents) although few of them match. The rows are read in pages of [_scanPageSize] by
    // path (the primary key) instead.
    String lastPath = prefixPath;
    bool firstPage = true;
    while (true) {
      final List<Map<String, dynamic>> page = await db.query(
        'SELECT $rowColumns FROM remote_documents '
        'WHERE path ${firstPage ? '>=' : '>'} ? AND path < ? AND path_length = ? '
        '$documentTypeCondition ${sinceOffset ? readTimeCondition : ''} '
        'ORDER BY path LIMIT $_scanPageSize',
        <Object>[
          lastPath,
          prefixSuccessorPath,
          immediateChildrenPathLength,
          foundDocument,
          ...readTimeBindings,
        ],
      );
      firstPage = false;
      addRows(page);
      if (page.length < _scanPageSize) {
        break;
      }
      lastPath = page.last['path'] as String;
    }

    _statsCollector.recordRowsRead(RemoteDocumentCache.statsTag, rowsRead);
    context?.incrementDocumentReadCount(rowsRead);

    // Backfill any null "document_type" columns discovered by _processRow().
    await _documentTypeBackfiller.backfill(db);
    return ImmutableSortedMap<DocumentKey, Document>.fromMap(
      results,
      DocumentKey.comparator,
    );
  }

  /// Decodes the document of a row selecting `contents, read_time_seconds, read_time_nanos, document_type, path`,
  /// and queues the backfill of its "document_type" column if that is null.
  ///
  /// [key] is the key of the row's document when the caller knows it (from the `path` column, or the key it read):
  /// then the name of the document is not parsed again.
  MaybeDocument _processRow(Map<String, dynamic> row, [DocumentKey? key]) {
    final MaybeDocument document = decodeMaybeDocument(row['contents'], key);
    if (row['document_type'] == null) {
      _documentTypeBackfiller.enqueue(
        row['path'],
        // A null read time reads as 0, as `Cursor.getInt()` does upstream.
        row['read_time_seconds'] ?? 0,
        row['read_time_nanos'] ?? 0,
        document,
      );
    }
    return document;
  }

  String _pathForKey(DocumentKey key) {
    return EncodedPath.encode(key.path);
  }

  /// Decodes a stored document from [bytes]; [key] is the key of the document when the caller knows it, which saves
  /// decoding it from the proto.
  MaybeDocument decodeMaybeDocument(Uint8List bytes, [DocumentKey? key]) {
    return serializer.decodeMaybeDocument(
      parseStoredProto(
        'MaybeDocument',
        () => proto.MaybeDocument.fromBuffer(bytes),
      ),
      key,
    );
  }

  /// The key of a document of the collection [collection] (encoded as [collectionPath]) from the stored [path] of the
  /// document: the collection's segments and the last segment of the path, which is all that needs decoding. Null
  /// (the key is then read from the document) if [path] is not that of a direct child of the collection.
  static DocumentKey? _keyInCollection(
    String path,
    ResourcePath collection,
    String collectionPath,
  ) {
    final int start = collectionPath.length;
    final int end = path.length - 2;
    if (collection.isEmpty ||
        end <= start ||
        !path.startsWith(collectionPath)) {
      return null;
    }
    final int escape = path.indexOf('\x01', start);
    if (escape != end) {
      // The id has escaped characters (or the path has more segments): decode it the slow way.
      final ResourcePath decoded = EncodedPath.decodeResourcePath(path);
      return decoded.length == collection.length + 1
          ? DocumentKey.fromPath(decoded)
          : null;
    }
    return DocumentKey.fromPath(
      collection.appendSegment(path.substring(start, end)),
    );
  }
}

/// The values of the "document_type" column of the `remote_documents` table.
///
/// PORTING NOTE: Android also has `INVALID_DOCUMENT(4)`, for a `MutableDocument` that is not valid. The port never
/// writes such a document to the cache (a missing document is `null`), so the value is not needed.
enum _DocumentType {
  noDocument(1),
  foundDocument(2),
  unknownDocument(3);

  const _DocumentType(this.dbValue);

  final int dbValue;

  static _DocumentType forMaybeDocument(MaybeDocument document) {
    if (document is NoDocument) {
      return noDocument;
    } else if (document is Document) {
      return foundDocument;
    } else if (document is UnknownDocument) {
      return unknownDocument;
    }
    throw fail('MaybeDocument has an unknown type: ${document.runtimeType}');
  }
}

/// The row of `remote_documents` whose "document_type" column is to be backfilled. The read time is part of it so
/// that a row rewritten in the meantime (which sets the column itself) is not touched.
typedef _BackfillKey = ({String path, int readTimeSeconds, int readTimeNanos});

/// Backfills the "document_type" column of the `remote_documents` table.
///
/// The column was added as an optimization to skip deleted document tombstones when running queries. Any row added
/// to the table has it set to the value that matches its "contents"; rows written before the column existed have it
/// null, and this backfiller replaces those null values to improve the performance of future queries.
///
/// When traversing the table call [enqueue] upon finding a row whose "document_type" is null, then call [backfill]
/// to update the queued rows in batches.
///
/// See https://github.com/firebase/firebase-android-sdk/issues/7295.
class _DocumentTypeBackfiller {
  final Map<_BackfillKey, _DocumentType> _documentTypeByBackfillKey =
      <_BackfillKey, _DocumentType>{};

  void enqueue(
    String path,
    int readTimeSeconds,
    int readTimeNanos,
    MaybeDocument document,
  ) {
    _documentTypeByBackfillKey.putIfAbsent((
      path: path,
      readTimeSeconds: readTimeSeconds,
      readTimeNanos: readTimeNanos,
    ), () => _DocumentType.forMaybeDocument(document));
  }

  Future<void> backfill(SQLitePersistence db) async {
    while (true) {
      final (String, List<Object>)? backfillSql = _calculateBackfillSql();
      if (backfillSql == null) {
        break;
      }
      await db.execute(backfillSql.$1, backfillSql.$2);
    }
  }

  /// Builds one UPDATE statement for at most [LongQuery._limit] bind arguments worth of queued rows, and removes
  /// those rows from the queue. Returns null if nothing is queued.
  (String, List<Object>)? _calculateBackfillSql() {
    if (_documentTypeByBackfillKey.isEmpty) {
      return null;
    }

    final List<Object> bindings = <Object>[];
    final StringBuffer caseClauses = StringBuffer();
    final StringBuffer whereClauses = StringBuffer();

    final List<_BackfillKey> backfillKeys = _documentTypeByBackfillKey.keys
        .toList();
    for (final _BackfillKey backfillKey in backfillKeys) {
      if (bindings.length >= LongQuery._limit) {
        break;
      }
      final _DocumentType documentType = _documentTypeByBackfillKey.remove(
        backfillKey,
      )!;

      bindings.add(backfillKey.path);
      final int pathBindingNumber = bindings.length;
      bindings.add(backfillKey.readTimeSeconds);
      final int readTimeSecondsBindingNumber = bindings.length;
      bindings.add(backfillKey.readTimeNanos);
      final int readTimeNanosBindingNumber = bindings.length;
      bindings.add(documentType.dbValue);
      final int dbValueBindingNumber = bindings.length;

      caseClauses.write(
        ' WHEN path=?$pathBindingNumber'
        ' AND read_time_seconds=?$readTimeSecondsBindingNumber'
        ' AND read_time_nanos=?$readTimeNanosBindingNumber'
        ' THEN ?$dbValueBindingNumber',
      );

      if (whereClauses.isNotEmpty) {
        whereClauses.write(' OR');
      }
      whereClauses.write(
        ' (path=?$pathBindingNumber'
        ' AND read_time_seconds=?$readTimeSecondsBindingNumber'
        ' AND read_time_nanos=?$readTimeNanosBindingNumber)',
      );
    }

    return (
      'UPDATE remote_documents SET document_type = CASE$caseClauses ELSE NULL END WHERE$whereClauses',
      bindings,
    );
  }
}
