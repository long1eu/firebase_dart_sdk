## Unreleased

- Security: two FlutterFire apps whose names differ only in leading or trailing white space ("x" and " x") are
  refused with a `StateError` while both exist (#485). `firebase_app_dart` keeps a name without that white space, so
  the two shared one `firebase_app_dart` app, and the second to be used ran on the token providers of the first:
  its operations went as the user of the first app.
- `cacheSettings` is no longer ignored: it turns on the cache of whole query results of
  `firebase_data_connect_dart`. No store is set for `CacheStorage.persistent`: the cache is in memory, with one
  warning, unless the app sets `FirebaseDataConnect.persistentCacheStore`.

## 0.1.0

- First version, taken from git through `dependency_overrides` (not published: the name belongs to FlutterFire). The
  library `package:firebase_data_connect/firebase_data_connect.dart` exports the names of FlutterFire's
  `firebase_data_connect` 0.4.2, so that generated Data Connect code compiles unchanged, and runs it on
  `firebase_data_connect_dart`.
- `FirebaseDataConnect.instanceFor({app, sdkType, connectorConfig, cacheSettings})` takes the FlutterFire
  `FirebaseApp` (by default `Firebase.app()`), caches one instance per app name and connector, and runs it on the
  `firebase_app_dart` app of the same name and options (the `dartAppFor` of the adapters of this repository; a copy
  of Storage's). A FlutterFire app deleted and created again under the name gets a new instance.
- The calls go as the signed-in user of the registered auth implementation (`FirebaseAuthDart.use()`,
  `FlutterFireBridge.useAuthForAdapters()`). `FirebaseDataConnectDart.use({tokenProviderFor, appCheckProviderFor,
  useDartCore})`, in `package:firebase_data_connect/firebase_data_connect_dart_setup.dart`, changes that and adds
  App Check. On Linux the package installs a pure-Dart `firebase_core` before `main()` when no other package did.
