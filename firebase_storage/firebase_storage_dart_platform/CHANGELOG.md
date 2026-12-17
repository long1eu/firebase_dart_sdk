## Unreleased

- Security: two FlutterFire apps whose names differ only in leading or trailing white space ("x" and " x") are
  refused with a `StateError` while both exist (#485). `firebase_app_dart` keeps a name without that white space, so
  the two shared one `firebase_app_dart` app, and the second to be used ran on the token providers of the first:
  its Storage requests went as the user of the first app.

## 0.3.4

- Uploads (`putData`, `putString`, `putFile` and their tasks) fail with `invalid-checksum` when the MD5 of the data
  is not the `md5Hash` the server returns, or the `md5Hash` given in the metadata is not that of the data: the check
  of `firebase_storage_dart` (unreleased). The object stays as written.

## 0.3.3

- No change in the API: `getDownloadURL`, `getMetadata` and `getData` call the renamed methods of
  `firebase_storage_dart` 0.4.0 (`getDownloadUrl`, `getMetadata`, `getData`).
- Requires firebase_app_dart ^0.3.0 and firebase_storage_dart ^0.4.0.

## 0.3.2

- `useDartCore: true` no longer replaces a `firebase_core` implementation that is already in place: like the
  default, it installs the pure-Dart core only over the method-channel one. Before, it replaced any core but this
  package's own, so with two adapters of this repository in one app (Firestore and Storage, say) the second
  `use(useDartCore: true)` dropped the first one's core and the apps made on it. Every FlutterFire adapter of this
  repository now follows the same rule: the first to install a core keeps it, and all of them see the same apps.
- Security, with `firebase_storage_dart` after 0.2.3: the host of `useStorageEmulator` and the value of
  `FIREBASE_STORAGE_EMULATOR_HOST` are read by the one emulator host rule of these packages. A production host of
  Google or Firebase, a name with `_` or `%`, an IPv6 zone id, a port outside 1 to 65535 or an IPv4 address in
  another spelling than `127.0.0.1` is refused: the next use of the instance (the creation of its client) throws
  an `ArgumentError` that does not contain the value, and nothing is sent. Before, such a value was used or
  refused by a narrower check. The changelog of `firebase_storage_dart` lists the values and what to write
  instead.

## 0.3.1

- Keeps its clients in an identity set: a `FirebaseStorage` of `firebase_storage_dart` now equals another of the same
  app, bucket and server, and the client a setter replaced must not be taken for the new one.

## 0.3.0

- **Breaking: the signed-in user by default.** Without `tokenProviderFor` the requests go as the signed-in user of
  the auth implementation registered at the start of `main` (`HostAuth` of `firebase_app_dart`):
  `firebase_auth_dart_platform` registers itself in `FirebaseAuthDart.use()`, and for the official `firebase_auth`
  the app calls `FlutterFireBridge.useAuthForAdapters()` of `cloud_firestore_dart_flutterfire`. Before, such an
  app sent no user. With no auth implementation registered, or for an app opted out there
  (`shareUserWithAdapters`), there is still no user, and one line says so.
- **Breaking:** a `tokenProviderFor` that returns null throws a `StateError` (it meant "no user"): leave it out.
  A `tokenProviderFor` also throws a `StateError` when the app already runs as the default user because another
  platform package of this repository was used first without one: before, the provider was dropped without a
  word. Pass the same `tokenProviderFor` to every package of an app, or to none.
- **Breaking:** registers itself on Windows and macOS too (a `dartPluginClass` for both). Listed as a direct
  dependency, it replaces the native implementation inside `firebase_storage`, which should leave the build (proven on Windows only; not yet run on macOS), with no code in
  `main()`; `firebase_core` stays native. As a transitive dependency the native one still wins, and the app calls
  `use()` as before. Not run on macOS yet.

## 0.2.3

- **Security: a FlutterFire app created again under a name no longer inherits the token provider of the app deleted
  before it.** A `firebase_app_dart` app, its token and App Check providers and the clients on it now serve only the
  FlutterFire app they were made for. Before, a first use of Storage while `FirebaseApp.delete()` of its app ran (or a
  use by another platform package of this repository in that time) left a `firebase_app_dart` app, or a provider on an
  app set up from outside, that the next app of the name went on using: its requests could carry the ID token of the
  earlier app's user. Now the app this package creates carries the FlutterFire app as its `host`, and so does a provider
  it installs on an app it finds (`firebase_app_dart` 0.2.4). The first call for an app created again deletes an app
  that outlived its host, which closes the clients on it, and creates a new one; it removes a provider that outlived its
  host; and it asks `tokenProviderFor` and `appCheckProviderFor` for the new app. When a factory throws, the app created
  for that call is deleted and the next call asks the factories again.
- A `FirebaseStorage` instance uses its client only for the FlutterFire app it was created for. When that app was
  deleted, also when the instance was first used while the delete ran, the next use closes the client and creates a new
  one for the app that holds the name now; an app created again with other options is refused with a `StateError` in
  that case too (before, an instance first used while the delete ran served it). Deleting the FlutterFire app closes
  every client the instance created, also those that a settings change replaced and those on a `firebase_app_dart` app
  set up from outside, which is kept: an upload in flight then fails, with `firebase_core`'s `app-deleted` when its
  `firebase_app_dart` app went with it.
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
  clients made for the app, so a close that hangs delays it. `tokenProviderFor` and
  `appCheckProviderFor` must return a live provider made for the app they are given, not one kept from an earlier app
  of the name.
- A client of an earlier FlutterFire app of the name that is still held (an upload or a download in progress) on a
  `firebase_app_dart` app that is kept refuses its next request with a `StateError`, without sending it, once the token
  or App Check provider of that app, or its host, is not the one the client was made with: another package's first
  call for the app created again installs a provider made for the new app there, and the client reads the provider at
  each request. While the FlutterFire app of the client exists, a provider installed since is used. The token of the
  refused request may have been asked for; it is not sent.
- A client that a settings change (`useStorageEmulator`, `setMax*RetryTime`) replaced is closed once nothing that
  started on it runs any more; before, each one was kept until the FlutterFire app was deleted.
- As in 0.2.2, while `FirebaseApp.delete()` runs, a Storage call that needs the `firebase_app_dart` app throws `firebase_core`'s
  `no-app`, as it does once the delete is done, and creates nothing: `firebase_core` has disposed the services of the
  app by then, and an app created in that time would not be deleted with the FlutterFire app. Two limits: a package's
  first call for the app that comes while the delete runs still creates one when there is none of the name (the first
  call for a FlutterFire app created again under the name deletes it, see above); and after a delete of another app than
  the default one failed, the calls throw `no-app` until a delete succeeds.
- `dartAppFor` finds the `firebase_app_dart` app of a FlutterFire app whose name has leading or trailing white space,
  which `firebase_app_dart` keeps without it; before, the second call for that app threw a `DuplicateAppException`.
- The constraints on `firebase_app_dart` and `firebase_storage_dart` are `^0.2.4` and `^0.2.1` instead of `^0.2.0`, the
  versions this package is developed and tested with.

## 0.2.2

- **Upgrade `firebase_database_dart_platform` to 0.1.1 as well if you use it: each package fixes only its own part.**
- **Security fix. Affected: every version up to and including 0.2.1, on platforms other than Linux with the Dart core
  of this repository, in an app that deletes a FlutterFire app (`FirebaseApp.delete()`) and creates one again under the
  same name in the same process.** Storage requests of the new app were sent with the ID token and the App Check token
  of the providers made for the deleted app, so they could run as the user who was signed in there. Now a
  `firebase_app_dart` app that this package created is deleted with its FlutterFire app, a provider that it installed on
  another package's app is taken back, and the factories are asked again for the new app. An operation or a task still
  running when the delete starts sends nothing more and fails with `core/app-deleted` when Storage created the
  `firebase_app_dart` app (the normal case; it is deleted with the FlutterFire app), or with `firebase_core`'s `no-app`
  on an app that Storage found; a single request already sent completes.
- **What to do:** upgrade. `tokenProviderFor` and `appCheckProviderFor` must return a provider made for the app they are
  given. Until you upgrade, restart the process instead of creating an app again under a name, or use a new name.
- A `firebase_app_dart` app that another package set up without a token provider now gets the one of
  `tokenProviderFor`; before, Storage requests on it went without a user. Clients that other packages create on that app
  later get it too. A provider that somebody else set is never replaced, and an app that this package did not create is
  never deleted.
- While `FirebaseApp.delete()` runs, and after one that failed until one succeeds, a Storage call throws `no-app` and
  creates nothing (not for the default app outside the web, whose delete always fails). After a delete that failed,
  Firestore or another product that shares an app that Storage found goes without a token,
  because the provider Storage installed was taken back. When a factory throws, the app created for the call is
  deleted and the next call asks again.
- Not fixed by this version: a provider that another package or your program set on the `firebase_app_dart` app stays.
  With `firebase_database_dart_platform` 0.1.0 used before Storage and its own `tokenProviderFor`, outside that Dart
  core, Storage still sends the token of Database's provider after the app was created again; restart the process or use
  a new name. A first use of Storage while a delete runs leaves its provider on the `firebase_app_dart` app until
  Storage's next use; another package used in between can take it, and keeps it. A factory that returns a provider (or
  a `FirebaseAuth`) kept from the deleted app is not detected.

## 0.2.1

- A deleted `firebase_app_dart` app is no longer created again for a deleted FlutterFire app. When another package
  deletes the `firebase_app_dart` app, the next call creates a new client on a new `firebase_app_dart` app while the
  FlutterFire app exists; when the FlutterFire app was deleted too, it throws `firebase_core`'s `no-app`, as
  `Firebase.app` does, and creates nothing; `FirebaseStorageDart.clientFor` too. Before, the client of the deleted
  app stayed in use and its calls failed with `firebase_core`'s `app-deleted`, and a new client (after a retry-time
  setter) created the `firebase_app_dart` app again even without the FlutterFire app. When the FlutterFire app was
  deleted and created again with other options, a new client throws a `StateError`, as the Realtime Database adapter
  does, instead of using the earlier options.
- Documentation of `FirebaseStorageDart.use`: when the App Check provider reports a failure, the request carries
  its placeholder token in the `X-Firebase-AppCheck` header (`FlutterFireAppCheckProvider` of
  `cloud_firestore_dart_flutterfire` 0.1.3 does so); it goes without the header only when the provider throws or
  gives an empty token. No change in this package's code.

## 0.2.0

- `writeToFile` runs on the `DownloadTask` of `firebase_storage_dart` 0.2.0: a pause closes the connection
  and resuming asks for the rest with a `Range` request, a network failure is resumed the same way, and an
  object overwritten during the download fails the task with `object-changed`.

## 0.1.2

- `FirebaseStorageDart.use` takes `appCheckProviderFor`: the App Check token of each FlutterFire app goes in the
  `X-Firebase-AppCheck` header. With `firebase_app_check`, return a `FlutterFireAppCheckProvider` of
  `cloud_firestore_dart_flutterfire` built on `FirebaseAppCheck.instanceFor(app: app)`. Without it, or when App
  Check has no token, requests go without the header and nothing fails. A `firebase_app_dart` app that already
  exists without an App Check provider gets this one.

## 0.1.1

- `FirebaseStorageDart.use` takes `maxConcurrentUploads` and `maxUploadChunkSize`, passed to each
  `firebase_storage_dart` client (0.1.1): uploads are queued per app and bucket, and on the VM an upload of bytes
  or a file goes as one streamed request unless chunks are set.

## 0.1.0

- First version: an implementation of `FirebaseStoragePlatform` (the platform interface of the official
  `firebase_storage` plugin) on top of `firebase_storage_dart`, so that an app keeps the official API.
- Registers itself on Linux; `FirebaseStorageDart.use()` selects it on any other platform. Under `flutter test` the
  registration leaves `firebase_core` alone.
- A small pure-Dart `firebase_core` implementation, installed on Linux only while `firebase_core` has no other one.
- Instances per app and bucket, the three retry times, `useStorageEmulator` (and `FIREBASE_STORAGE_EMULATOR_HOST`),
  references, metadata, download URLs, delete, list, `getData`, and tasks for `putData`, `putString`, `putFile` and
  `writeToFile` with progress, pause, resume and cancel.
- `tokenProviderFor` gives the requests a user; `FirebaseStorageDart.clientFor(app)` returns the client behind an
  instance.
- Not supported: `putBlob` (web only).
