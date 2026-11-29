// The file behind FileOidcConfigurationCache (see its documentation). Not exported: tests use
// [OidcFileStore] with a reader that fails, and [createPrivateFile].

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:secure_flow/src/discovery.dart';
import 'package:secure_flow/src/replace_file_io.dart';

/// The largest cache file read: 1 MiB. A larger one is a miss.
const int _maxFileBytes = 1024 * 1024;

/// The deepest nesting of JSON values read: a cache file holds four levels. A deeper file is a miss
/// (`jsonEncode`, which a write runs over the other issuers' entries, recurses and would overflow
/// the stack on one nested thousands of levels deep).
const int _maxJsonDepth = 32;

/// The mode bits `0o022`: the group and other users may write.
const int _othersWrite = 0x12;

/// The mode bits `0o077`: the group and other users may read, write or open.
const int _othersAny = 0x3f;

/// Whether file modes are checked and set: Linux and macOS. Windows has ACLs, which a file
/// inherits from its folder; iOS and Android keep each app's files apart.
bool get _posix => Platform.isLinux || Platform.isMacOS;

/// The implementation of `FileOidcConfigurationCache`, in the file at [path].
final class OidcFileStore implements OidcConfigurationCache {
  /// A store in the file at [path]. For tests: [readBytes] reads the file (`File.readAsBytes` by
  /// default), and [rename] renames each new file over it (`File.rename` by default).
  OidcFileStore(
    this.path, {
    Future<Uint8List> Function(File file)? readBytes,
    Future<File> Function(File source, String target)? rename,
  }) : _readBytes = readBytes ?? ((File file) => file.readAsBytes()),
       _rename = rename;

  /// The file.
  final String path;

  final Future<Uint8List> Function(File file) _readBytes;

  final Future<File> Function(File source, String target)? _rename;

  Future<void> _writes = Future<void>.value();

  @override
  Future<OidcCacheEntry?> read(Uri issuer) async {
    final Map<String, Object?> entries;
    try {
      if (await _othersCanWriteDirectory()) {
        return null;
      }
      entries = await _load();
    } on FileSystemException {
      return null;
    }
    final OidcCacheEntry? entry = OidcCacheEntry.fromJson(
      entries[issuer.toString()],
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
      await _createDirectory();
      if (await _othersCanWriteDirectory()) {
        throw FileSystemException(
          'The OIDC cache directory is group- or world-writable, so the cache is not used: '
          'chmod 700 it',
          File(path).parent.path,
        );
      }
      final Map<String, Object?> entries = await retryWhileInUse(_load);
      change(entries);
      await _replace(
        jsonEncode(<String, Object?>{'version': 1, 'entries': entries}),
      );
    });
    _writes = next.then<void>((_) {}, onError: (_) {});
    return next;
  }

  /// Creates the directory of [path] when it is missing, owner-only from the start whatever the
  /// umask: a new directory (`Directory.createTemp`, then `chmod 700`) is renamed to
  /// it. When another program creates the directory first, that one is used (and checked like any
  /// other) or, while it is still empty, replaced. The directory's own parent must exist.
  Future<void> _createDirectory() async {
    final Directory directory = File(path).parent;
    Future<bool> exists() async =>
        (await FileStat.stat(directory.path)).type !=
        FileSystemEntityType.notFound;
    if (await exists()) {
      return;
    }
    final Directory created = await directory.parent.createTemp(
      '${File(directory.path).uri.pathSegments.last}.',
    );
    try {
      await _makeDirectoryOwnerOnly(created);
      await created.rename(directory.path);
    } on FileSystemException {
      try {
        await retryWhileInUse(() => created.delete());
      } on FileSystemException {
        // An empty directory that only this user can open stays next to the cache directory.
      }
      if (!await exists()) {
        rethrow;
      }
    }
  }

  /// Whether the group or other users can write the directory of [path] (Linux and macOS only).
  Future<bool> _othersCanWriteDirectory() async {
    if (!_posix) {
      return false;
    }
    final FileStat stat = await FileStat.stat(File(path).parent.path);
    return stat.type == FileSystemEntityType.directory &&
        stat.mode & _othersWrite != 0;
  }

  /// The entries of the file: none when it is missing, too large, not in this format or (Linux and
  /// macOS) writable by the group or other users. Throws a [FileSystemException] when the file
  /// exists but cannot be read.
  Future<Map<String, Object?>> _load() async {
    final File file = File(path);
    final FileStat stat = await FileStat.stat(file.path);
    if (stat.type == FileSystemEntityType.notFound ||
        stat.size > _maxFileBytes ||
        (_posix && stat.mode & _othersWrite != 0)) {
      return <String, Object?>{};
    }
    final Uint8List bytes = await _readBytes(file);
    if (bytes.length > _maxFileBytes) {
      return <String, Object?>{};
    }
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      return <String, Object?>{};
    }
    if (_deeperThan(json, _maxJsonDepth)) {
      return <String, Object?>{};
    }
    if (json is Map<String, Object?> &&
        json['version'] == 1 &&
        json['entries'] is Map<String, Object?>) {
      return Map<String, Object?>.of(json['entries']! as Map<String, Object?>);
    }
    return <String, Object?>{};
  }

  Future<void> _replace(String contents) async {
    final File temporary = await createPrivateFile(path);
    try {
      await temporary.writeAsString(contents, flush: true);
      await replaceFile(temporary, path, rename: _rename);
    } on Object {
      try {
        await retryWhileInUse(() => temporary.parent.delete(recursive: true));
      } on FileSystemException {
        // The write's own failure is the one to report.
      }
      rethrow;
    }
    try {
      await retryWhileInUse(() => temporary.parent.delete(recursive: true));
    } on FileSystemException {
      // The rename went through, so the write did: what is left is an empty directory that only
      // this user can open, which no read looks at.
    }
  }
}

/// Whether [json] (a decoded JSON value) nests deeper than [depth] lists and maps. Walks the value
/// without recursion, so that a deep one cannot overflow the stack here either.
bool _deeperThan(Object? json, int depth) {
  final List<(Object?, int)> pending = <(Object?, int)>[(json, 0)];
  while (pending.isNotEmpty) {
    final (Object? value, int level) = pending.removeLast();
    final Iterable<Object?> children = switch (value) {
      final List<Object?> list => list,
      final Map<String, Object?> map => map.values,
      _ => const <Object?>[],
    };
    if (children.isEmpty) {
      continue;
    }
    if (level == depth) {
      return true;
    }
    for (final Object? child in children) {
      pending.add((child, level + 1));
    }
  }
  return false;
}

/// A new, empty file for the next contents of [target], in a new directory next to [target] that
/// only this user can open (`Directory.createTemp`, then `chmod 700`), so that no other
/// user can open the file while it is written. On Linux and macOS the file is made owner-only
/// (`chmod 600`) before it is returned, and both modes are checked, so the mode the file carries
/// to [target] when it is renamed does not depend on the umask.
///
/// The caller deletes the file's directory when done. Throws a [FileSystemException] when the
/// directory cannot be created or the file cannot be made owner-only. [restrict] makes the file
/// owner-only and checks both modes (for tests).
Future<File> createPrivateFile(
  String target, {
  Future<void> Function(Directory directory, File file)? restrict,
}) async {
  final File file = File(target);
  final Directory directory = await file.parent.createTemp(
    '${file.uri.pathSegments.last}.',
  );
  final File created = File('${directory.path}${Platform.pathSeparator}next');
  try {
    await _makeDirectoryOwnerOnly(directory);
    await created.create(exclusive: true);
    if (_posix) {
      await (restrict ?? _restrict)(directory, created);
    }
  } on Object {
    try {
      await retryWhileInUse(() => directory.delete(recursive: true));
    } on FileSystemException {
      // The first failure is the one to report. The directory, which only this user can open,
      // stays next to the cache file; no read looks at it.
    }
    rethrow;
  }
  return created;
}

/// Makes [directory] owner-only (`chmod 700`) on Linux and macOS. `Directory.createTemp` does not
/// do it on every SDK this package supports (Dart 3.8 on Linux gives the umask's mode), so the
/// mode is set here rather than assumed.
Future<void> _makeDirectoryOwnerOnly(Directory directory) async {
  if (!_posix) {
    return;
  }
  final ProcessResult result;
  try {
    result = await Process.run('chmod', <String>['700', directory.path]);
  } on ProcessException catch (e) {
    throw FileSystemException(
      'Cannot make the OIDC cache directory owner-only: chmod did not run (${e.message})',
      directory.path,
    );
  }
  if (result.exitCode != 0) {
    throw FileSystemException(
      'Cannot make the OIDC cache directory owner-only (chmod exit ${result.exitCode})',
      directory.path,
    );
  }
}

Future<void> _restrict(Directory directory, File file) async {
  final ProcessResult result;
  try {
    result = await Process.run('chmod', <String>['600', file.path]);
  } on ProcessException catch (e) {
    throw FileSystemException(
      'Cannot make the OIDC cache file owner-only: chmod did not run (${e.message})',
      file.path,
    );
  }
  final FileStat directoryStat = await FileStat.stat(directory.path);
  final FileStat fileStat = await FileStat.stat(file.path);
  if (result.exitCode != 0 ||
      directoryStat.mode & _othersAny != 0 ||
      fileStat.mode & _othersAny != 0) {
    throw FileSystemException(
      'Cannot make the OIDC cache file owner-only (chmod exit ${result.exitCode})',
      file.path,
    );
  }
}
