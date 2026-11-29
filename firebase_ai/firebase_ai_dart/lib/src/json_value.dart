/// Value equality of JSON-like values (maps, lists and scalars), for the `==` of the request
/// types. Map key order does not count; list order does.
library;

/// Whether [a] and [b] hold the same JSON-like value.
bool jsonEquals(Object? a, Object? b) {
  if (identical(a, b)) {
    return true;
  }
  if (a is Map<Object?, Object?> && b is Map<Object?, Object?>) {
    if (a.length != b.length) {
      return false;
    }
    for (final MapEntry<Object?, Object?> entry in a.entries) {
      if (!b.containsKey(entry.key) || !jsonEquals(entry.value, b[entry.key])) {
        return false;
      }
    }
    return true;
  }
  if (a is List<Object?> && b is List<Object?>) {
    if (a.length != b.length) {
      return false;
    }
    for (int i = 0; i < a.length; i++) {
      if (!jsonEquals(a[i], b[i])) {
        return false;
      }
    }
    return true;
  }
  return a == b;
}

/// A hash code consistent with [jsonEquals].
int jsonHash(Object? value) => switch (value) {
  final Map<Object?, Object?> map => Object.hashAllUnordered(
    map.entries.map(
      (MapEntry<Object?, Object?> entry) =>
          Object.hash(entry.key, jsonHash(entry.value)),
    ),
  ),
  final List<Object?> list => Object.hashAll(list.map(jsonHash)),
  _ => value.hashCode,
};
