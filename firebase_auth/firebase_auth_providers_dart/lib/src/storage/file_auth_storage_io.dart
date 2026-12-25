import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../auth_storage.dart';

/// An [AuthStorage] in a file that only its owner can read (Dart VM: command line tools, servers, Flutter desktop).
///
/// The file holds a JSON object of the stored values, one per key, so several `FirebaseAuth` instances (apps,
/// projects) can share it. It is written atomically: a new file is written in a new staging directory next to it
/// and renamed over the old one. The writes of all the objects over one file (by its absolute path) in the process
/// run one after the other.
///
/// **One file per program.** Two processes that share one file are not ordered: each write reads the whole file and
/// writes it back, so a write by one process can undo a write by the other, and can bring back a session that the
/// other has just signed out.
///
/// **Not a symbolic link.** [path] should be a file, not a link to one: a write replaces the link with a new file,
/// and a sign-out that empties the file removes the link. The target is left as it was, with the session it held.
///
/// A process killed during a write leaves its staging directory (`.<name>.<pid>_<random>.d`) behind, with the
/// session in it. Every write and sign-out of the same file deletes those that are older than an hour; until then
/// the directory, which only the owner can enter, holds a copy of the session.
///
/// * Linux and macOS: the staging directory gets mode 0700 before the file is created in it, so no other user can
///   open the file while it is written, not even for a moment; the file gets mode 0600 (`chmod`, run as a process,
///   because `dart:io` cannot set permissions). Both modes are checked before anything is written: when they are
///   not owner-only (for example `chmod` is missing), [write] throws a [FileSystemException] and stores nothing.
///   When the directory of the file does not exist, this class creates it and gives it 0700; the parents it
///   creates on the way get the default mode of the process (its umask), and an existing directory is neither
///   changed nor checked. Put the file in a directory of the user that other users cannot write to (for example
///   `~/.config/<app>/`).
/// * Windows: files have no POSIX mode; a new file inherits the access control list of its directory. A directory
///   in the user's profile (`%APPDATA%\<app>` or `%LOCALAPPDATA%\<app>`) is readable by the user, administrators
///   and SYSTEM only, which is what this class relies on: it does not change ACLs. Do not use a shared directory
///   such as `C:\ProgramData` or a temporary directory.
/// * Android and iOS: the app's private directory (from `path_provider`'s `getApplicationSupportDirectory`) is
///   protected by the platform sandbox; no `chmod` runs there. Prefer the platform keystore through a secure storage
///   plugin when the device may be shared or backed up.
///
/// **What the file exposes.** It holds the refresh token of the signed-in user, which does not expire: anyone who
/// can read the file can act as that user (whatever the security rules allow the user) until the user signs out,
/// the account is disabled or its tokens are revoked. Owner-only permissions protect it from other users of the
/// machine, not from other programs of the same user, from backups, or from root. Keep it out of version control
/// and out of container images; on a shared or untrusted machine prefer the system keychain.
///
/// ```dart
/// final FirebaseAuth auth = await FirebaseAuth.forApp(
///   app,
///   storage: FileAuthStorage('${Platform.environment['HOME']}/.config/my_tool/session.json'),
/// );
/// ```
class FileAuthStorage implements AuthStorage {
  /// A storage in the file at [path]. Nothing is read or created until it is used.
  FileAuthStorage(this.path);

  /// The path of the file.
  final String path;

  /// The last write of each file, by its absolute path, for all the objects of this class in the process (an
  /// isolate): two objects over one file write one after the other, so that one does not write back a value the
  /// other has just replaced or deleted.
  static final Map<String, Future<void>> _last = <String, Future<void>>{};

  String get _id => fileAuthStorageId(this);

  static final Random _random = Random.secure();

  @override
  Future<String?> read(String key) async {
    await _last[_id];
    return (await _readAll())[key];
  }

  @override
  Future<void> write(String key, String? value) {
    // One write of the file at a time, in order: each one reads what the previous one wrote.
    final String id = _id;
    final Future<void> next = (_last[id] ?? Future<void>.value()).then(
      (_) => _write(key, value),
    );
    final Future<void> done = next.then<void>((_) {}, onError: (Object _) {});
    _last[id] = done;
    unawaited(
      done.then((_) {
        if (identical(_last[id], done)) {
          _last.remove(id);
        }
      }),
    );
    return next;
  }

  Future<Map<String, String>> _readAll() async {
    final File file = File(path);
    if (!file.existsSync()) {
      return <String, String>{};
    }
    final String text = await file.readAsString();
    if (text.trim().isEmpty) {
      return <String, String>{};
    }
    final Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException {
      // Not a file of this class: treated as empty, and replaced at the next write.
      return <String, String>{};
    }
    return <String, String>{
      if (json is Map)
        for (final MapEntry<Object?, Object?> e in json.entries)
          if (e.key is String && e.value is String)
            e.key! as String: e.value! as String,
    };
  }

  Future<void> _write(String key, String? value) async {
    final File file = File(path);
    final String name = file.uri.pathSegments.last;
    // First, so that a sign-out, which returns early, does it too.
    _deleteStaleStaging(file.parent, name);
    final Map<String, String> all = await _readAll();
    if (value == null) {
      all.remove(key);
    } else {
      all[key] = value;
    }
    if (all.isEmpty) {
      if (file.existsSync()) {
        await file.delete();
      }
      return;
    }
    final Directory directory = file.parent;
    if (!directory.existsSync()) {
      await directory.create(recursive: true);
      await _restrict(directory.path, '700');
    }
    // A staging directory that only the owner can enter: the file is created inside it only after its mode is
    // checked, so no other user can open the file between its creation and its chmod. Same filesystem as [path],
    // so the rename is atomic.
    final Directory staging = Directory(
      '${directory.path}${Platform.pathSeparator}.$name.${pid}_${_random.nextInt(1 << 32).toRadixString(16)}.d',
    );
    await staging.create();
    try {
      await _restrict(staging.path, '700');
      _checkOwnerOnly(staging);
      final File temporary = File(
        '${staging.path}${Platform.pathSeparator}$name',
      );
      await temporary.create(exclusive: true);
      await _restrict(temporary.path, '600');
      _checkOwnerOnly(temporary);
      await temporary.writeAsString(jsonEncode(all), flush: true);
      await temporary.rename(path);
    } finally {
      if (staging.existsSync()) {
        await staging.delete(recursive: true);
      }
    }
  }

  /// The age from which a staging directory counts as left behind by a killed process. A write takes milliseconds;
  /// another process that writes the same file right now keeps its directory.
  static const Duration _staleStaging = Duration(hours: 1);

  /// Deletes the staging directories of the session file [name] in [directory] that are older than [_staleStaging]:
  /// a process killed during a write leaves one, with the session in it. Only real directories named
  /// `.<name>.<pid>_<random>.d`, never a link, and not the directories of another file. Never throws.
  static void _deleteStaleStaging(Directory directory, String name) {
    try {
      if (!directory.existsSync()) {
        return;
      }
      final RegExp staging = RegExp(
        '^\\.${RegExp.escape(name)}\\.[0-9]+_[0-9a-f]{1,8}\\.d\$',
      );
      final DateTime limit = DateTime.now().subtract(_staleStaging);
      for (final FileSystemEntity entity in directory.listSync(
        followLinks: false,
      )) {
        final String entry = entity.uri.pathSegments.lastWhere(
          (String segment) => segment.isNotEmpty,
          orElse: () => '',
        );
        if (entity is Directory &&
            staging.hasMatch(entry) &&
            entity.statSync().modified.isBefore(limit)) {
          entity.deleteSync(recursive: true);
        }
      }
    } on FileSystemException {
      // Left for the next write.
    }
  }

  static bool get _posix => Platform.isLinux || Platform.isMacOS;

  /// `chmod <mode> <path>` on Linux and macOS.
  static Future<void> _restrict(String path, String mode) async {
    if (!_posix) {
      return;
    }
    final ProcessResult result;
    try {
      result = await Process.run('chmod', <String>[mode, path]);
    } on ProcessException catch (e) {
      throw FileSystemException(
        'Could not run chmod to make the file readable by its owner only: ${e.message}',
        path,
      );
    }
    if (result.exitCode != 0) {
      throw FileSystemException(
        'chmod $mode failed: ${result.stderr}'.trim(),
        path,
      );
    }
  }

  /// Throws when [entity] (a file or a directory) can be accessed by others than its owner (Linux and macOS).
  static void _checkOwnerOnly(FileSystemEntity entity) {
    if (!_posix) {
      return;
    }
    final int mode = entity.statSync().mode;
    if (mode & 0x3f != 0) {
      throw FileSystemException(
        'The ${entity is Directory ? 'directory' : 'file'} is accessible to other users '
        '(mode ${(mode & 0x1ff).toRadixString(8)}); nothing was written',
        entity.path,
      );
    }
  }
}

/// The absolute path of the file of [storage], without `.` and `..` segments: the same for two objects over one
/// file (symbolic links are not followed). Internal.
String fileAuthStorageId(FileAuthStorage storage) =>
    File(storage.path).absolute.uri.normalizePath().toFilePath();
