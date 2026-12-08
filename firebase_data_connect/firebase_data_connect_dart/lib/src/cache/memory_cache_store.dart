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

  /// The stored texts of every partition that exists, by `<scope key>-<user key or "none">`;
  /// for tests.
  @visibleForTesting
  Map<String, List<String>> dump() => <String, List<String>>{
    for (final MapEntry<(String, String?), _Rows> partition
        in _partitions.entries)
      '${partition.key.$1}-${partition.key.$2 ?? 'none'}': <String>[
        for (final CacheEntry entry in partition.value.entries.values)
          entry.dataJson,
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

/// The entries of one partition and their total size.
final class _Rows {
  final Map<String, CacheEntry> entries = <String, CacheEntry>{};
  int size = 0;

  void clear() {
    entries.clear();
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
  List<String> write(String key, CacheEntry entry) {
    delete(key);
    _rows.entries[key] = entry;
    _rows.size += entry.sizeBytes;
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
      delete(oldest);
      removed.add(oldest);
    }
    return removed;
  }

  @override
  void delete(String key) {
    final CacheEntry? previous = _rows.entries.remove(key);
    if (previous != null) {
      _rows.size -= previous.sizeBytes;
    }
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
