import 'dart:io' show Platform;

import 'package:cloud_firestore_dart/cloud_firestore_dart.dart' as fs;
import 'package:cloud_firestore_dart_sqlite/cloud_firestore_dart_sqlite.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// The opener of the disk cache when `CloudFirestoreDart.use` got none:
/// SQLite files in `firestore` under the application support directory on
/// Android, iOS, macOS, Windows and Linux, found at the first open. Null (a
/// cache in memory) on the web, where SQLite needs the files that
/// `dart run cloud_firestore_dart_sqlite:setup_web` adds, and under
/// `flutter test` (`FLUTTER_TEST` is set), where `path_provider` has no
/// implementation.
///
/// When the directory cannot be found or the file cannot be opened (a
/// read-only or full disk, a corrupt file), that instance keeps its cache in
/// SQLite in memory, and one line says so. When SQLite itself cannot be
/// loaded, the memory database fails too, and so do the operations of the
/// instance.
fs.OpenDatabase? defaultOpenDatabase() =>
    kIsWeb || Platform.environment.containsKey('FLUTTER_TEST') ? null : _open;

// The parameters of OpenDatabase are not nullable: the defaults are what the
// opener does without them. Firestore passes all of them but onOpen.
Future<fs.Database> _open(
  String name, {
  int version = 1,
  fs.OnConfigure onConfigure = _noOpen,
  fs.OnCreate onCreate = _noCreate,
  fs.OnVersionChange onUpgrade = _noChange,
  fs.OnVersionChange onDowngrade = _noChange,
  fs.OnOpen onOpen = _noOpen,
}) async {
  Future<fs.Database> openWith(fs.OpenDatabase open) => open(
    name,
    version: version,
    onConfigure: onConfigure,
    onCreate: onCreate,
    onUpgrade: onUpgrade,
    onDowngrade: onDowngrade,
    onOpen: onOpen,
  );
  try {
    final String support = (await getApplicationSupportDirectory()).path;
    return await openWith(
      sqliteOpener(directory: '$support${Platform.pathSeparator}firestore'),
    );
  } on Object catch (e) {
    debugPrint(
      'cloud_firestore_dart_platform: the SQLite cache "$name" could not be '
      'opened (${e.runtimeType}); this instance keeps its cache in memory.',
    );
    return openWith(sqliteMemoryOpener());
  }
}

Future<void> _noOpen(fs.Database db) async {}

Future<void> _noCreate(fs.Database db, int version) async {}

Future<void> _noChange(fs.Database db, int from, int to) async {}
