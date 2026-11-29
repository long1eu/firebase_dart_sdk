import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';

import 'defaults.dart';
import 'web/sqlite_database_web.dart';
import 'web_options.dart';

/// A browser: SQLite as WebAssembly, in IndexedDB or OPFS.
OpenDatabase platformSqliteOpener({
  required String? directory,
  required int? pageCacheKib,
  required SqliteWebOptions web,
}) {
  return sqliteWebOpener(
    sqlite3Wasm: web.sqlite3Wasm ?? Uri.parse(defaultSqlite3Wasm),
    opfsWorker: web.opfsWorker,
    storagePrefix: web.storagePrefix,
    lockTimeout: web.lockTimeout,
    acceptIndexedDbWriteLoss: web.acceptIndexedDbWriteLoss,
  );
}
