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

/// An event a listener receives.
final class DatabaseEvent {
  DatabaseEvent._(this.type, this.snapshot, [this.previousChildKey]);

  /// What happened.
  final EventType type;

  /// The data: the whole query for [EventType.value], the child otherwise
  /// (its old data for [EventType.childRemoved]).
  final DataSnapshot snapshot;

  /// For `child_added`, `child_changed` and `child_moved`: the key of the
  /// child before this one in query order, or `null` when it is first.
  final String? previousChildKey;

  @override
  String toString() =>
      'DatabaseEvent(${type.wireName}, ${snapshot.key}, '
      'after: $previousChildKey)';
}

/// Timing of listener connections.
@internal
final class DatabaseStreamTiming {
  const DatabaseStreamTiming({
    this.keepAliveTimeout = const Duration(seconds: 60),
    this.initialBackoff = const Duration(seconds: 1),
    this.maxBackoff = const Duration(seconds: 30),
  });

  /// With no event (the server sends `keep-alive` about every 30 s) for this
  /// long, the connection is treated as dropped.
  final Duration keepAliveTimeout;

  /// First reconnect delay; doubles per failed attempt up to [maxBackoff],
  /// with jitter, and resets once a connection delivers data.
  final Duration initialBackoff;

  /// Longest reconnect delay.
  final Duration maxBackoff;
}

/// One listener of a [_QueryStream].
final class _Listener {
  _Listener(this.type, this.controller);

  final EventType type;
  final MultiStreamController<DatabaseEvent> controller;
}

/// Why one connection ended.
enum _ConnectionEnd { ended, authRevoked, cancelled, closed }

/// The single HTTP event stream of one query, shared by all its listeners.
///
/// Holds the query's data as the server sent it (export format), applies
/// `put` and `patch` events, trims it to the query's range and limit (the
/// server sends children that enter a limited window but not those that leave
/// it), and derives Node's events by comparing the data before and after.
final class _QueryStream {
  _QueryStream(this._database, this._query, this._key);

  final Database _database;
  final Query _query;
  final String _key;
  final _listeners = <_Listener>[];
  final _random = Random();

  /// The query's data in export format; meaningful once [_hasData].
  Object? _data;
  bool _hasData = false;
  bool _closed = false;
  bool _running = false;
  Completer<void>? _abort;
  Completer<void>? _sleep;
  Timer? _sleepTimer;
  Duration? _serverRetry;

  DatabaseStreamTiming get _timing => _database._streamTiming;

  void add(_Listener listener) {
    _listeners.add(listener);
    if (_hasData) {
      for (final event in _initialEvents(listener.type)) {
        listener.controller.add(event);
      }
    }
    if (!_running) {
      _running = true;
      unawaited(_run());
    }
  }

  void remove(_Listener listener) {
    _listeners.remove(listener);
    if (_listeners.isEmpty) close();
  }

  /// Stops the connection; listeners still attached get done.
  void close() {
    if (_closed) return;
    _closed = true;
    _database._streams.remove(_key);
    if (!(_abort?.isCompleted ?? true)) _abort!.complete();
    _sleepTimer?.cancel();
    if (!(_sleep?.isCompleted ?? true)) _sleep!.complete();
    for (final listener in [..._listeners]) {
      listener.controller.closeSync();
    }
    _listeners.clear();
  }

  void _fail(FirebaseDatabaseException error) {
    for (final listener in [..._listeners]) {
      listener.controller
        ..addErrorSync(error)
        ..closeSync();
    }
    _listeners.clear();
    close();
  }

  Future<void> _run() async {
    var backoff = _timing.initialBackoff;
    while (!_closed) {
      var gotData = false;
      _ConnectionEnd end;
      try {
        end = await _connect(() => gotData = true);
      } on FirebaseDatabaseException catch (error) {
        if (_isPermanent(error)) {
          if (!_closed) _fail(error);
          return;
        }
        end = _ConnectionEnd.ended;
      } on Object {
        // Network errors, timeouts, aborted requests: reconnect.
        end = _ConnectionEnd.ended;
      }
      if (_closed) return;
      if (end == _ConnectionEnd.authRevoked) {
        // The token expired: reconnect at once; the client sends a fresh one.
        backoff = _timing.initialBackoff;
        continue;
      }
      if (gotData) backoff = _timing.initialBackoff;
      var delay = backoff * (0.5 + _random.nextDouble() / 2);
      if (_serverRetry case final retry? when retry > delay) delay = retry;
      await _wait(delay);
      final doubled = backoff * 2;
      backoff = doubled > _timing.maxBackoff ? _timing.maxBackoff : doubled;
    }
  }

  static bool _isPermanent(FirebaseDatabaseException error) =>
      switch (error.errorCode) {
        DatabaseErrorCode.unavailable ||
        DatabaseErrorCode.unknownError => false,
        _ => true,
      };

  Future<void> _wait(Duration delay) {
    final sleep = _sleep = Completer<void>();
    _sleepTimer = Timer(delay, () {
      if (!sleep.isCompleted) sleep.complete();
    });
    return sleep.future;
  }

  /// One connection: open, read events until it ends.
  Future<_ConnectionEnd> _connect(void Function() onData) async {
    final http = _database._handler.httpClient;
    final abort = _abort = Completer<void>();
    final uri = http.uri(
      _query._path,
      query: {..._query._params.toRest(), 'format': 'export'},
    );
    final response = await http
        .openStream(uri, abortTrigger: abort.future)
        .timeout(_timing.keepAliveTimeout);
    if (_closed) return _ConnectionEnd.closed;
    if (response.statusCode != 200) {
      final body = await response.stream.bytesToString();
      throw FirebaseDatabaseException.fromResponse(response.statusCode, body);
    }

    final done = Completer<_ConnectionEnd>();
    void finish(_ConnectionEnd end) {
      if (!done.isCompleted) done.complete(end);
    }

    Timer? idle;
    void arm() {
      idle?.cancel();
      idle = Timer(
        _timing.keepAliveTimeout,
        () => finish(_ConnectionEnd.ended),
      );
    }

    arm();
    final subscription = response.stream
        .transform(const SseParser())
        .listen(
          (event) {
            arm();
            if (event.retry case final retry?) _serverRetry = retry;
            switch (event.event) {
              case 'put' || 'patch':
                if (_closed) return;
                _apply(event.event, event.data);
                onData();
              case 'cancel':
                finish(_ConnectionEnd.cancelled);
                _fail(
                  FirebaseDatabaseException(
                    DatabaseErrorCode.permissionDenied,
                    event.data.isEmpty ? 'Permission denied' : event.data,
                  ),
                );
              case 'auth_revoked':
                finish(_ConnectionEnd.authRevoked);
            }
          },
          onError: (Object _) => finish(_ConnectionEnd.ended),
          onDone: () => finish(_ConnectionEnd.ended),
          cancelOnError: true,
        );
    final end = await done.future;
    idle?.cancel();
    if (!abort.isCompleted) abort.complete();
    unawaited(subscription.cancel());
    return end;
  }

  void _apply(String type, String json) {
    final Object? payload;
    try {
      payload = jsonDecode(json);
    } on FormatException {
      return;
    }
    if (payload case {'path': final String path, 'data': final data}) {
      final segments = path.split('/').where((s) => s.isNotEmpty).toList();
      var next = _data;
      if (type == 'put') {
        next = _setAt(next, segments, data);
      } else if (data is Map<String, Object?>) {
        for (final MapEntry(:key, :value) in data.entries) {
          next = _setAt(next, [
            ...segments,
            ...key.split('/').where((s) => s.isNotEmpty),
          ], value);
        }
      }
      next = _filter(next, _query._params);
      final first = !_hasData;
      final previous = _data;
      _data = next;
      _hasData = true;
      _emit(first ? null : previous, next, first: first);
    }
  }

  // --- Events -------------------------------------------------------------

  DataSnapshot _snapshot(Object? node) =>
      DataSnapshot._(_query.ref, node, _query._params.index);

  DataSnapshot _childSnapshot(String key, Object? node) =>
      DataSnapshot._(_query.ref.child(key), node, _Index.priority);

  /// Events for a listener that joins after data arrived.
  List<DatabaseEvent> _initialEvents(EventType type) => switch (type) {
    EventType.value => [DatabaseEvent._(type, _snapshot(_data))],
    EventType.childAdded => _childAddedAll(_data),
    _ => const [],
  };

  List<DatabaseEvent> _childAddedAll(Object? node) {
    String? previous;
    return [
      for (final MapEntry(:key, :value) in _sortedChildren(
        node,
        _query._params.index,
      ))
        DatabaseEvent._(
          EventType.childAdded,
          _childSnapshot(key, value),
          (previous, previous = key).$1,
        ),
    ];
  }

  void _emit(Object? before, Object? after, {required bool first}) {
    final events = first
        ? [
            ..._childAddedAll(after),
            DatabaseEvent._(EventType.value, _snapshot(after)),
          ]
        : _diff(before, after);
    for (final event in events) {
      for (final listener in [..._listeners]) {
        if (listener.type == event.type) listener.controller.addSync(event);
      }
    }
  }

  /// Node's event order: removed, added, moved, changed, then value.
  List<DatabaseEvent> _diff(Object? before, Object? after) {
    if (_deepEquals(before, after)) return const [];
    final index = _query._params.index;
    final oldChildren = _childrenOf(before);
    final sorted = _sortedChildren(after, index);
    final previousKey = <String, String?>{};
    String? previous;
    for (final entry in sorted) {
      previousKey[entry.key] = previous;
      previous = entry.key;
    }
    final removed = _sortedChildren(before, index)
        .where((e) => !previousKey.containsKey(e.key))
        .map(
          (e) => DatabaseEvent._(
            EventType.childRemoved,
            _childSnapshot(e.key, e.value),
          ),
        );
    final added = <DatabaseEvent>[];
    final moved = <DatabaseEvent>[];
    final changed = <DatabaseEvent>[];
    for (final MapEntry(:key, :value) in sorted) {
      final snapshot = _childSnapshot(key, value);
      if (!oldChildren.containsKey(key)) {
        added.add(
          DatabaseEvent._(EventType.childAdded, snapshot, previousKey[key]),
        );
      } else if (!_deepEquals(oldChildren[key], value)) {
        if (index.indexedValueChanged(oldChildren[key], value)) {
          moved.add(
            DatabaseEvent._(EventType.childMoved, snapshot, previousKey[key]),
          );
        }
        changed.add(
          DatabaseEvent._(EventType.childChanged, snapshot, previousKey[key]),
        );
      }
    }
    return [
      ...removed,
      ...added,
      ...moved,
      ...changed,
      DatabaseEvent._(EventType.value, _snapshot(after)),
    ];
  }
}

// --- Cache updates -----------------------------------------------------------

/// [node] with [value] written at [path] (export format; `.priority` as the
/// last segment sets a priority). Empty objects collapse to `null`.
Object? _setAt(Object? node, List<String> path, Object? value) {
  if (path.isEmpty) return value;
  final [head, ...rest] = path;
  if (head == _priorityKey && rest.isEmpty) {
    if (_isEmptyNode(node)) return node;
    if (_isLeaf(node)) {
      final leaf = _leafValue(node);
      return value == null ? leaf : {_valueKey: leaf, _priorityKey: value};
    }
    final map = Map<String, Object?>.of(_childrenOf(node));
    if (value != null) map[_priorityKey] = value;
    return map;
  }
  final map = Map<String, Object?>.of(_childrenOf(node));
  if (_priorityOf(node) case final priority? when !_isLeaf(node)) {
    map[_priorityKey] = priority;
  }
  final child = _setAt(map[head], rest, value);
  if (_isEmptyNode(child)) {
    map.remove(head);
  } else {
    map[head] = child;
  }
  return map.keys.any((k) => k != _priorityKey) ? map : null;
}

/// Keeps the children of [node] that the query's range and limit allow.
Object? _filter(Object? node, _QueryParams params) {
  if (params.isDefault || _isLeaf(node)) return node;
  var children = _sortedChildren(
    node,
    params.index,
  ).where((e) => _inRange(params, e.key, e.value)).toList();
  if (params.limit case final limit? when children.length > limit) {
    children = params.limitFromLast
        ? children.sublist(children.length - limit)
        : children.sublist(0, limit);
  }
  if (children.isEmpty) return null;
  return {
    for (final MapEntry(:key, :value) in children) key: value,
    _priorityKey: ?_priorityOf(node),
  };
}

bool _inRange(_QueryParams params, String key, Object? node) {
  if (params.start case final start?) {
    final c = _compareToBound(params.index, key, node, start);
    if (c < 0 || c == 0 && start.exclusive) return false;
  }
  if (params.end case final end?) {
    final c = _compareToBound(params.index, key, node, end);
    if (c > 0 || c == 0 && end.exclusive) return false;
  }
  return true;
}

/// Compares a child with a bound: by the indexed value, then (when the bound
/// names a key) by key. Equal values with no bound key compare equal.
int _compareToBound(_Index index, String key, Object? node, _Bound bound) {
  final byValue = switch (index.kind) {
    _IndexKind.key => _compareKeys(key, bound.value! as String),
    _IndexKind.priority => _comparePriorities(_priorityOf(node), bound.value),
    _IndexKind.value => _compareValues(node, bound.value),
    _IndexKind.child => _compareValues(
      _childAt(node, index.childPath),
      bound.value,
    ),
  };
  if (byValue != 0 || index.kind == _IndexKind.key) return byValue;
  return bound.key == null ? 0 : _compareKeys(key, bound.key!);
}
