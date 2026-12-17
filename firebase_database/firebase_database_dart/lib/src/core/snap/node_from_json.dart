/// JSON to node. JS: `core/snap/nodeFromJSON.ts`; Android: `snapshot/NodeUtilities.java`
/// (`NodeFromJSON`).
///
/// Node to JSON is [Node.toJson] (plain value and export form).
library;

import 'package:firebase_database_dart/src/core/snap/child_key.dart';
import 'package:firebase_database_dart/src/core/snap/child_set.dart';
import 'package:firebase_database_dart/src/core/snap/children_node.dart';
import 'package:firebase_database_dart/src/core/snap/comparators.dart';
import 'package:firebase_database_dart/src/core/snap/index_map.dart';
import 'package:firebase_database_dart/src/core/snap/indexes/index.dart';
import 'package:firebase_database_dart/src/core/snap/indexes/priority_index.dart';
import 'package:firebase_database_dart/src/core/snap/leaf_node.dart';
import 'package:firebase_database_dart/src/core/snap/named_node.dart';
import 'package:firebase_database_dart/src/core/snap/node.dart';
import 'package:firebase_database_dart/src/core/util/sorted_map.dart';

/// The node of [json] (export form accepted: `.priority`, `.value`; other keys starting with `.`
/// ignored), with [priority] when given.
///
/// Numbers are kept as given (server data: `1.0`, `-0.0` and large integers stay as they are).
/// A `List` is read as a map of its indices (null entries skipped), like JS's array branch, but
/// built in linear time like the object branch.
///
/// A name that occurs many times in [json] (the field names of a list of records) gets one
/// [ChildKey] and one string for the whole call. The table lives for this call only: it cannot
/// grow without bound and nothing is shared between two messages or two databases.
Node nodeFromJson(Object? json, [Object? priority]) =>
    _nodeFromJson(json, priority, null, keepHidden: false);

/// The node of server data [json]: as [nodeFromJson], except that an object holding only
/// `.priority` (or only such objects) is kept as hidden state, as the server sends a node emptied
/// by a write below it (`{".priority": p}`, also inside its parent's data). See [ChildrenNode].
/// A `.priority` that is not a valid priority (an object, an array, a boolean) is read as none.
///
/// For data the server sent, never for a user's value.
Node nodeFromServerJson(Object? json) =>
    _nodeFromJson(json, null, null, keepHidden: true);

Node _nodeFromJson(
  Object? json,
  Object? priority,
  Map<String, ChildKey>? keys, {
  required bool keepHidden,
}) {
  if (json == null) {
    return ChildrenNode.empty;
  }

  Object? data = json;
  Object? priorityValue = priority;
  if (data is Map && data.containsKey('.priority')) {
    priorityValue = data['.priority'];
  }

  if (!(priorityValue == null ||
      priorityValue is String ||
      priorityValue is num ||
      (priorityValue is Map && priorityValue.containsKey('.sv')))) {
    // Server data: a priority the client cannot hold (an object, an array, a boolean) is read
    // as no priority, so the rest of the data applies (Android 4ce359b19 keeps it; JS and
    // Android's own parser reject the data). The server sends such data in full again when the
    // listen hash, computed without it, differs from its own.
    if (keepHidden) {
      return _nodeFromJson(
        data is Map ? (<Object?, Object?>{...data}..remove('.priority')) : data,
        null,
        keys,
        keepHidden: true,
      );
    }
    throw ArgumentError.value(
      priorityValue,
      'priority',
      'Invalid priority type found: ${priorityValue.runtimeType}',
    );
  }

  if (data is Map && data.containsKey('.value') && data['.value'] != null) {
    data = data['.value'];
  }

  // Valid leaf nodes include non-objects or server-value wrapper objects.
  if (data is! Map && data is! List || data is Map && data.containsKey('.sv')) {
    return LeafNode(data!, _priorityNode(priorityValue, keys));
  }

  final _ChildrenBuilder builder = _ChildrenBuilder(
    keys ?? <String, ChildKey>{},
    data is List ? data.length : (data as Map<Object?, Object?>).length,
    keepHidden: keepHidden,
  );
  if (data is List) {
    for (int i = 0; i < data.length; i++) {
      builder.add('$i', data[i]);
    }
  } else {
    for (final MapEntry<Object?, Object?> entry
        in (data as Map<Object?, Object?>).entries) {
      builder.add('${entry.key}', entry.value);
    }
  }
  return builder.build(priorityValue);
}

/// The children of one object or list, gathered in arrival order.
///
/// The server sends children in key order, so the keys are checked as they arrive: when they
/// are already strictly ascending the child set is built from them as they are, without a sort
/// and without a [NamedNode] per child. Otherwise they are sorted.
final class _ChildrenBuilder {
  _ChildrenBuilder(this._table, int capacity, {required this.keepHidden})
    : _keys = List<ChildKey>.filled(capacity, ChildKey.min),
      _nodes = List<Node>.filled(capacity, ChildrenNode.empty);

  /// One [ChildKey] per name for the whole call (see [nodeFromJson]).
  final Map<String, ChildKey> _table;
  final bool keepHidden;
  final List<ChildKey> _keys;
  final List<Node> _nodes;
  int _count = 0;
  bool _ascending = true;
  bool _hasPriority = false;
  List<NamedNode>? _hidden;

  void add(String name, Object? childData) {
    // Ignore metadata nodes.
    if (name.startsWith('.')) {
      return;
    }
    final Node node = _nodeFromJson(
      childData,
      null,
      _table,
      keepHidden: keepHidden,
    );
    if (!node.isEmpty) {
      final ChildKey key = _table[name] ??= ChildKey(name);
      if (_ascending && _count > 0 && _keys[_count - 1].compareTo(key) >= 0) {
        _ascending = false;
      }
      _hasPriority = _hasPriority || !node.priority.isEmpty;
      _keys[_count] = key;
      _nodes[_count] = node;
      _count++;
    } else if (node is ChildrenNode && node.holdsHiddenState) {
      (_hidden ??= <NamedNode>[]).add(
        NamedNode(_table[name] ??= ChildKey(name), node),
      );
    }
  }

  Node build(Object? priorityValue) {
    final List<NamedNode>? hidden = _hidden;
    final SortedMap<ChildKey, Node>? hiddenSet = hidden == null
        ? null
        : _childSet(hidden);
    if (_count == 0) {
      if (keepHidden && (priorityValue != null || hiddenSet != null)) {
        return ChildrenNode.withHidden(
          SortedMap<ChildKey, Node>(nameComparator),
          _priorityNode(priorityValue, _table),
          IndexMap.defaultMap,
          hiddenSet,
        );
      }
      return ChildrenNode.empty;
    }

    final SortedMap<ChildKey, Node> childSet = _ascending
        ? SortedMap<ChildKey, Node>.fromSortedLists(
            _exact(_keys),
            _exact(_nodes),
            nameComparator,
          )
        : _childSet(_namedNodes());
    final Node priorityNode = _priorityNode(priorityValue, _table);
    return ChildrenNode.withHidden(
      childSet,
      priorityNode,
      _hasPriority ? _priorityIndexMap() : IndexMap.defaultMap,
      hiddenSet,
    );
  }

  IndexMap _priorityIndexMap() => IndexMap(
    <String, SortedMap<NamedNode, Node>?>{
      '.priority': buildChildSet<NamedNode, Node>(
        _namedNodes(),
        priorityIndex.comparator,
        keyOf: (NamedNode n) => n,
        valueOf: (NamedNode n) => n.node,
      ),
    },
    const <String, Index>{'.priority': priorityIndex},
  );

  List<NamedNode> _namedNodes() => <NamedNode>[
    for (int i = 0; i < _count; i++) NamedNode(_keys[i], _nodes[i]),
  ];

  /// The first [_count] items of [list] (the list itself when it is full).
  List<T> _exact<T>(List<T> list) => _count == list.length
      ? list
      : List<T>.generate(_count, (int i) => list[i], growable: false);
}

SortedMap<ChildKey, Node> _childSet(List<NamedNode> children) =>
    buildChildSet<ChildKey, Node>(
      children,
      nameOnlyComparator,
      keyOf: (NamedNode n) => n.name,
      valueOf: (NamedNode n) => n.node,
      keyCompare: nameComparator,
    );

Node _priorityNode(Object? priority, Map<String, ChildKey>? keys) =>
    priority == null
    ? ChildrenNode.empty
    : _nodeFromJson(priority, null, keys, keepHidden: false);
