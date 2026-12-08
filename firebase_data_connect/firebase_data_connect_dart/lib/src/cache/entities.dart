/// Cutting the entities out of a query result and putting them back
/// (docs/data_connect_entity_cache.md, section 2). The rules are Android's
/// (`sqlite/QueryResultDehydrator.kt`, `util/ProtoPrune.kt`, `sqlite/QueryResultRehydrator.kt`).
library;

import 'dart:convert';

import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:firebase_data_connect_dart/src/value/json_values.dart';
import 'package:meta/meta.dart';

/// A result with its entities cut out.
@internal
final class NormalisedResult {
  NormalisedResult._(this.skeleton, this.refs, this.entities);

  /// The data without the entities.
  final Map<String, Object?> skeleton;

  /// Where each entity goes back, as JSON: a list of `{"p": path, "e": key, "s": shape}` for
  /// one entity and `{"p": path, "l": [{"e": key, "s": shape}, ...]}` for a list of them. The
  /// keys are [EntityKeyOf] of the ids: no id is stored in clear text. The shape is what this
  /// result received of the entity, at every depth: an object of the shapes of its fields, a list
  /// of the shapes of its elements, `0` for a scalar or null.
  final List<Object?> refs;

  /// The fields of each entity of this response, by key; an entity met at two places has the
  /// fields of both, which agree where they overlap.
  final Map<String, Map<String, Object?>> entities;
}

/// The store key of the entity id [id].
typedef EntityKeyOf = String Function(String id);

/// The metadata of a response does not fit its data
/// (docs/data_connect_entity_cache.md, section 5).
@internal
final class EntityMismatch implements Exception {
  const EntityMismatch();
}

/// [data] with the entities that [entries] name cut out; null when no entry names an entity at a
/// path other than the root (the result is then stored whole).
///
/// An object that is the value of a field and has an id is an entity. A list that is the value
/// of a field is a list of entities when every element has an id; otherwise it stays inline. The
/// root and the direct elements of lists are never tested themselves; the search goes on inside
/// entities, but not into an inline list inside an entity, which is kept whole. Entries with an
/// empty path are skipped, as on Android.
///
/// Throws [EntityMismatch] when an entry does not fit [data]: a path that leads nowhere, an
/// `entityId` at something that is not an object, `entityIds` at something that is not a list
/// of objects of the same length, or two entries for one path; and when one entity is met at two
/// places with different values of one field, at any depth (Android keeps the last).
@internal
NormalisedResult? normaliseResult(
  Map<String, Object?> data,
  List<EntityIdsAtPath> entries,
  EntityKeyOf keyOf,
) {
  final Map<String, String> idByPath = <String, String>{};
  void put(List<Object> path, String id) {
    if (idByPath.containsKey(_pathKey(path))) {
      throw const EntityMismatch();
    }
    idByPath[_pathKey(path)] = id;
  }

  for (final EntityIdsAtPath entry in entries) {
    if (entry.path.isEmpty) {
      continue;
    }
    final Object? target = _resolve(data, entry.path);
    final String? id = entry.entityId;
    if (id != null) {
      if (target is! Map<String, Object?>) {
        throw const EntityMismatch();
      }
      put(entry.path, id);
    }
    if (entry.entityIds.isNotEmpty) {
      if (target is! List<Object?> ||
          target.length != entry.entityIds.length ||
          target.any((Object? element) => element is! Map<String, Object?>)) {
        throw const EntityMismatch();
      }
      for (int i = 0; i < entry.entityIds.length; i++) {
        put(<Object>[...entry.path, i], entry.entityIds[i]);
      }
    }
  }
  if (idByPath.isEmpty) {
    return null;
  }
  final _Pruner pruner = _Pruner(idByPath, keyOf);
  final Map<String, Object?> skeleton = pruner.map(
    data,
    <Object>[],
    inEntity: false,
  );
  if (pruner.refs.isEmpty) {
    return null;
  }
  return NormalisedResult._(skeleton, pruner.refs, pruner.entities);
}

/// The keys of the entities [refs] names, in order, each once; throws a [FormatException] when
/// [refs] is not of the shape [NormalisedResult.refs] describes.
@internal
List<String> entityKeysOf(List<Object?> refs) {
  final Set<String> keys = <String>{};
  for (final Object? ref in refs) {
    if (ref is! Map<String, Object?>) {
      throw const FormatException('bad entity reference');
    }
    final Object? list = ref['l'];
    if (list is List<Object?>) {
      for (final Object? element in list) {
        keys.add(_placementOf(element).key);
      }
    } else {
      keys.add(_placementOf(ref).key);
    }
  }
  return keys.toList();
}

/// [skeleton] with the entities of [refs] put back from [entities] (the stored fields by key),
/// each with exactly what the result received of it, at every depth; null when an entity is
/// missing or its stored value does not have the shape the result received anywhere: a missing
/// field, a scalar where an object or a list was, a list of another length. Android checks only
/// the top-level field names. Throws a [FormatException] when [refs] or a path in it does not fit
/// [skeleton].
@internal
Map<String, Object?>? rebuildResult(
  Map<String, Object?> skeleton,
  List<Object?> refs,
  Map<String, Map<String, Object?>> entities,
) {
  // Parents before children: an entity inside an entity goes into the copy put back first.
  final List<(List<Object?>, Object?)> placements =
      <(List<Object?>, Object?)>[];
  for (final Object? ref in refs) {
    if (ref is! Map<String, Object?>) {
      throw const FormatException('bad entity reference');
    }
    final Object? path = ref['p'];
    if (path is! List<Object?> || path.isEmpty) {
      throw const FormatException('bad entity path');
    }
    final Object? list = ref['l'];
    if (list is List<Object?>) {
      final List<Object?> values = <Object?>[];
      for (final Object? element in list) {
        final Map<String, Object?>? value = _fieldsOf(
          _placementOf(element),
          entities,
        );
        if (value == null) {
          return null;
        }
        values.add(value);
      }
      placements.add((path, values));
    } else {
      final Map<String, Object?>? value = _fieldsOf(
        _placementOf(ref),
        entities,
      );
      if (value == null) {
        return null;
      }
      placements.add((path, value));
    }
  }
  placements.sort(
    ((List<Object?>, Object?) a, (List<Object?>, Object?) b) =>
        a.$1.length.compareTo(b.$1.length),
  );
  final Map<String, Object?> result = copyJsonObject(skeleton);
  for (final (List<Object?> path, Object? value) in placements) {
    Object? parent = result;
    for (int i = 0; i < path.length - 1; i++) {
      parent = _child(parent, path[i]);
    }
    final Object? last = path.last;
    if (parent is! Map<String, Object?> || last is! String) {
      throw const FormatException('an entity path does not fit');
    }
    parent[last] = value;
  }
  return result;
}

({String key, Map<String, Object?> shape}) _placementOf(Object? raw) {
  if (raw is! Map<String, Object?>) {
    throw const FormatException('bad entity reference');
  }
  final Object? key = raw['e'];
  final Object? shape = raw['s'];
  if (key is! String || shape is! Map<String, Object?>) {
    throw const FormatException('bad entity reference');
  }
  return (key: key, shape: shape);
}

/// A fresh copy of what [placement] received of its stored entity; null when the entity is
/// missing or does not have that shape.
Map<String, Object?>? _fieldsOf(
  ({String key, Map<String, Object?> shape}) placement,
  Map<String, Map<String, Object?>> entities,
) {
  final Map<String, Object?>? stored = entities[placement.key];
  if (stored == null) {
    return null;
  }
  final _Projected projected = _project(stored, placement.shape);
  return projected.ok ? projected.value! as Map<String, Object?> : null;
}

/// The result of `_project`: `ok` false when the value does not have the shape.
typedef _Projected = ({bool ok, Object? value});

const _Projected _noFit = (ok: false, value: null);

/// A copy of the parts of [value] that [shape] names; see [NormalisedResult.refs].
_Projected _project(Object? value, Object? shape) {
  switch (shape) {
    case final Map<String, Object?> fields:
      if (value is! Map<String, Object?>) {
        return _noFit;
      }
      final Map<String, Object?> copy = <String, Object?>{};
      for (final MapEntry<String, Object?> field in fields.entries) {
        if (!value.containsKey(field.key)) {
          return _noFit;
        }
        final _Projected inner = _project(value[field.key], field.value);
        if (!inner.ok) {
          return _noFit;
        }
        copy[field.key] = inner.value;
      }
      return (ok: true, value: copy);
    case final List<Object?> elements:
      if (value is! List<Object?> || value.length != elements.length) {
        return _noFit;
      }
      final List<Object?> copy = <Object?>[];
      for (int i = 0; i < elements.length; i++) {
        final _Projected inner = _project(value[i], elements[i]);
        if (!inner.ok) {
          return _noFit;
        }
        copy.add(inner.value);
      }
      return (ok: true, value: copy);
    case 0:
      if (value is Map<Object?, Object?> || value is List<Object?>) {
        return _noFit;
      }
      return (ok: true, value: value);
    default:
      throw const FormatException('bad entity shape');
  }
}

/// The shape of [value]; see [NormalisedResult.refs].
Object _shapeOf(Object? value) => switch (value) {
  final Map<String, Object?> map => <String, Object?>{
    for (final MapEntry<String, Object?> entry in map.entries)
      entry.key: _shapeOf(entry.value),
  },
  final List<Object?> list => <Object?>[
    for (final Object? element in list) _shapeOf(element),
  ],
  _ => 0,
};

/// Whether the JSON values [a] and [b] are equal, at every depth.
bool _jsonEquals(Object? a, Object? b) {
  if (a is Map<String, Object?>) {
    if (b is! Map<String, Object?> || a.length != b.length) {
      return false;
    }
    for (final MapEntry<String, Object?> entry in a.entries) {
      if (!b.containsKey(entry.key) ||
          !_jsonEquals(entry.value, b[entry.key])) {
        return false;
      }
    }
    return true;
  }
  if (a is List<Object?>) {
    if (b is! List<Object?> || a.length != b.length) {
      return false;
    }
    for (int i = 0; i < a.length; i++) {
      if (!_jsonEquals(a[i], b[i])) {
        return false;
      }
    }
    return true;
  }
  return a == b;
}

Object? _child(Object? parent, Object? segment) {
  if (parent is Map<String, Object?> && segment is String) {
    return parent[segment];
  }
  if (parent is List<Object?> &&
      segment is int &&
      segment >= 0 &&
      segment < parent.length) {
    return parent[segment];
  }
  throw const FormatException('an entity path does not fit');
}

/// The value at [path] in [data]; throws [EntityMismatch] when the path leads nowhere.
Object? _resolve(Map<String, Object?> data, List<Object> path) {
  Object? node = data;
  for (final Object segment in path) {
    if (node is Map<String, Object?> &&
        segment is String &&
        node.containsKey(segment)) {
      node = node[segment];
    } else if (node is List<Object?> &&
        segment is int &&
        segment < node.length) {
      node = node[segment];
    } else {
      throw const EntityMismatch();
    }
  }
  return node;
}

/// A path as a map key: JSON keeps `"0"` and `0` apart.
String _pathKey(List<Object?> path) => jsonEncode(path);

final class _Pruner {
  _Pruner(this._idByPath, this._keyOf);

  final Map<String, String> _idByPath;
  final EntityKeyOf _keyOf;
  final List<Object?> refs = <Object?>[];
  final Map<String, Map<String, Object?>> entities =
      <String, Map<String, Object?>>{};

  String? _idAt(List<Object> path) => _idByPath[_pathKey(path)];

  /// [value] at [path] without its entities. [inEntity] is true inside the fields of an entity.
  Map<String, Object?> map(
    Map<String, Object?> value,
    List<Object> path, {
    required bool inEntity,
  }) {
    final Map<String, Object?> kept = <String, Object?>{};
    value.forEach((String field, Object? child) {
      final List<Object> childPath = <Object>[...path, field];
      if (child is Map<String, Object?>) {
        final String? id = _idAt(childPath);
        if (id == null) {
          kept[field] = map(child, childPath, inEntity: inEntity);
        } else {
          refs.add(<String, Object?>{
            'p': childPath,
            ..._entity(id, map(child, childPath, inEntity: true)),
          });
        }
      } else if (child is List<Object?>) {
        if (_allEntities(child, childPath)) {
          final List<Object?> placements = <Object?>[];
          for (int i = 0; i < child.length; i++) {
            final List<Object> elementPath = <Object>[...childPath, i];
            placements.add(
              _entity(
                _idAt(elementPath)!,
                map(
                  child[i]! as Map<String, Object?>,
                  elementPath,
                  inEntity: true,
                ),
              ),
            );
          }
          refs.add(<String, Object?>{'p': childPath, 'l': placements});
        } else if (inEntity) {
          // An inline list of an entity is stored inside the entity, and the next writer
          // replaces it whole, maybe in another order. An entity cut out from under it would keep
          // a place by index in this result and pair with another row: it stays inline instead.
          kept[field] = child;
        } else {
          kept[field] = list(child, childPath);
        }
      } else {
        kept[field] = child;
      }
    });
    return kept;
  }

  /// [value] at [path], an inline list of the result's own (not inside an entity), without its
  /// entities.
  List<Object?> list(List<Object?> value, List<Object> path) => <Object?>[
    for (int i = 0; i < value.length; i++)
      switch (value[i]) {
        final Map<String, Object?> element => map(element, <Object>[
          ...path,
          i,
        ], inEntity: false),
        final List<Object?> element => list(element, <Object>[...path, i]),
        final Object? element => element,
      },
  ];

  /// Whether every element of the non-empty [value] has an id. An element with an id was
  /// checked to be an object when the ids were read.
  bool _allEntities(List<Object?> value, List<Object> path) {
    if (value.isEmpty) {
      return false;
    }
    for (int i = 0; i < value.length; i++) {
      if (_idAt(<Object>[...path, i]) == null ||
          value[i] is! Map<String, Object?>) {
        return false;
      }
    }
    return true;
  }

  Map<String, Object?> _entity(String id, Map<String, Object?> fields) {
    final String key = _keyOf(id);
    final Map<String, Object?> merged = entities[key] ??= <String, Object?>{};
    fields.forEach((String field, Object? value) {
      // Two places of one entity that disagree: two selections or argument sets of one field,
      // or an alias. Neither can be stored as one entity.
      if (merged.containsKey(field) && !_jsonEquals(merged[field], value)) {
        throw const EntityMismatch();
      }
      merged[field] = value;
    });
    return <String, Object?>{'e': key, 's': _shapeOf(fields)};
  }
}
