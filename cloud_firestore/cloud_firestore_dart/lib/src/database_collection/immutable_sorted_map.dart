// File created by
// Lung Razvan <long1eu>
// on 19/09/2018

import 'package:cloud_firestore_dart/src/database_collection/array_sorted_map.dart';
import 'package:cloud_firestore_dart/src/database_collection/llrb_node.dart';
import 'package:cloud_firestore_dart/src/database_collection/rb_tree_sorted_map.dart';

typedef KeyTranslator<C, D> = D Function(C key);

/// Whether [list] is in ascending order of [comparator] applied to [keyOf] of its elements.
bool isSortedBy<E, K>(
  List<E> list,
  K Function(E element) keyOf,
  Comparator<K> comparator,
) {
  for (int i = 1; i < list.length; i++) {
    if (comparator(keyOf(list[i - 1]), keyOf(list[i])) > 0) {
      return false;
    }
  }
  return true;
}

abstract class ImmutableSortedMap<K, V> extends Iterable<MapEntry<K, V>> {
  const ImmutableSortedMap();

  factory ImmutableSortedMap.emptyMap(Comparator<K> comparator) {
    return ArraySortedMap<K, V>(comparator);
  }

  factory ImmutableSortedMap.fromMap(
    Map<K, V> values,
    Comparator<K> comparator,
  ) {
    if (values.length < arrayToRbTreeSizeThreshold) {
      return ArraySortedMap<K, V>.fromMap(values, comparator);
    } else {
      return RBTreeSortedMap<K, V>.fromMap(values, comparator);
    }
  }

  /// A map of [keys], which must be sorted by [comparator] and distinct, to the [values] at the same positions. Built
  /// in linear time, without comparing the keys. The lists are kept; the caller must not change them.
  factory ImmutableSortedMap.fromSortedLists(
    List<K> keys,
    List<V> values,
    Comparator<K> comparator,
  ) {
    if (keys.length < arrayToRbTreeSizeThreshold) {
      return ArraySortedMap<K, V>(comparator, keys, values);
    } else {
      return RBTreeSortedMap<K, V>.fromSortedLists(keys, values, comparator);
    }
  }

  /// The size threshold where we use a tree backed sorted map instead of an
  /// array backed sorted map. This is a more or less arbitrary chosen value,
  /// that was chosen to be large enough to fit most of object kind of Database
  /// data, but small enough to not notice degradation in performance for
  /// inserting and lookups. Feel free to empirically determine this constant,
  /// but don't expect much gain in real world performance.
  static const int arrayToRbTreeSizeThreshold = 25;

  static ImmutableSortedMap<A, C> buildFrom<A, B, C>(
    List<A> keys,
    Map<B, C> values,
    KeyTranslator<A, B> translator,
    Comparator<A> comparator,
  ) {
    if (keys.length < arrayToRbTreeSizeThreshold) {
      return ArraySortedMap.buildFrom(keys, values, translator, comparator);
    } else {
      return RBTreeSortedMap.buildFrom(keys, values, translator, comparator);
    }
  }

  static KeyTranslator<A, A> identityTranslator<A>() =>
      (A key) => key;

  bool containsKey(K key);

  V? operator [](K key);

  ImmutableSortedMap<K, V> remove(K key);

  ImmutableSortedMap<K, V> insert(K key, V value);

  K? get minKey;

  K? get maxKey;

  @override
  int get length;

  @override
  bool get isEmpty;

  void inOrderTraversal(NodeVisitor<K, V> visitor);

  @override
  Iterator<MapEntry<K, V>> get iterator;

  Iterator<MapEntry<K, V>> get reverseIterator;

  Iterator<MapEntry<K, V>> iteratorFrom(K key);

  Iterator<MapEntry<K, V>> reverseIteratorFrom(K key);

  K? getPredecessorKey(K key);

  K? getSuccessorKey(K key);

  int indexOf(K key);

  Comparator<K> get comparator;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }

    if (other is! ImmutableSortedMap) {
      return false;
    }

    final ImmutableSortedMap<dynamic, dynamic> that = other;

    // Read through `dynamic` so the comparator's type argument isn't checked
    // (a Comparator<String> is not a Comparator<dynamic> at runtime).
    final Object? thatComparator = (that as dynamic).comparator;
    final Object thisComparator = comparator;
    if (thisComparator != thatComparator) {
      return false;
    }

    if (length != that.length) {
      return false;
    }

    final Iterator<MapEntry<K, V>> thisIterator = iterator;
    final Iterator<MapEntry<dynamic, dynamic>> thatIterator = that.iterator;
    while (thisIterator.moveNext()) {
      thatIterator.moveNext();

      if (!_areEqual(thisIterator.current, thatIterator.current)) {
        return false;
      }
    }

    return true;
  }

  @override
  int get hashCode {
    int result = 0;
    for (final MapEntry<K, V> entry in this) {
      result =
          result * 31 + entry.key.hashCode * 31 + entry.value.hashCode * 31;
    }

    return result;
  }

  @override
  String toString() {
    final StringBuffer b = StringBuffer()
      ..write(runtimeType)
      ..write('{');
    bool first = true;
    for (final MapEntry<K, V> entry in this) {
      if (first) {
        first = false;
      } else {
        b.write(', ');
      }
      b
        ..write('(')
        ..write(entry.key)
        ..write('=>')
        ..write(entry.value)
        ..write(')');
    }
    b.write('};');
    return b.toString();
  }

  static bool _areEqual<K, V>(MapEntry<K, V> a, MapEntry<K, V> b) {
    final bool cmp = a.key == b.key;
    if (!cmp) {
      return false;
    }
    return a.value == b.value;
  }
}
