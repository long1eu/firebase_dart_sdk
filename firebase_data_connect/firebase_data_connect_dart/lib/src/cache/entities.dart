/// Cutting the shared values out of a query result and putting them back
/// (docs/data_connect_entity_cache.md, section 2).
///
/// Only what the service gives an id is shared, and of that only the plain scalars: a relation
/// takes arguments, so two queries give one field of one entity two values, and a list or an
/// object without an id is a value of the query. All of that stays in the result. Which objects
/// are entities follows Android (`sqlite/QueryResultDehydrator.kt`, `util/ProtoPrune.kt`); what
/// is stored of them does not.
library;

import 'dart:convert';

import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:firebase_data_connect_dart/src/value/json_values.dart';
import 'package:meta/meta.dart';

/// A result with the shared values of its entities cut out.
@internal
final class NormalisedResult {
  NormalisedResult._(this.skeleton, this.refs, this.entities);

  /// The data as it arrived, but with null for every plain scalar (null included) that is a
  /// direct field of an entity. So a null directly in an entity always means "in the entity".
  final Map<String, Object?> skeleton;

  /// Which objects of [skeleton] are entities, as JSON: a list of `{"p": path, "e": key}` for
  /// one entity and `{"p": path, "l": [key, ...]}` for a list of them. The keys are
  /// [EntityKeyOf] of the ids: no id is stored in clear text.
  final List<Object?> refs;

  /// The plain scalars of each entity of this response, by key; an entity met at two places has
  /// the fields of both, which agree where they overlap.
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

/// [data] with the plain scalars of the entities that [entries] name cut out; null when no entry
/// names an entity at a path other than the root (the result is then stored whole).
///
/// An object that is the value of a field and has an id is an entity. A list that is the value
/// of a field is a list of entities when every element has an id; otherwise it is an inline
/// list. The root and the direct elements of lists are never tested themselves; the search goes
/// on everywhere below, also inside entities and inline lists: every object and list stays in
/// the skeleton, so a path by index always leads to the row it was made for. Entries with an
/// empty path are skipped, as on Android.
///
/// Throws [EntityMismatch] when an entry does not fit [data]: a path that leads nowhere, an
/// `entityId` at something that is not an object, `entityIds` at something that is not a list
/// of objects of the same length, or two entries for one path; and when one entity is met at two
/// places with different scalars in one field (Android keeps the last).
@internal
NormalisedResult? normaliseResult(
  Map<String, Object?> data,
  List<EntityIdsAtPath> entries,
  EntityKeyOf keyOf,
) {
  final Map<String, String> idByPath = _idsByPath(data, entries);
  if (idByPath.isEmpty) {
    return null;
  }
  final _Pruner pruner = _Pruner(idByPath, keyOf);
  final Map<String, Object?> skeleton = pruner.map(data, <Object>[]);
  if (pruner.refs.isEmpty) {
    return null;
  }
  return NormalisedResult._(skeleton, pruner.refs, pruner.entities);
}

/// The entity ids of [entries] by the [_pathKey] of the object they name in [data]. Throws
/// [EntityMismatch] when an entry does not fit.
Map<String, String> _idsByPath(
  Map<String, Object?> data,
  List<EntityIdsAtPath> entries,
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
  return idByPath;
}

/// The path of an entity in a result, and its key.
@internal
typedef EntityPlace = (List<Object?> path, String key);

/// Where the entities that [entries] name stand in [data], by the rules of [normaliseResult];
/// empty when [entries] do not fit [data].
///
/// One entity with two scalars in one field is no reason to give up here: a stream shows the
/// data as it arrived, and both places take the newer value when there is one.
@internal
List<EntityPlace> entityPlacesOf(
  Map<String, Object?> data,
  List<EntityIdsAtPath> entries,
  EntityKeyOf keyOf,
) {
  final Map<String, String> idByPath;
  try {
    idByPath = _idsByPath(data, entries);
  } on EntityMismatch {
    return const <EntityPlace>[];
  }
  if (idByPath.isEmpty) {
    return const <EntityPlace>[];
  }
  final _Pruner pruner = _Pruner(idByPath, keyOf, conflicts: true)
    ..map(data, <Object>[]);
  return <EntityPlace>[
    for (final Object? ref in pruner.refs) ..._placesOf(ref),
  ];
}

/// Calls [visit] with each plain scalar of the entities at [places] in [data], which [places]
/// were made for, and puts back what it returns.
@internal
void updateScalars(
  Map<String, Object?> data,
  List<EntityPlace> places,
  Object? Function(String key, String field, Object? value) visit,
) {
  for (final (List<Object?> path, String key) in places) {
    Object? place = data;
    for (final Object? segment in path) {
      place = _child(place, segment);
    }
    final Map<String, Object?> entity = place! as Map<String, Object?>;
    for (final String field in entity.keys.toList()) {
      final Object? value = entity[field];
      if (_isScalar(value)) {
        entity[field] = visit(key, field, value);
      }
    }
  }
}

/// The keys of the entities [refs] names, in order, each once; throws a [FormatException] when
/// [refs] is not of the shape [NormalisedResult.refs] describes.
@internal
List<String> entityKeysOf(List<Object?> refs) => <String>{
  for (final Object? ref in refs)
    for (final (List<Object?> _, String key) in _placesOf(ref)) key,
}.toList();

/// [skeleton] with the scalars of the entities of [refs] put back from [entities] (the stored
/// fields by key), in the key order it arrived in; null when an entity is missing, lacks a field
/// the result received, or holds something else than a plain scalar there. Throws a
/// [FormatException] when [refs] or a path in it does not fit [skeleton].
@internal
Map<String, Object?>? rebuildResult(
  Map<String, Object?> skeleton,
  List<Object?> refs,
  Map<String, Map<String, Object?>> entities,
) {
  final Map<String, Object?> result = copyJsonObject(skeleton);
  for (final Object? ref in refs) {
    for (final (List<Object?> path, String key) in _placesOf(ref)) {
      Object? place = result;
      for (final Object? segment in path) {
        place = _child(place, segment);
      }
      if (place is! Map<String, Object?>) {
        throw const FormatException('an entity path does not fit');
      }
      final Map<String, Object?>? stored = entities[key];
      if (stored == null) {
        return null;
      }
      for (final String field in place.keys.toList()) {
        if (place[field] != null) {
          continue;
        }
        final Object? value = stored[field];
        if (!stored.containsKey(field) || !_isScalar(value)) {
          return null;
        }
        place[field] = value;
      }
    }
  }
  return result;
}

/// The path and the key of each entity that [ref], an element of [NormalisedResult.refs], names.
Iterable<EntityPlace> _placesOf(Object? ref) sync* {
  if (ref is! Map<String, Object?>) {
    throw const FormatException('bad entity reference');
  }
  final Object? path = ref['p'];
  if (path is! List<Object?> || path.isEmpty) {
    throw const FormatException('bad entity path');
  }
  final Object? list = ref['l'];
  final Object keys = list ?? <Object?>[ref['e']];
  if (keys is! List<Object?>) {
    throw const FormatException('bad entity reference');
  }
  for (int i = 0; i < keys.length; i++) {
    final Object? key = keys[i];
    if (key is! String) {
      throw const FormatException('bad entity reference');
    }
    yield (list == null ? path : <Object?>[...path, i], key);
  }
}

/// Whether [value] is a text, a number, a bool or null.
bool _isScalar(Object? value) =>
    value is! Map<Object?, Object?> && value is! List<Object?>;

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
  _Pruner(this._idByPath, this._keyOf, {this.conflicts = false});

  /// Whether one entity may have two scalars in one field.
  final bool conflicts;

  final Map<String, String> _idByPath;
  final EntityKeyOf _keyOf;
  final List<Object?> refs = <Object?>[];
  final Map<String, Map<String, Object?>> entities =
      <String, Map<String, Object?>>{};

  String? _idAt(List<Object> path) => _idByPath[_pathKey(path)];

  /// [value] at [path], which is not an entity itself, with the scalars of the entities below it
  /// cut out.
  Map<String, Object?> map(Map<String, Object?> value, List<Object> path) =>
      <String, Object?>{
        for (final MapEntry<String, Object?> field in value.entries)
          field.key: _field(field.value, <Object>[...path, field.key]),
      };

  /// The value [child] of a field at [path].
  Object? _field(Object? child, List<Object> path) {
    if (child is Map<String, Object?>) {
      final String? id = _idAt(path);
      if (id == null) {
        return map(child, path);
      }
      final String key = _keyOf(id);
      refs.add(<String, Object?>{'p': path, 'e': key});
      return _entity(key, child, path);
    }
    if (child is List<Object?>) {
      if (!_allEntities(child, path)) {
        return _list(child, path);
      }
      final List<String> keys = <String>[
        for (int i = 0; i < child.length; i++)
          _keyOf(_idAt(<Object>[...path, i])!),
      ];
      refs.add(<String, Object?>{'p': path, 'l': keys});
      return <Object?>[
        for (int i = 0; i < child.length; i++)
          _entity(keys[i], child[i]! as Map<String, Object?>, <Object>[
            ...path,
            i,
          ]),
      ];
    }
    return child;
  }

  /// [value] at [path], an inline list, with the scalars of the entities below it cut out.
  List<Object?> _list(List<Object?> value, List<Object> path) => <Object?>[
    for (int i = 0; i < value.length; i++)
      switch (value[i]) {
        final Map<String, Object?> element => map(element, <Object>[
          ...path,
          i,
        ]),
        final List<Object?> element => _list(element, <Object>[...path, i]),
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

  /// The entity [value] at [path]: its scalars go into [entities] under [key], the rest is
  /// returned.
  Map<String, Object?> _entity(
    String key,
    Map<String, Object?> value,
    List<Object> path,
  ) {
    final Map<String, Object?> shared = entities[key] ??= <String, Object?>{};
    return <String, Object?>{
      for (final MapEntry<String, Object?> field in value.entries)
        field.key: _isScalar(field.value)
            ? _share(shared, field.key, field.value)
            : _field(field.value, <Object>[...path, field.key]),
    };
  }

  /// Puts [value] into [shared]; returns the null that stands for it in the skeleton.
  Object? _share(Map<String, Object?> shared, String field, Object? value) {
    // Two places of one entity with two scalars in one field: an alias, or two moments. Neither
    // can be stored as one entity.
    if (!conflicts && shared.containsKey(field) && shared[field] != value) {
      throw const EntityMismatch();
    }
    shared[field] = value;
    return null;
  }
}
