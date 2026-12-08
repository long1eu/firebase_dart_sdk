## Unreleased

- Schema 2: a file also holds the entities its results share (`entities` with the write id of each entity's last
  writer, and `result_entities`); an entity goes with the last result that refers to it, and the size bound counts
  each entity once. A file of schema 1, or of schema 2 whose tables or columns differ, is deleted and started empty;
  a locked file is refused and kept.
- Requires the next firebase_data_connect_dart release (the entity cache's store interface).

## 0.1.0

- First version: `sqliteCacheStore(directory)`, a store for `CacheSettings.store` of `firebase_data_connect_dart`
  that keeps query results in SQLite files, one per app, project, connector, server address and user; and
  `clearSqliteCache(directory)`.
- A file is named by SHA-256 digests and holds results in clear text. On macOS and Linux the directory is created
  with mode 0700 and a file with 0600; a directory that others can write to, a link, or a file whose mode cannot be
  set means no cache. A file that is not a cache of this version is deleted.
- Requires firebase_data_connect_dart ^0.2.0.
