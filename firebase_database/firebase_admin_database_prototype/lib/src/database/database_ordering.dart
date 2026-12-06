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

// Data arrives in the REST "export" format (`format=export`): a leaf with a
// priority is `{".value": v, ".priority": p}`, an object with a priority has a
// `.priority` member, and array-like objects may arrive as JSON arrays. The
// helpers below read that format; ordering follows "How Data is Ordered" and
// the JS SDK's indexes.

const _priorityKey = '.priority';
const _valueKey = '.value';

final _integerKey = RegExp(r'^-?(0*)\d{1,10}$');
final _arrayIndexKey = RegExp(r'^(0|[1-9]\d*)$');
final _invalidPathChars = RegExp(r'[\[\].#$\x00-\x1F\x7F]');
final _invalidKeyChars = RegExp(r'[\[\].#$/\x00-\x1F\x7F]');

/// The int32 value of [key], or `null` when it is not an integer key.
int? _tryParseIntKey(String key) {
  if (!_integerKey.hasMatch(key)) return null;
  final value = int.parse(key);
  return value >= -2147483648 && value <= 2147483647 ? value : null;
}

/// Node's `nameCompare`: integer keys first, numerically, then the rest by
/// UTF-16 code units.
int _compareKeys(String a, String b) {
  if (a == b) return 0;
  final aInt = _tryParseIntKey(a);
  final bInt = _tryParseIntKey(b);
  if (aInt != null && bInt != null) {
    return aInt == bInt ? a.length - b.length : aInt.compareTo(bInt);
  }
  if (aInt != null) return -1;
  if (bInt != null) return 1;
  return a.compareTo(b);
}

/// Whether [node] is a leaf (a primitive or a `.value` wrapper).
bool _isLeaf(Object? node) =>
    node is! Map<String, Object?> && node is! List<Object?> ||
    node is Map<String, Object?> && node.containsKey(_valueKey);

/// The primitive of a leaf, or `null` for an object.
Object? _leafValue(Object? node) => switch (node) {
  {_valueKey: final value} => value,
  Map<String, Object?>() || List<Object?>() => null,
  _ => node,
};

/// The priority of [node], or `null`.
Object? _priorityOf(Object? node) =>
    node is Map<String, Object?> ? node[_priorityKey] : null;

/// The children of an object node, unsorted; empty for a leaf.
Map<String, Object?> _childrenOf(Object? node) {
  if (_isLeaf(node)) return const {};
  if (node is List<Object?>) {
    return {
      for (var i = 0; i < node.length; i++)
        if (node[i] != null) '$i': node[i],
    };
  }
  return {
    for (final MapEntry(:key, :value)
        in (node! as Map<String, Object?>).entries)
      if (!key.startsWith('.') && value != null) key: value,
  };
}

/// The node at [path] under [node], or `null`.
Object? _childAt(Object? node, List<String> path) {
  var current = node;
  for (final segment in path) {
    if (current == null || _isLeaf(current)) return null;
    current = switch (current) {
      final List<Object?> list => switch (int.tryParse(segment)) {
        final i? when i >= 0 && i < list.length && '$i' == segment => list[i],
        _ => null,
      },
      final Map<String, Object?> map => map[segment],
      _ => null,
    };
  }
  return current;
}

/// Whether [node] holds no data.
bool _isEmptyNode(Object? node) =>
    node == null || !_isLeaf(node) && _childrenOf(node).isEmpty;

/// `val()`: the plain value, priorities stripped, array-like objects (all
/// keys non-negative integers, more than half filled) as lists, as Node.
Object? _exportToVal(Object? node) {
  if (_isLeaf(node)) return _leafValue(node);
  final children = _childrenOf(node);
  if (children.isEmpty) return null;
  var maxIndex = -1;
  var allIndexes = true;
  for (final key in children.keys) {
    if (_arrayIndexKey.hasMatch(key)) {
      maxIndex = max(maxIndex, int.parse(key));
    } else {
      allIndexes = false;
      break;
    }
  }
  if (allIndexes && maxIndex < 2 * children.length) {
    final list = List<Object?>.filled(maxIndex + 1, null);
    children.forEach(
      (key, child) => list[int.parse(key)] = _exportToVal(child),
    );
    return list;
  }
  final keys = children.keys.toList()..sort(_compareKeys);
  return {for (final key in keys) key: _exportToVal(children[key])};
}

/// `exportVal()`: the export format with objects only (no lists).
Object? _exportVal(Object? node) {
  if (_isLeaf(node)) {
    final priority = _priorityOf(node);
    final value = _leafValue(node);
    return priority == null
        ? value
        : {_valueKey: value, _priorityKey: priority};
  }
  final children = _childrenOf(node);
  if (children.isEmpty) return null;
  final keys = children.keys.toList()..sort(_compareKeys);
  return {
    for (final key in keys) key: _exportVal(children[key]),
    _priorityKey: ?_priorityOf(node),
  };
}

/// Rank of a value in the "by value" order: null < false < true < numbers <
/// strings < objects.
int _valueRank(Object? node) {
  if (_isEmptyNode(node)) return 0;
  if (!_isLeaf(node)) return 5;
  return switch (_leafValue(node)) {
    false => 1,
    true => 2,
    num() => 3,
    String() => 4,
    _ => 0,
  };
}

int _compareValues(Object? a, Object? b) {
  final ra = _valueRank(a);
  final rb = _valueRank(b);
  if (ra != rb) return ra.compareTo(rb);
  return switch ((_leafValue(a), _leafValue(b))) {
    (final num x, final num y) => x.compareTo(y),
    (final String x, final String y) => x.compareTo(y),
    _ => 0,
  };
}

/// Priorities: none < numbers < strings.
int _comparePriorities(Object? a, Object? b) {
  int rank(Object? p) => switch (p) {
    null => 0,
    num() => 1,
    _ => 2,
  };
  final ra = rank(a);
  final rb = rank(b);
  if (ra != rb) return ra.compareTo(rb);
  return switch ((a, b)) {
    (final num x, final num y) => x.compareTo(y),
    (final String x, final String y) => x.compareTo(y),
    _ => 0,
  };
}

/// The index a query orders by.
enum _IndexKind { priority, key, value, child }

final class _Index {
  const _Index(this.kind, [this.childPath = const []]);

  static const priority = _Index(_IndexKind.priority);

  final _IndexKind kind;
  final List<String> childPath;

  /// The REST `orderBy` value (before JSON encoding).
  String get orderBy => switch (kind) {
    _IndexKind.priority => r'$priority',
    _IndexKind.key => r'$key',
    _IndexKind.value => r'$value',
    _IndexKind.child => childPath.join('/'),
  };

  /// Orders the children `(key, node)` of a snapshot by this index, ties by
  /// key.
  int compare(String aKey, Object? aNode, String bKey, Object? bNode) {
    final byIndex = switch (kind) {
      _IndexKind.key => 0,
      _IndexKind.priority => _comparePriorities(
        _priorityOf(aNode),
        _priorityOf(bNode),
      ),
      _IndexKind.value => _compareValues(aNode, bNode),
      _IndexKind.child => _compareValues(
        _childAt(aNode, childPath),
        _childAt(bNode, childPath),
      ),
    };
    return byIndex != 0 ? byIndex : _compareKeys(aKey, bKey);
  }

  /// Whether a change of [oldNode] to [newNode] can move the child (Node's
  /// `indexedValueChanged`).
  bool indexedValueChanged(Object? oldNode, Object? newNode) => switch (kind) {
    _IndexKind.key => false,
    _IndexKind.priority =>
      _comparePriorities(_priorityOf(oldNode), _priorityOf(newNode)) != 0,
    _IndexKind.value => !_deepEquals(oldNode, newNode),
    _IndexKind.child => !_deepEquals(
      _childAt(oldNode, childPath),
      _childAt(newNode, childPath),
    ),
  };

  @override
  bool operator ==(Object other) =>
      other is _Index &&
      other.kind == kind &&
      const ListEquality<String>().equals(other.childPath, childPath);

  @override
  int get hashCode => Object.hash(kind, Object.hashAll(childPath));
}

bool _deepEquals(Object? a, Object? b) =>
    const DeepCollectionEquality().equals(a, b);

/// The children of [node] as `(key, node)` pairs in [index] order.
List<MapEntry<String, Object?>> _sortedChildren(Object? node, _Index index) =>
    _childrenOf(node).entries.toList()
      ..sort((a, b) => index.compare(a.key, a.value, b.key, b.value));

// --- Paths, keys and values ------------------------------------------------

/// Splits and checks a path; empty segments are dropped (`a//b` is `a/b`).
List<String> _parsePath(String path, {String what = 'path'}) {
  final segments = path.split('/').where((s) => s.isNotEmpty).toList();
  for (final segment in segments) {
    if (_invalidPathChars.hasMatch(segment)) {
      throw ArgumentError.value(
        path,
        what,
        'must be a non-empty string and can\'t contain ".", "#", "\$", "[", '
        'or "]"',
      );
    }
    _checkKeyLength(segment, path, what);
  }
  return List.unmodifiable(segments);
}

void _checkKeyLength(String key, Object? context, String what) {
  if (utf8.encode(key).length > 768) {
    throw ArgumentError.value(context, what, 'key longer than 768 bytes');
  }
}

/// Checks a value before it is written: JSON types only, finite numbers,
/// valid keys, `.sv` placeholders, `.value`/`.priority` only where allowed.
void _checkWritable(Object? value, String what) {
  switch (value) {
    case null || bool() || String():
      return;
    case final double d when d.isNaN || d.isInfinite:
      throw ArgumentError.value(value, what, 'contains NaN or Infinity');
    case num():
      return;
    case final List<Object?> list:
      for (final item in list) {
        _checkWritable(item, what);
      }
    case final Map<String, Object?> map:
      if (map.containsKey('.sv')) {
        if (map.length != 1 || !_isServerValue(map['.sv'])) {
          throw ArgumentError.value(value, what, 'invalid server value');
        }
        return;
      }
      if (map.containsKey(_valueKey)) {
        if (map.keys.any((k) => k != _valueKey && k != _priorityKey)) {
          throw ArgumentError.value(
            value,
            what,
            'a ".value" object can only also contain ".priority"',
          );
        }
        final inner = map[_valueKey];
        if (inner is List || inner is Map && !inner.containsKey('.sv')) {
          throw ArgumentError.value(value, what, '".value" must be a leaf');
        }
      }
      for (final MapEntry(:key, value: child) in map.entries) {
        if (key == _priorityKey) {
          _checkPriority(child);
        } else if (key != _valueKey) {
          if (key.isEmpty || _invalidKeyChars.hasMatch(key)) {
            throw ArgumentError.value(
              value,
              what,
              'key "$key" can\'t be empty or contain ".", "#", "\$", "/", '
              '"[", or "]"',
            );
          }
          _checkKeyLength(key, value, what);
        }
        _checkWritable(child, what);
      }
    default:
      throw ArgumentError.value(
        value,
        what,
        'must be null, a bool, a num, a String, a List or a Map with String '
        'keys',
      );
  }
}

bool _isServerValue(Object? sv) => switch (sv) {
  'timestamp' => true,
  {'increment': final num delta} when delta.isFinite => true,
  _ => false,
};

void _checkPriority(Object? priority) {
  switch (priority) {
    case null || String():
      return;
    case final num n when n.isFinite:
      return;
    default:
      throw ArgumentError.value(
        priority,
        'priority',
        'must be null, a finite number or a String',
      );
  }
}

/// [value] with [priority] attached, in the export format.
Object? _withPriority(Object? value, Object? priority) {
  if (value == null) return null;
  if (value is Map<String, Object?> && value.containsKey('.sv')) {
    return {_valueKey: value, _priorityKey: priority};
  }
  if (_isLeaf(value)) {
    return {_valueKey: _leafValue(value), _priorityKey: priority};
  }
  return {..._childrenOf(value), _priorityKey: priority};
}

// --- Push IDs ----------------------------------------------------------------

const _pushChars =
    '-0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ_abcdefghijklmnopqrstuvwxyz';

/// Node's push-ID generator: 8 characters of milliseconds, then 12 random
/// characters, incremented within the same millisecond so that IDs made by
/// one process sort in creation order.
final class _PushIdGenerator {
  _PushIdGenerator([Random? random]) : _random = random ?? Random.secure();

  final Random _random;
  int _lastTime = 0;
  final _lastRandom = List<int>.filled(12, 0);

  String next([int? nowMillis]) {
    var now = nowMillis ?? DateTime.now().millisecondsSinceEpoch;
    final duplicate = now == _lastTime;
    _lastTime = now;
    final time = List<String>.filled(8, '');
    for (var i = 7; i >= 0; i--) {
      time[i] = _pushChars[now % 64];
      now ~/= 64;
    }
    if (!duplicate) {
      for (var i = 0; i < 12; i++) {
        _lastRandom[i] = _random.nextInt(64);
      }
    } else {
      var i = 11;
      for (; i >= 0 && _lastRandom[i] == 63; i--) {
        _lastRandom[i] = 0;
      }
      if (i >= 0) _lastRandom[i]++;
    }
    return time.join() + _lastRandom.map((c) => _pushChars[c]).join();
  }
}
