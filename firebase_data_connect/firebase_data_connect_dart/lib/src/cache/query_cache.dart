import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/src/cache/cache_store.dart';
import 'package:firebase_data_connect_dart/src/cache/entities.dart';
import 'package:firebase_data_connect_dart/src/cache/memory_cache_store.dart';
import 'package:firebase_data_connect_dart/src/retry.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:meta/meta.dart';

/// The lowercase hexadecimal SHA-256 of the UTF-8 bytes of [text]: how every name reaches a
/// [CacheStore].
@internal
String cacheKeyOf(String text) => sha256.convert(utf8.encode(text)).toString();

/// The key of a cache scope: the SHA-256 of the JSON array of the seven values, in this order.
///
/// A JSON array, not a joined text: an app name is free text, and no two lists of values may
/// give the same input.
@internal
String cacheScopeKey({
  required String appName,
  required String projectId,
  required String location,
  required String serviceId,
  required String connector,
  required String hostAndPort,
  required bool secure,
}) => cacheKeyOf(
  jsonEncode(<Object>[
    appName,
    projectId,
    location,
    serviceId,
    connector,
    hostAndPort,
    secure,
  ]),
);

/// A result read from the cache.
@internal
typedef CacheHit = ({
  Map<String, Object?> data,
  DateTime fetchTime,

  /// The user the partition it was read from belongs to; null for nobody.
  String? uid,

  /// The entities it was rebuilt from that this instance wrote last, by key, with the scalars
  /// whose request is known.
  Map<String, WrittenEntity> entities,
});

/// Stored scalars of an entity, by field, each with the number of the request that brought it.
@internal
typedef WrittenEntity = Map<String, ({int sequence, Object? value})>;

/// The query cache of one `DataConnect` instance: results by `operationId`, for one identity at
/// a time; whole, or with the plain scalars of their entities cut out and shared when the response names them
/// (docs/data_connect_entity_cache.md).
///
/// An identity is the scope of the instance, the Auth provider object of the app and the id of
/// its signed-in user (or none). The cache holds at most one [IdentityPartition], the only object
/// through which data is read or written, and it holds the data of exactly that identity:
///
/// - [partitionFor] is called with the caller read in the same synchronous turn before every
///   read and write. A caller that is not the partition's identity makes the cache leave the
///   partition and open another; no listener is needed to notice it.
/// - Leaving the partition of a user destroys it, on disk too. The partition of nobody is only
///   closed: it holds what the service gives a caller without a token.
/// - Arriving at a user deletes the partitions of every other user of the scope: what a
///   sign-out left behind while no instance ran.
/// - A response is written only into the partition object captured when its request started,
///   and only while that object is still the current one ([write]).
///
/// Freshness is kept here, in memory, per partition object, and never in the store: which
/// entries this object wrote ([CacheEntry.writeId]), when on the monotonic clock, and in which
/// generation. An entry of an earlier run, or one another process stored, is never fresh. The
/// wall clock can only end the freshness of an entry: the monotonic clock of a device stops
/// while it sleeps, so the age since [CacheEntry.fetchedAtMs] must be within `maxAge` too.
///
/// No failure of the store leaves this class: a failed read is a miss, a failed write is
/// skipped, and after a failed open or three failures in a row the instance has no cache. A
/// warning names the kind of failure, never a path, a user or data.
@internal
final class QueryCache {
  /// The cache of the scope [scopeKey] with [settings], which were checked by [checkSettings].
  /// [elapsed] is the monotonic clock of freshness and [now] the wall clock, the one the fetch
  /// times are read from; [warn] receives the warnings.
  QueryCache({
    required CacheSettings settings,
    required String scopeKey,
    required Duration Function() elapsed,
    required DateTime Function() now,
    required void Function(String message) warn,
  }) : _maxAge = settings.maxAge,
       _store = settings.store ?? MemoryCacheStore(),
       _scopeKey = scopeKey,
       _elapsed = elapsed,
       _now = now,
       _warn = warn {
    _maxSizeBytes = settings.maxSizeBytes ?? _store.defaultMaxSizeBytes;
  }

  /// How many failures of the store in a row end the cache of the instance.
  static const int maxFailures = 3;

  /// How long [holdsNoToken] waits for the Auth provider.
  static const Duration tokenCheckTimeout = Duration(seconds: 2);

  final Duration _maxAge;
  final CacheStore _store;
  final String _scopeKey;
  final Duration Function() _elapsed;
  final DateTime Function() _now;
  final void Function(String message) _warn;
  late final int _maxSizeBytes;

  /// Write ids must differ across instances and processes: another writer's entity is told
  /// apart by its write id (docs/data_connect_entity_cache.md, section 4).
  final Random _random = Random.secure();
  final Set<String> _warned = <String>{};

  IdentityPartition? _current;
  bool _disabled = false;

  /// Throws an [ArgumentError] when [settings] has a negative `maxAge` or a `maxSizeBytes`
  /// outside its range.
  static void checkSettings(CacheSettings settings) {
    if (settings.maxAge.isNegative) {
      throw ArgumentError('cache.maxAge must not be negative');
    }
    final int? size = settings.maxSizeBytes;
    if (size != null &&
        (size < CacheSettings.smallestMaxSizeBytes ||
            size > CacheSettings.largestMaxSizeBytes)) {
      throw ArgumentError('cache.maxSizeBytes must be from 1 MiB to 1 GiB');
    }
  }

  /// The partition of [caller], which must have been read in this synchronous turn; null when
  /// the instance has no cache (any more).
  ///
  /// When [caller] is not the identity of the current partition, that one is left first: a
  /// user's partition is destroyed, the partition of nobody closed. Opening the partition of a
  /// user deletes those of the other users of the scope.
  IdentityPartition? partitionFor(Caller caller) {
    if (_disabled) {
      return null;
    }
    final IdentityPartition? current = _current;
    if (current != null) {
      if (current._isFor(caller)) {
        return current;
      }
      _leave();
    }
    final String? uid = caller.uid;
    final String? userKey = uid == null ? null : cacheKeyOf(uid);
    final CachePartition opened;
    try {
      opened = _store.open(
        scopeKey: _scopeKey,
        userKey: userKey,
        maxSizeBytes: _maxSizeBytes,
      );
    } on Object catch (error) {
      _disable('could not be opened', error);
      return null;
    }
    if (userKey != null) {
      _deleteOthers(userKey);
    }
    return _current = IdentityPartition._(caller.provider, uid, opened);
  }

  /// Deletes the partitions of the users of the scope other than [keepUserKey]; of every user
  /// when it is null.
  void _deleteOthers(String? keepUserKey) {
    try {
      _store.deleteOthers(scopeKey: _scopeKey, keepUserKey: keepUserKey);
    } on Object catch (error) {
      // Nobody is served from another user's partition; the next sign-in tries again.
      _warnOnce(
        'delete-others',
        'the cached results of an earlier user could not be deleted',
        error,
      );
    }
  }

  /// The Auth provider announced something, or was replaced; [caller] is who is there now.
  ///
  /// Another identity: the current partition is left at once (a sign-out deletes the user's
  /// results when it happens, not at the next query). The same identity with a new token: a new
  /// generation, so nothing fetched under the token before is fresh.
  ///
  /// [previousUid] is the user the instance watched before, null for none: at the first watch
  /// of an instance, and when nobody was signed in. When that user is no longer the caller, or
  /// the provider was [replaced], the user's partition is deleted through the store as well:
  /// the instance may never have opened it (only mutations ran, or a query ran before Auth
  /// restored the user), may have closed it, or may have no cache any more, and the sign-out
  /// it saw still deletes the user's results. The partition of nobody stays, and without a
  /// previous user nothing is deleted: a start with nobody signed in keeps what a user left.
  void authChanged(
    Caller caller, {
    required String? previousUid,
    bool replaced = false,
  }) {
    final IdentityPartition? current = _current;
    if (current != null) {
      if (current._isFor(caller)) {
        current._generation++;
        if (caller.uid == null) {
          // The provider is not known to hold the same identity: as strict as a mutation.
          current._overtaken = current._generation;
        }
      } else {
        _leave();
      }
    }
    final String? uid = caller.uid;
    if (previousUid != null && (replaced || previousUid != uid)) {
      // After a replaced provider no user's partition is open (it was left above), and the
      // same user id under another provider is another identity: nothing is kept.
      _deleteOthers(replaced || uid == null ? null : cacheKeyOf(uid));
    }
  }

  /// A mutation of this instance is sent, or ended: nothing whose request started before is
  /// fresh.
  void mutated() {
    final IdentityPartition? current = _current;
    if (current != null) {
      current._overtaken = ++current._generation;
    }
  }

  /// The entry of [operationId] in [partition], which [partitionFor] returned in this
  /// synchronous turn; null when there is none, when it cannot be read, or when it is not fresh
  /// and [staleAllowed] is false.
  ///
  /// Fresh means all of: this partition object wrote the entry that is stored now; its request
  /// started in the current generation; and at most `maxAge` passed since it was written, on
  /// the monotonic clock and on the wall clock both. A `maxAge` of zero makes nothing fresh.
  CacheHit? read(
    IdentityPartition partition,
    String operationId, {
    required bool staleAllowed,
  }) {
    if (!identical(partition, _current)) {
      return null;
    }
    return _read(
      partition,
      cacheKeyOf(operationId),
      staleAllowed: staleAllowed,
    );
  }

  /// The stored scalars of the entities under [keys] that this object wrote for a request after
  /// number [sequence]. For a stream whose answer, of the request [sequence], arrived after the
  /// answers of later requests.
  ///
  /// An entity that another instance or process wrote last is left out: its requests are not
  /// ordered with those here.
  Map<String, WrittenEntity> newerThan(
    IdentityPartition partition,
    Set<String> keys,
    int sequence,
  ) {
    final Map<String, WrittenEntity> newer = <String, WrittenEntity>{};
    final List<String> wanted = <String>[
      for (final String key in keys)
        if ((partition._entityWriters[key]?.sequence ?? 0) > sequence) key,
    ];
    if (wanted.isEmpty || !identical(partition, _current)) {
      return newer;
    }
    try {
      partition._rows.readEntities(wanted).forEach((
        String key,
        StoredEntity entity,
      ) {
        final Object? fields = jsonDecode(entity.json);
        if (fields is Map<String, Object?>) {
          newer[key] = _knownOf(partition, key, entity, fields)
            ..removeWhere(
              (String _, ({int sequence, Object? value}) field) =>
                  field.sequence <= sequence,
            );
        }
      });
    } on FormatException {
      // A damaged text: the read of an entry that refers to it removes that entry.
    } on Object catch (error) {
      _failed(partition, error);
    }
    return newer;
  }

  /// The [fields] of the stored [entity] under [key] with the numbers of their requests; empty
  /// when [partition] did not write it last.
  static WrittenEntity _knownOf(
    IdentityPartition partition,
    String key,
    StoredEntity entity,
    Map<String, Object?> fields,
  ) {
    final _EntityWriter? writer = partition._entityWriters[key];
    return <String, ({int sequence, Object? value})>{
      if (writer != null && writer.writeId == entity.writeId)
        for (final MapEntry<String, int> field in writer.fields.entries)
          if (fields.containsKey(field.key))
            field.key: (sequence: field.value, value: fields[field.key]),
    };
  }

  CacheHit? _read(
    IdentityPartition partition,
    String key, {
    required bool staleAllowed,
  }) {
    final CacheEntry? entry;
    try {
      entry = partition._rows.read(key);
    } on Object catch (error) {
      _failed(partition, error);
      return null;
    }
    partition._failures = 0;
    if (entry == null) {
      partition._written.remove(key);
      return null;
    }
    if (!staleAllowed && !_isFresh(partition, key, entry)) {
      return null;
    }
    final Object? skeleton;
    try {
      skeleton = jsonDecode(entry.dataJson);
    } on FormatException {
      _drop(partition, key);
      return null;
    }
    if (skeleton is! Map<String, Object?>) {
      _drop(partition, key);
      return null;
    }
    final String? refsJson = entry.refsJson;
    final Map<String, Object?> data;
    final Map<String, WrittenEntity> written = <String, WrittenEntity>{};
    if (refsJson == null) {
      data = skeleton;
    } else {
      final Map<String, Object?>? rebuilt = _rebuild(
        partition,
        key,
        skeleton,
        refsJson,
        fresh: !staleAllowed,
        written: written,
      );
      if (rebuilt == null) {
        return null;
      }
      data = rebuilt;
    }
    return (
      data: data,
      fetchTime: DateTime.fromMillisecondsSinceEpoch(
        entry.fetchedAtMs,
        isUtc: true,
      ),
      uid: partition._uid,
      entities: written,
    );
  }

  /// The result of [skeleton] with its entities put back; null, with the entry removed when it
  /// cannot be rebuilt (an entity or a field of one is missing, or a text is damaged), or when
  /// the store failed.
  ///
  /// Puts the entities this partition object wrote last into [written]. With [fresh], also null,
  /// and the entry kept, when an entity was last written by another writer than the one this
  /// partition object knows for it: another instance or process may end the freshness of a
  /// result here, never make its data fresh.
  Map<String, Object?>? _rebuild(
    IdentityPartition partition,
    String key,
    Map<String, Object?> skeleton,
    String refsJson, {
    required bool fresh,
    required Map<String, WrittenEntity> written,
  }) {
    final List<Object?> refs;
    final List<String> keys;
    try {
      final Object? decoded = jsonDecode(refsJson);
      if (decoded is! List<Object?>) {
        throw const FormatException('refs is not a list');
      }
      refs = decoded;
      keys = entityKeysOf(refs);
    } on FormatException {
      _drop(partition, key);
      return null;
    }
    final Map<String, StoredEntity> stored;
    try {
      stored = partition._rows.readEntities(keys);
    } on Object catch (error) {
      _failed(partition, error);
      return null;
    }
    if (fresh) {
      for (final MapEntry<String, StoredEntity> entity in stored.entries) {
        if (entity.value.writeId !=
            partition._entityWriters[entity.key]?.writeId) {
          return null;
        }
      }
    }
    final Map<String, Map<String, Object?>> entities =
        <String, Map<String, Object?>>{};
    Map<String, Object?>? rebuilt;
    try {
      stored.forEach((String entityKey, StoredEntity entity) {
        final Object? fields = jsonDecode(entity.json);
        if (fields is! Map<String, Object?>) {
          throw const FormatException('an entity is not an object');
        }
        entities[entityKey] = fields;
        written[entityKey] = _knownOf(partition, entityKey, entity, fields);
      });
      rebuilt = rebuildResult(skeleton, refs, entities);
    } on FormatException {
      rebuilt = null;
    }
    if (rebuilt == null) {
      // A missing entity or field is a miss, as on Android; the entry cannot serve again.
      _drop(partition, key);
    }
    return rebuilt;
  }

  bool _isFresh(IdentityPartition partition, String key, CacheEntry entry) {
    if (_maxAge <= Duration.zero) {
      return false;
    }
    final _Written? written = partition._written[key];
    if (written == null ||
        written.writeId != entry.writeId ||
        written.generation != partition._generation ||
        _elapsed() - written.at > _maxAge) {
      return false;
    }
    // The monotonic clock stops while the device sleeps; the wall clock does not. An entry
    // must be young on both, so the wall clock can only make it less fresh: one set back gives
    // a small or negative age here and leaves the decision to the monotonic clock above.
    final Duration wallAge = _now().toUtc().difference(
      DateTime.fromMillisecondsSinceEpoch(entry.fetchedAtMs, isUtc: true),
    );
    return wallAge <= _maxAge;
  }

  /// Stores [data], which arrived at [fetchTime] for a request that started with [captured] as
  /// the current partition in [startGeneration], as request number [sequence], with the
  /// plain scalars of the entities that [entityIds] name cut out (docs/data_connect_entity_cache.md).
  ///
  /// Nothing is stored when [captured] is no longer the current partition: the caller calls
  /// [partitionFor] with the caller of now first, so a changed identity has replaced it. Nor
  /// when an entry of a request that started later was written already. Nor when the text is
  /// larger than a quarter of the bound, or the entity ids were [entityIdsMalformed] or do not
  /// fit [data]: the entry of the id is then removed, it is older than what the server answered
  /// last. Nor when the response is behind its entities ([_behindItsEntities]): the entry of the id
  /// then stays, no longer fresh, so that `cacheOnly` still has an answer.
  ///
  /// Returns the scalars of the entities it stored, by entity key; empty when nothing was stored.
  Map<String, Map<String, Object?>> write(
    IdentityPartition captured,
    int startGeneration,
    String operationId,
    Map<String, Object?> data,
    DateTime fetchTime,
    int sequence, {
    List<EntityIdsAtPath> entityIds = const <EntityIdsAtPath>[],
    bool entityIdsMalformed = false,
  }) {
    if (!identical(captured, _current)) {
      return const <String, Map<String, Object?>>{};
    }
    final String key = cacheKeyOf(operationId);
    final _Written? previous = captured._written[key];
    if (previous != null && sequence < previous.sequence) {
      return const <String, Map<String, Object?>>{};
    }
    void notStored({bool keepEntry = false}) {
      if (!keepEntry) {
        _drop(captured, key);
      }
      // Never fresh, but a response that started earlier still must not be stored after it.
      captured._written[key] = _Written(
        null,
        startGeneration,
        sequence,
        _elapsed(),
      );
    }

    NormalisedResult? normalised;
    if (entityIdsMalformed) {
      _warnFixed('entities', _entityWarning);
      notStored();
      return const <String, Map<String, Object?>>{};
    }
    try {
      normalised = normaliseResult(data, entityIds, cacheKeyOf);
    } on EntityMismatch {
      _warnFixed('entities', _entityWarning);
      notStored();
      return const <String, Map<String, Object?>>{};
    }
    if (normalised != null &&
        _behindItsEntities(captured, normalised, startGeneration, sequence)) {
      notStored(keepEntry: true);
      return const <String, Map<String, Object?>>{};
    }
    final String text;
    final String? refsText;
    final Map<String, Map<String, Object?>> entities;
    int entitySize = 0;
    try {
      if (normalised == null) {
        text = jsonEncode(data);
        refsText = null;
        entities = const <String, Map<String, Object?>>{};
      } else {
        text = jsonEncode(normalised.skeleton);
        refsText = jsonEncode(normalised.refs);
        entities = normalised.entities;
        for (final Map<String, Object?> fields in entities.values) {
          entitySize += jsonEncode(fields).length;
        }
      }
    } on Object {
      // Not JSON (a non-finite number): the response is the caller's, not the cache's.
      _drop(captured, key);
      return const <String, Map<String, Object?>>{};
    }
    if (text.length + (refsText?.length ?? 0) + entitySize >
        _maxSizeBytes ~/ 4) {
      notStored();
      return const <String, Map<String, Object?>>{};
    }
    final String writeId = <String>[
      for (int i = 0; i < 4; i++)
        _random.nextInt(_twoTo32).toRadixString(16).padLeft(8, '0'),
    ].join();
    final CacheWriteResult result;
    try {
      result = captured._rows.write(
        key,
        CacheEntry(
          dataJson: text,
          refsJson: refsText,
          fetchedAtMs: fetchTime.millisecondsSinceEpoch,
          writeId: writeId,
        ),
        entities: entities,
        ownWriteIds: <String, String>{
          for (final String entityKey in entities.keys)
            if (captured._entityWriters[entityKey] case final _EntityWriter own)
              entityKey: own.writeId,
        },
      );
    } on Object catch (error) {
      captured._written.remove(key);
      _failed(captured, error);
      return const <String, Map<String, Object?>>{};
    }
    captured._failures = 0;
    result.removed.forEach(captured._written.remove);
    result.removedEntities.forEach(captured._entityWriters.remove);
    captured._written[key] = _Written(
      writeId,
      startGeneration,
      sequence,
      _elapsed(),
    );
    if (normalised != null) {
      for (final MapEntry<String, Map<String, Object?>> entity
          in normalised.entities.entries) {
        captured._entityWriters[entity.key] = (
          sequence: sequence,
          writeId: writeId,
          fields: <String, int>{
            ...?captured._entityWriters[entity.key]?.fields,
            for (final String field in entity.value.keys) field: sequence,
          },
        );
      }
    }
    return entities;
  }

  /// Whether a response with entities, of a request that started in [startGeneration] as request
  /// number [sequence], would move an entity back in time: a mutation of the instance was sent or
  /// ended since it started, or an entity it holds was last written by this partition object from
  /// a request that started later. Its entities would then show in results fresh after it, so
  /// nothing of it is stored (docs/data_connect_entity_cache.md, section 4).
  ///
  /// A new token of the same user is no reason: [write] stores only into the partition object the
  /// request started with, which every change of user leaves; and what was fetched with the new
  /// token started later, so the second rule keeps this response off its entities. Without a user
  /// id a token event may be another identity, and counts like a mutation.
  ///
  /// A response without entities is stored as before: it changes no other result.
  bool _behindItsEntities(
    IdentityPartition partition,
    NormalisedResult normalised,
    int startGeneration,
    int sequence,
  ) {
    if (startGeneration < partition._overtaken) {
      return true;
    }
    for (final String entityKey in normalised.entities.keys) {
      final _EntityWriter? last = partition._entityWriters[entityKey];
      if (last != null && last.sequence > sequence) {
        return true;
      }
    }
    return false;
  }

  /// Whether [provider] gives no Auth token now, so a caller without a user may be answered
  /// from the partition of nobody. That partition holds only what was fetched without an Auth
  /// token, and a provider with a token and no user id (a service account) must neither read it
  /// nor add to it.
  ///
  /// The provider is asked directly and without a refresh, for at most [tokenCheckTimeout]:
  /// App Check is not waited for, so an offline `cacheOnly` does not hang. "Nobody is signed
  /// in" and "no Auth" are the usual answers of a provider without a user and mean no token.
  /// Any other failure, and no answer in time, mean that the token is not known to be absent:
  /// false.
  Future<bool> holdsNoToken(AuthTokenProvider provider) async {
    try {
      final IdTokenResult result = await provider
          .getAccessToken(forceRefresh: false)
          .timeout(tokenCheckTimeout);
      return result.token.isEmpty;
    } on FirebaseNoSignedInUserException {
      return true;
    } on FirebaseApiNotAvailableException {
      return true;
    } on Object {
      return false;
    }
  }

  /// Deletes every partition of the scope, the current one and that of nobody included.
  void clear() {
    final IdentityPartition? current = _current;
    _current = null;
    if (current != null) {
      try {
        current._rows.close();
      } on Object catch (error) {
        _warnOnce('close', 'could not be closed', error);
      }
    }
    try {
      _store.deleteAll(_scopeKey);
    } on Object catch (error) {
      _warn('Data Connect cache: could not be cleared (${_nameOf(error)}).');
    }
  }

  /// Ends the cache of the instance, leaving the current partition as a change of identity
  /// would: the Auth provider cannot be watched, so a sign-out would not be seen.
  void disableUnwatched(Object error) {
    if (!_disabled) {
      _leave();
      _disable('is off: the Auth provider cannot be listened to', error);
    }
  }

  /// Closes the current partition and keeps its data; the instance has no cache afterwards.
  void close() {
    final IdentityPartition? current = _current;
    _current = null;
    _disabled = true;
    if (current != null) {
      try {
        current._rows.close();
      } on Object catch (error) {
        _warnOnce('close', 'could not be closed', error);
      }
    }
  }

  /// Leaves the current partition: destroys a user's, closes the one of nobody.
  void _leave() {
    final IdentityPartition? current = _current;
    if (current == null) {
      return;
    }
    _current = null;
    try {
      if (current._uid != null) {
        current._rows.destroy();
      } else {
        current._rows.close();
      }
    } on Object catch (error) {
      // What is left is deleted at the next sign-in and by clearCache().
      _warn(
        'Data Connect cache: the cached results of the user who left could '
        'not be deleted (${_nameOf(error)}).',
      );
    }
  }

  /// Removes the entry under [key] and what is remembered of it.
  void _drop(IdentityPartition partition, String key) {
    partition._written.remove(key);
    try {
      partition._rows.delete(key).forEach(partition._entityWriters.remove);
    } on Object catch (error) {
      _failed(partition, error);
    }
  }

  void _failed(IdentityPartition partition, Object error) {
    partition._failures++;
    _warnOnce('io', 'a read or a write failed', error);
    if (partition._failures >= maxFailures && identical(partition, _current)) {
      _current = null;
      try {
        partition._rows.close();
      } on Object {
        // Already failing.
      }
      _disable('is off after $maxFailures failures in a row', error);
    }
  }

  void _disable(String what, Object error) {
    _disabled = true;
    _warnOnce('disabled', '$what; this instance runs without a cache', error);
  }

  void _warnFixed(String id, String message) {
    if (_warned.add(id)) {
      _warn(message);
    }
  }

  void _warnOnce(String id, String what, Object error) {
    if (_warned.add(id)) {
      _warn('Data Connect cache: $what (${_nameOf(error)}).');
    }
  }

  /// The fixed reason of a store's own exception, else only the type of [error]: its text may
  /// hold a path.
  static String _nameOf(Object error) => error is CacheStoreException
      ? error.reason
      : error.runtimeType.toString();
}

const String _entityWarning =
    'Data Connect cache: the entity ids of a response do not fit its data; '
    'it was not stored.';

/// 2^32, written out: `1 << 32` is 1 in JavaScript.
const int _twoTo32 = 4294967296;

/// The cached data of one identity and what this object knows about the entries it wrote.
///
/// Made by [QueryCache.partitionFor] and never re-keyed: a caller with another provider or user
/// id gets another object.
@internal
final class IdentityPartition {
  IdentityPartition._(this._provider, this._uid, this._rows);

  final Object _provider;
  final String? _uid;
  final CachePartition _rows;

  /// What this object wrote, by entry key.
  final Map<String, _Written> _written = <String, _Written>{};

  /// The request number of the response that last wrote each entity through this
  /// object, by entity key. None of it is stored.
  final Map<String, _EntityWriter> _entityWriters = <String, _EntityWriter>{};
  int _generation = 0;

  /// The generation the last mutation (or token event without a user id) began: a response with
  /// entities of a request that started in an earlier one is not stored.
  int _overtaken = 0;
  int _failures = 0;

  /// The generation of now: what a request that starts now is stored with.
  int get generation => _generation;

  bool _isFor(Caller caller) =>
      identical(caller.provider, _provider) && caller.uid == _uid;
}

/// The write of this partition object that last wrote an entity: the number of its request, and its [CacheEntry.writeId]; and the number of the request that last brought
/// each field (the store may have dropped a field since).
typedef _EntityWriter = ({
  int sequence,
  String writeId,
  Map<String, int> fields,
});

/// What a partition object remembers of an entry it wrote. None of it is stored.
final class _Written {
  const _Written(this.writeId, this.generation, this.sequence, this.at);

  /// The [CacheEntry.writeId] of the write; null when the response was too large to store.
  final String? writeId;

  /// The generation in which the request started.
  final int generation;

  /// The number of the request among those of the instance.
  final int sequence;

  /// The monotonic clock when the entry was written.
  final Duration at;
}
