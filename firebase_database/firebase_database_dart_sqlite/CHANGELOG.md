## (unreleased)

- With a `firebase_database_dart` whose estimator sizes an unresolved server value (`{'.sv': ...}`) as 8 bytes, a
  server-cache node holding one is split into rows like any other, without the warning. With 0.3.0 and 0.3.1 it is
  still stored in one row, with the warning.

## 0.2.4

- No change in the API. The example uses the new names of `firebase_database_dart` 0.3.0
  (`keepSynced(true)`, `await goOffline()`).
- Requires firebase_database_dart ^0.3.0.

## 0.2.3

- NOTICE: attribution of the ported Firebase SDK code.

## 0.2.2

- README: the status line no longer names a version; the CHANGELOG lists what each version changed.

## 0.2.1

- README: the status line and the install constraint name the current versions. No code change.

## 0.2.0

- **Breaking:** removed the `options` parameter of the `SqlitePersistence(directory)` constructor
  (`@visibleForTesting`): use `SqlitePersistence.test(directory, options:)`, new in this release.
- **Breaking:** requires `firebase_database_dart` `^0.2.0` (was `^0.1.2`), the release that removes its deprecated
  members (its CHANGELOG lists them).
- `SqlitePersistence.test(directory, options:)` carries the test hooks.
- Better `ArgumentError` messages for an empty directory and for a URL that is not a database URL.
- Docs: who owns the store and the order of close and clear.
- The example and the docs use `FirebaseDatabase.emulator` and `Query.startKeepingSynced` of `firebase_database_dart`,
  in place of the `emulatorHost:` parameter and `keepSynced(true)` that it removes.

## 0.1.1

- An example, `example/main.dart`. No code change.

## 0.1.0

- First version. The SQLite offline cache of `firebase_database_dart`, for the Dart VM and Flutter, on top of
  `package:sqlite3`. `sqlitePersistence(directory, {cacheSizeBytes, cacheServerData})` returns the client's
  `DatabasePersistence`. Pending writes survive a restart and are sent again; cached server data answers listeners
  and `get()` while the app is offline. `clearSqlitePersistence` deletes a cache that no instance holds.
- Where it ran. Dart VM: 287 tests of the package on Dart 3.12.2 (247 on Dart 3.11.5 and on Dart 3.8.0 at an earlier
  commit), including Android's own persistence suites run on the SQLite engine. Windows 11 x64: the disk cache test
  of the Windows example app, with an earlier version of the app. Not run: Android, iOS, a release build of a desktop
  app. No run of this package is recorded on Linux x64 (the client's own suites ran there).
- Verified against production. One check (38) of the client's verification kit used this cache: it closed and
  reopened a cache file and listened again. It ran in the 39-check run of 2026-11-25 and 26 and again in the run of all
  41 checks on 2026-11-27, both against a dedicated database instance of one Firebase project, and passed each time.
  Checks 40 and 41 of the kit do not use this package. Nothing else of this package ran against production.
- Known limits:
  - One owner per cache file, by a lease. A second process or isolate runs memory-only after about 7.5 s with one
    logged warning, and its writes are not durable.
  - After a storage error the instance is memory-only for the rest of the session. Nothing is deleted: the writes
    committed before the error stay in the file. Those the server acknowledged or refused before the instance closed
    are removed at close, when no other instance took the file over and no clear deleted it, and the file can still be
    written; otherwise they are sent again at the next start, and a `ServerValue.increment` among them applies twice.
    A write made after the error is not durable. (README, "Limits".)
  - A file that cannot be used (damaged, of another program, or of a newer major version) is renamed to
    `<file>.bad-<time>` with its pending writes and the cache starts empty; only the newest such copy is kept.
    (README, "Limits", "One moved-aside copy".)
  - The cache belongs to the app and the database URL, not to a user. Call `clearSqlitePersistence` at sign-out.
  - The cache file is clear text.
  - SQLite runs on the caller's isolate, which in Flutter is the UI isolate. A cold read of a large subtree can drop
    a frame.
  - Writes are delivered at least once; transactions and `onDisconnect` registrations are not stored.
  - No web persistence and no write-behind journal.
- Differences from the JS SDK, which has no disk cache here, are in section 25 of `docs/database_decisions.md`
  (row 18 for this package) and in the README of `firebase_database_dart`, "How it differs from the JS SDK".
- `sqlitePersistence(directory, {cacheSizeBytes, cacheServerData})` returns the client's `DatabasePersistence`.
  `cacheSizeBytes` is 1 MiB to 100 MiB, 10 MiB by default; `cacheServerData: false` stores the pending writes only.
- Pending writes survive a restart and are sent again; cached server data answers listeners and `get()` offline.
  Least recently used queries are pruned above the size limit; pending writes never are.
- One owner per cache file, by a lease; a second instance runs memory-only after about 7.5 s and logs a warning.
- A storage error makes the instance memory-only for the session and deletes nothing; a file that cannot be used is
  moved aside once and the cache starts empty.
- `clearSqlitePersistence(directory, appName:, databaseUrl:)` deletes a cache that no instance holds.
- The file is named by a hash of the app name and the normalised database URL (two `?ns=` values on one host are two
  caches); on POSIX the directory is 0700 and the file 0600.
- Only data under a listener or `keepSynced` is written to the cache, and an offline `get()` is answered from it only
  when it holds the complete value for the query.
