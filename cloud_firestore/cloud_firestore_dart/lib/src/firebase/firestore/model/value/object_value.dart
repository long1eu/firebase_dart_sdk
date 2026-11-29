// File created by
// Lung Razvan <long1eu>
// on 17/09/2018

part of 'field_value.dart';

/// A map of field names to values, sorted by key (in UTF-8 byte order).
///
/// It is immutable: changing a field returns a new value.
class ObjectValue extends FieldValue {
  /// Wraps an already sorted map; [_keyOrder] records the proto key order when it is known.
  const ObjectValue(this._value, [this._keyOrder]);

  /// Sorts [value] by key (UTF-8 order) into a new value; an empty map gives the shared [empty].
  factory ObjectValue.fromMap(Map<String, FieldValue> value) {
    return ObjectValue.fromImmutableMap(
      ImmutableSortedMap<String, FieldValue>.fromMap(value, compareUtf8Strings),
    );
  }

  /// Wraps an already sorted map and keeps [keyOrder] when given; an empty map gives the shared [empty].
  factory ObjectValue.fromImmutableMap(
    ImmutableSortedMap<String, FieldValue> value, {
    List<String>? keyOrder,
  }) {
    if (value.isEmpty) {
      return empty;
    } else {
      return ObjectValue(value, keyOrder);
    }
  }

  /// The shared value with no fields; also what a document without data decodes to.
  static final ObjectValue empty = ObjectValue(
    ImmutableSortedMap<String, FieldValue>.emptyMap(compareUtf8Strings),
  );

  final ImmutableSortedMap<String, FieldValue> _value;

  /// NOT IN THE OFFICIAL SDKS: the order of the keys of the proto map this value was decoded from (as the backend or
  /// a cache row of the JS SDK had it), or null for a value made otherwise (from the user's data, or field by field).
  /// Not part of the value: equality, comparison, encoding and every other use go by the sorted keys.
  final List<String>? _keyOrder;

  /// The entries in the order of the proto map this value was decoded from, when it is known, else sorted by key.
  ///
  /// NOT IN THE OFFICIAL SDKS: only for the JS SDK's index encoding of a map value (in the IndexedDB cache), which
  /// follows the order of the JS object, that is the order of the stored document. What this SDK sends and stores
  /// is sorted, as in the official SDKs.
  Iterable<MapEntry<String, FieldValue>> get entriesInKeyOrder {
    final List<String>? order = _keyOrder;
    if (order == null || order.length != _value.length) {
      return _value;
    }
    return <MapEntry<String, FieldValue>>[
      for (final String key in order)
        if (_value[key] case final FieldValue value) MapEntry(key, value),
    ];
  }

  /// Whether this value has no proto key order (see [entriesInKeyOrder]).
  bool get hasNoKeyOrder => _keyOrder == null;

  @override
  int get typeOrder => FieldValue.typeOrderObject;

  /// Recursively extracts the FieldPaths that are set in this ObjectValue.
  FieldMask get fieldMask {
    final Set<FieldPath> fields = <FieldPath>{};
    for (final MapEntry<String, FieldValue> entry in internalValue) {
      final FieldPath currentPath = FieldPath.fromSingleSegment(entry.key);
      final FieldValue value = entry.value;
      if (value is ObjectValue) {
        final FieldMask nestedMask = value.fieldMask;
        final Set<FieldPath> nestedFields = nestedMask.mask;
        if (nestedFields.isEmpty) {
          // Preserve the empty map by adding it to the FieldMask.
          fields.add(currentPath);
        } else {
          // For nested and non-empty ObjectValues, add the FieldPath of the
          // leaf nodes.
          for (final FieldPath nestedPath in nestedFields) {
            fields.add(currentPath.appendField(nestedPath));
          }
        }
      } else {
        fields.add(currentPath);
      }
    }
    return FieldMask(fields);
  }

  @override
  Map<String, Object?> get value {
    final Map<String, Object?> res = <String, Object?>{};
    for (final MapEntry<String, FieldValue> entry in _value) {
      res[entry.key] = entry.value.value;
    }
    return res;
  }

  /// The sorted map of the fields as model values, without converting them (unlike [value]).
  ImmutableSortedMap<String, FieldValue> get internalValue => _value;

  @override
  int compareTo(FieldValue other) {
    if (other is ObjectValue) {
      // Walk both maps with iterators: elementAt(i) on a sorted map is linear,
      // which made comparing large objects quadratic.
      final Iterator<MapEntry<String, FieldValue>> iterator1 = _value.iterator;
      final Iterator<MapEntry<String, FieldValue>> iterator2 =
          other._value.iterator;
      while (iterator1.moveNext() && iterator2.moveNext()) {
        final MapEntry<String, FieldValue> entry1 = iterator1.current;
        final MapEntry<String, FieldValue> entry2 = iterator2.current;

        final int keyCompare = compareUtf8Strings(entry1.key, entry2.key);
        if (keyCompare != 0) {
          return keyCompare;
        }

        final int valueCompare = entry1.value.compareTo(entry2.value);

        if (valueCompare != 0) {
          return valueCompare;
        }
      }

      return _value.length.compareTo(other._value.length);
    } else {
      return defaultCompareTo(other);
    }
  }

  /// Returns a new ObjectValue with the field at the named path set to value.
  ObjectValue set(FieldPath path, FieldValue value) {
    hardAssert(
      path.isNotEmpty,
      'Cannot set field for empty path on ObjectValue',
    );

    final String childName = path.first;
    if (path.length == 1) {
      return _setChild(childName, value);
    } else {
      final FieldValue? child = internalValue[childName];
      final ObjectValue obj;
      if (child is ObjectValue) {
        obj = child;
      } else {
        obj = ObjectValue.empty;
      }

      final ObjectValue newChild = obj.set(path.popFirst(), value);
      return _setChild(childName, newChild);
    }
  }

  /// Returns an ObjectValue with the field path deleted. If there is no field at the specified path
  /// nothing is changed.
  ObjectValue delete(FieldPath path) {
    hardAssert(
      path.isNotEmpty,
      'Cannot delete field for empty path on ObjectValue',
    );

    final String childName = path.first;
    if (path.length == 1) {
      return ObjectValue.fromImmutableMap(_value.remove(childName));
    } else {
      final FieldValue? child = _value[childName];
      if (child is ObjectValue) {
        final ObjectValue newChild = child.delete(path.popFirst());
        return _setChild(childName, newChild);
      } else {
        // Don't actually change a primitive value to an object for a delete.
        return this;
      }
    }
  }

  /// Returns the value at the given path or null
  FieldValue? get(FieldPath fieldPath) {
    FieldValue? current = this;

    for (int i = 0; i < fieldPath.length; i++) {
      if (current is ObjectValue) {
        final ObjectValue object = current;
        current = object._value[fieldPath[i]];
      } else {
        return null;
      }
    }

    return current;
  }

  ObjectValue _setChild(String childName, FieldValue value) {
    return ObjectValue.fromImmutableMap(internalValue.insert(childName, value));
  }

  @override
  // As Android: the canonical string of the map, on one line.
  String toString() => 'ObjectValue{internalValue=${canonifyValue(this)}}';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ObjectValue &&
          runtimeType == other.runtimeType &&
          _value == other._value;

  @override
  int get hashCode => _value.hashCode;
}
