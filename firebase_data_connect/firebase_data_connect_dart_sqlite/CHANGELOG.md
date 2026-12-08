## Unreleased

- First version: `sqliteCacheStore(directory)`, a store for `CacheSettings.store` of `firebase_data_connect_dart`
  that keeps query results in SQLite files, one per app, project, connector, server address and user; and
  `clearSqliteCache(directory)`.
- A file is named by SHA-256 digests and holds results in clear text. On macOS and Linux the directory is created
  with mode 0700 and a file with 0600; a directory that others can write to, a link, or a file whose mode cannot be
  set means no cache. A file that is not a cache of this version is deleted.
- Requires the `firebase_data_connect_dart` release that has `CacheStore`.
