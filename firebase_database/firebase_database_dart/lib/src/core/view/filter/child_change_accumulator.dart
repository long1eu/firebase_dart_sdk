/// Collects child changes, merging several for one child. JS: `core/view/ChildChangeAccumulator.ts`;
/// Android: `core/view/filter/ChildChangeAccumulator.java`.
library;

import 'package:firebase_database_dart/src/core/snap/child_key.dart';
import 'package:firebase_database_dart/src/core/snap/children_node.dart';
import 'package:firebase_database_dart/src/core/snap/indexes/priority_index.dart';
import 'package:firebase_database_dart/src/core/snap/node.dart';
import 'package:firebase_database_dart/src/core/view/change.dart';
import 'package:firebase_database_dart/src/core/view/event.dart';

/// Accumulates child changes; a remove after an add cancels out, and so on.
final class ChildChangeAccumulator {
  /// Creates an empty accumulator.
  ChildChangeAccumulator() : _summary = false;

  /// An accumulator read through [isNotEmpty], for a view that needs to know whether a child
  /// changed but not which (no JS or Android counterpart). It answers as the full one would,
  /// without walking a whole-node change that is the only change of the operation.
  ChildChangeAccumulator.summary() : _summary = true;

  final bool _summary;

  // Insertion ordered, as the JS `Map`; the event generator sorts each type anyway.
  final Map<ChildKey, Change> _changeMap = <ChildKey, Change>{};

  // A whole-node change of a summary accumulator, not yet walked into [_changeMap].
  Node? _pendingOld;
  Node? _pendingNew;

  /// Records the child changes from [oldSnap] to [newSnap]: the children removed, changed and
  /// added (the walk of JS `IndexedFilter.updateFullNode`). A summary accumulator keeps the
  /// first change of an operation unwalked; [trackChildChange] walks it before any later change.
  void trackFullNodeChange(Node oldSnap, Node newSnap) {
    if (_summary && _changeMap.isEmpty && _pendingNew == null) {
      _pendingOld = oldSnap;
      _pendingNew = newSnap;
      return;
    }
    _walk(oldSnap, newSnap);
  }

  void _walk(Node oldSnap, Node newSnap) {
    if (!oldSnap.isLeafNode) {
      oldSnap.forEachChild(priorityIndex, (ChildKey key, Node childNode) {
        if (!newSnap.hasChild(key)) {
          trackChildChange(Change.childRemoved(key, childNode));
        }
        return false;
      });
    }
    if (!newSnap.isLeafNode) {
      newSnap.forEachChild(priorityIndex, (ChildKey key, Node childNode) {
        if (oldSnap.hasChild(key)) {
          final Node oldChild = oldSnap.getImmediateChild(key);
          if (oldChild != childNode) {
            trackChildChange(Change.childChanged(key, childNode, oldChild));
          }
        } else {
          trackChildChange(Change.childAdded(key, childNode));
        }
        return false;
      });
    }
  }

  void _walkPending() {
    final Node? oldSnap = _pendingOld;
    final Node? newSnap = _pendingNew;
    if (oldSnap == null || newSnap == null) {
      return;
    }
    _pendingOld = null;
    _pendingNew = null;
    _walk(oldSnap, newSnap);
  }

  /// Whether any change is accumulated.
  ///
  /// An unwalked whole-node change is the only one, and its walk would give a change per child
  /// that differs: there is one when the children differ.
  bool get isNotEmpty {
    final Node? oldSnap = _pendingOld;
    final Node? newSnap = _pendingNew;
    if (oldSnap == null || newSnap == null) {
      return _changeMap.isNotEmpty;
    }
    final bool oldHasNone = oldSnap.isLeafNode || oldSnap.isEmpty;
    final bool newHasNone = newSnap.isLeafNode || newSnap.isEmpty;
    if (oldHasNone || newHasNone) {
      return oldHasNone != newHasNone;
    }
    return !ChildrenNode.sameChildren(
      oldSnap as ChildrenNode,
      newSnap as ChildrenNode,
    );
  }

  /// Records [change] (a child added, changed or removed change), merged with an earlier change
  /// of the same child as JS `ChildChangeAccumulator.trackChildChange`:
  ///
  /// - removed then added: changed (old node from the remove);
  /// - added then removed: nothing;
  /// - changed then removed: removed (with the old node of the change);
  /// - added then changed: added (with the new node);
  /// - changed then changed: changed (new node of the second, old node of the first);
  /// - any other pair throws a [StateError].
  void trackChildChange(Change change) {
    _walkPending();
    final EventType type = change.eventType;
    final ChildKey? childKey = change.childKey;
    if (type != EventType.childAdded &&
        type != EventType.childChanged &&
        type != EventType.childRemoved) {
      throw StateError('Only child changes supported for tracking');
    }
    if (childKey == null || childKey.isPriorityKey) {
      throw StateError('Only non-priority child changes can be tracked.');
    }
    final Change? oldChange = _changeMap[childKey];
    if (oldChange == null) {
      _changeMap[childKey] = change;
      return;
    }
    final EventType oldType = oldChange.eventType;
    if (type == EventType.childAdded && oldType == EventType.childRemoved) {
      _changeMap[childKey] = Change.childChanged(
        childKey,
        change.node,
        oldChange.node,
      );
    } else if (type == EventType.childRemoved &&
        oldType == EventType.childAdded) {
      _changeMap.remove(childKey);
    } else if (type == EventType.childRemoved &&
        oldType == EventType.childChanged) {
      _changeMap[childKey] = Change.childRemoved(childKey, oldChange.oldNode!);
    } else if (type == EventType.childChanged &&
        oldType == EventType.childAdded) {
      _changeMap[childKey] = Change.childAdded(childKey, change.node);
    } else if (type == EventType.childChanged &&
        oldType == EventType.childChanged) {
      _changeMap[childKey] = Change.childChanged(
        childKey,
        change.node,
        oldChange.oldNode!,
      );
    } else {
      throw StateError(
        'Illegal combination of changes: $change occurred after $oldChange',
      );
    }
  }

  /// The accumulated changes, in the order their children were first tracked (JS
  /// `ChildChangeAccumulator.getChanges`).
  List<Change> get changes {
    _walkPending();
    return List<Change>.of(_changeMap.values);
  }
}
