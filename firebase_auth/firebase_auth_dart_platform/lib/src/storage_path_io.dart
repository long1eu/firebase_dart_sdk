import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart'
    show getApplicationSupportDirectory;

/// The session file of earlier versions, or null where there was none
/// (Android, iOS). The default storage moves the sessions out of it into the
/// secure store and never writes a session to it; an app that wants a
/// session file passes `storageFor: (app) => FileAuthStorage(...)` to
/// `FirebaseAuthDart.use`, with this path or another.
///
/// * Linux and other Unix systems: `$XDG_DATA_HOME` (or `~/.local/share`)
///   `/<executable>/firebase_auth_dart_platform/sessions.json`.
/// * macOS: `~/Library/Application Support/<executable>/...`.
/// * Windows: `%APPDATA%\<executable>\...`.
///
/// `<executable>` is the file name of the running program (without `.exe`): a
/// Flutter desktop app is built under the name of its project, so each app has
/// its own file. The file holds one session per Firebase app (keyed by API key
/// and app name).
String? defaultSessionFile() {
  final Map<String, String> env = Platform.environment;
  String? base;
  if (Platform.isWindows) {
    base = env['APPDATA'];
  } else if (Platform.isAndroid || Platform.isIOS) {
    return null;
  } else {
    final String? home = env['HOME'];
    final String? xdg = env['XDG_DATA_HOME'];
    if (Platform.isMacOS) {
      base = home == null || home.isEmpty
          ? null
          : '$home/Library/Application Support';
    } else if (xdg != null && xdg.startsWith('/')) {
      // The XDG specification ignores a relative value.
      base = xdg;
    } else if (home != null && home.isNotEmpty) {
      base = '$home/.local/share';
    }
  }
  if (base == null || base.isEmpty) {
    return null;
  }
  return <String>[
    base,
    _executableName(),
    'firebase_auth_dart_platform',
    'sessions.json',
  ].join(Platform.pathSeparator);
}

String _executableName() {
  String name = Platform.resolvedExecutable.split(RegExp(r'[/\\]')).last;
  if (name.toLowerCase().endsWith('.exe')) {
    name = name.substring(0, name.length - 4);
  }
  return name.isEmpty ? 'flutter_app' : name;
}

/// Where the marker of the secure store is kept, as a lookup made at each use
/// (the container path of an iOS app changes at an update, so the path is
/// never stored); null where there is no place for it.
///
/// * Android and iOS: `<application support>/firebase_auth_dart_platform/`
///   `sessions.json.secure`, the directory `path_provider` gives. There is no
///   session file there ([defaultSessionFile] is null).
/// * Linux, macOS and Windows: `<defaultSessionFile()>.secure`, next to the
///   session file of earlier versions.
///
/// The lookup may throw anything (the channel versions of `path_provider`
/// throw an `Error` without a binding): the marker catches it.
///
/// [mobile] says whether the Android and iOS place is used; null asks the
/// platform. Tests pass true, since they run on neither.
Future<String> Function()? defaultMarkerFile({bool? mobile}) {
  if (mobile ?? (Platform.isAndroid || Platform.isIOS)) {
    return () async => <String>[
      (await getApplicationSupportDirectory()).path,
      'firebase_auth_dart_platform',
      'sessions.json.secure',
    ].join(Platform.pathSeparator);
  }
  final String? sessionFile = defaultSessionFile();
  return sessionFile == null ? null : () async => '$sessionFile.secure';
}

/// The name under which the writes of the marker file at [path] are ordered
/// in the isolate: its absolute path.
String markerFileId(String path) => File(path).absolute.path;

/// The bytes of the marker file at [path]; null when there is no file. Bytes,
/// so that text that is not UTF-8 is seen by the caller as damage and not as
/// a failed read.
Future<Uint8List?> readMarkerFile(String path) async {
  try {
    return await File(path).readAsBytes();
  } on PathNotFoundException {
    return null;
  }
}

final Random _random = Random.secure();

bool get _posix => Platform.isLinux || Platform.isMacOS;

/// Replaces the marker file at [path] with [text] in one step, with the write
/// steps of `FileAuthStorage`: a new file in a staging directory only the
/// owner can enter, flushed, then renamed over the old one. A reader sees the
/// old file or the new one, never a part. The staging directory is in the
/// directory of the file, so that the rename stays on one file system. The
/// modes are set and checked on Linux and macOS only.
///
/// [beforeRename] is called when the new file is complete, just before the
/// rename (tests).
///
/// A staging directory that a killed process left behind (it holds session
/// keys and marks, never a session) is deleted here once it is older than
/// [_staleStaging]; a failure of that is ignored.
Future<void> replaceMarkerFile(
  String path,
  String text, {
  void Function()? beforeRename,
}) async {
  final File file = File(path);
  final Directory directory = file.parent;
  if (!directory.existsSync()) {
    await directory.create(recursive: true);
    await _restrict(directory.path, '700');
  }
  final String name = file.uri.pathSegments.last;
  _deleteStaleStaging(directory, name);
  final Directory staging = Directory(
    '${directory.path}${Platform.pathSeparator}'
    '.$name.${pid}_${_random.nextInt(1 << 32).toRadixString(16)}.d',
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
    await temporary.writeAsString(text, flush: true);
    beforeRename?.call();
    await temporary.rename(path);
  } finally {
    if (staging.existsSync()) {
      await staging.delete(recursive: true);
    }
  }
}

/// The age from which a staging directory counts as left behind. A replace
/// takes milliseconds; another process that writes the same marker right now
/// keeps its directory.
const Duration _staleStaging = Duration(hours: 1);

/// Deletes the staging directories of the marker file [name] in [directory]
/// that are older than [_staleStaging]. Only real directories with the name
/// of a staging directory, never a link. Never throws.
void _deleteStaleStaging(Directory directory, String name) {
  try {
    final DateTime limit = DateTime.now().subtract(_staleStaging);
    for (final FileSystemEntity entity in directory.listSync(
      followLinks: false,
    )) {
      final String entry = entity.uri.pathSegments.lastWhere(
        (String segment) => segment.isNotEmpty,
        orElse: () => '',
      );
      if (entity is Directory &&
          entry.startsWith('.$name.') &&
          entry.endsWith('.d') &&
          entity.statSync().modified.isBefore(limit)) {
        entity.deleteSync(recursive: true);
      }
    }
  } on FileSystemException {
    // Left for the next replace.
  }
}

/// `chmod <mode> <path>` on Linux and macOS.
Future<void> _restrict(String path, String mode) async {
  if (!_posix) {
    return;
  }
  final ProcessResult result;
  try {
    result = await Process.run('chmod', <String>[mode, path]);
  } on ProcessException catch (e) {
    throw FileSystemException(
      'Could not run chmod to make the marker of the secure store readable '
      'by its owner only: ${e.message}',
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

/// Throws when [entity] can be accessed by others than its owner (Linux and
/// macOS).
void _checkOwnerOnly(FileSystemEntity entity) {
  if (!_posix) {
    return;
  }
  if (entity.statSync().mode & 0x3f != 0) {
    throw FileSystemException(
      'The marker of the secure store would be accessible to other users',
      entity.path,
    );
  }
}

/// A failed read or write of the marker file, with [message] only.
Exception markerFileException(String message) => FileSystemException(message);

/// Whether [error] is a [FileSystemException] (a failed read or write of a
/// file).
bool isFileSystemException(Object error) => error is FileSystemException;

/// Whether the program runs under `flutter test`, which sets `FLUTTER_TEST`.
bool runningUnderFlutterTest() =>
    Platform.environment.containsKey('FLUTTER_TEST');
