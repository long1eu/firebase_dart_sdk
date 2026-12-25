## Unreleased

- Schema 2: a file also holds the plain scalars of the entities its results share (`entities` with the write id of each entity's last
  writer, and `result_entities`); an entity goes with the last result that refers to it, and the size bound counts
  each entity once. A file of schema 1 (0.1.0), or of schema 2 whose tables, columns or `shape` differ, is deleted and started empty;
  a locked file is refused and kept.
- Documented: files survive an update of the app, so an alias that the update gives to another field can show the wrong
  value in a stored result; use a new alias or clear the cache once.
- Requires the next firebase_data_connect_dart release (the entity cache's store interface).
- Fixed: opening a file that another process or isolate kept locked for more than 250 ms (while it created the file
  on a slow disk, for example) failed, and the `DataConnect` instance then had no cache for as long as it lived. An
  open now waits up to 2 seconds, and blocks its isolate for that time. Reads and writes still wait 250 ms.

## 0.1.0

- First version: `sqliteCacheStore(directory)`, a store for `CacheSettings.store` of `firebase_data_connect_dart`
  that keeps query results in SQLite files, one per app, project, connector, server address and user; and
  `clearSqliteCache(directory)`.
- A file is named by SHA-256 digests and holds results in clear text. On macOS and Linux the directory is created
  with mode 0700 and a file with 0600; a directory that others can write to, a link, or a file whose mode cannot be
  set means no cache. A file that is not a cache of this version is deleted.
- Requires firebase_data_connect_dart ^0.2.0.
