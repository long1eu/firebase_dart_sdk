## 0.1.3

- No change in the API. The documentation names `FirebaseAuth`, the new name of `FirebaseUserAuth` in
  `firebase_auth_providers_dart` 0.6.0.
- Requires firebase_app_dart ^0.3.0.

## 0.1.2

- The wrapper that `readAppIdentityAtInitializeApp` installs on Android is a `MethodChannelFirebase`, so it still
  counts as `firebase_core`'s default implementation: an adapter's `use(useDartCore: true)` replaces it, as it replaces
  the unwrapped one.
- `readAppIdentityAtInitializeApp` (`package:firebase_app_identity/flutterfire.dart`): on Android, has FlutterFire's
  `Firebase.initializeApp` first pass the app's package name and signing SHA-1 to `FirebaseOptions.setAndroidApp`,
  once per process. It was a private copy in each of `cloud_firestore_dart_platform`, `firebase_auth_dart_platform`
  and `firebase_remote_config_dart_platform`. New dependency: `firebase_core_platform_interface`.

## 0.1.1

- README: the status line no longer names a version; the CHANGELOG lists what each version changed.

## 0.1.0

- `AppIdentity.apply`, `AppIdentity.apiKeyHeaders` and `AppIdentity.setAndroidApp`: the running
  app's package name and signing SHA-1 (Android) or bundle ID (iOS, macOS), read on the device.
