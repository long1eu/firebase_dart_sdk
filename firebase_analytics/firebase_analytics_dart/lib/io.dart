/// File storage for `firebase_analytics_dart`, for programs that run on dart:io.
///
/// Not available on the web; the main library does not import it.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'firebase_analytics_dart.dart';

final Random _random = Random();

/// An [AnalyticsStore] that keeps one file per key in [directory].
///
/// Each write goes to a temporary file that then replaces the old one, so a crash leaves either the old or
/// the new value, never half of one. The directory is created on the first write. File names are the
/// base64url form of the key, so any key maps to one file.
///
/// The files hold the client id, the user id, user properties and unsent events. They are created with the
/// process's default permissions: put them where the user's other application data lives (for example the
/// application support directory), not in a shared location.
///
/// **One process and one isolate per directory.** Every call of the constructor for one directory answers
/// the same object, so that the clients on it in this isolate know of each other: the second one is refused
/// until the first is closed. Two isolates or two processes on one directory (two runs of a command-line
/// tool at once, for example) are not kept apart: they write over each other's queue and state, events are
/// lost, and one can undo the other's `resetAnalyticsData`. Also then, an event never goes with another
/// user's token or under another client id.
///
/// Which directory a path names is read when the store is made: a relative path is taken from the current
/// directory of that moment, and links are followed then. Three cases give two objects for one directory,
/// with the losses above: two spellings that differ only in case, on a volume that ignores case, before the
/// directory exists; a link that is pointed elsewhere after the first call (the first object goes on
/// writing where the link pointed); and any other object, of this class in another isolate or of another
/// class, on the same files. The objects are kept for the life of the isolate.
final class FileAnalyticsStore implements AnalyticsStore {
  /// The store in [directory]: the same object for the same directory, whatever the spelling of its path.
  ///
  /// Reads the file system once, synchronously, to follow the links of the part of the path that exists.
  factory FileAnalyticsStore(Directory directory) {
    final String path = File(directory.path).absolute.path;
    return _stores[_key(path)] ??= FileAnalyticsStore._(Directory(path));
  }

  FileAnalyticsStore._(this.directory);

  static final Map<String, FileAnalyticsStore> _stores =
      <String, FileAnalyticsStore>{};

  /// Where the files are kept, as an absolute path.
  final Directory directory;

  static final Pattern _separator = Platform.isWindows ? RegExp(r'[\\/]') : '/';

  /// What names the directory at the absolute [path]: the longest part of it that exists, as the operating
  /// system resolves it (links followed, and a `..` after a link taken from where the link points), then
  /// the rest with `.` and `..` removed as text.
  ///
  /// In that order: `link/../store` is not `store` beside the link.
  static String _key(String path) {
    final List<String> rest = <String>[];
    String existing = path;
    List<String> resolved;
    while (true) {
      try {
        resolved = Directory(
          existing,
        ).resolveSymbolicLinksSync().split(_separator);
        break;
      } on FileSystemException {
        final int cut = existing.lastIndexOf(_separator);
        if (cut < 0) {
          // Nothing of it exists, not even its root.
          resolved = <String>[existing];
          break;
        }
        rest.add(existing.substring(cut + 1));
        // The root keeps its separator.
        existing = cut == 0
            ? existing.substring(0, 1)
            : existing.substring(0, cut);
        if (cut == 0 && rest.last.isEmpty) {
          resolved = <String>[''];
          break;
        }
      }
    }
    if (resolved.length > 1 && resolved.last.isEmpty) {
      resolved.removeLast();
    }
    for (final String segment in rest.reversed) {
      if (segment == '..') {
        if (resolved.length > 1) {
          resolved.removeLast();
        }
      } else if (segment.isNotEmpty && segment != '.') {
        resolved.add(segment);
      }
    }
    return resolved.join(Platform.pathSeparator);
  }

  File _file(String key) => File(
    '${directory.path}${Platform.pathSeparator}'
    '${base64Url.encode(utf8.encode(key)).replaceAll('=', '')}.json',
  );

  @override
  Future<String?> read(String key) async {
    final File file = _file(key);
    try {
      return await file.readAsString();
    } on PathNotFoundException {
      return null;
    }
  }

  @override
  Future<void> write(String key, String? value) async {
    final File file = _file(key);
    if (value == null) {
      try {
        await file.delete();
      } on PathNotFoundException {
        // Already gone.
      }
      return;
    }
    await directory.create(recursive: true);
    // A name of its own per write, so two processes on one directory never write the same temporary file.
    final File temporary = File(
      '${file.path}.${DateTime.now().microsecondsSinceEpoch}-${_random.nextInt(0x7fffffff)}.tmp',
    );
    try {
      await temporary.writeAsString(value, flush: true);
      await temporary.rename(file.path);
    } on Object {
      try {
        await temporary.delete();
      } on Object {
        // Nothing left to clean up.
      }
      rethrow;
    }
  }
}
