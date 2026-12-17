## Unreleased

- Security: two FlutterFire apps whose names differ only in leading or trailing white space ("x" and " x") are
  refused with a `StateError` while both exist (#485). `firebase_app_dart` keeps a name without that white space, so
  the two shared one `firebase_app_dart` app, and the second to be used ran on the token providers of the first:
  its Database connection ran as the user of the first app.

## 0.2.4

- Requires firebase_database_dart ^0.3.1.
- Security: `TokenOnChangeProvider`, the wrapper this package installs around the app's token provider, passes the
  provider's change events on as they are, in the step in which the provider emits them. Before, it answered each
  non-empty event with a token it fetched itself, so the connection saw a switch of users only after that fetch, and
  never when the fetch failed: a write issued in between left under the earlier user's credential. With
  `firebase_database_dart` after 0.3.0 the connection sends `unauth` inside the event when the user differs, then
  fetches the token itself; until it arrives the connection runs as nobody (writes are refused with
  `permission_denied`, new listens on protected paths are cancelled). The marker in the events of
  `FlutterFireAuthTokenProvider` is still never sent as a token: the connection reads a non-empty event as a signal.
- For the release: this entry holds only with the `firebase_database_dart` that drops the credential at the event
  (the release after 0.3.0). The constraint in `pubspec.yaml` is still `^0.3.0`; raise its lower bound to that
  release in the release commit, and remove this note.

## 0.2.3

- No change in the API: `onDisconnect()` and `keepSynced` call the new methods of `firebase_database_dart` 0.3.0
  (`onDisconnect()`, `keepSynced(bool)`).
- Requires firebase_app_dart ^0.3.0 and firebase_database_dart ^0.3.0.

## 0.2.2

- The rule for `useDartCore` is unchanged here (only the method-channel `firebase_core` is replaced, also with
  `true`); every other FlutterFire adapter of this repository now follows it, so with Database and another adapter
  in one app the first to install a core keeps it, whichever was called with `useDartCore: true`.
- Security, with `firebase_database_dart` after 0.2.2: the host of `useDatabaseEmulator` is read by the one emulator
  host rule of these packages, so a production host of Google or Firebase (`x.firebaseio.com`, `googleapis.com`,
  ...) is refused when the client is created, with an `ArgumentError`.
- The `ArgumentError` for an emulator host that is not `host:port` no longer contains the value (its `invalidValue`
  is null): the value may hold a secret.

## 0.2.1

- README: the status line no longer names a version; the CHANGELOG lists what each version changed.

## 0.2.0

- **Breaking: the signed-in user by default.** Without `tokenProviderFor` the connection authenticates as the signed-in user of
  the auth implementation registered at the start of `main` (`HostAuth` of `firebase_app_dart`):
  `firebase_auth_dart_platform` registers itself in `FirebaseAuthDart.use()`, and for the official `firebase_auth`
  the app calls `FlutterFireBridge.useAuthForAdapters()` of `cloud_firestore_dart_flutterfire`. Before, such an
  app sent no user. With no auth implementation registered, or for an app opted out there
  (`shareUserWithAdapters`), there is still no user, and one line says so.
- **Breaking:** a `tokenProviderFor` that returns null throws a `StateError` (it meant "no user"): leave it out.
  A `tokenProviderFor` also throws a `StateError` when the app already runs as the default user because another
  platform package of this repository was used first without one: before, the provider was dropped without a
  word. Pass the same `tokenProviderFor` to every package of an app, or to none.
- **Breaking:** registers itself on macOS too (a `dartPluginClass`), as on Windows: listed as a direct dependency,
  it replaces FlutterFire's native `firebase_database` plugin, which leaves the build on Windows; on macOS it should too, not yet run.
- **Breaking:** persistence is on by default (the native SDKs start with it off): without `persistenceFor`, each
  client keeps its cache and pending writes in SQLite files of `firebase_database_dart_sqlite` (now a dependency,
  with `path_provider`) in `firebase_database` under the application support directory, found when the client opens
  its store. `setPersistenceEnabled(false)` keeps an instance in memory, and a `persistenceFor` passed to `use()`
  still wins. On the web, and under `flutter test`, the clients stay in memory.

## 0.1.3

- **Security: a FlutterFire app created again under a name no longer inherits the token provider of the app deleted
  before it.** A `firebase_app_dart` app, its token and App Check providers and the Realtime Database clients on it now
  serve only the FlutterFire app they were made for, as in the Firestore, Storage and Analytics platform packages
  (`dartAppFor` is now the same block in the four). Before, a first use of the Realtime Database while
  `FirebaseApp.delete()` of its app ran (or a use by another platform package of this repository in that time) could
  leave a `firebase_app_dart` app, or a provider on an app set up from outside, that the connection of the next app of
  the name authenticated with: it could run with the rights of the earlier app's user. Now the app this package creates
  carries the FlutterFire app as its `host`, and so does a provider it installs on an app it finds (`firebase_app_dart`
  0.2.4). The first call for an app created again deletes an app that outlived its host, which closes the clients on
  it, and creates a new one; it removes a provider that outlived its host; and it asks `tokenProviderFor` and
  `appCheckProviderFor` for the new app. When a factory throws, the app created for that call is deleted and the next
  call asks the factories again. This closes what 0.1.2 left open until this fix.
- The token provider of `tokenProviderFor` is still installed as a `TokenOnChangeProvider` around it, and a provider
  that another package installed stays as it is. The provider taken back when the FlutterFire app is deleted is that
  `TokenOnChangeProvider`.
- A `FirebaseDatabase` object uses its client only for the FlutterFire app it was made for. When that app was deleted,
  also when the object was first used while the delete ran, the next use of any object of the name closes every client
  made for the earlier app, which ends its connection, before it creates a new one for the app that holds the name now,
  or throws `no-app` or the other-options `StateError`. A client reads the providers of its `firebase_app_dart` app
  when it is made, so a connection of an earlier app never authenticates with the providers installed for the app
  created again, and never goes on with the earlier app's token for it. Deleting the FlutterFire app closes every
  client this package made for it, also one on a `firebase_app_dart` app set up from outside, which is kept (on a core that deletes every
  `firebase_app_dart` app of the name, such as this package's Dart core, it goes too), and takes
  back the providers this package installed on such an app. The `firebase_app_dart` app of a client closed this way is
  deleted when it was made for a FlutterFire app that is gone (by this package or by another one), and kept otherwise.
- The default FlutterFire app outside the web, whose `delete()` always fails, keeps its `firebase_app_dart` app, which
  has no host, and the providers on it. Its Realtime Database clients are still closed when that delete starts, as in
  0.1.2 (a connection keeps the rights of the token it sent until it reconnects), and the next use makes a new client
  on the same app; a provider that the delete disposed (that of `firebase_auth`) gives no token from then on, so that
  connection goes without a user instead of as another one.
- Limits of the above. A client made while the delete of its app ran stays open, with the connection and the token of
  that app, until the first use of any `FirebaseDatabase` object of the name after the delete: nothing runs at the end
  of a delete for a service that `firebase_core` has forgotten. Code that reads the `firebase_app_dart` app directly
  (not through a platform package of this repository) in that time still gets the earlier app, or the provider
  installed while the delete ran. A `firebase_app_dart` app set up from outside (without a host) is not deleted: the
  first call for the app created again removes the provider installed while the delete ran and installs one made for
  the new app. `FirebaseApp.delete()` awaits the closing of the clients made for the app, so a close that hangs delays
  it. `tokenProviderFor` and `appCheckProviderFor` must return a live provider made for the app they are given, not one
  kept from an earlier app of the name. On a core that removes the app before its delete finishes (the web): when this
  package was not used for the deleted app, an app of the name created and used before that delete finished keeps
  its client after its own delete, with its connection and token, until the next use of any object of the name. With
  persistence on, writes of the earlier app that were not acknowledged are sent again by the client of the app
  created again, with its token (see the README).
- Unchanged from 0.1.2: with persistence on, a client that replaces one closed without awaiting the close opens its
  cache file after that close (`DatabasePersistence.openedAfter`); a `DatabaseReference` or `Query` reaches the client
  through its `FirebaseDatabase` object at each call; when the persistence or client factory throws, the
  `firebase_app_dart` app created for that use is deleted.
- The constraint on `firebase_app_dart` is `^0.2.4` instead of `^0.2.3`, the version this package is developed and
  tested with.

## 0.1.2

- Raised the dependency on `firebase_database_dart` from `^0.1.2` to `^0.2.0`, which removes the members it
  deprecated (its CHANGELOG lists them; this package used none of them), and the dev dependency on
  `firebase_database_dart_sqlite` from `^0.1.0` to `^0.2.0`. The public API of this package is unchanged.
- Docs: README names the different-user case for pending writes in the persistence cache (official SDKs behave the same) and the ways out; "durable at once" holds when the old close finishes within 5 s (worst case 5 s + 7.5 s). Corrected a stale comment on `forApp` (`_instanceKey` does not throw).
- Raised the floor of `firebase_app_dart` from `^0.2.0` to `^0.2.3` (the package it wraps, `firebase_database_dart`, requires it).

- As in 0.1.1, deleting a FlutterFire app deletes the `firebase_app_dart` app that this package created for it, on
  every platform; it now does so as the Firestore, Storage, Remote Config and Analytics platform packages do. An app created again under the same name, also with the same options, gets a new `firebase_app_dart` app,
  and `tokenProviderFor` and `appCheckProviderFor` are asked again. An app that another package set up is not deleted,
  and neither is that of the default app outside the web. A token provider that another package installed on the shared app is
  kept as it is, not wrapped in a `TokenOnChangeProvider`: the connection fetches the token after each change event.
- While `FirebaseApp.delete()` runs, `dartAppFor` and every use of the app's `FirebaseDatabase` objects throw
  `firebase_core`'s `no-app` exception and create nothing, as in the Firestore, Storage, Remote Config and Analytics
  platform packages. Before, such a use made a client that the delete did not close; on the native and web cores the
  object kept using it after the app was created again. After a delete of a named app that failed, the uses throw
  `no-app` until a delete succeeds. A limit: a package's first call of `dartAppFor` for the app that comes while the
  delete runs still creates one when there is none of the name, which the FlutterFire app created again takes over:
  that package's next call for the name uses it and deletes it with that app, and it keeps its first providers.
- A `FirebaseDatabase` object whose first use comes while its app's delete runs makes a client then, which
  `firebase_core` forgets to close. The first use of any of the app's objects after the delete, or an `instanceFor`
  that throws the other-options `StateError`, closes every client made then and deletes the `firebase_app_dart` app
  this package created for them, then goes on as after any delete: a new client on a new `firebase_app_dart` app, with
  providers the factories return for the app created again (same options), whichever database is used first; `no-app`
  with no app of the name; the other-options `StateError`. When the persistence or client factory throws, the
  `firebase_app_dart` app created for that use is deleted. Deleting the app this package created also closes, once,
  clients another package made on it. Before, the object kept the client and its providers, a second database used
  first after the create again took that `firebase_app_dart` app over with the providers minted during the delete,
  and the delete of the app created again closed neither. Left open until the shared `dartAppFor` fix of
  `firebase_app_dart` 0.2.4: a `firebase_app_dart` app of the name that this package did not create, found while the
  delete runs, gets the providers minted then when it has none and is not deleted; the new client uses it with them.
- With persistence on, a client that replaces one this package closed without awaiting the close (made while the
  app's delete ran, or on a `firebase_app_dart` app deleted directly) opens its cache file only after that close, at
  most 5 s later (`DatabasePersistence.openedAfter` of `firebase_database_dart`). Before, with a `sqlitePersistence`
  per call its first calls waited about 7.5 s for the file, or it kept its data in memory for the session when the
  file stayed held longer; with one persistence object for every call it always kept its data in memory. The writes
  the closed client had not had acknowledged are still sent again by the new client, under the token of the app
  created again, although their callers got `database-closed`, as across any delete and create again; now at its
  open.
- `instanceFor` with other options discards the clients of an earlier incarnation before it reads the database URL,
  so a URL it cannot read (an `?ns=` that is not UTF-8) no longer skips that. The other-options `StateError` also
  names the case of an app object of an earlier app of the name.
- A `DatabaseReference` or `Query` made before a delete no longer keeps the client it first used: each call goes
  through its `FirebaseDatabase` object, so after the delete `get`, `set`, `onValue` and transactions throw `no-app`,
  and after the app is created again they use the new client.
- `dartAppFor` finds the `firebase_app_dart` app of a FlutterFire app whose name has leading or trailing white space,
  which `firebase_app_dart` keeps without it; before, the second call for that app threw a `DuplicateAppException`.
- The adapter creates its client with `FirebaseDatabase.emulator` after `useDatabaseEmulator`, and maps `keepSynced`
  to `Query.startKeepingSynced` and `stopKeepingSynced`, in place of the members `firebase_database_dart` removes.
- Emulator errors when the client is created: an emulator host that is not `host:port` (`localhost`, `localhost:abc`)
  throws `ArgumentError.value` named `emulatorHost` with `Must be host:port.`; a port out of range throws an
  `ArgumentError` named `port`. Before, the first threw a `RangeError` or `FormatException`.
- The port of an emulator host must be 1 to 5 ASCII digits: a sign, whitespace or a hex prefix (`localhost:+9000`,
  `localhost: 9000`, `localhost:0x10`) throws the `emulatorHost` error. Before, they were accepted.

## 0.1.1

- **Upgrade `firebase_storage_dart_platform` to 0.2.2 as well if you use it: each package fixes only its own part.**
- **Security: after a FlutterFire app was deleted and created again under the same name, its Realtime Database
  connections could be authenticated as the user of the deleted app.** In 0.1.0, on every `firebase_core` except the
  Dart core of Linux (shown on a test core that behaves as the native ones), the `firebase_app_dart` app that this
  package created, or gave a token or App Check provider to, kept that provider after `FirebaseApp.delete()`, and the
  app created again sent its tokens. Reads and writes then ran with the rights of the earlier user. Apps that never
  delete a FlutterFire app are not affected, and neither is the default app outside the web, which cannot be deleted
  there. Now `FirebaseApp.delete()` deletes the `firebase_app_dart` app that this package created, and takes the
  providers it installed on one that it found out again, unless another provider was set since; `tokenProviderFor` and
  `appCheckProviderFor` are asked again. An app that another package or your code created is not deleted by this, and a
  provider they set is not touched. Another package or code that shares the `firebase_app_dart` app that this package
  created finds it deleted with its FlutterFire app.
- Not fixed by this release. The user of the deleted app can still be sent:
  - when this package is used while `FirebaseApp.delete()` runs, also by a stream listener that listens again when its
    stream ends then, and when the app is created again before that delete completed;
  - when another package (`firebase_storage_dart_platform` up to 0.2.1, `FlutterFireBridge` of
    `cloud_firestore_dart_flutterfire`) or your code created the `firebase_app_dart` app, or set its provider, and
    keeps it after the delete: delete that `firebase_app_dart` app or replace its provider yourself.

  With `persistenceFor`, writes that were not sent before the delete stay on disk, and the client of the app created
  again sends them with its own user's token, as the official SDKs do; return a persistence for a directory per user
  from `persistenceFor` to keep them apart.
- After a delete that failed, a product that shares an app that this package found goes without a token until Database
  is used again, because the provider this package installed was taken out.

## 0.1.0

- First version. An implementation of the platform interface of the official `firebase_database` plugin (13.1.0,
  `firebase_database_platform_interface` 0.4.3+10) on top of `firebase_database_dart`, so that an app keeps the
  official API. It is not affiliated with or endorsed by Google or Firebase.
- It registers itself on Linux, where FlutterFire has no plugin for `firebase_database`, and on Windows when it is a
  direct dependency, in place of FlutterFire's C++ plugin. On other platforms `FirebaseDatabaseDart.use()` selects
  it. Web is not supported.
- Where it ran. Windows 11 x64 (Flutter 3.47.8, debug): the example app passes its 4 integration tests against the
  Database emulator. Linux x64 (Debian 13 container): the example app builds and passes its 4 integration tests under a
  virtual display. macOS with the host test runner: FlutterFire's own `firebase_database` integration suite (77 tests)
  through the adapter, against the emulator, 76 pass and 1 skips itself. The package has 328 tests, 5 of them skipped
  without the emulator. That suite has not run on Linux or Windows. Not run: a release build of a desktop app, a real
  display, anything on Android, iOS or the web.
- Verified against production. Not through this adapter. The client underneath, `firebase_database_dart`, ran its
  verification kit (41 checks; all 41 ran as one run on 2026-11-27 against a dedicated database instance of one
  Firebase project, and all 41 passed; earlier runs, checks 1 to 39 and checks 40 and 41 each alone, passed too).
- Known limits:
  - Settings are captured when the client is created, at the first read, write or listen of an instance. After that
    `useDatabaseEmulator` with another host throws a `StateError`, and `setPersistenceEnabled` and
    `setPersistenceCacheSizeBytes` are ignored with a debug message.
  - An instance is never replaced and never released. After an app is deleted and created again under the same name
    with other options while an instance of the earlier app is kept, each call that needs a new client throws a
    `StateError` for the rest of the process, unless the app is created again with the earlier options; use another
    app name or restart. (README, "Emulator, logging, deleting an app", and "How it differs from the official
    plugin".)
  - A client made while `FirebaseApp.delete()` runs is not closed by that delete, nor by a later one, on the native and
    web cores (the Dart core of Linux closes it); the object keeps using it after the app is created again. (README,
    "Emulator, logging, deleting an app".)
  - Persistence is injected as a factory (`persistenceFor`), not switched on by the native SDK.
  - Long polling is not supported.
  - `DatabasePlatform.getChannelArguments` is not overridden and throws `UnimplementedError`.
  - On platforms other than Linux and Windows the native SDK stays in the build, unused.
- Differences from the official plugin are in the README, "How it differs from the official plugin". Differences of
  the client from the JS SDK are in section 25 of `docs/database_decisions.md` and in the client's README, "How it
  differs from the JS SDK".
- One instance and client per app and database: `instance` and `instanceFor` with the same database share them.
- A change event of the token provider is a signal for the client, which fetches the token from the provider (an
  empty token means signed out); the adapter never forwards a placeholder as a token, also from
  `FlutterFireAuthTokenProvider`, whose events hold a marker.
- `FirebaseApp.delete()` closes the app's clients on every platform, except a client made while the delete runs (see
  the limits). An app created again under the same name with the same options keeps its `FirebaseDatabase` objects
  working: the next call creates a new client with the settings the object had.
- Closing the client or deleting the app is not an error: every stream ends with done and no error event. A stream
  also ends, after the error, when the server cancels its listen. A pending `once()` then fails with `StateError`
  "No element", and `get()` and the other Futures with `database-closed`.
- The emulator only through `useDatabaseEmulator` (no environment variable); client warnings and errors are printed
  also with logging off; an event stream creates the client when it is listened to, not when it is made.
- `FirebaseDatabaseDart.use` takes `tokenProviderFor`, `appCheckProviderFor`, `persistenceFor` (a factory from
  the cache size to the client's persistence) and `useDartCore`; `FirebaseDatabaseDart.clientFor(app)` returns the
  client behind an instance.
- Transactions: the handler gets a fresh mutable copy of the value on each run, its exception is rethrown
  unchanged, an abort completes with `committed: false` and the snapshot it saw.
- `onDisconnect()`: `set`, `setWithPriority`, `update`, `remove` and `cancel`.
- Fixed on purpose against FlutterFire: child snapshots keep their priority, the snapshot of a child event has
  the child's reference, and a null cursor stays null.
