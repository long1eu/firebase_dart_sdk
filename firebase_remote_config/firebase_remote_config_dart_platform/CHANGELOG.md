## Unreleased

- The constraint on `firebase_app_dart` is `^0.2.4` instead of `^0.2.3`, the version this package is developed and
  tested with.
- **Security: a FlutterFire app created again under a name no longer inherits the token provider of the app deleted
  before it.** A `firebase_app_dart` app, its token and App Check providers and the clients on it now serve only the
  FlutterFire app they were made for. Before, a first use of Remote Config while `FirebaseApp.delete()` of its app ran
  (or a use by another platform package of this repository in that time) left a `firebase_app_dart` app, or a provider
  on an app set up from outside, that the next app of the name went on using: its requests could carry the ID token of
  the earlier app's user. Now the app this package creates carries the FlutterFire app as its `host`, and so does a
  provider it installs on an app it finds (`firebase_app_dart` 0.2.4). The first call for an app created again deletes
  an app that outlived its host, which closes the clients on it, and creates a new one; it removes a provider that
  outlived its host; and it asks `tokenProviderFor` and `appCheckProviderFor` for the new app. When a factory throws,
  the app created for that call is deleted and the next call asks the factories again.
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
  for the app created again removes the provider installed while the delete ran and installs one made for the new app.
  `FirebaseApp.delete()` awaits the closing of the clients made for the app, so a close that hangs delays it.
- Not to be released before `firebase_database_dart_platform` has the same `dartAppFor` block (with the hosts, and
  `firebase_app_dart` ^0.2.4): until then a `firebase_app_dart` app that the Realtime Database adapter creates while a
  delete runs has no host, so this package keeps its provider for the app created again, and the Database adapter does
  not delete an app that outlived its host.
- README: the status now records the first run in a Linux desktop build against a real project
  ([`examples/flutterfire_remote_config_on_linux`](https://github.com/long1eu/firebase_dart_sdk/tree/main/examples/flutterfire_remote_config_on_linux)).
- Deleting a FlutterFire app deletes the `firebase_app_dart` app that this package created for it, on every platform,
  as the Firestore platform package does. An app created again under the same name, also with other options, then
  gets new clients on a new `firebase_app_dart` app; the `internal` error for other options is left for a
  `firebase_app_dart` app that another package set up and still holds the old options. `dartAppFor` now has the
  checks of the other adapters (an existing app without a token provider gets the factory's, and an earlier
  `FirebaseApp` object of an app created again with other options throws a `StateError`); Remote Config passes no
  token provider and always asks with the current `FirebaseApp`, so neither changes its behaviour.
  `dartAppFor` also creates nothing while `FirebaseApp.delete()` runs, as in the other adapters; Remote Config
  already refused to create clients then (`internal`), and still does.
- After its FlutterFire app was deleted, a call that needs the clients throws `firebase_core`'s `no-app`, as
  `Firebase.app` does and as the Analytics and Realtime Database adapters do, instead of `internal`; nothing is
  created. A `firebase_app_dart` app deleted alone (by another package) still gets new clients on a new one.
- Follows the breaking changes of the unreleased `firebase_remote_config_dart` and `firebase_installations_dart`
  (the sealed exceptions, `fetchTimeout`, the renamed `ValueSource`, `KeyValueStore.remove`). The adapter keeps its
  API and behaviour: the warnings the Dart client reports on `onRealtimeWarning` are delivered as error events of
  `onConfigUpdated`, as before, and a fatal realtime error (a refused request, an Installations refusal) is delivered
  as an error event after which `onConfigUpdated` stays open, as before, although the Dart client's own stream now
  ends there. Only `realtime-unavailable` ends it, as before, and the client's close (also when the app is deleted)
  ends it and the adapter's subscription to the warnings.
- Follows the lifecycle change of `firebase_remote_config_dart` and `firebase_installations_dart` (a call after
  `close()` throws a `StateError`; `remote-config-closed` is now only a call in flight when the client closed). The
  adapter's behaviour is unchanged: it never calls a closed client, since it creates new clients after the app is
  deleted, and a call in flight at the deletion still reports `remote-config-closed` on the web and `internal` on the
  VM. `lastFetchStatus` maps a fetch status added in a later `firebase_remote_config_dart` to `failure`.
- `dartAppFor` finds the `firebase_app_dart` app of a FlutterFire app whose name has leading or trailing white space,
  which `firebase_app_dart` keeps without it; before, the second call for that app threw a `DuplicateAppException`.
- The `firebase_app_dart` app that a package's first call for the app creates while `FirebaseApp.delete()` runs is
  deleted by the first call for the FlutterFire app created again under the name, which creates a new one with providers
  made for that app (see above); before, nothing deleted it and it kept its first providers.
- While `FirebaseApp.delete()` runs, a call that needs the clients throws the documented `internal` also when this
  instance's clients for the app could not be created before (for example an app created again without a project id);
  before, it threw `firebase_core`'s `no-app` then.

## 0.1.0

- First version: an implementation of `FirebaseRemoteConfigPlatform` (the platform interface of the official
  `firebase_remote_config` plugin) on top of `firebase_remote_config_dart` and `firebase_installations_dart`, so that
  an app keeps the official API.
- Registers itself on Linux; `FirebaseRemoteConfigDart.use()` selects it on any other platform. Under `flutter test`
  the registration leaves `firebase_core` alone.
- A small pure-Dart `firebase_core` implementation, installed on Linux only while `firebase_core` has no other one.
- One Installations and one Remote Config client per app, sharing one store per isolate by default (a file store
  under the application support directory on the VM, IndexedDB on the web); `use(store:)` replaces it.
- Every error that leaves the adapter is a `FirebaseException` of the plugin `firebase_remote_config` with an
  interface code; anything unclassified is `internal`. `onConfigUpdated` reports errors through its stream. An app
  re-created under the same name with other options is not supported on the native and web cores until restart.
- `use(httpClient:)` serves both Installations and Remote Config.
- `fetch`, `activate`, `fetchAndActivate`, `ensureInitialized`, the getters, `getAll`, `setConfigSettings`,
  `setDefaults`, `setCustomSignals`, `lastFetchTime`, `lastFetchStatus` and `onConfigUpdated` (realtime, on every
  platform).
