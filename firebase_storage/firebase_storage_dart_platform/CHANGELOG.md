## 0.2.2 (unreleased)

- The constraint on `firebase_storage_dart` is `^0.3.0` instead of `^0.2.1`. 0.3.0 removes the deprecated test
  parameters of the `FirebaseStorage` constructor, which this package does not use.
- Deleting a FlutterFire app (`FirebaseApp.delete()` of `firebase_core`) deletes the `firebase_app_dart` app that
  this package created for it, on every platform, as the Firestore platform package does; before, only the Dart core
  of Linux did. A FlutterFire app created again under the same name then gets a new `firebase_app_dart` app, and
  `tokenProviderFor` and `appCheckProviderFor` are asked again, instead of the earlier app keeping the providers of
  the deleted app. An app that another package set up is not deleted, and neither is that of the default app outside
  the web, whose `delete()` always fails.
- A `firebase_app_dart` app that another package set up without a token provider (for example the Firestore platform
  package without `tokenProviderFor`) gets the one of `tokenProviderFor`. Before, Storage requests on that app went
  without a user, so the result depended on which package set up the app first.
- While `FirebaseApp.delete()` runs, a Storage call that needs the `firebase_app_dart` app throws `firebase_core`'s
  `no-app`, as it does once the delete is done, and creates nothing: `firebase_core` has disposed the services of the
  app by then, and an app created in that time would not be deleted with the FlutterFire app. Two limits: a package's
  first call for the app that comes while the delete runs still creates one when there is none of the name, which the
  FlutterFire app created again takes over: that package's next call for the name uses it and deletes it with that app,
  and it keeps its first providers; and after a delete of another app than the default one failed, the calls throw
  `no-app` until a delete succeeds.
- `dartAppFor` finds the `firebase_app_dart` app of a FlutterFire app whose name has leading or trailing white space,
  which `firebase_app_dart` keeps without it; before, the second call for that app threw a `DuplicateAppException`.
- The constraints on `firebase_app_dart` and `firebase_storage_dart` are `^0.2.3` and `^0.2.1` instead of `^0.2.0`,
  the versions this package is developed and tested with.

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
