// File created by
// Lung Razvan <long1eu>
// on 19/09/2018

import 'package:cloud_firestore_dart/src/database_collection/array_sorted_map.dart';
import 'package:cloud_firestore_dart/src/database_collection/llrb_node.dart';
import 'package:cloud_firestore_dart/src/database_collection/rb_tree_sorted_map.dart';

/// Translates a key of one type to the key of another, for building a map from keys and a separate
/// lookup.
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

/// A sorted map that is never modified: [insert] and [remove] return a new map and the old one
/// stays valid. It is an [ArraySortedMap] for small maps and an [RBTreeSortedMap] for large ones.
/// Mirrors the Android SDK's `ImmutableSortedMap`.
abstract class ImmutableSortedMap<K, V> extends Iterable<MapEntry<K, V>> {
  /// Base constructor of the immutable map implementations; they hold no state of their own to initialise.
  const ImmutableSortedMap();

  /// Returns an empty map ordered by [comparator].
  factory ImmutableSortedMap.emptyMap(Comparator<K> comparator) {
    return ArraySortedMap<K, V>(comparator);
  }

  /// Returns a map with the entries of [values], ordered by [comparator].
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

  /// Builds a map from [keys], reading the value of each key from [values] under the key
  /// [translator] gives for it. The [keys] list is sorted in place.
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

  /// Returns a translator that returns each key as it is.
  static KeyTranslator<A, A> identityTranslator<A>() =>
      (A key) => key;

  /// Whether the map has [key].
  bool containsKey(K key);

  /// Returns the value of [key], or null if the map has none.
  V? operator [](K key);

  /// Returns a map without [key]; the same map when the key is absent.
  ImmutableSortedMap<K, V> remove(K key);

  /// Returns a map with [key] set to [value], replacing an equal key.
  ImmutableSortedMap<K, V> insert(K key, V value);

  /// The smallest key, or null when the map is empty.
  K? get minKey;

  /// The largest key, or null when the map is empty.
  K? get maxKey;

  @override
  int get length;

  @override
  bool get isEmpty;

  /// Calls [visitor] for every entry, from the smallest key to the largest.
  void inOrderTraversal(NodeVisitor<K, V> visitor);

  @override
  Iterator<MapEntry<K, V>> get iterator;

  /// An iterator over the entries from the largest key to the smallest.
  Iterator<MapEntry<K, V>> get reverseIterator;

  /// An iterator over the entries from [key], or the first key after it, upwards.
  Iterator<MapEntry<K, V>> iteratorFrom(K key);

  /// An iterator over the entries from [key], or the first key before it, downwards.
  Iterator<MapEntry<K, V>> reverseIteratorFrom(K key);

  /// Returns the greatest key smaller than [key], or null when there is none. Throws if [key] is
  /// not in the map.
  K? getPredecessorKey(K key);

  /// Returns the smallest key greater than [key], or null when there is none. Throws if [key] is
  /// not in the map.
  K? getSuccessorKey(K key);

  /// Returns the position of [key] in key order, or -1 when the map does not have it.
  int indexOf(K key);

  /// The order of the keys, which the map was built with and which decides which keys count as equal.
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
