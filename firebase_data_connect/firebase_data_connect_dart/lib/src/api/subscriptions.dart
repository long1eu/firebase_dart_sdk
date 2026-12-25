/// `QueryRef.subscribe()` in 0.1.0: streams of the results this instance fetches. There is no
/// server push.
library;

import 'dart:async';

import 'package:firebase_data_connect_dart/src/api/refs.dart';
import 'package:firebase_data_connect_dart/src/cache/cache_store.dart';
import 'package:firebase_data_connect_dart/src/cache/entities.dart';
import 'package:firebase_data_connect_dart/src/cache/query_cache.dart';
import 'package:firebase_data_connect_dart/src/errors.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:firebase_data_connect_dart/src/value/json_values.dart';
import 'package:meta/meta.dart';

/// The subscription streams of one `DataConnect` instance, grouped by `operationId`.
///
/// One stream returned by `subscribe` is one listener of its group. The first listener of a group
/// runs the query once; every successful query of that id on the instance then reaches every
/// listener, each decoding its own copy with its own reference. A listener that joins later gets
/// the last data, unless the signed-in user changed since it was stored or [forget] ran (the Auth
/// token changed or the Auth provider was replaced). A response to a request
/// that started before the one last published for a group is dropped: it would replace newer data
/// with older. When the last listener of a group cancels, the group is dropped with its data.
@internal
final class SubscriptionHub {
  /// A hub that reads the signed-in user's id with [uid] (`app.authProvider.uid`).
  ///
  /// [beforeJoin] runs when a stream gets its first listener, before anything is replayed to it:
  /// the place to notice a replaced Auth provider and call [forget].
  ///
  /// [cached] is the cache of the instance, for the first listener of a group: it calls
  /// `deliver` with the cached data of an `operationId` and the time it was fetched, in the
  /// synchronous turn in which it read them for the caller of that moment, or not at all. It
  /// never throws.
  SubscriptionHub({
    required String? Function() uid,
    void Function()? beforeJoin,
    CachedForSubscribe? cached,
  }) : _uid = uid,
       _beforeJoin = beforeJoin,
       _cached = cached;

  final String? Function() _uid;
  final void Function()? _beforeJoin;
  final CachedForSubscribe? _cached;
  final Map<String, _Group> _groups = <String, _Group>{};
  int _lastSequence = 0;

  /// Requests with a sequence number up to this one are not published: they started under an Auth
  /// provider that was replaced since.
  int _droppedThrough = 0;
  bool _closed = false;

  /// The sequence number of a query request that starts now, to pass to [publish] with its data.
  ///
  /// One counter for the instance: the numbers of the requests of one `operationId` grow in the
  /// order they started.
  int nextSequence() => ++_lastSequence;

  /// The number of the request [sequence] when an attempt of it is sent: a new one, or
  /// [sequence] when a [forget] with `inFlight` came since it was taken, so that the data stays
  /// away from the streams although its last attempt was sent after that.
  int resequence(int sequence) =>
      sequence <= _droppedThrough ? sequence : nextSequence();

  /// A broadcast stream of [ref]'s results.
  ///
  /// The group is joined when the stream gets its first listener and left when its last one
  /// cancels. Variables that break the value rules end the stream with their [ArgumentError], and
  /// an `encodeVariables` that throws ends it with what it threw; after [close] it ends with
  /// `client-closed`.
  Stream<QueryResult<Data, Variables>> subscribe<Data, Variables>(
    QueryRef<Data, Variables> ref,
  ) {
    late final _Listener<Data, Variables> listener;
    final StreamController<QueryResult<Data, Variables>> controller =
        StreamController<QueryResult<Data, Variables>>.broadcast(
          onListen: () => _join(listener),
          onCancel: () => _leave(listener),
        );
    listener = _Listener<Data, Variables>(ref, controller);
    return controller.stream;
  }

  /// Drops the data every group keeps for listeners that join later: it was fetched with a token
  /// that is no longer the current one, so two identities with the same user id (none, for two
  /// service accounts) or one user whose claims changed never get it replayed.
  ///
  /// With [inFlight] the responses of the requests that already started are not published either.
  /// That is for a replaced Auth provider and for a changed user: their requests carry the old
  /// identity, and the user id alone does not tell when the same user is signed in again by the
  /// time the response arrives. It is not for a new token of the same user, which the Auth retry
  /// of a request in flight causes itself.
  ///
  /// The cache is the one exception to "never replayed": the first listener of a group still
  /// gets the cached result of the same user and the same provider after a token event, as an
  /// event marked `DataSource.cache`, while the server is asked. A changed user or provider has
  /// another cache partition and gets nothing of it.
  ///
  /// With [sameUser] (a new token of one signed-in user) the listeners that saw the data still
  /// get the newer values of its entities ([refresh]).
  void forget({required bool inFlight, bool sameUser = false}) {
    for (final _Group group in _groups.values) {
      group.replays = false;
      if (inFlight || !sameUser) {
        group
          ..lastData = null
          ..lastFetchTime = null
          ..lastSource = DataSource.server
          ..lastUid = null
          ..places = const <EntityPlace>[]
          ..newer.clear();
      }
    }
    if (inFlight) {
      _droppedThrough = _lastSequence;
    }
  }

  void _join(_Listener<Object?, Object?> listener) {
    try {
      _beforeJoin?.call();
    } on Object catch (error) {
      // The Auth provider could not be watched: nothing is replayed or fetched for this stream.
      listener.end(error);
      return;
    }
    if (_closed) {
      listener.end(clientClosedException());
      return;
    }
    final String id;
    try {
      id = listener.ref.operationId;
    } on Object catch (error) {
      // Variables that break the value rules (ArgumentError), or an encodeVariables that threw:
      // either ends this stream instead of escaping from onListen.
      listener.end(error);
      return;
    }
    listener.id = id;
    final _Group group = _groups.putIfAbsent(id, _Group.new);
    final bool first = group.listeners.isEmpty;
    group.listeners.add(listener);
    if (first) {
      // The fetch does not wait for the cache, and the cache is not shown after the server.
      unawaited(_fetchFirst(listener));
      final CachedForSubscribe? cached = _cached;
      if (cached != null) {
        unawaited(
          cached(id, (CacheHit hit) {
            if (!_closed &&
                identical(_groups[id], group) &&
                group.listeners.contains(listener) &&
                group.lastSequence == null) {
              // The answer it waits for may be of a request that started before these.
              group.addNewer(hit.entities);
              listener.deliver(hit.data, hit.fetchTime, DataSource.cache);
            }
          }),
        );
      }
      return;
    }
    final Map<String, Object?>? last = group.lastData;
    final DateTime? lastFetchTime = group.lastFetchTime;
    if (group.replays &&
        last != null &&
        lastFetchTime != null &&
        group.lastUid == _uid()) {
      listener.current = true;
      listener.deliver(copyJsonObject(last), lastFetchTime, group.lastSource);
    }
  }

  /// Runs the query of the first listener of a group. Its data reaches the group through [publish];
  /// its error goes to that listener only.
  Future<void> _fetchFirst(_Listener<Object?, Object?> listener) async {
    try {
      await fetchQueryData(listener.ref);
    } on Object catch (error) {
      listener.fail(error);
    }
  }

  void _leave(_Listener<Object?, Object?> listener) {
    final String? id = listener.id;
    final _Group? group = id == null ? null : _groups[id];
    if (group == null) {
      return;
    }
    group.listeners.remove(listener);
    if (group.listeners.isEmpty) {
      _groups.remove(id);
    }
  }

  /// Hands [data], the data of a successful query with [operationId] that arrived at [fetchTime], to
  /// every listener of that id, each as its own copy, and keeps both for listeners that join later.
  ///
  /// [uid] is the user who was signed in when the query was sent. When another user (or none) is
  /// signed in now, the data is neither delivered nor kept: the listeners may be that other user's.
  /// A user who changed and is back is not seen here: the owner calls [forget] with `inFlight`
  /// on every change of user.
  ///
  /// [sequence] is the [nextSequence] taken when the request started. Data of a request older than
  /// the one last published for the group is neither delivered nor kept; the same or a newer one
  /// is. Neither is data of a request that started before the last [forget] with `inFlight`. Does
  /// nothing without listeners.
  ///
  /// An entity that the group showed as a later request brought it ([refresh]) keeps those
  /// scalars: [entityIds] name the entities of [data]. So a stream takes the lists of this
  /// answer and never shows an older value of an entity again.
  ///
  /// With [newer], the data belongs to a partition of the cache: the group is linked to its
  /// entities, whether the cache stores the answer or not, and gets what later requests bring of
  /// them ([refresh]). [newer] gives what later requests brought before this answer arrived.
  void publish(
    String operationId,
    Map<String, Object?> data,
    DateTime fetchTime, {
    required String? uid,
    required int sequence,
    List<EntityIdsAtPath> entityIds = const <EntityIdsAtPath>[],
    Map<String, WrittenEntity> Function(Set<String> keys)? newer,
  }) {
    final _Group? group = _groups[operationId];
    if (group == null || group.listeners.isEmpty || _uid() != uid) {
      return;
    }
    if (sequence <= _droppedThrough) {
      return;
    }
    final int? lastSequence = group.lastSequence;
    if (lastSequence != null && sequence < lastSequence) {
      return;
    }
    final List<EntityPlace> places = entityPlacesOf(
      data,
      entityIds,
      cacheKeyOf,
    );
    if (newer != null && places.isNotEmpty) {
      group.addNewer(
        newer(<String>{
          for (final (List<Object?> _, String key) in places) key,
        }),
      );
    }
    group.forgetNewerThrough(sequence);
    final Map<String, Object?> shown = copyJsonObject(data);
    if (group.newer.isNotEmpty) {
      updateScalars(shown, places, (String key, String field, Object? value) {
        final ({int sequence, Object? value})? later = group.newer[key]?[field];
        return later == null ? value : later.value;
      });
    }
    group
      ..lastSequence = sequence
      ..replays = true
      ..places = newer == null ? const <EntityPlace>[] : places
      ..lastData = shown
      ..lastFetchTime = fetchTime
      ..lastSource = DataSource.server
      ..lastUid = uid;
    for (final _Listener<Object?, Object?> listener
        in group.listeners.toList()) {
      listener.current = true;
      listener.deliver(copyJsonObject(shown), fetchTime, DataSource.server);
    }
  }

  /// Gives the groups that show one of [entities] (scalars by entity key, as the cache stored
  /// them from the answer of the request number [sequence] of [uid]) the values that are newer
  /// than theirs, marked `DataSource.cache` with the time the data of the group was fetched; and
  /// keeps the result for listeners that join later.
  ///
  /// A value is newer when [sequence] is larger than the number of the request that brought the
  /// one shown. The rest of the data stays. Only groups linked by [publish] get any: not one
  /// whose data [forget] dropped for another identity, until its next [publish] (a provider
  /// without a user that got a token is not "nobody"). No event when nothing changes, and none
  /// for a listener that joined after a new token and was shown nothing yet: the lists were
  /// fetched with the token before.
  void refresh(
    Map<String, Map<String, Object?>> entities, {
    required String? uid,
    required int sequence,
  }) {
    if (entities.isEmpty || _uid() != uid) {
      return;
    }
    for (final _Group group in _groups.values.toList()) {
      final Map<String, Object?>? shown = group.lastData;
      final DateTime? fetchTime = group.lastFetchTime;
      final int? own = group.lastSequence;
      if (shown == null ||
          fetchTime == null ||
          own == null ||
          own >= sequence ||
          own <= _droppedThrough ||
          group.lastUid != uid ||
          !group.places.any(
            (EntityPlace place) => entities.containsKey(place.$2),
          )) {
        continue;
      }
      final Map<String, Object?> data = copyJsonObject(shown);
      updateScalars(data, group.places, (
        String key,
        String field,
        Object? value,
      ) {
        final Map<String, Object?>? fields = entities[key];
        if (fields == null || !fields.containsKey(field)) {
          return value;
        }
        group.addNewer(<String, WrittenEntity>{
          key: <String, ({int sequence, Object? value})>{
            field: (sequence: sequence, value: fields[field]),
          },
        });
        return group.newer[key]![field]!.value;
      });
      if (jsonEquals(data, shown)) {
        continue;
      }
      group
        ..lastData = data
        ..lastSource = DataSource.cache;
      for (final _Listener<Object?, Object?> listener
          in group.listeners.toList()) {
        if (listener.current) {
          listener.deliver(copyJsonObject(data), fetchTime, DataSource.cache);
        }
      }
    }
  }

  /// Ends every stream with `client-closed`; later streams end with it as soon as they are listened
  /// to. Idempotent.
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    final List<_Listener<Object?, Object?>> listeners =
        <_Listener<Object?, Object?>>[
          for (final _Group group in _groups.values) ...group.listeners,
        ];
    _groups.clear();
    for (final _Listener<Object?, Object?> listener in listeners) {
      listener.end(clientClosedException());
    }
  }
}

/// Reads the cached result of [operationId] for the caller of now and hands it to [deliver] in
/// the turn it was read; see [SubscriptionHub.new].
@internal
typedef CachedForSubscribe =
    Future<void> Function(
      String operationId,
      void Function(CacheHit hit) deliver,
    );

/// The listeners of one `operationId` and the last data they received.
final class _Group {
  final List<_Listener<Object?, Object?>> listeners =
      <_Listener<Object?, Object?>>[];

  /// What the listeners were shown last.
  Map<String, Object?>? lastData;

  /// Whether a listener that joins later gets [lastData]: not once the token it was fetched with
  /// was replaced.
  bool replays = false;

  /// The scalars of entities shown as a request brought them that started after [lastSequence],
  /// by entity key and field.
  final Map<String, WrittenEntity> newer = <String, WrittenEntity>{};

  /// Where the entities stand in [lastData]; empty when it gets no newer values of them.
  List<EntityPlace> places = const <EntityPlace>[];

  /// Remembers those of [entities] that [newer] is for and that are newer than what it holds.
  void addNewer(Map<String, WrittenEntity> entities) {
    final int last = lastSequence ?? 0;
    entities.forEach((String key, WrittenEntity fields) {
      fields.forEach((String field, ({int sequence, Object? value}) shown) {
        if (shown.sequence > last &&
            shown.sequence > (newer[key]?[field]?.sequence ?? 0)) {
          (newer[key] ??= <String, ({int sequence, Object? value})>{})[field] =
              shown;
        }
      });
    });
  }

  /// Drops from [newer] what no request after [sequence] brought.
  void forgetNewerThrough(int sequence) {
    newer.removeWhere((String _, WrittenEntity fields) {
      fields.removeWhere(
        (String _, ({int sequence, Object? value}) shown) =>
            shown.sequence <= sequence,
      );
      return fields.isEmpty;
    });
  }

  DateTime? lastFetchTime;

  /// Where [lastData] came from: the server, or the cache after another response changed one of
  /// its entities.
  DataSource lastSource = DataSource.server;
  String? lastUid;

  /// The [SubscriptionHub.nextSequence] of the request whose data was published last.
  int? lastSequence;
}

/// One stream returned by [SubscriptionHub.subscribe], with the reference that decodes for it.
final class _Listener<Data, Variables> {
  _Listener(this.ref, this._controller);

  final QueryRef<Data, Variables> ref;
  final StreamController<QueryResult<Data, Variables>> _controller;

  /// The group joined; null before the first listen.
  String? id;

  /// Whether it was shown the data of its group: a replay or a published answer.
  bool current = false;

  /// Emits [data], fetched at [fetchTime] from [source], read by [ref], or the `codec-failed`
  /// error of its `decode` on this stream only.
  void deliver(
    Map<String, Object?> data,
    DateTime fetchTime,
    DataSource source,
  ) {
    if (_controller.isClosed) {
      return;
    }
    try {
      _controller.add(queryResultOf(ref, data, fetchTime, source));
    } on DataConnectException catch (error) {
      _controller.addError(error);
    }
  }

  /// Emits [error] on this stream.
  void fail(Object error) {
    if (!_controller.isClosed) {
      _controller.addError(error);
    }
  }

  /// Emits [error] and closes the stream.
  void end(Object error) {
    if (_controller.isClosed) {
      return;
    }
    _controller.addError(error);
    unawaited(_controller.close());
  }
}
