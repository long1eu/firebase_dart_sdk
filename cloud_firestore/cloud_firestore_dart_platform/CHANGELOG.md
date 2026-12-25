## 0.3.3

- Documentation: with `FlutterFireBridge.useAuthForAdapters()`, the README told apps to wait for
  `authStateChanges()` before a write that must belong to a new user. That is not enough (the plugin's auth-state
  event can come before the bridge has seen its ID-token event): `await FlutterFireBridge.waitForCurrentUser()`.
- Requires `cloud_firestore_dart` 0.4.5, which has the fix for requests made in an auth listener.

## 0.3.2

- Security: two FlutterFire apps whose names differ only in leading or trailing white space ("x" and " x") are
  refused with a `StateError` while both exist (#485). `firebase_app_dart` keeps a name without that white space, so
  the two shared one `firebase_app_dart` app, and the second to be used ran on the token providers of the first:
  its Firestore read and wrote as the user of the first app.

## 0.3.1

- 0.3.0 left out of its CHANGELOG: the `settings` setter refuses every setting `cloud_firestore_dart` refuses (a
  `cacheSizeBytes` below the minimum, for example) at the call also before the first operation. Before, with no
  client running yet, that error came at the first operation; with a running client it already came at the call.
- `useFirestoreEmulator(host, port, sslEnabled: true)` of `cloud_firestore` reaches this adapter as settings with
  `sslEnabled: true`: the adapter does not apply the emulator host rule to that call, and connects to the host as a
  plain TLS host, as `Settings(host: 'host:port')` does. An emulator behind TLS under a suffix the rule refuses (on
  Cloud Run, `*.run.app`) therefore keeps working here.
- The documentation names `FirebaseAuth`, the new name of `FirebaseUserAuth` in `firebase_auth_providers_dart`
  0.6.0.
- Requires firebase_app_dart ^0.3.0.

## 0.3.0

### Breaking changes

- Security: settings without TLS (`useFirestoreEmulator`, or `Settings(host: ..., sslEnabled: false)`) must name an
  emulator: the host and the port are read by the emulator host rule of `cloud_firestore_dart` (see its CHANGELOG).
  Before, `useFirestoreEmulator('nam5-firestore.googleapis.com', 443)` sent the ID token and the App Check token in
  clear text. What was accepted and now throws an `ArgumentError`, which does not repeat the host:
  - A production host of Google or Firebase, or a subdomain of one: use TLS, which is the default of `Settings`.
  - A Cloud Workstations host (`*.cloudworkstations.dev`): pass `sslEnabled: true` to `useFirestoreEmulator`. On the
    web `cloud_firestore` does not pass that argument to the platform implementation, so set
    `settings = Settings(host: 'host:443', sslEnabled: true)` there.
  - A name with `_` (`firestore_emulator`, a Docker Compose service name): rename the service with `-`.
  - An IPv6 zone id (`fe80::1%en0`): it is kept only with TLS. Use an address without a zone, or a name.
  - A numeric spelling of an IPv4 address (`127.1`), a trailing dot (`localhost.`).
- The refusal comes at the call (`useFirestoreEmulator`, the `settings` setter), also when the client is already
  running, and leaves the settings as they were. Android's mapping of `localhost` to `10.0.2.2` is accepted.
- Requires the release of `cloud_firestore_dart` with this rule.

### Other changes

- `useDartCore: true` no longer replaces a `firebase_core` implementation that is already in place: like the
  default, it installs the pure-Dart core only over the method-channel one. Before, it replaced any core but this
  package's own, so with two adapters of this repository in one app (Firestore and Storage, say) the second
  `use(useDartCore: true)` dropped the first one's core and the apps made on it. Every FlutterFire adapter of this
  repository now follows the same rule: the first to install a core keeps it, and all of them see the same apps.
- The read of the app's identity at `Firebase.initializeApp` (Android) is `readAppIdentityAtInitializeApp` of
  `firebase_app_identity` (`^0.1.2`), not a copy in this package; the behaviour is unchanged.

## 0.2.1

- README: the status line no longer names a version; the CHANGELOG lists what each version changed.

## 0.2.0

- **Breaking: the signed-in user by default.** Without `tokenProviderFor` the requests go as the signed-in user of
  the auth implementation registered at the start of `main` (`HostAuth` of `firebase_app_dart`):
  `firebase_auth_dart_platform` registers itself in `FirebaseAuthDart.use()`, and for the official `firebase_auth`
  the app calls `FlutterFireBridge.useAuthForAdapters()` of `cloud_firestore_dart_flutterfire`. Before, such an
  app sent no user. With no auth implementation registered, or for an app opted out there
  (`shareUserWithAdapters`), there is still no user, and one line says so. A write issued before the stored session of a start is restored is queued for no user and is not sent as the restored user: await `FirebaseAuth.instance.authStateChanges().first` before the first write.
- **Breaking:** a `tokenProviderFor` that returns null throws a `StateError` (it meant "no user"): leave it out.
  A `tokenProviderFor` also throws a `StateError` when the app already runs as the default user because another
  platform package of this repository was used first without one: before, the provider was dropped without a
  word. Pass the same `tokenProviderFor` to every package of an app, or to none.
- **Breaking:** registers itself on Windows and macOS too (a `dartPluginClass` for both). Listed as a direct
  dependency, it replaces the native implementation inside `cloud_firestore`, which should leave the build (proven on Windows only; not yet run on macOS), with no code in
  `main()`; `firebase_core` stays native. As a transitive dependency the native one still wins, and the app calls
  `use()` as before. Not run on macOS yet.
- **Breaking:** the offline cache is on disk by default: without `openDatabase`, SQLite files of
  `cloud_firestore_dart_sqlite` (new dependency, with `path_provider`) in `firestore` under the application support
  directory, found at the first open. `Settings(persistenceEnabled: false)` keeps an instance in memory, and an
  `openDatabase` passed to `use()` still wins. On the web, and under `flutter test`, the cache stays in memory (on the
  web SQLite needs `setup_web` of `cloud_firestore_dart_sqlite`). When that cache cannot be opened, the instance keeps
  it in SQLite in memory (`sqliteMemoryOpener()`, new in `cloud_firestore_dart_sqlite`) and prints one line.
- On Android, `use()` has `Firebase.initializeApp` first read the app's package name and signing SHA-1 through
  `firebase_app_identity` (new dependency) and pass them to `FirebaseOptions.setAndroidApp`, once, so that an API key
  limited to the app accepts the requests. The app no longer calls `AppIdentity.setAndroidApp()` itself; it calls
  `use()` before `Firebase.initializeApp`. Nothing changes on other platforms or under `flutter test`.
- Needs Flutter 3.38 (that of `firebase_app_identity`).

## 0.1.4

- **Security: a FlutterFire app created again under a name no longer inherits the token provider of the app deleted
  before it.** A `firebase_app_dart` app, its token and App Check providers and the clients on it now serve only the
  FlutterFire app they were made for. Before, a first use of Firestore while `FirebaseApp.delete()` of its app ran (or a
  use by another platform package of this repository in that time) left a `firebase_app_dart` app, or a provider on an
  app set up from outside, that the next app of the name went on using: its requests could carry the ID token of the
  earlier app's user. Now the app this package creates carries the FlutterFire app as its `host`, and so does a provider
  it installs on an app it finds (`firebase_app_dart` 0.2.4). The first call for an app created again deletes an app
  that outlived its host, which closes the clients on it, and creates a new one; it removes a provider that outlived its
  host; and it asks `tokenProviderFor` and `appCheckProviderFor` for the new app. When a factory throws, the app created
  for that call is deleted and the next call asks the factories again.
- A `FirebaseFirestore` instance uses its `cloud_firestore_dart` instance only for the FlutterFire app it was started
  for. When that app was deleted, also when the instance was first used while the delete ran, the next use terminates it
  and starts a new one for the app that holds the name now; an app created again with other options is refused with a
  `StateError` in that case too (before, an instance first used while the delete ran served it). Deleting the
  FlutterFire app terminates the instance also when its `firebase_app_dart` app was set up from outside and is kept. The
  snapshot listeners of an instance terminated this way end with a `cancelled` error; before, they stayed open without
  events.
- Deleting a `firebase_app_dart` app that outlived its FlutterFire app closes, once, the clients that other packages
  still have on it; the platform packages of this repository create new ones at their next use. `cloud_firestore_dart`
  has one instance per app and database, so terminating it ends the listeners of everybody who holds that instance.
- Limits of the above. Code that reads the `firebase_app_dart` app directly (not through a platform package of this
  repository), between the end of a delete and the first call of any of these packages for the app created again, still
  gets the earlier app, or the provider installed while the delete ran: nothing runs at the end of a delete for a
  service that `firebase_core` has forgotten. And the `firebase_app_dart` app of the default FlutterFire app outside the
  web has no host, and the providers installed for it have none: `delete()` of that app always fails, so its app is
  never replaced and nothing is taken back from it. It keeps its providers after such a delete; one that the delete
  disposed (that of `firebase_auth`) gives no token from then on, so its requests fail closed instead of going as
  another user. A `firebase_app_dart` app set up from outside (without a host) is not deleted either: the first call
  for the app created again removes the provider installed while the delete ran and installs one made for the new app,
  which a client of the earlier app still held on that app may read. `FirebaseApp.delete()` awaits the closing of the
  clients made for the app, so a terminate that hangs delays it. `tokenProviderFor` must return a live provider made
  for the app it is given, not one kept from an earlier app of the name.
- Limit: a `cloud_firestore_dart` instance takes its token provider when it starts. One started while the delete of
  its FlutterFire app ran, on a `firebase_app_dart` app set up from outside, keeps the provider of that time, and so do
  its `WriteBatch` and `Transaction` objects, until the next use of this package for the app created again terminates
  it (or that app is deleted).
- Ending an instance of an earlier FlutterFire app terminates its `cloud_firestore_dart` instance, which is shared by
  everyone who uses that `firebase_app_dart` app and database: the listeners that `cloud_firestore_dart_flutterfire`
  or another package opened on it end with `cancelled` too, and their writes not yet sent from a memory cache are
  lost. This package cannot tell those users from a provider that is gone, so it terminates.
- A `firebase_app_dart` app that another package set up without a token provider gets the one of `tokenProviderFor`,
  as with the Storage, Realtime Database, Remote Config and Analytics adapters. Before, Firestore requests on that app
  went without a user. The Storage, Realtime Database, Remote Config and Analytics adapters now also delete the app
  they created with its FlutterFire app: whichever of the five creates the shared app, it is deleted with the
  FlutterFire app, and each adapter installs its own provider only on an app that has none. The providers themselves
  are those of the adapter that came first; this package has no App Check setting, so an app it creates has an App
  Check provider only once another adapter installs one, and Firestore sends App Check tokens only when that happened
  before its instance started.
- While `FirebaseApp.delete()` of `firebase_core` runs, a Firestore call that needs the `firebase_app_dart` app throws
  `firebase_core`'s `no-app`, as it does once the delete is done, and creates nothing. `firebase_core` disposes the
  services of the app first and forgets them only after the delete of the platform, and `Firebase.app` returns the app
  in between. Before, a call made then created a new `firebase_app_dart` app that nothing deleted: a FlutterFire app
  created again with the same options used it with the token provider of the deleted app, and with other options every
  adapter threw a `StateError` until the restart. Two limits: a package's first call for the app that comes while the
  delete runs still creates one when there is none of the name (the first call for a FlutterFire app created again under
  the name deletes it, see above); and after a delete of another app than the default one failed, the calls throw
  `no-app` until a delete succeeds.
- `dartAppFor` finds the `firebase_app_dart` app of a FlutterFire app whose name has leading or trailing white space,
  which `firebase_app_dart` keeps without it; before, the second call for that app threw a `DuplicateAppException`.
- The constraint on `firebase_app_dart` is `^0.2.4` instead of `^0.2.0`, the version this package is developed and
  tested with.

## 0.1.3

- Deleting a FlutterFire app (`FirebaseApp.delete()` of `firebase_core`) deletes the `firebase_app_dart` app that
  this package created for it, which shuts down its `cloud_firestore_dart` instances, on every platform; before, only
  the Dart core of Linux did. Only an app this package created is deleted: when the Storage, Realtime Database, Remote
  Config or Analytics adapter created the shared `firebase_app_dart` app first, it has no such hook, and outside
  Linux it stays (with its token provider) after the FlutterFire app is deleted. When this package created it, a
  FlutterFire app created again under the same name with the same options gets a new `firebase_app_dart` app, and
  `tokenProviderFor` is asked again. Before, the earlier app and its token
  provider stayed in use: with `FlutterFireAuthTokenProvider(FirebaseAuth.instanceFor(app: app))` that is the
  `FirebaseAuth` of the deleted app, which `firebase_auth` has disposed. A `firebase_app_dart` app that another
  package set up is not deleted, and neither is that of the default app outside the web, whose `delete()` always
  fails.
- A host with NUL or another control character (U+0000 to U+001F, U+007F to U+009F) is refused with an
  `ArgumentError` that does not repeat it, by `useFirestoreEmulator` and the `settings` setter, as by `Settings` of
  `cloud_firestore_dart`.
- The instances are kept by the pair of app name and database id, no longer by the two joined with `|`, which was
  the same text for the app `a` with the database `b|c` and the app `a|b` with the database `c`. `cloud_firestore`
  itself still keys its `FirebaseFirestore` objects by the joined text.
- A deleted `firebase_app_dart` app is no longer created again for a deleted FlutterFire app. When another package
  deletes the `firebase_app_dart` app (which shuts down its `cloud_firestore_dart` instance), the next operation starts
  a new instance on a new `firebase_app_dart` app while the FlutterFire app exists (with the `settings` set in
  between, which no longer go to the shut-down instance); when the FlutterFire app was
  deleted too, it throws `firebase_core`'s `no-app`, as `Firebase.app` does, and creates nothing. Before, the
  shut-down instance stayed in use and its operations failed with `failed-precondition` ("The client has already been
  terminated"), and a later start (after `terminate`) created the `firebase_app_dart` app again even without the
  FlutterFire app. A `WriteBatch` or transaction opened before the deletion stays on the shut-down instance and still
  fails with `failed-precondition`. When the FlutterFire app was deleted and created again with other options, the
  next start throws a `StateError`, as the Realtime Database adapter does, instead of using the earlier options.
- An IPv6 emulator host is read correctly, with or without brackets: `useFirestoreEmulator('::1', 8080)`,
  `('[::1]', 8080)`, `('fe80::1', 8080)` and `('[fe80::1]', 8080)` reach the emulator at that address, also through
  `Settings(host: '[::1]:8080')`. A bracketed host used to reach `cloud_firestore_dart` with its brackets, and on the
  web a bare one was put into the URL without them. A zone id (`fe80::1%en0`, `[fe80::1%en0]:8080`) still reaches the
  socket, as in 0.1.2, except one written as in a URL (`fe80::1%25en0`; a numeric zone such as `%25` stays valid); on
  the web, where browsers cannot use one in a URL, it throws an `ArgumentError`. So do a port
  inside the host (`useFirestoreEmulator('localhost:8080', 8080)`), a port outside 1 to 65535, and whitespace, `/`,
  `@`, `?`, `#`, `\` or a leading `+` in the host, when the host is set rather than at the first operation. The
  message does not repeat the host.

## 0.1.2

No code change. A shorter package description (it was 208 characters, which pub.dev scores as too long) and the
topic `linux`.

## 0.1.1

- The constraint on `cloud_firestore_dart` is `>=0.2.0 <0.4.0` instead of `^0.2.0`, so that the package can be used with
  `cloud_firestore_dart` 0.3.0. No code change.
- README: records the first Windows run (Windows 11 x64, Flutter 3.47.8, against the emulator):
  `CloudFirestoreDart.use()` replaced the native Firestore of `cloud_firestore` in
  `examples/flutterfire_on_windows`, whose integration tests passed, sum and average aggregations included. No
  code change.
- README: the package was tried in a Flutter Linux desktop app (`examples/flutterfire_on_linux`, Debian 13 x86_64,
  Flutter 3.44.9): automatic registration, `Firebase.initializeApp`, listeners, writes, batch, transaction, query and
  the disk cache, against the emulator.

## 0.1.0

- First version, built against the 0.2 API of `cloud_firestore_dart`: an implementation of `FirebaseFirestorePlatform` (the platform interface of the official
  `cloud_firestore` plugin) on top of `cloud_firestore_dart`, so that an app keeps the official API.
- Registers itself on Linux; `CloudFirestoreDart.use()` selects it on any other platform.
- `DartFirebaseCore`: a small pure-Dart `firebase_core` implementation, installed on Linux, where `firebase_core` has
  none.
- Token providers for the signed-in user through `CloudFirestoreDart.use(tokenProviderFor: ...)`, for example
  `FlutterFireAuthTokenProvider` of `cloud_firestore_dart_flutterfire` or `FirebaseUserAuth` of
  `firebase_auth_providers_dart`.
- Not implemented: Pipelines (`pipeline`, `executePipeline`) and `TransactionPlatform.commands`; both throw
  `UnimplementedError`.
