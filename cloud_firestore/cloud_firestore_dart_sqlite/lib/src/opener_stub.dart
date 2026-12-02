import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';

import 'web_options.dart';

/// Neither `dart:io` nor `dart:js_interop`: no SQLite binding.
OpenDatabase platformSqliteOpener({
  required String? directory,
  required int? pageCacheKib,
  required SqliteWebOptions web,
}) {
  throw UnsupportedError(
    'cloud_firestore_dart_sqlite needs dart:io (the Dart VM, Flutter) or '
    'dart:js_interop (a browser).',
  );
}

/// Neither `dart:io` nor `dart:js_interop`: no SQLite binding.
OpenDatabase platformSqliteMemoryOpener() {
  throw UnsupportedError(
    'cloud_firestore_dart_sqlite needs dart:io (the Dart VM, Flutter) or '
    'dart:js_interop (a browser).',
  );
}
