import 'dart:io' show Directory, Platform;

import 'package:cloud_firestore_dart/cloud_firestore_dart.dart' as fs;
import 'package:cloud_firestore_dart_sqlite/cloud_firestore_dart_sqlite.dart';
import 'package:path_provider/path_provider.dart';

/// The Dart VM: SQLite files in `firestore` under the application support
/// directory, null under `flutter test` (see `defaultOpenDatabase`).
fs.OpenDatabase? defaultOpenDatabase() =>
    Platform.environment.containsKey('FLUTTER_TEST') ? null : _open;

/// The `sqliteOpener` of the directory, once it was found. A failure to find
/// it fails that open, and the next open tries again.
Future<fs.OpenDatabase>? _opener;

Future<fs.OpenDatabase> _find() async {
  final Directory support = await getApplicationSupportDirectory();
  return sqliteOpener(
    directory: '${support.path}${Platform.pathSeparator}firestore',
  );
}

Future<fs.Database> _open(
  String name, {
  int? version,
  fs.OnConfigure? onConfigure,
  fs.OnCreate? onCreate,
  fs.OnVersionChange? onUpgrade,
  fs.OnVersionChange? onDowngrade,
  fs.OnOpen? onOpen,
}) async {
  final Future<fs.OpenDatabase> finding = _opener ??= _find();
  final fs.OpenDatabase open;
  try {
    open = await finding;
  } on Object {
    if (identical(_opener, finding)) {
      _opener = null;
    }
    rethrow;
  }
  // Only the arguments given: the parameters of OpenDatabase are not
  // nullable.
  return Function.apply(
        open,
        <Object?>[name],
        <Symbol, Object?>{
          #version: ?version,
          #onConfigure: ?onConfigure,
          #onCreate: ?onCreate,
          #onUpgrade: ?onUpgrade,
          #onDowngrade: ?onDowngrade,
          #onOpen: ?onOpen,
        },
      )
      as Future<fs.Database>;
}
