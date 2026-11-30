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
