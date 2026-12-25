import 'dart:io';

import 'package:cloud_firestore_dart/src/firebase/firestore/firestore_error.dart';

/// Suffixes of the files SQLite keeps next to a database file: the rollback
/// journal, the write-ahead log and its shared memory index.
const List<String> sqliteSideFileSuffixes = <String>[
  '-journal',
  '-wal',
  '-shm',
];

/// Deletes the SQLite database file at [path] and its side files. Files that
/// don't exist are skipped.
///
/// The side files go first, and every one of them is attempted. The database
/// file is deleted only when they are all gone: a journal or write-ahead log
/// left next to a new database with the same name would be applied to it (a
/// hot journal is rolled back into whatever file has that name), while one
/// left next to its own database is harmless.
///
/// When [path] is a symbolic link, SQLite opened the file it points to and
/// keeps the side files next to that file: the target and its side files are
/// deleted, then the link. Deleting only the link would leave the whole cache
/// on disk.
///
/// [verified] says that the file was opened as the cache just before. Pass
/// false for a file that could not be opened (a damaged one): it is then
/// deleted only when [path] itself is a regular file. A symbolic link is not
/// followed, because nothing shows that its target is the cache and not some
/// other file, and a directory or a device is not touched.
///
/// Throws a [FirestoreException] with [FirestoreErrorCode.unknown] that names every
/// file that couldn't be deleted (like `SQLitePersistence.clearPersistence` on
/// Android), or the reason why nothing was deleted.
void deleteSqliteDatabaseFiles(String path, {bool verified = true}) {
  final FileSystemEntityType type = FileSystemEntity.typeSync(
    path,
    followLinks: false,
  );
  final bool isLink = type == FileSystemEntityType.link;
  if (!verified &&
      type != FileSystemEntityType.file &&
      type != FileSystemEntityType.notFound) {
    throw FirestoreException(
      message:
          'Failed to clear persistence: $path could not be opened as a database and is '
          '${isLink ? 'a symbolic link, which is not followed' : 'not a regular file'}. Nothing was deleted.',
      errorCode: FirestoreErrorCode.unknown,
    );
  }
  // Null for a link that points nowhere: only the link is left to delete.
  String? target = path;
  if (isLink) {
    try {
      target = File(path).resolveSymbolicLinksSync();
    } on FileSystemException {
      target = null;
    }
  }

  final List<FileSystemException> failures = <FileSystemException>[];
  void delete(String name, {bool link = false}) {
    if (FileSystemEntity.typeSync(name, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return;
    }
    try {
      link ? Link(name).deleteSync() : File(name).deleteSync();
    } on FileSystemException catch (e) {
      failures.add(e);
    }
  }

  for (final String suffix in sqliteSideFileSuffixes) {
    if (target != null) {
      delete('$target$suffix');
    }
    if (isLink) {
      delete('$path$suffix');
    }
  }
  if (failures.isEmpty && target != null) {
    delete(target);
  }
  if (failures.isEmpty && isLink) {
    delete(path, link: true);
  }
  if (failures.isNotEmpty) {
    throw FirestoreException(
      message: 'Failed to clear persistence: ${failures.join('; ')}',
      errorCode: FirestoreErrorCode.unknown,
      cause: failures.first,
    );
  }
}

/// One name for the database file at [path], whatever way it is spelled: `dir/./cache.db`, a directory reached
/// through a symbolic link, a link to the file and, where the file system ignores letter case, another case all
/// give the name of `dir/cache.db`. Two clients work on the same file when their keys are equal.
///
/// The file is resolved when it exists, and otherwise its directory (a database that was not created yet). Null
/// when neither can be resolved: the caller then knows nothing about who else uses the file. A name that is not a
/// path of a file (the empty name, `:memory:`, a `file:` URI) is its own key.
String? sqliteDatabaseFileKey(String path) {
  if (path.isEmpty || path == ':memory:' || path.startsWith('file:')) {
    return path;
  }
  try {
    return File(path).resolveSymbolicLinksSync();
  } on FileSystemException {
    // Not there (yet), or not reachable.
  }
  try {
    final File file = File(path).absolute;
    final String directory = file.parent.resolveSymbolicLinksSync();
    final String name = file.uri.pathSegments.lastWhere(
      (String segment) => segment.isNotEmpty,
    );
    return '$directory${Platform.pathSeparator}$name';
  } catch (_) {
    return null;
  }
}

/// Whether [a] and [b] are the same file now (also through a hard link). False when one of them can not be read.
bool isSameSqliteDatabaseFile(String a, String b) {
  if (a == b) {
    return true;
  }
  try {
    return FileSystemEntity.identicalSync(a, b);
  } on FileSystemException {
    return false;
  }
}
