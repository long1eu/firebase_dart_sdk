// File created by
// Lung Razvan <long1eu>
// on 17/09/2018

import 'package:cloud_firestore_dart/src/firebase/firestore/util/assert.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/util.dart';
import 'package:collection/collection.dart';

/// BasePath represents a path sequence in the Firestore database. It is composed of an ordered
/// sequence of string segments.
abstract class BasePath<B extends BasePath<B>> implements Comparable<B> {
  /// Wraps [segments] without copying, so callers must not modify the list afterwards.
  const BasePath(this.segments);

  /// The path components from the root, e.g. `['users', 'abc']`; empty for the empty path.
  final List<String> segments;

  /// Returns the segment at [index]; throws a [RangeError] when out of range.
  String getSegment(int index) => segments[index];

  /// Returns the segment at [index], like [getSegment].
  String operator [](int index) => segments[index];

  /// Returns a new path whose segments are the current path plus the passed in path
  ///
  /// Returns a new path with this path's segment plus the new one.
  B appendSegment(String segment) {
    final List<String> newPath = List<String>.from(segments)..add(segment);
    return createPathWithSegments(newPath);
  }

  /// Returns a new path whose segments are the current path plus another's
  ///
  /// Returns a new path with this segments path plus the new one
  B appendField(B path) {
    final List<String> newPath = List<String>.from(segments)
      ..addAll(path.segments);
    return createPathWithSegments(newPath);
  }

  /// If count is null it returns a new path with the current path's first segment removed.
  /// Otherwise will return a new path with the current path's first [count] segments removed.
  B popFirst([int count = 1]) {
    final int length = this.length;
    hardAssertLazy(
      length >= count,
      () => 'Can\'t call popFirst with count > length() ($count > $length)',
    );
    return createPathWithSegments(segments.sublist(count, length));
  }

  /// Returns a new path with the current path's last segment removed.
  B popLast() {
    return createPathWithSegments(segments.sublist(0, length - 1));
  }

  /// Returns a new path made up of the first count segments of the current path.
  B keepFirst(int count) {
    return createPathWithSegments(segments.sublist(0, count));
  }

  @override
  int compareTo(B o) {
    int i = 0;
    final int myLength = length;
    final int theirLength = o.length;
    while (i < myLength && i < theirLength) {
      final int localCompare = _compareSegments(getSegment(i), o.getSegment(i));
      if (localCompare != 0) {
        return localCompare;
      }
      i++;
    }

    return myLength.compareTo(theirLength);
  }

  /// Compares two segments. Numeric ids (`__id<n>__`) sort numerically and
  /// before all other segments; other segments are compared in UTF-8 byte
  /// order.
  static int _compareSegments(String lhs, String rhs) {
    final int? lhsId = _numericId(lhs);
    final int? rhsId = _numericId(rhs);
    if (lhsId != null && rhsId == null) {
      return -1;
    } else if (lhsId == null && rhsId != null) {
      return 1;
    } else if (lhsId != null && rhsId != null) {
      return lhsId.compareTo(rhsId);
    }
    return compareUtf8Strings(lhs, rhs);
  }

  static final RegExp _digits = RegExp(r'^-?[0-9]+$');

  /// Returns the number of a segment of the form `__id<n>__`, or null.
  static int? _numericId(String segment) {
    if (segment.length > 6 &&
        segment.startsWith('__id') &&
        segment.endsWith('__')) {
      final String digits = segment.substring(4, segment.length - 2);
      if (_digits.hasMatch(digits)) {
        return int.tryParse(digits);
      }
    }
    return null;
  }

  /// Whether this path sorts after [other] by [compareTo].
  bool operator >(B other) => compareTo(other) > 0;

  /// Whether this path sorts after or at the same place as [other] by [compareTo].
  bool operator >=(B other) => compareTo(other) >= 0;

  /// Whether this path sorts before [other] by [compareTo].
  bool operator <(B other) => compareTo(other) < 0;

  /// Whether this path sorts before or at the same place as [other] by [compareTo].
  bool operator <=(B other) => compareTo(other) <= 0;

  /// Returns the last segment of the path
  String getLastSegment() => segments.last;

  /// The last segment; throws a [StateError] on the empty path.
  String get last => segments.last;

  /// Returns the first segment of the path
  String getFirstSegment() => segments.first;

  /// The first segment; throws a [StateError] on the empty path.
  String get first => segments.first;

  /// => Whether the path is the empty (root) path.
  bool get isEmpty => segments.isEmpty;

  /// => Whether the path has at least one segment, i.e. it is not the empty path.
  bool get isNotEmpty => segments.isNotEmpty;

  /// Checks to see if this path is a prefix of (or equals) another path.
  ///
  /// Returns true if current path is a prefix of the other path.
  bool isPrefixOf(B path) {
    if (length > path.length) {
      return false;
    }
    for (int i = 0; i < length; i++) {
      if (getSegment(i) != path.getSegment(i)) {
        return false;
      }
    }
    return true;
  }

  /// Returns true if the given argument is a direct child of this path.
  ///
  /// Empty path is a parent of any path that consists of a single segment.
  bool isImmediateParentOf(B potentialChild) {
    if (length + 1 != potentialChild.length) {
      return false;
    }
    for (int i = 0; i < length; i++) {
      if (getSegment(i) != potentialChild.getSegment(i)) {
        return false;
      }
    }
    return true;
  }

  /// The `/`-joined form of the path, which is also the string sent to the backend and shown in logs.
  String get canonicalString;

  /// Builds a path of the concrete subclass (e.g. `ResourcePath`) so that operations such as `child` keep the type.
  B createPathWithSegments(List<String> segments);

  /// The number of segments; the empty path has length 0.
  int get length {
    return segments.length;
  }

  // FieldPath and ResourcePath are the only subclasses, and neither is extended: `other is B` is the runtime type test.
  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! B) {
      return false;
    }
    final List<String> a = segments;
    final List<String> b = other.segments;
    if (identical(a, b)) {
      return true;
    }
    final int n = a.length;
    if (n != b.length) {
      return false;
    }
    for (int i = 0; i < n; i++) {
      if (a[i] != b[i]) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => const ListEquality<String>().hash(segments);

  @override
  String toString() => canonicalString;
}
