// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

part of 'database.dart';

/// Placeholder values the server fills in when it writes them.
abstract final class ServerValue {
  /// The server's time in milliseconds since the Unix epoch (Node:
  /// `ServerValue.TIMESTAMP`).
  static const Map<String, Object> timestamp = {'.sv': 'timestamp'};

  /// Adds [delta] to the current number at the location (or writes [delta]
  /// when there is none or it is not a number).
  static Map<String, Object> increment(num delta) => {
    '.sv': {'increment': delta},
  };
}

/// One end of a query range.
final class _Bound {
  const _Bound(this.value, this.key, {required this.exclusive});

  final Object? value;
  final String? key;
  final bool exclusive;

  /// The REST value: the JSON value, plus `,"key"` for a key tie-breaker.
  String get rest => key == null
      ? jsonEncode(value)
      : '${jsonEncode(value)},${jsonEncode(key)}';

  @override
  bool operator ==(Object other) =>
      other is _Bound &&
      other.value == value &&
      other.key == key &&
      other.exclusive == exclusive;

  @override
  int get hashCode => Object.hash(value, key, exclusive);
}

/// The ordering, range and limit of a [Query].
final class _QueryParams {
  const _QueryParams({
    this.index = _Index.priority,
    this.orderBySet = false,
    this.start,
    this.end,
    this.limit,
    this.limitFromLast = false,
  });

  static const none = _QueryParams();

  final _Index index;
  final bool orderBySet;
  final _Bound? start;
  final _Bound? end;
  final int? limit;
  final bool limitFromLast;

  bool get isDefault =>
      !orderBySet && start == null && end == null && limit == null;

  _QueryParams copyWith({
    _Index? index,
    bool? orderBySet,
    _Bound? start,
    _Bound? end,
    int? limit,
    bool? limitFromLast,
  }) => _QueryParams(
    index: index ?? this.index,
    orderBySet: orderBySet ?? this.orderBySet,
    start: start ?? this.start,
    end: end ?? this.end,
    limit: limit ?? this.limit,
    limitFromLast: limitFromLast ?? this.limitFromLast,
  );

  /// The REST query parameters, as the JS SDK's
  /// `queryParamsToRestQueryStringParameters`: nothing for a plain location,
  /// otherwise always an `orderBy` (`$priority` when none was chosen).
  Map<String, String> toRest() {
    if (isDefault) return const {};
    return {
      'orderBy': jsonEncode(index.orderBy),
      if (start case final start?)
        start.exclusive ? 'startAfter' : 'startAt': start.rest,
      if (end case final end?) end.exclusive ? 'endBefore' : 'endAt': end.rest,
      if (limit case final limit?)
        limitFromLast ? 'limitToLast' : 'limitToFirst': '$limit',
    };
  }

  @override
  bool operator ==(Object other) =>
      other is _QueryParams &&
      other.index == index &&
      other.orderBySet == orderBySet &&
      other.start == start &&
      other.end == end &&
      other.limit == limit &&
      other.limitFromLast == limitFromLast;

  @override
  int get hashCode =>
      Object.hash(index, orderBySet, start, end, limit, limitFromLast);
}

/// A sorted, filtered and limited view of a location.
///
/// Queries are immutable: each method returns a new one. Results are read
/// with [get] (and, in later stages, listened to). A query that is a plain
/// location is a [Reference].
interface class Query {
  Query._(this._database, this._path, this._params);

  final Database _database;
  final List<String> _path;
  final _QueryParams _params;

  /// The location this query reads.
  Reference get ref => Reference._(_database, _path);

  /// Orders the results by the value of the child at [path].
  Query orderByChild(String path) {
    final segments = _parsePath(path);
    if (segments.isEmpty) {
      throw ArgumentError.value(path, 'path', 'must not be empty');
    }
    if (segments.first == r'$key' ||
        segments.first == r'$value' ||
        segments.first == r'$priority') {
      throw ArgumentError.value(
        path,
        'path',
        'use orderByKey(), orderByValue() or orderByPriority() instead',
      );
    }
    return _orderBy(_Index(_IndexKind.child, segments), 'orderByChild');
  }

  /// Orders the results by key.
  Query orderByKey() => _orderBy(const _Index(_IndexKind.key), 'orderByKey');

  /// Orders the results by value.
  Query orderByValue() =>
      _orderBy(const _Index(_IndexKind.value), 'orderByValue');

  /// Orders the results by priority.
  Query orderByPriority() => _orderBy(_Index.priority, 'orderByPriority');

  /// Starts at [value] (and, among equal values, at [key]).
  Query startAt(Object? value, {String? key}) =>
      _start(value, key, exclusive: false, method: 'startAt');

  /// Starts after [value] (and, among equal values, after [key]).
  Query startAfter(Object? value, {String? key}) =>
      _start(value, key, exclusive: true, method: 'startAfter');

  /// Ends at [value] (and, among equal values, at [key]).
  Query endAt(Object? value, {String? key}) =>
      _end(value, key, exclusive: false, method: 'endAt');

  /// Ends before [value] (and, among equal values, before [key]).
  Query endBefore(Object? value, {String? key}) =>
      _end(value, key, exclusive: true, method: 'endBefore');

  /// Only children equal to [value] (and, if given, with [key]).
  Query equalTo(Object? value, {String? key}) {
    if (_params.start != null || _params.end != null) {
      throw StateError(
        'Query.equalTo: Starting or ending point was already set (by another '
        'call to startAt, startAfter, endAt, endBefore or equalTo).',
      );
    }
    return _start(
      value,
      key,
      exclusive: false,
      method: 'equalTo',
    )._end(value, key, exclusive: false, method: 'equalTo');
  }

  /// The first [limit] children in query order.
  Query limitToFirst(int limit) => _limit(limit, fromLast: false);

  /// The last [limit] children in query order.
  Query limitToLast(int limit) => _limit(limit, fromLast: true);

  /// Reads the query's data from the server.
  Future<DataSnapshot> get() async {
    final node = await _database._handler.get(_path, _params.toRest());
    return DataSnapshot._(ref, node, _params.index);
  }

  /// The first event of [type].
  ///
  /// For [EventType.value] this is one read, like [get]. For the child event
  /// types it is the first such event of a listener, so it waits for one (a
  /// query with no children never completes `childAdded`, as in Node).
  Future<DataSnapshot> once([EventType type = EventType.value]) async {
    if (type == EventType.value) return get();
    return (await on(type).first).snapshot;
  }

  /// Listens for events of [type] on this query.
  ///
  /// All listeners of one query share one HTTP event stream, opened by the
  /// first `listen` and closed when the last subscription is cancelled (Node:
  /// `on()` and `off()`). The first events come from the initial data: one
  /// `value`, or a `childAdded` per child in query order. A rules denial
  /// (at connect or later) ends the stream with
  /// `database/permission-denied`; dropped connections are reopened with
  /// backoff and only real changes are reported after a reconnect.
  Stream<DatabaseEvent> on(EventType type) => Stream.multi((controller) {
    final stream = _database._streamOf(this);
    final listener = _Listener(type, controller);
    controller.onCancel = () => stream.remove(listener);
    stream.add(listener);
  });

  /// `value` events: the whole query result whenever it changes.
  Stream<DatabaseEvent> get onValue => on(EventType.value);

  /// `child_added` events.
  Stream<DatabaseEvent> get onChildAdded => on(EventType.childAdded);

  /// `child_changed` events.
  Stream<DatabaseEvent> get onChildChanged => on(EventType.childChanged);

  /// `child_removed` events.
  Stream<DatabaseEvent> get onChildRemoved => on(EventType.childRemoved);

  /// `child_moved` events: a child's position in query order changed.
  Stream<DatabaseEvent> get onChildMoved => on(EventType.childMoved);

  Query _orderBy(_Index index, String method) {
    if (_params.orderBySet) {
      throw StateError(
        "Query.$method: You can't combine multiple orderBy calls.",
      );
    }
    final params = _params.copyWith(index: index, orderBySet: true);
    _checkBounds(params, method);
    return Query._(_database, _path, params);
  }

  Query _start(
    Object? value,
    String? key, {
    required bool exclusive,
    required String method,
  }) {
    if (_params.start != null) {
      throw StateError(
        'Query.$method: Starting point was already set (by another call to '
        'startAt, startAfter or equalTo).',
      );
    }
    final params = _params.copyWith(
      start: _Bound(
        _checkBoundValue(value, key, method),
        key,
        exclusive: exclusive,
      ),
    );
    _checkBounds(params, method);
    return Query._(_database, _path, params);
  }

  Query _end(
    Object? value,
    String? key, {
    required bool exclusive,
    required String method,
  }) {
    if (_params.end != null) {
      throw StateError(
        'Query.$method: Ending point was already set (by another call to '
        'endAt, endBefore or equalTo).',
      );
    }
    final params = _params.copyWith(
      end: _Bound(
        _checkBoundValue(value, key, method),
        key,
        exclusive: exclusive,
      ),
    );
    _checkBounds(params, method);
    return Query._(_database, _path, params);
  }

  Query _limit(int limit, {required bool fromLast}) {
    final method = fromLast ? 'limitToLast' : 'limitToFirst';
    if (limit <= 0) {
      throw ArgumentError.value(limit, 'limit', 'must be a positive integer');
    }
    if (_params.limit != null) {
      throw StateError(
        'Query.$method: Limit was already set (by another call to '
        'limitToFirst or limitToLast).',
      );
    }
    return Query._(
      _database,
      _path,
      _params.copyWith(limit: limit, limitFromLast: fromLast),
    );
  }

  static Object? _checkBoundValue(Object? value, String? key, String method) {
    switch (value) {
      case null || bool() || String():
        break;
      case final num n when n.isFinite:
        break;
      default:
        throw ArgumentError.value(
          value,
          'value',
          'Query.$method: must be null, a bool, a finite number or a String',
        );
    }
    if (key != null && (key.isEmpty || _invalidKeyChars.hasMatch(key))) {
      throw ArgumentError.value(key, 'key', 'Query.$method: invalid key');
    }
    return value;
  }

  /// The checks of the JS SDK's `validateQueryEndpoints` for the index.
  static void _checkBounds(_QueryParams params, String method) {
    final bounds = [?params.start, ?params.end];
    switch (params.index.kind) {
      case _IndexKind.key:
        for (final bound in bounds) {
          if (bound.key != null) {
            throw ArgumentError(
              'Query.$method: When ordering by key, you may only pass one '
              'argument to startAt(), endAt(), or equalTo().',
            );
          }
          if (bound.value is! String) {
            throw ArgumentError(
              'Query.$method: When ordering by key, the argument passed to '
              'startAt(), startAfter(), endAt(), endBefore(), or equalTo() '
              'must be a string.',
            );
          }
        }
      case _IndexKind.priority:
        for (final bound in bounds) {
          if (bound.value is bool) {
            throw ArgumentError(
              'Query.$method: When ordering by priority, the first argument '
              'passed to startAt(), startAfter(), endAt(), endBefore(), or '
              'equalTo() must be a valid priority value (null, a number, or a '
              'string).',
            );
          }
        }
      case _IndexKind.value || _IndexKind.child:
        break;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is Query &&
      identical(other._database, _database) &&
      const ListEquality<String>().equals(other._path, _path) &&
      other._params == _params;

  @override
  int get hashCode =>
      Object.hash(identityHashCode(_database), Object.hashAll(_path), _params);

  /// The absolute URL of this location (Node: `toString()`).
  @override
  String toString() => _database._handler.httpClient.target.urlOf(_path);

  /// Same as [toString] (Node: `toJSON()`).
  String toJson() => toString();
}

/// A location in the database, used to read and write its data.
interface class Reference extends Query {
  Reference._(Database database, List<String> path)
    : super._(database, path, _QueryParams.none);

  @override
  Reference get ref => this;

  /// The last segment of the path, or `null` at the root.
  String? get key => _path.isEmpty ? null : _path.last;

  /// The parent location, or `null` at the root.
  Reference? get parent => _path.isEmpty
      ? null
      : Reference._(_database, _path.sublist(0, _path.length - 1));

  /// The root of the database.
  Reference get root => Reference._(_database, const []);

  /// The location at [path] relative to this one.
  Reference child(String path) =>
      Reference._(_database, [..._path, ..._parsePath(path)]);

  /// Replaces the data at this location with [value]; `null` deletes it.
  Future<void> set(Object? value) {
    _checkWritable(value, 'value');
    return _database._handler.set(_path, value);
  }

  /// Replaces the data at this location with [value] and its priority.
  Future<void> setWithPriority(Object? value, Object? priority) {
    _checkWritable(value, 'value');
    _checkPriority(priority);
    return _database._handler.set(_path, _withPriority(value, priority));
  }

  /// Sets the priority of the data at this location.
  Future<void> setPriority(Object? priority) {
    _checkPriority(priority);
    return _database._handler.set([..._path, _priorityKey], priority);
  }

  /// Writes several children at once; keys may be paths (`a/b`).
  ///
  /// Locations the map does not name are left as they are. An empty map
  /// sends nothing, as Node.
  Future<void> update(Map<String, Object?> values) async {
    if (values.isEmpty) return;
    final paths = <List<String>>[];
    for (final MapEntry(:key, :value) in values.entries) {
      final path = _parseUpdatePath(key);
      if (path.isEmpty) {
        throw ArgumentError.value(key, 'values', 'empty path');
      }
      if (path.last == _priorityKey) {
        _checkPriority(value);
      } else {
        _checkWritable(value, 'values');
      }
      paths.add(path);
    }
    paths.sort((a, b) {
      for (var i = 0; i < min(a.length, b.length); i++) {
        final byKey = a[i].compareTo(b[i]);
        if (byKey != 0) return byKey;
      }
      return a.length - b.length;
    });
    for (var i = 1; i < paths.length; i++) {
      final previous = paths[i - 1];
      final current = paths[i];
      if (previous.length <= current.length &&
          const ListEquality<String>().equals(
            previous,
            current.sublist(0, previous.length),
          )) {
        throw ArgumentError(
          'Reference.update: path ${previous.join('/')} is an ancestor of '
          '${current.join('/')}',
        );
      }
    }
    await _database._handler.update(_path, {
      for (final MapEntry(:key, :value) in values.entries)
        _parseUpdatePath(key).join('/'): value,
    });
  }

  /// The segments of an [update] key. As in Node, the last one may be
  /// `.priority`, which sets the priority of the location before it.
  static List<String> _parseUpdatePath(String key) {
    final segments = key.split('/').where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty || segments.last != _priorityKey) {
      return _parsePath(key, what: 'values');
    }
    segments.removeLast();
    return [..._parsePath(segments.join('/'), what: 'values'), _priorityKey];
  }

  /// Deletes the data at this location.
  Future<void> remove() => _database._handler.remove(_path);

  /// Atomically modifies the data at this location.
  ///
  /// [handler] gets the current value (as `val()` returns it) and returns
  /// [TransactionUpdate.set] with the new value (`null` deletes) or
  /// [TransactionUpdate.abort]. The write is conditional on the data not
  /// having changed (ETag); when it has, [handler] runs again with the new
  /// value, up to 25 times, then the call fails with `database/max-retries`.
  /// An abort completes with `committed: false`; an exception thrown by
  /// [handler] fails the call and nothing is written. The data's priority is
  /// kept.
  ///
  /// Node's `applyLocally` and `onComplete` do not apply: there is no local
  /// cache, and the returned future completes instead.
  Future<TransactionResult> transaction(TransactionHandler handler) =>
      _database._handler.transaction(this, handler);

  /// Creates a child with a new push ID (chronologically ordered) and, if
  /// [value] is given, writes it there.
  ///
  /// Node returns a thenable reference; here [ThenableReference.future]
  /// completes when the write does.
  ThenableReference push([Object? value]) {
    final key = _database._pushIds.next();
    final path = [..._path, key];
    if (value == null) {
      return ThenableReference._(
        _database,
        path,
        Future.value(Reference._(_database, path)),
      );
    }
    _checkWritable(value, 'value');
    final reference = Reference._(_database, path);
    return ThenableReference._(
      _database,
      path,
      _database._handler.set(path, value).then((_) => reference),
    );
  }
}

/// The result of [Reference.push]: the new location, plus [future] for the
/// write.
final class ThenableReference extends Reference {
  ThenableReference._(super.database, super.path, this.future) : super._();

  /// Completes with this location when the write is done (at once when no
  /// value was given).
  final Future<Reference> future;
}

/// The data at a location (or the results of a query) at one moment.
final class DataSnapshot {
  DataSnapshot._(this.ref, this._node, this._index);

  /// The location of this data.
  final Reference ref;

  /// The data in export format.
  final Object? _node;

  /// The order of the children.
  final _Index _index;

  late final List<MapEntry<String, Object?>> _sorted = _sortedChildren(
    _node,
    _index,
  );

  /// The key of the location.
  String? get key => ref.key;

  /// The data as `null`, `bool`, `num`, `String`, `List<Object?>` or
  /// `Map<String, Object?>`, without priorities.
  Object? val() => _exportToVal(_node);

  /// The data with priorities (`.priority`, `.value`), as Node's
  /// `exportVal()`.
  Object? exportVal() => _exportVal(_node);

  /// Whether there is data.
  bool exists() => !_isEmptyNode(_node);

  /// The snapshot of the location at [path] below this one.
  DataSnapshot child(String path) {
    final segments = _parsePath(path);
    return DataSnapshot._(
      ref.child(path),
      _childAt(_node, segments),
      _Index.priority,
    );
  }

  /// Whether there is data at [path].
  bool hasChild(String path) => child(path).exists();

  /// Whether the data has children.
  bool hasChildren() => _sorted.isNotEmpty;

  /// The number of children.
  int numChildren() => _sorted.length;

  /// The priority of the data, or `null`.
  Object? getPriority() => _priorityOf(_node);

  /// Calls [action] for each child in query order; stops (and returns
  /// `true`) when [action] returns `true`.
  bool forEach(bool? Function(DataSnapshot child) action) {
    for (final child in children) {
      if (action(child) ?? false) return true;
    }
    return false;
  }

  /// The children in query order.
  Iterable<DataSnapshot> get children => _sorted.map(
    (e) => DataSnapshot._(ref.child(e.key), e.value, _Index.priority),
  );

  /// Same as [exportVal] (Node: `toJSON()`).
  Object? toJson() => exportVal();

  @override
  String toString() => 'DataSnapshot($ref, ${val()})';
}

/// The kinds of events a listener receives.
enum EventType {
  value('value'),
  childAdded('child_added'),
  childChanged('child_changed'),
  childRemoved('child_removed'),
  childMoved('child_moved');

  const EventType(this.wireName);

  /// Node's name for the event type.
  final String wireName;
}

/// What a transaction handler returns: a new value, or abort.
///
/// Node aborts when the handler returns `undefined` and deletes on `null`;
/// Dart has one `null`, so abort has its own value.
sealed class TransactionUpdate {
  const TransactionUpdate._();

  /// Write [value] (`null` deletes the data).
  const factory TransactionUpdate.set(Object? value) = _TransactionSet;

  /// Write nothing; the transaction completes with `committed: false`.
  const factory TransactionUpdate.abort() = _TransactionAbort;
}

final class _TransactionSet extends TransactionUpdate {
  const _TransactionSet(this.value) : super._();

  final Object? value;
}

final class _TransactionAbort extends TransactionUpdate {
  const _TransactionAbort() : super._();
}

/// Computes a transaction's new data from the current value.
typedef TransactionHandler = TransactionUpdate Function(Object? currentData);

/// The outcome of [Reference.transaction].
final class TransactionResult {
  TransactionResult._({required this.committed, required this.snapshot});

  /// Whether the new value was written (false when the handler aborted).
  final bool committed;

  /// The data at the location after the transaction (the current data when
  /// it aborted).
  final DataSnapshot snapshot;

  /// Node's `toJSON()`.
  Map<String, Object?> toJson() => {
    'committed': committed,
    'snapshot': snapshot.toJson(),
  };
}
