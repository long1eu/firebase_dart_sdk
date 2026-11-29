## (unreleased)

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
