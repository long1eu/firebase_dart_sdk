import 'dart:convert';

import 'package:firebase_data_connect_dart/src/cache/cache_store.dart';
import 'package:meta/meta.dart';

/// The store of a cache without [CacheSettings.store]: maps in memory, gone with the object.
///
/// It keeps the data of a partition across [CachePartition.close] and a later [open], as a file
/// would, so the rules of the client are the same on both stores.
@internal
final class MemoryCacheStore implements CacheStore {
  final Map<(String, String?), _Rows> _partitions =
      <(String, String?), _Rows>{};

  @override
  int get defaultMaxSizeBytes => 16 * 1024 * 1024;

  /// The stored texts of every partition that exists, by `<scope key>-<user key or "none">`:
  /// the data of each entry, then the text of each entity; for tests.
  @visibleForTesting
  Map<String, List<String>> dump() => <String, List<String>>{
    for (final MapEntry<(String, String?), _Rows> partition
        in _partitions.entries)
      '${partition.key.$1}-${partition.key.$2 ?? 'none'}': <String>[
        for (final CacheEntry entry in partition.value.entries.values)
          entry.dataJson,
        ...partition.value.entities.values,
      ],
  };

  @override
  CachePartition open({
    required String scopeKey,
    required String? userKey,
    required int maxSizeBytes,
  }) {
    final (String, String?) key = (scopeKey, userKey);
    return _MemoryPartition(
      _partitions.putIfAbsent(key, _Rows.new),
      maxSizeBytes,
      () => _partitions.remove(key),
    );
  }

  @override
  void deleteOthers({required String scopeKey, required String? keepUserKey}) {
    _partitions.removeWhere(((String, String?) key, _Rows rows) {
      final bool other =
          key.$1 == scopeKey && key.$2 != null && key.$2 != keepUserKey;
      if (other) {
        rows.clear();
      }
      return other;
    });
  }

  @override
  void deleteAll(String scopeKey) {
    _partitions.removeWhere(((String, String?) key, _Rows rows) {
      if (key.$1 == scopeKey) {
        rows.clear();
        return true;
      }
      return false;
    });
  }
}

/// The entries and entities of one partition, the links between them and their total size.
final class _Rows {
  final Map<String, CacheEntry> entries = <String, CacheEntry>{};

  /// The text of each entity, by key.
  final Map<String, String> entities = <String, String>{};

  /// The entities each entry refers to.
  final Map<String, Set<String>> entitiesOf = <String, Set<String>>{};

  /// The entries that refer to each entity.
  final Map<String, Set<String>> entriesOf = <String, Set<String>>{};

  /// The write id of the write that last merged into each entity.
  final Map<String, String> writerOf = <String, String>{};
  int size = 0;

  void clear() {
    entries.clear();
    entities.clear();
    writerOf.clear();
    entitiesOf.clear();
    entriesOf.clear();
    size = 0;
  }
}

final class _MemoryPartition implements CachePartition {
  _MemoryPartition(this._rows, this._maxSizeBytes, this._forget);

  final _Rows _rows;
  final int _maxSizeBytes;
  final void Function() _forget;

  @override
  CacheEntry? read(String key) => _rows.entries[key];

  @override
  Map<String, StoredEntity> readEntities(List<String> keys) =>
      <String, StoredEntity>{
        for (final String key in keys)
          if (_rows.entities[key] case final String text)
            key: (json: text, writeId: _rows.writerOf[key]!),
      };

  @override
  CacheWriteResult write(
    String key,
    CacheEntry entry, {
    Map<String, Map<String, Object?>> entities =
        const <String, Map<String, Object?>>{},
    Map<String, String> ownWriteIds = const <String, String>{},
  }) {
    // The entities first: deleting the old entry must not drop one this write keeps.
    entities.forEach((String entityKey, Map<String, Object?> fields) {
      final String? old = _rows.entities[entityKey];
      final String? own = ownWriteIds[entityKey];
      final bool replace = own != null && _rows.writerOf[entityKey] != own;
      final Map<String, Object?> merged = <String, Object?>{
        if (!replace) ...?_objectOf(old),
        ...fields,
      };
      final String text = jsonEncode(merged);
      _rows.size += text.length - (old?.length ?? 0);
      _rows.entities[entityKey] = text;
      _rows.writerOf[entityKey] = entry.writeId;
      _rows.entriesOf.putIfAbsent(entityKey, () => <String>{});
    });
    final List<String> removedEntities = <String>[];
    final Set<String>? replaced = _deleteEntry(key);
    _rows.entries[key] = entry;
    _rows.size += entry.sizeBytes;
    _rows.entitiesOf[key] = entities.keys.toSet();
    final Set<String> changed = <String>{};
    for (final String entityKey in entities.keys) {
      changed.addAll(_rows.entriesOf[entityKey]!);
      _rows.entriesOf[entityKey]!.add(key);
    }
    // Entities only the replaced entry referred to.
    if (replaced != null) {
      removedEntities.addAll(_dropUnreferenced(replaced));
    }
    final List<String> removed = <String>[];
    while (_rows.size > _maxSizeBytes) {
      // The entry fetched longest ago, the new one excepted; among equals, the one stored first.
      String? oldest;
      int? oldestMs;
      for (final MapEntry<String, CacheEntry> row in _rows.entries.entries) {
        if (row.key != key &&
            (oldestMs == null || row.value.fetchedAtMs < oldestMs)) {
          oldest = row.key;
          oldestMs = row.value.fetchedAtMs;
        }
      }
      if (oldest == null) {
        break;
      }
      removedEntities.addAll(delete(oldest));
      removed.add(oldest);
    }
    if (_rows.size > _maxSizeBytes) {
      // Only this entry is left, and its entities still carry fields of the results removed:
      // they keep what this write brought, which no other result needs any more.
      entities.forEach((String entityKey, Map<String, Object?> fields) {
        final String text = jsonEncode(fields);
        _rows.size += text.length - _rows.entities[entityKey]!.length;
        _rows.entities[entityKey] = text;
      });
    }
    changed
      ..remove(key)
      ..removeAll(removed);
    return (
      removed: removed,
      removedEntities: removedEntities,
      changed: changed.toList(),
    );
  }

  @override
  List<String> delete(String key) {
    final Set<String>? entities = _deleteEntry(key);
    return entities == null ? const <String>[] : _dropUnreferenced(entities);
  }

  /// Removes the entry under [key] and its links; returns the entities it referred to.
  Set<String>? _deleteEntry(String key) {
    final CacheEntry? previous = _rows.entries.remove(key);
    if (previous != null) {
      _rows.size -= previous.sizeBytes;
    }
    final Set<String>? entities = _rows.entitiesOf.remove(key);
    if (entities != null) {
      for (final String entityKey in entities) {
        _rows.entriesOf[entityKey]?.remove(key);
      }
    }
    return entities;
  }

  /// Removes those of [candidates] no entry refers to; returns their keys.
  List<String> _dropUnreferenced(Iterable<String> candidates) {
    final List<String> dropped = <String>[];
    for (final String entityKey in candidates.toList()) {
      final Set<String>? entries = _rows.entriesOf[entityKey];
      if (entries == null || entries.isEmpty) {
        _rows.entriesOf.remove(entityKey);
        _rows.writerOf.remove(entityKey);
        final String? text = _rows.entities.remove(entityKey);
        if (text != null) {
          _rows.size -= text.length;
          dropped.add(entityKey);
        }
      }
    }
    return dropped;
  }

  @override
  void clear() => _rows.clear();

  @override
  void close() {}

  @override
  void destroy() {
    _rows.clear();
    _forget();
  }
}

/// The JSON object of a stored entity text; null for none or for a text that is not one.
Map<String, Object?>? _objectOf(String? text) {
  if (text == null) {
    return null;
  }
  try {
    final Object? decoded = jsonDecode(text);
    return decoded is Map<String, Object?> ? decoded : null;
  } on FormatException {
    return null;
  }
}
