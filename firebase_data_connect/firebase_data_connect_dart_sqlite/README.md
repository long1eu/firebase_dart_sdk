# firebase_data_connect_dart_sqlite

The query cache of [`firebase_data_connect_dart`](https://pub.dev/packages/firebase_data_connect_dart), the unofficial
Dart client of Firebase Data Connect, in SQLite files. It is for the Dart VM and Flutter (Android, iOS, macOS,
Windows, Linux), on top of `package:sqlite3`. Without it the client keeps its cache in memory, and the cache is gone
when the program ends. It is not affiliated with or endorsed by Google or Firebase.

> **Status:** new, and not released yet. Each version's changes are in the [changelog](CHANGELOG.md); the known
> limits are under [Limits](#limits). What has run: the tests of this package on macOS (Dart 3.12), which include the
> client's own user-isolation tests on real SQLite files, two isolates and two processes on one file, and the file
> mode and link rules. Nothing has run on Windows, Android or iOS, and nothing against production. One person
> maintains it.

## Use it when

- A query result should be on screen at the next start of the app, before the network answers (or without it).

## Do not use it when

- You build for the web. The package does not support it; the client's memory cache works there.
- The cached data must be encrypted by the package. A file is clear text (see [What is in a file](#what-is-in-a-file)).
- Two users are signed in at the same time, in two instances of one app, with one cache directory. Each sign-in
  deletes the files of the other user.

## Install

```shell
dart pub add firebase_data_connect_dart firebase_data_connect_dart_sqlite
```

On Dart 3.10 or later `package:sqlite3` 3.x brings its own SQLite through a build hook. On older SDKs pub picks
`sqlite3` 2.x, which loads the SQLite of the system; a Flutter app then adds `sqlite3_flutter_libs`. The cache needs
SQLite 3.24.0 or later and runs without a cache on an older one.

## Use

Give the client a store in a directory that belongs to your app alone. In a Flutter app that is a directory under
`getApplicationCacheDirectory()` of `path_provider`.

```dart
import 'package:firebase_data_connect_dart_sqlite/firebase_data_connect_dart_sqlite.dart';

final DataConnect dataConnect = DataConnect(
  app,
  connector: const ConnectorConfig(
    location: 'us-central1',
    serviceId: 'my-service',
    connector: 'my-connector',
  ),
  cache: CacheSettings(
    maxAge: const Duration(minutes: 5),
    store: sqliteCacheStore('/path/of/my/app/cache/data_connect'),
  ),
);

// At the start of the app, without the network: what the last run fetched.
final QueryRef<Map<String, Object?>, void> movies = dataConnect
    .query<Map<String, Object?>, void>(
      'ListMovies',
      decode: (Map<String, Object?> data) => data,
    );
try {
  final QueryResult<Map<String, Object?>, void> cached = await movies.execute(
    fetchPolicy: FetchPolicy.cacheOnly,
  );
  print('${cached.data} from ${cached.fetchTime}');
} on DataConnectException catch (e) {
  if (e.errorCode != DataConnectExceptionCode.cacheMiss) {
    rethrow;
  }
}
```

What the fetch policies do, and when a result is fresh, is the client's part: see the
[Data Connect guide](https://github.com/long1eu/firebase_dart_sdk/blob/main/docs/guides/data_connect.md#the-cache).
Three points matter for a cache on disk:

- **A result of an earlier run is never fresh.** `FetchPolicy.preferCache` (the default) asks the server for it,
  whatever `maxAge` is. Read it with `FetchPolicy.cacheOnly`, or with `subscribe()`, whose first event is the cached
  result. The official Android and iOS SDKs count `maxAge` across restarts by the clock of the device; here that
  clock can end the freshness of a result and never give it.
- **A sign-out deletes the file of the user**, and so does the sign-in of another user. The results fetched with no
  user signed in have a file of their own, which stays.
- **An update of the app keeps the files.** The cache knows a value by its name in the response. Do not give an alias of
  a released query to another field: a result stored by the earlier version can then show the value of the other field,
  in `cacheOnly` and the first event of `subscribe()`. Use a new alias; or call `clearCache()` once at the first start
  of the updated app, before any query, or give it a new directory. (A connector deployed again while the app runs has
  the same effect, there also with `preferCache` until `maxAge` passes.)

To delete every cache file in a directory, with or without a running instance:

```dart
import 'package:firebase_data_connect_dart_sqlite/firebase_data_connect_dart_sqlite.dart';

await clearSqliteCache('/path/of/my/app/cache/data_connect');
```

`dataConnect.clearCache()` deletes the files of one instance's app, connector and server address.

## What is in a file

One file per app, project, connector, server address and user: `fdc-<32 hex>-<32 hex>.sqlite`, or `…-none.sqlite`
for the results fetched with nobody signed in. The names are SHA-256 digests, so no app name, project, connector or
user id is in a path. The digest of the user id has no salt: someone who can list the directory can confirm a user
id they already know.

A file holds the `data` of each query result as JSON **in clear text**, the time it arrived, and a digest of the
operation name and variables. It does not hold tokens, errors, results that came with GraphQL errors, or the results
of mutations. The variables of a query are not stored; what the server answered to them is.

**The package does not encrypt.** Anyone who can read the files of the app's user account can read the results.
Disk encryption is the operating system's job, and the app sandbox on Android and iOS is what keeps other apps out.
Deleting a file at sign-out removes it from the directory; it does not erase the blocks of a flash disk.

## The rules of a directory and a file

They are checked every time a file is opened. When one fails, the `DataConnect` instance logs one warning (a fixed
text, no path) and runs without a cache: queries go to the server as if no cache was set.

| Rule | macOS, Linux | Android, iOS | Windows |
|---|---|---|---|
| The directory is created when missing | mode 0700 | yes | yes |
| An existing directory that its group or others can write to is refused | yes | not checked | not checked |
| The directory or the file is a link: refused, never followed | yes | yes | yes |
| A new file is created with mode 0600 before SQLite opens it | yes | no mode is set | no mode is set |
| The mode of an existing file is set again; a failure (the file of another account) refuses it | yes | no | no |
| A file that is not a cache of this version, or is damaged, is deleted and started empty | yes | yes | yes |

On Windows the package sets no access list and checks none: the directory must be inside the user's profile
(`%LOCALAPPDATA%`). On Android and iOS the directory must be inside the app's own storage.

Deletion (sign-out, sign-in of another user, `clearCache()`, `clearSqliteCache`) removes only regular files whose
whole name is that of a cache file, and their `-wal`, `-shm` and `-journal` files. Other files, directories and
links in the directory are left alone.

## Limits

- **Size.** One user's file keeps at most 64 MiB of JSON text by default (`CacheSettings.maxSizeBytes`, 1 MiB to
  1 GiB), results and entities together; the results fetched longest ago are removed first, and a result larger than a quarter of the bound is not
  kept. The bound is per file: every app name, connector and emulator address has files of its own.
- **Results and entities.** A result is stored per query and variables. When the response names its entities (a
  connector with `clientCache`), the plain scalars of each are stored once per file and shared by the results that hold
  it; everything else, and any other result, is stored with the result. A mutation does not update a cached result, it only ends its freshness. A file of an
  earlier schema (before the entities) is deleted at open.
- **Writes block.** `package:sqlite3` is synchronous: a large result is written on the isolate that received it.
  While another process or isolate holds the lock of the file, a read or write waits up to 250 ms and an open up to
  2 seconds. After an open that failed, the `DataConnect` instance works without a cache.
- **Several instances or processes on one directory** work for one user: each statement is a transaction of
  SQLite, and a result another instance stored is readable and never fresh. There is no owner of a file. Two
  different users at once are not supported (see above); on macOS and Linux the instance whose file was deleted
  keeps working on the deleted file until it closes, and nothing of it remains afterwards.
- **A sign-out that nobody saw.** When the user signs out while no instance is running, the file stays until the
  next sign-in of any user on that app and connector, `clearCache()` or `clearSqliteCache`. No caller is served
  from it.
- **Not tested:** Windows (in particular a file that cannot be deleted because another handle has it open: its
  rows are deleted instead and the deletion is tried again at the next sign-in), Android, iOS, and a file system
  without shared memory (the cache then keeps a rollback journal instead of a write-ahead log).

## Documentation

- [Data Connect guide](https://github.com/long1eu/firebase_dart_sdk/blob/main/docs/guides/data_connect.md)
- [Parity with the official SDKs](https://github.com/long1eu/firebase_dart_sdk/blob/main/docs/data_connect_parity.md)

## License

Apache 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
