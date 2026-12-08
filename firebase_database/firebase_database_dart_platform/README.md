# firebase_database_dart_platform

An unofficial implementation of the platform interface of the official
[`firebase_database`](https://pub.dev/packages/firebase_database) Flutter plugin (13.1.0,
`firebase_database_platform_interface` 0.4.3+10), on top of `firebase_database_dart`, a pure-Dart client of the
Firebase Realtime Database over its WebSocket protocol. An app keeps the official API
(`FirebaseDatabase.instance.ref('notes').onValue`, `set`, `runTransaction`, `onDisconnect()`, ...) and the Dart
client does the work underneath, without the native Firebase SDKs.

It is for a Flutter app on Linux desktop, where `firebase_database` and `firebase_core` have no implementation of
their own: FlutterFire has no Linux plugin for `firebase_database`, so this package is the only implementation there,
and adding the dependency registers it. On Windows and macOS FlutterFire has its own plugin (built on the Firebase C++
SDK on Windows); an app that lists this package as a direct dependency gets this package in its place. On Android,
iOS and the web it is an opt-in through `FirebaseDatabaseDart.use()`. It is not affiliated with or endorsed by Google or Firebase.

> **Status:** (the counts below are from the first-version runs) ([differences](#how-it-differs-from-the-official-plugin)). What ran and what did not:
>
> - The client underneath, `firebase_database_dart`, passes its own suites (2,645 tests on the Dart VM) and its tests
>   against the Database emulator.
> - This package has 328 tests, 5 of them skipped without the emulator (another session's run, 2026-11-27). The unit
>   tests run against the client's fake server (`package:firebase_database_dart/testing.dart`).
> - FlutterFire's own `firebase_database` integration suite (77 tests) is the acceptance gate
>   (`tool/test_flutterfire_database_gate.sh`, against the Database emulator): 76 pass and 1 skips itself, on
>   macOS with the host test runner. It has **not run** on Linux or Windows.
> - On Windows 11 x64 (Flutter 3.47.8, debug) the Windows example app, written against `firebase_database` alone,
>   builds with this package (the generated plugin registrant calls `FirebaseDatabaseDart.registerWith()`) and passes
>   its 4 integration tests against the Database emulator.
> - On Linux x64 (a Debian 13 container) the Linux example app builds and passes its 4 integration tests under a
>   virtual display.
> - An independent review of the adapter found 2 high, 4 medium and 6 low findings; all were fixed with a test each.
> - Not run: a release build of a desktop app, a real display, a production project through this adapter (the client
>   underneath ran its verification kit against production once; see its README).

## How to enable it

```yaml
dependencies:
  firebase_core: ^5.1.0
  firebase_database: ^13.1.0
  firebase_database_dart_platform: ^0.2.0
```

**On Linux** nothing else is needed for the emulator or open rules: Flutter calls `FirebaseDatabaseDart.registerWith()`
before `main()`. Pass the options to `Firebase.initializeApp` (there is no native configuration file to read them
from), with a `databaseURL`, or at least a `projectId`, from which the client derives
`https://<projectId>-default-rtdb.firebaseio.com` as the native SDKs do:

```dart
await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
await FirebaseDatabase.instance.ref('notes/today').set('Hello');
```

**On Windows and macOS**, list the package as a direct dependency (as above): it then replaces FlutterFire's native
`firebase_database` plugin (the C++ SDK on Windows), which leaves the build, and registers before `main()` as on
Linux: the generated plugin registrant calls `FirebaseDatabaseDart.registerWith()`. `firebase_core` stays native.
Run on Windows 11; macOS declares it the same way and has not run yet.

**On Android, iOS and the web**, call `FirebaseDatabaseDart.use()` at the start of `main()`, before the first use of
`Firebase` or `FirebaseDatabase`. There `firebase_core` keeps its native implementation, and the native Realtime
Database SDK is still built into the app, unused.

### The signed-in user

The connection authenticates as the signed-in user of the app, with nothing to pass: the auth implementation is
registered once as the source of the user, and the Firestore, Storage and Realtime Database platform packages of this
repository ask it when they first work for an app.

- With `firebase_auth_dart_platform`, `FirebaseAuthDart.use()` registers it, and so does its registration before
  `main()` on Linux, Windows and macOS.
- With the official `firebase_auth` (its native implementation), call `FlutterFireBridge.useAuthForAdapters()` of
  `cloud_firestore_dart_flutterfire`:

```dart
// At the start of main(), before the first use of Firebase.
FlutterFireBridge.useAuthForAdapters();
FirebaseDatabaseDart.use();
```

Register before the first use of a product: the last registration before it is the one asked, and a registration
after it throws a `StateError`. With nothing registered the connection carries no user (one log line says so), which
is enough for the emulator and for open rules. A connection opened at the start of the app waits until the stored
session is read.

To keep the user of an app away from these packages, pass `shareUserWithAdapters` to the registration. The unit is
the app, not the product:

```dart
FirebaseAuthDart.use(
  shareUserWithAdapters: (FirebaseApp app) => app.name != 'public',
);
```

A sign-in, a switch of users and a token refresh re-authenticate the open connection without dropping it. A change
event of the provider is a signal: the client fetches the token from the provider, and an empty token means signed out.
On an event for another user the client first drops the earlier user's credential, so until the new token arrives a
write is refused with `permission_denied`. The provider is installed behind a wrapper that passes its events on as
they are; the marker in the events of `FlutterFireAuthTokenProvider` is never sent as a token.

`tokenProviderFor` replaces the default for this package: the provider it returns is used, and it must return one
(null throws a `StateError`). The platform packages of one app share a `firebase_app_dart` app and its token provider,
so pass the same `tokenProviderFor` to each of them, or to none: a package that was given one throws a `StateError`
when another package already runs the app as the default user. A `firebase_app_dart` app that the application set up
itself with its own token provider keeps it. The wrapper is installed only on a provider this package installed; a
provider that another package installed on the shared app is used as it is, and its change events are read the same way.

### App Check

Pass `appCheckProviderFor` with the `FlutterFireAppCheckProvider` of
[`cloud_firestore_dart_flutterfire`](https://pub.dev/packages/cloud_firestore_dart_flutterfire), built on the official
`firebase_app_check`, as for the Storage platform package:

```dart
FirebaseDatabaseDart.use(
  appCheckProviderFor: (FirebaseApp app) {
    final FirebaseAppCheck appCheck = FirebaseAppCheck.instanceFor(app: app);
    return FlutterFireAppCheckProvider(
      getToken: appCheck.getToken,
      onTokenChange: appCheck.onTokenChange,
    );
  },
);
```

Without it, or when it returns null, the connection sends no App Check token.

### Options of `use`

| Argument | Default | What it does |
| --- | --- | --- |
| `tokenProviderFor` | the signed-in user of the registered auth implementation; no user when none is registered | Returns the token provider of a FlutterFire app in its place; called when a client is created and the app has no token provider yet (above), and must not return null. |
| `appCheckProviderFor` | none: no App Check token | Returns the App Check token provider of a FlutterFire app; called as `tokenProviderFor` is. |
| `persistenceFor` | SQLite in the application support directory; memory on the web | A `DatabasePersistenceFactory`: returns the client's `DatabasePersistence` for the cache size the app set (below). |
| `useDartCore` | Linux only | Installs a small pure-Dart `firebase_core` in place of its method-channel implementation; a core another package installed is kept, also with `true`. Pass `true` for any platform (tests), `false` to never do it. |

`use()` throws a `StateError` once an instance has created its client, because the configuration is read then.
Called again before that, it replaces the whole configuration: `tokenProviderFor`, `appCheckProviderFor` and
`persistenceFor` left out of the later call are unset, not kept from the earlier one (a Dart core already installed
stays). The provider factories are called when a client is created and the `firebase_app_dart` app of the FlutterFire
app has no provider of that kind yet: while a factory returns null, for every client created (each database, each new
client after a delete); once it returned a provider, not again for that app. A `firebase_app_dart` app, its providers
and the clients on it serve only the FlutterFire app they were made for: one that this package created is deleted with
the FlutterFire app on every core, so a delete and create calls the factories again; one that somebody else set up is
kept with its providers, and a provider this package installed on it is taken back with the FlutterFire app; that of
the default app outside the web is kept with its providers. The factories must return a live provider made for the app
they are given, not one kept from an earlier app of the name.
`FirebaseDatabaseDart.clientFor(app)` returns the client behind an instance, for what the official API does not
have: `onConnected`, `isConnected`, `serverTimeOffset`, `onChildEvents`, `close`.

### Persistence

Persistence is **on by default** (the native SDKs start with it off): each client keeps its cache and pending writes
in SQLite files of [`firebase_database_dart_sqlite`](https://pub.dev/packages/firebase_database_dart_sqlite) in
`firebase_database` under the application support directory (`getApplicationSupportDirectory()` of `path_provider`),
found when the client opens its store. The app writes no path code. On the web there is no default (that package does
not run there) and the clients keep their data in memory; so do they under `flutter test`.

Pass `persistenceFor`, a function from the cache size to a `DatabasePersistence`, for another directory or store, for
example `(int size) => sqlitePersistence(directory, cacheSizeBytes: size)`. The function is called each time an
instance (app and database URL) creates a client, at the first use and again after the app was deleted, with the size
of `FirebaseDatabase.setPersistenceCacheSizeBytes`, 10 MiB when the app set none. The client keys the cache by app name
and database URL, so one directory serves every app.

- `setPersistenceEnabled(false)` keeps an instance in memory; call it before the first use of that instance.
  `setPersistenceEnabled(true)` without a factory (on the web without `persistenceFor`) prints a warning and stays in
  memory.
- With persistence, pending writes survive a restart and are sent again (at least once). Transactions and
  `onDisconnect` registrations do not: they are memory only. Register `onDisconnect` writes again when the client
  reconnects (`clientFor(app).onConnected`).

### Emulator, logging, deleting an app

- The emulator is used only when the app calls `useDatabaseEmulator`. The `FIREBASE_DATABASE_EMULATOR_HOST`
  environment variable is not read, as with the Firestore and Storage platform packages and FlutterFire's own
  plugins.
- The client's warnings and errors (for example that persistence could not be opened and the client runs in memory)
  are printed with `debugPrint` always; its debug and info lines only after `setLoggingEnabled(true)`.
- `FirebaseApp.delete()` closes the clients of that app on every platform (through `firebase_core`'s
  `registerService`).
- Created again under the same name with the same options, the app's `FirebaseDatabase` objects keep working: the next
  call creates a new client with the settings the object had, also after a second delete and create.
  `useDatabaseEmulator` called after the delete and before that call takes effect. `instanceFor(app: newApp)` returns
  the same object, and `clientFor` with the new or the old app object returns the client that object uses.
- A use while `FirebaseApp.delete()` runs (after `firebase_core` disposed the services, before the core removed the app)
  throws `firebase_core`'s `no-app` exception and creates no client, on every core; the object works again once the app
  is created again. After a delete of a named app that failed, its uses throw `no-app` until a delete succeeds. When this
  package's first use of the app comes while the delete runs, it cannot tell, and makes clients (one per database used
  then) that this delete does not close: until then they keep their connection and the token of the deleted app. The
  first use of any of the app's objects after the delete, or an `instanceFor` that throws the `StateError` below,
  closes all of them and deletes their `firebase_app_dart` app when it was made for the deleted app (by this package
  or another one), then goes on as after any delete: a new client, on a new `firebase_app_dart` app with providers the
  factories return for the app created again (same options), in whichever order the databases are used; `no-app`
  without an app of the name; the `StateError` below with other options. Deleting that `firebase_app_dart` app also
  closes, once, the clients another package made on it after finding it. An app set up from outside is kept: the
  providers installed on it while the delete ran are replaced by ones made for the app created again. With persistence on, the new client opens
  its cache file only after the closed client released it (`DatabasePersistence.openedAfter`, at most 5 s later), so it
  is durable as soon as the old client's `close()` finishes, which is normally at once; when that close hangs, the
  worst case is that 5 s wait plus the 7.5 s the store itself waits for a held file. Without that wait the file was still held: with a new `sqlitePersistence` per call the first
  calls waited about 7.5 s, or the client kept its data in memory for the session when the file stayed held longer;
  with one persistence object for every call it always kept its data in memory. A close that takes longer than 5 s
  leaves those outcomes to the store again.
- The cache keeps pending writes across a delete and create again, as across a restart: once a new client of the same
  app name and database owns the cache file, it sends again the writes the closed client had not had acknowledged,
  with the token of the app created again, although their callers got `database-closed`. `openedAfter` changes only
  when that happens (at the new client's open, instead of after the 7.5 s wait or, with memory only, at a later
  start), not which writes are sent.
- The cache is not scoped to a user. If user A writes offline, the app signs A out (or deletes the app) and user B
  signs in, B's client sends A's pending writes with B's token, and the security rules judge them as B. The same
  happens after a restart and when the adapter discards a client. The official Android SDK (cache named by database
  and app name), the iOS SDK (cache directory named by host and namespace) and the JS SDK (no disk cache; its queued
  writes live in the connection) do not scope the cache per user either; the Android and iOS SDKs also restore and
  resend persisted writes on startup, with whatever token the new session has (sources in the
  `firebase_database_dart` changelog entry). Two ways out: (1) have `persistenceFor` return a persistence for a
  directory chosen per uid (it is called at every client creation but only receives the cache size, so read the
  current uid from your own state, e.g. a variable your sign-in code sets before it creates the app again), so
  that each user's writes stay in that user's file; (2) call `clearSqlitePersistence` (from
  `firebase_database_dart_sqlite`) for the old user's directory, app name and database URL after the old client's
  `close()` finished and before the next client is created, which drops that user's unsent offline writes.
- When the persistence or client factory throws, the `firebase_app_dart` app that this package created for that use
  is deleted, so an app created while the delete ran is not left for the app created again.
- A `DatabaseReference` or `Query` made before a delete reaches the client through its `FirebaseDatabase` object at
  each call: after the delete its `get`, `set`, `onValue` and transactions throw `no-app` (a listen started then gets
  it as an error event; one started before the delete ends, without an error, when the delete closes its client), and
  after the app is created again they use the new client.
- When the `firebase_app_dart` app of the name is deleted directly and the FlutterFire app is kept, the next call
  creates a new client with the object's settings.
- Created again under the same name with other options (any field that `FirebaseOptions ==` compares; `recaptchaSiteKey`
  is not one) while an instance of the earlier app is kept, a call that needs a new client throws a `StateError` ("The
  Firebase app ... was deleted and created again with other options"), for the database the earlier app used and for any
  other: `instanceFor(app: newApp, databaseURL: anyUrl)`, `clientFor` with the new or the old app object, with or
  without a URL, and the old object's `get`, `set`, `goOnline`, `goOffline` and `purgeOutstandingWrites` (a listen of
  `onValue` gets it as an error event). No client without the settings made before the delete is created. `ref`,
  `useDatabaseEmulator` and `setPersistenceEnabled` need no client and do not throw. The tests show this on the Dart
  core and on test cores that behave like the native ones and like the web one.
- Instances are never released, so after such a recreate the name throws for the rest of the process; creating the app
  again with the earlier options makes it work again. To use other options, give the app another name, or restart the
  app. A test suite that, in one process, uses a database of an app name and later creates that name again with other
  options meets this throw; give each test its own app name.
- An app that never had a `FirebaseDatabase` instance before its delete has nothing kept: created again with other
  options, it works as a new app. With the same options, a database the earlier app did not use gets a new client of its
  own, without the settings of the first database.

## What is implemented

| Official API | Underneath | Notes |
| --- | --- | --- |
| `FirebaseDatabase.instanceFor(app:, databaseURL:)` | one `firebase_database_dart` client per app and database, created at the first I/O | `instance` and `instanceFor` with the same database (the app's URL, a trailing slash, another case of the host) share it, as on Android |
| `useDatabaseEmulator`, `setPersistenceEnabled`, `setPersistenceCacheSizeBytes`, `setLoggingEnabled` | the client's constructor arguments | captured before the client exists; see "How it differs" |
| `goOnline`, `goOffline`, `purgeOutstandingWrites` | the same client calls | pending writes fail with `write-cancelled` |
| `ref`, `refFromURL`, `child`, `parent`, `root`, `key`, `path` | the location's keys | no client, no I/O |
| `set`, `setWithPriority`, `update`, `setPriority`, `remove`, `push` | `set`, `update`, `setPriority`, `push` | map keys are stringified (as FlutterFire does) |
| `onValue`, `onChildAdded`, `onChildChanged`, `onChildRemoved`, `onChildMoved`, `once`, `get` | the client's streams and `get` | a `once()` pending at close or app deletion fails with `StateError` "No element"; `get()` fails with `database-closed` |
| `orderBy*`, `startAt`, `startAfter`, `endAt`, `endBefore`, `equalTo`, `limitToFirst`, `limitToLast`, `keepSynced` | the client's `Query` | |
| `runTransaction(handler, applyLocally:)` | `runTransaction` | the handler gets a fresh mutable copy on each run; it may run several times |
| `onDisconnect()`: `set`, `setWithPriority`, `update`, `remove`, `cancel` | `onDisconnect` | |
| `ServerValue.timestamp`, `ServerValue.increment` | resolved by the server, and by the client for local events | |
| `DataSnapshot`: `key`, `value`, `priority`, `exists`, `child`, `hasChild`, `children`, `ref` | the client's `DataSnapshot` | `value` is a mutable copy |

Errors are `FirebaseException`s of `firebase_core` with the plugin `firebase_database` and FlutterFire's codes:
`permission-denied`, `disconnected`, `max-retries`, `overridden-by-set`, `unavailable`, `network-error`,
`index-not-defined`, `write-cancelled`, `failure`, `data-stale`, `unknown`, plus the client's `database-closed` and `too-big`,
which FlutterFire does not have.

### Transactions

The handler is synchronous and may run several times: first on the value the client holds (null when it holds
none), then again on the server's value each time the server says the local one was stale. Each run gets its own
mutable copy (`Map<Object?, Object?>`, `List<Object?>`), so changing it and returning it is safe. Return
`Transaction.success(value)` to write or `Transaction.abort()` to stop: an abort completes with `committed: false`
and the snapshot the handler saw, and writes nothing. An exception the handler throws fails `runTransaction` with
that same object. With `applyLocally: false`, listeners see no local event before the server's answer.

### Not supported

- **Web**: use the official plugin.
- **Long polling**: the client speaks only the WebSocket protocol.
- **`DatabasePlatform.getChannelArguments`** is not overridden and throws `UnimplementedError`, as in FlutterFire's
  web implementation: only the method-channel implementation builds channel arguments, and the official
  `firebase_database` never calls it.

## How it differs from the official plugin

- **Streams are not broadcast streams.** Each listen of `onValue` (or another event stream) is its own registration
  with its own initial event, and cancelling it removes only that registration, as the client's streams do.
- **Settings are captured when the client is created**, at the first I/O of an instance (a read, a write, the first
  listen of an event stream, `push`, `goOnline`...). `push()` makes no request, but it needs the client for the
  server time offset of the key, so call `useDatabaseEmulator` before it. After the client is created,
  `useDatabaseEmulator` with the same host does nothing and with another one throws a `StateError` (ignoring it would
  send the traffic to production); `setPersistenceEnabled` that does not match the client (on disk only with
  `persistenceFor`) and `setPersistenceCacheSizeBytes` with another size than the stored one are ignored with a debug
  message, as on Android; `setLoggingEnabled` takes effect at once.
- **An app deleted and created again under the same name with other options gets no client** while an instance of
  the earlier app is kept: each call that needs one throws a `StateError` (see "Emulator, logging, deleting an app").
  The instances and their settings stay with the earlier app, are not replaced and are never released, so the name
  throws for the rest of the process unless it is created again with the earlier options; use another app name or
  restart.
- **Persistence is on by default** (SQLite in the application support directory, memory on the web), where the
  native SDKs start with it off; `persistenceFor` replaces the store with a factory from the cache size.
- **References are made without the client**: `ref`, `child`, `parent`, `root`, `key`, `path` and `onDisconnect()`
  only build a location. So an invalid key, `ref('a.b')`, is reported at the first read or write of it (an
  `ArgumentError`), not when the reference is made.
- **Values are mutable copies**, typed `Map<Object?, Object?>` and `List<Object?>` as the native plugins type them,
  made once per snapshot; two listeners never share one. `snapshot.child(...)` and `snapshot.children` make their own
  copies from the client's data, and `children` makes new ones on each iteration: a change to the parent's `value`
  map, or to the value of a child taken from an earlier iteration, is not seen through them. The native plugins derive
  children from the parent's `value` map, so there they see it.
- **A stream ends after the server cancels its listen** (`permission-denied`, then done), as the client's streams do;
  on Android the stream reports the error and stays open, so an `await for` loop ends here and waits there.
- **Closing the client or deleting the app is not an error**: every stream ends with done and no error event, as the
  client's streams do. FlutterFire's `once(eventType)` is the `first` of the stream of that event type (`onValue` by
  default), so a `once()` pending then fails with `StateError` "No element" instead of `database-closed`; `get()` and
  the other Futures fail with `database-closed`.
- **A child snapshot keeps its priority** (`snapshot.child('a').priority`, `children`); the native plugins give null.
- **A whole-number priority is an `int`** (`1`, not `1.0`), as values are; on Android FlutterFire returns every
  numeric priority as a `double`, so `priority as double` must become `(priority as num).toDouble()`.
- **The snapshot of a child event has the child's reference** (`event.snapshot.ref` of `onChildAdded` is the child,
  as in the JS and native SDKs); FlutterFire gives the query's reference. Code that used `event.snapshot.ref` as the
  list's reference must use the query's reference instead.
- **A null cursor stays null**: `startAt(null)` is a bound at null (which sorts first), as in JS; on Android
  FlutterFire sends the string `"null"`.
- **`path` has a leading slash** (`'/notes/a'`, `'/'` at the root), as on the web; native has none.
- **Modifiers are applied in one order** (orderBy, start, end, limit) whatever the call order, so
  `startAt(1).orderByChild('x')` works; an invalid combination is an error of the stream or of `get`, not of the call.
- **Error codes**: the client's `write-canceled` is reported as `write-cancelled` and `operation-failed` as `failure`,
  FlutterFire's spellings; `database-closed` (a Future of a closed client or deleted app) is not in FlutterFire.
- **Programmer errors stay Dart errors**: a bad path, key, value or query is an `ArgumentError` or a `StateError`,
  and a transaction handler's exception is rethrown as itself, where the native plugins report
  `FirebaseException('unknown')`.
- **`keepSynced`** is a flag per query, not a counter.
- **On Windows**, `ServerValue.increment`, `startAfter` and `endBefore` work, and a rejected transaction is
  `permission-denied`; the native C++ plugin gets these wrong (FlutterFire's own tests skip them there).

## Platforms

| Platform | Selected by | Notes |
| --- | --- | --- |
| Linux | automatic (`dartPluginClass`) | `firebase_core` is installed too, unless another package did it first. FlutterFire has no Linux plugin for `firebase_database`. Run on Linux x64 (Debian 13 container): the example app builds and passes its 4 integration tests under a virtual display |
| Windows | automatic when a direct dependency (`dartPluginClass`) | replaces FlutterFire's native plugin (C++ SDK); `firebase_core` stays native. Run on Windows 11 x64, Flutter 3.47.8, debug: the example app passes its 4 integration tests against the emulator |
| macOS | automatic when a direct dependency (`dartPluginClass`) | replaces FlutterFire's native plugin, which stays in the build (proven on Windows only); `firebase_core` stays native; not run yet |
| Android, iOS | `FirebaseDatabaseDart.use()` | `firebase_core` and the native SDK stay in the build |
| Web | not supported | use the official plugin |

Under `flutter test`, the registration on Linux leaves `firebase_core` alone, so that `setupFirebaseCoreMocks` keeps
working; call `use()` to choose otherwise.

## Example

[`example/main.dart`](https://github.com/long1eu/firebase_dart_sdk/blob/main/firebase_database/firebase_database_dart_platform/example/main.dart) writes, listens, runs a transaction and registers an `onDisconnect` write
against the Database emulator.
