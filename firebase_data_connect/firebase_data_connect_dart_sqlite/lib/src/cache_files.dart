import 'dart:io';

/// Names and removal of the files of a cache.
///
/// A cache file is `fdc-<32 hex>-<32 hex or "none">.sqlite`: the first 32 hexadecimal digits of
/// the scope key, then those of the user key, or `none` for nobody. No app name, project,
/// connector or user id appears in a path, and any name is safe on every file system.
abstract final class CacheFiles {
  /// The suffixes of the files SQLite keeps next to a database file: the write-ahead log, its
  /// shared-memory index and a rollback journal.
  static const List<String> sideSuffixes = <String>['-wal', '-shm', '-journal'];

  static const String _hex32 = '[0-9a-f]{32}';
  static const String _side = '(-wal|-shm|-journal)?';

  /// Every cache file of every scope, and its side files.
  static final RegExp anyScope = RegExp(
    '^fdc-$_hex32-($_hex32|none)\\.sqlite$_side\$',
  );

  /// The 32 digits of [key] a file name carries.
  static String short(String key) {
    if (!RegExp('^[0-9a-f]{64}\$').hasMatch(key)) {
      throw ArgumentError('not a SHA-256 in lowercase hexadecimal');
    }
    return key.substring(0, 32);
  }

  /// The file name of the partition of [scopeKey] for [userKey], or for nobody when it is null.
  static String fileName(String scopeKey, String? userKey) =>
      'fdc-${short(scopeKey)}-${userKey == null ? 'none' : short(userKey)}'
      '.sqlite';

  /// The files of the users of [scopeKey] other than [keepUserKey] (of every user when it is
  /// null), and their side files; not the file of nobody.
  static bool Function(String name) otherUsersOf(
    String scopeKey,
    String? keepUserKey,
  ) {
    final RegExp pattern = RegExp(
      '^fdc-${short(scopeKey)}-($_hex32)\\.sqlite$_side\$',
    );
    final String? keep = keepUserKey == null ? null : short(keepUserKey);
    return (String name) =>
        pattern.firstMatch(name)?.group(1) != keep && pattern.hasMatch(name);
  }

  /// Every file of [scopeKey], the one of nobody included, and their side files.
  static bool Function(String name) allOf(String scopeKey) {
    final RegExp pattern = RegExp(
      '^fdc-${short(scopeKey)}-($_hex32|none)\\.sqlite$_side\$',
    );
    return pattern.hasMatch;
  }

  /// [directory] without separators at its end, so that a link is seen as a link.
  static String trimmed(String directory) {
    String path = directory;
    while (path.length > 1 &&
        (path.endsWith('/') || path.endsWith(Platform.pathSeparator))) {
      path = path.substring(0, path.length - 1);
    }
    return path;
  }

  /// [name] inside [directory].
  static String join(String directory, String name) =>
      '${trimmed(directory)}${Platform.pathSeparator}$name';

  /// The last segment of [path].
  static String baseName(String path) {
    final int slash = path.lastIndexOf('/');
    final int separator = path.lastIndexOf(Platform.pathSeparator);
    return path.substring((slash > separator ? slash : separator) + 1);
  }

  /// What is at [path], a link not followed.
  static FileSystemEntityType typeOf(String path) =>
      FileSystemEntity.typeSync(path, followLinks: false);

  /// Deletes the regular files directly in [directory] whose name [matches], side files before
  /// their database file (a log left next to a new file of the same name would be replayed into
  /// it). A link is never followed and never deleted, and neither is a directory; when
  /// [directory] itself is a link or no directory, nothing is touched.
  ///
  /// Returns how many files could not be deleted.
  static int deleteMatching(
    String directory,
    bool Function(String name) matches,
  ) {
    final String path = trimmed(directory);
    if (typeOf(path) != FileSystemEntityType.directory) {
      return 0;
    }
    final List<String> names = <String>[
      for (final FileSystemEntity entity in Directory(
        path,
      ).listSync(followLinks: false))
        if (entity is File && matches(baseName(entity.path)))
          baseName(entity.path),
    ];
    // "x.sqlite-wal" before "x.sqlite".
    names.sort((String a, String b) => b.length.compareTo(a.length));
    final Set<String> kept = <String>{};
    int failures = 0;
    for (final String name in names) {
      // The database file stays while one of its side files does.
      if (sideSuffixes.any((String suffix) => kept.contains('$name$suffix'))) {
        failures++;
        continue;
      }
      if (!deleteFile(join(path, name))) {
        kept.add(name);
        failures++;
      }
    }
    return failures;
  }

  /// Deletes the cache file at [path] with its side files, the side files first. Returns false
  /// when one of them is still there.
  static bool deleteWithSideFiles(String path) {
    bool deleted = true;
    for (final String suffix in sideSuffixes) {
      deleted = deleteFile('$path$suffix') && deleted;
    }
    return deleted && deleteFile(path);
  }

  /// Deletes the regular file at [path]. Returns true when nothing is there afterwards; a link
  /// or a directory is left alone and is a failure.
  static bool deleteFile(String path) {
    final FileSystemEntityType type = typeOf(path);
    if (type == FileSystemEntityType.notFound) {
      return true;
    }
    if (type != FileSystemEntityType.file) {
      return false;
    }
    try {
      File(path).deleteSync();
      return true;
    } on FileSystemException {
      return typeOf(path) == FileSystemEntityType.notFound;
    }
  }
}
