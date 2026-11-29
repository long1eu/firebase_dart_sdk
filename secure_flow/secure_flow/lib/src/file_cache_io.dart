import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:secure_flow/src/discovery.dart';
import 'package:secure_flow/src/replace_file_io.dart';
import 'package:secure_flow/src/secrets.dart';

/// The largest cache file read: 1 MiB. A larger one is a miss.
const int _maxFileBytes = 1024 * 1024;

/// An [OidcConfigurationCache] in one JSON file at [path], which the app chooses (the library
/// never picks a location on disk). Entries are keyed by issuer.
///
/// * A file that is missing, unreadable, larger than 1 MiB or not in this format is a miss, and
///   the next write replaces it.
/// * Writes go to a new file next to [path] that is then renamed over it, so a reader sees the old
///   file or the new one, never a part. On Windows, which refuses to replace a file while it is
///   open, the rename is tried again for up to 250 ms; a write that still fails throws, as every
///   failed write does, and leaves the old file. Writes of one object run one after the other; with
///   several processes, the last write wins.
/// * Whoever can write the file chooses the endpoints (see [OidcConfigurationCache]): put it in a
///   directory only this user can write.
final class FileOidcConfigurationCache implements OidcConfigurationCache {
  /// A cache in the file at [path].
  FileOidcConfigurationCache(this.path) {
    if (path.isEmpty) {
      throw ArgumentError.value(path, 'path', 'must not be empty');
    }
  }

  /// The file.
  final String path;

  Future<void> _writes = Future<void>.value();

  @override
  Future<OidcCacheEntry?> read(Uri issuer) async {
    final OidcCacheEntry? entry = OidcCacheEntry.fromJson(
      (await _load())[issuer.toString()],
    );
    return entry != null && entry.issuer.toString() == issuer.toString()
        ? entry
        : null;
  }

  @override
  Future<void> write(OidcCacheEntry entry) => _update(
    (Map<String, Object?> entries) =>
        entries[entry.issuer.toString()] = entry.toJson(),
  );

  @override
  Future<void> remove(Uri issuer) => _update(
    (Map<String, Object?> entries) => entries.remove(issuer.toString()),
  );

  Future<void> _update(void Function(Map<String, Object?> entries) change) {
    final Future<void> next = _writes.then<void>((_) async {
      final Map<String, Object?> entries = await _load();
      change(entries);
      await _replace(
        jsonEncode(<String, Object?>{'version': 1, 'entries': entries}),
      );
    });
    _writes = next.then<void>((_) {}, onError: (_) {});
    return next;
  }

  Future<Map<String, Object?>> _load() async {
    try {
      final File file = File(path);
      if (await file.length() > _maxFileBytes) {
        return <String, Object?>{};
      }
      final Object? json = jsonDecode(await file.readAsString());
      if (json is Map<String, Object?> &&
          json['version'] == 1 &&
          json['entries'] is Map<String, Object?>) {
        return Map<String, Object?>.of(
          json['entries']! as Map<String, Object?>,
        );
      }
    } on Object {
      // Missing, unreadable or corrupt: a miss.
    }
    return <String, Object?>{};
  }

  Future<void> _replace(String contents) async {
    final File temporary = File(
      '$path.${randomUnreservedString(12).replaceAll('~', '_')}.tmp',
    );
    try {
      await temporary.writeAsString(contents, flush: true);
      await replaceFile(temporary, path);
    } on Object {
      try {
        await temporary.delete();
      } on Object {
        // Never created.
      }
      rethrow;
    }
  }
}
