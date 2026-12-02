// The default values of `sqliteOpener`, in a file of their own so that the
// platform openers can use them.

/// The default `storagePrefix` of `sqliteOpener`: the prefix of the IndexedDB
/// databases, OPFS directories and Web Locks of a browser.
const String defaultStoragePrefix = 'cloud_firestore_dart';

/// The URL of the OPFS worker that `dart run cloud_firestore_dart_sqlite:setup_web`
/// writes, relative to the page. There is no default for `opfsWorker`: pass
/// `Uri.parse(setupWebOpfsWorker)` to use the file next to the page.
const String setupWebOpfsWorker = 'sqlite_opfs_worker.js';

/// The default `sqlite3Wasm` of `sqliteOpener`: `sqlite3.wasm` next to the page.
const String defaultSqlite3Wasm = 'sqlite3.wasm';

/// The default `lockTimeout` of `SqliteWebOptions` (not exported).
const Duration defaultLockTimeout = Duration(seconds: 2);
