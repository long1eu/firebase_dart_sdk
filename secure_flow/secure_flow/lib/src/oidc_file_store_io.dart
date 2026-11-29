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

/// The mode bits `0o022`: the group and other users may write.
const int _othersWrite = 0x12;

/// The mode bits `0o077`: the group and other users may read, write or open.
const int _othersAny = 0x3f;

/// Whether file modes are checked and set: Linux and macOS. Windows has ACLs, which a file
/// inherits from its folder; iOS and Android keep each app's files apart.
bool get _posix => Platform.isLinux || Platform.isMacOS;

/// The implementation of `FileOidcConfigurationCache`, in the file at [path].
final class OidcFileStore implements OidcConfigurationCache {
  /// A store in the file at [path]; [readBytes] reads the file (`File.readAsBytes` by default; for
  /// tests).
  OidcFileStore(this.path, {Future<Uint8List> Function(File file)? readBytes})
    : _readBytes = readBytes ?? ((File file) => file.readAsBytes());

  /// The file.
  final String path;

  final Future<Uint8List> Function(File file) _readBytes;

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
      if (await _othersCanWriteDirectory()) {
        throw FileSystemException(
          'Not writing the OIDC cache: other users can write its directory',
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
      await replaceFile(temporary, path);
    } on Object {
      try {
        await retryWhileInUse(() => temporary.parent.delete(recursive: true));
      } on FileSystemException {
        // The write's own failure is the one to report.
      }
      rethrow;
    }
    await retryWhileInUse(() => temporary.parent.delete(recursive: true));
  }
}

/// A new, empty file for the next contents of [target], in a new directory next to [target] that
/// only this user can open (`Directory.createTemp`, mode 0700 on Linux and macOS), so that no other
/// user can open the file while it is written. On Linux and macOS the file is made owner-only
/// (`chmod 600`) before it is returned, and both modes are checked, so the mode the file carries
/// to [target] when it is renamed does not depend on the umask.
///
/// The caller deletes the file's directory when done. Throws a [FileSystemException] when the
/// directory cannot be created or the file cannot be made owner-only.
Future<File> createPrivateFile(String target) async {
  final File file = File(target);
  final Directory directory = await file.parent.createTemp(
    '${file.uri.pathSegments.last}.',
  );
  final File created = File('${directory.path}${Platform.pathSeparator}next');
  try {
    await created.create(exclusive: true);
    if (_posix) {
      await _restrict(directory, created);
    }
  } on Object {
    await directory.delete(recursive: true);
    rethrow;
  }
  return created;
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
