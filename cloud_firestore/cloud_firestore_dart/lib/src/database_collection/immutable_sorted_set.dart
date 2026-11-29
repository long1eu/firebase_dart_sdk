// File created by
// Lung Razvan <long1eu>
// on 19/09/2018

import 'package:cloud_firestore_dart/src/database_collection/immutable_sorted_map.dart';
import 'package:cloud_firestore_dart/src/database_collection/standard_compartor.dart';

/// A sorted set that is never modified: [insert] and [remove] return a new set. It is an
/// [ImmutableSortedMap] whose values are not used. Mirrors the Android SDK's `ImmutableSortedSet`.
class ImmutableSortedSet<T> extends Iterable<T> {
  /// Creates a set of [elements] ordered by [comparator], which defaults to the natural order of
  /// the elements.
  factory ImmutableSortedSet([List<T>? elements, Comparator<T>? comparator]) {
    return ImmutableSortedSet<T>._(
      ImmutableSortedMap.buildFrom(
        elements ?? <T>[],
        <T, void>{},
        ImmutableSortedMap.identityTranslator(),
        comparator ?? naturalComparator<T>(),
      ),
    );
  }

  /// A set of [elements], which must be sorted by [comparator] and distinct. Built in linear time; the list is kept,
  /// the caller must not change it.
  factory ImmutableSortedSet.fromSortedList(
    List<T> elements,
    Comparator<T> comparator,
  ) {
    return ImmutableSortedSet<T>._(
      ImmutableSortedMap<T, void>.fromSortedLists(
        elements,
        List<void>.filled(elements.length, null),
        comparator,
      ),
    );
  }

  ImmutableSortedSet._(this._map);

  final ImmutableSortedMap<T, void> _map;

  @override
  bool contains(Object? element) {
    return element is T && _map.containsKey(element);
  }

  /// Returns a set without [entry]; the same set when it is absent.
  ImmutableSortedSet<T> remove(T entry) {
    final ImmutableSortedMap<T, void> newMap = _map.remove(entry);
    return (newMap == _map) ? this : ImmutableSortedSet<T>._(newMap);
  }

  /// Returns a set with [entry] added.
  ImmutableSortedSet<T> insert(T entry) {
    return ImmutableSortedSet<T>._(_map.insert(entry, null));
  }

  /// Returns a set with the elements of this set and of [other].
  ImmutableSortedSet<T> unionWith(ImmutableSortedSet<T> other) {
    ImmutableSortedSet<T> result = this;
    ImmutableSortedSet<T> smaller = other;
    // Make sure `result` always refers to the larger one of the two sets.
    if (result.length < smaller.length) {
      result = other;
      smaller = this;
    }
    for (final T element in smaller) {
      result = result.insert(element);
    }
    return result;
  }

  /// => The order of the elements, which decides which elements count as equal.
  Comparator<T> get comparator => _map.comparator;

  /// The smallest element, or null when the set is empty.
  T? get minEntry => _map.minKey;

  /// The largest element, or null when the set is empty.
  T? get maxEntry => _map.maxKey;

  @override
  int get length => _map.length;

  @override
  bool get isEmpty => _map.isEmpty;

  @override
  Iterator<T> get iterator => _getIterator(_map.iterator).iterator;

  /// An iterator from the largest element to the smallest.
  Iterator<T> get reverseIterator {
    return _getIterator(_map.reverseIterator).iterator;
  }

  /// An iterator from [key], or the first element after it, upwards.
  Iterator<T> iteratorFrom(T key) {
    return _getIterator(_map.iteratorFrom(key)).iterator;
  }

  /// An iterator from [key], or the first element before it, downwards.
  Iterator<T> reverseIteratorFrom(T key) {
    return _getIterator(_map.reverseIteratorFrom(key)).iterator;
  }

  /// Returns the greatest element smaller than [entry], or null when there is none.
  T? getPredecessorEntry(T entry) => _map.getPredecessorKey(entry);

  /// Returns the position of [entry] in order, or -1 when it is not in the set.
  int indexOf(T entry) => _map.indexOf(entry);

  Iterable<T> _getIterator(Iterator<MapEntry<T, void>> it) sync* {
    while (it.moveNext()) {
      yield it.current.key;
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ImmutableSortedSet &&
          runtimeType == other.runtimeType &&
          _map == other._map;

  @override
  int get hashCode => _map.hashCode;
}
